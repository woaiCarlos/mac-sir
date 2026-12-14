import CoreAudio
import Foundation

/// Why talking to the virtual microphone failed.
public enum VirtualMicrophoneError: Error, Equatable, CustomStringConvertible {

    /// The HAL plug-in is not installed, or coreaudiod has not loaded it.
    case notInstalled

    /// CoreAudio answered with an error status.
    case audio(OSStatus)

    /// A property came back in a shape that could not be read.
    case unexpectedShape(String)

    public var description: String {
        switch self {
        case .notInstalled:
            return "the virtual microphone driver is not installed"
        case .audio(let status):
            return "CoreAudio returned \(status)"
        case .unexpectedShape(let detail):
            return "unexpected property shape: \(detail)"
        }
    }
}

/// The counters the plug-in keeps.
public struct VirtualMicrophoneStatistics: Sendable, Equatable {

    public var pushedFrames = 0
    public var droppedFrames = 0
    public var readFrames = 0
    public var underrunFrames = 0
    public var underrunCount = 0
    public var staleSkippedFrames = 0
    public var pushCount = 0
    public var clearCount = 0
    public var parseFailures = 0
    public var bufferedFrames = 0
    public var readOperations = 0
    public var channelCount = 0
    public var clientCount = 0
    public var runningClientCount = 0
    public var nominalSampleRate: Double = 0

    public init() {}

    /// Reads the dictionary the plug-in publishes.  The keys are the ones in
    /// AudioDriver/A1962AudioDriver.h.
    public init(dictionary: [String: Any]) {
        func integer(_ key: String) -> Int {
            (dictionary[key] as? NSNumber)?.intValue ?? 0
        }
        func double(_ key: String) -> Double {
            (dictionary[key] as? NSNumber)?.doubleValue ?? 0
        }
        pushedFrames = integer("pushedFrames")
        droppedFrames = integer("droppedFrames")
        readFrames = integer("readFrames")
        underrunFrames = integer("underrunFrames")
        underrunCount = integer("underrunCount")
        staleSkippedFrames = integer("staleSkippedFrames")
        pushCount = integer("pushCount")
        clearCount = integer("clearCount")
        parseFailures = integer("parseFailures")
        bufferedFrames = integer("bufferedFrames")
        readOperations = integer("readOperations")
        channelCount = integer("channelCount")
        clientCount = integer("clientCount")
        runningClientCount = integer("runningClientCount")
        nominalSampleRate = double("nominalSampleRate")
    }
}

/// The client side of the virtual microphone HAL plug-in.
///
/// The plug-in publishes an input device that any application can select as
/// its microphone.  Audio reaches it through a custom property:  the plug-in
/// runs inside the sandboxed coreaudiod, so a property is the only channel
/// that needs no extra privileges.  The installed driver of the application
/// this project is modelled on uses the same shape.
public final class VirtualMicrophone: VoiceAudioSink {

    /// UID of the device the plug-in publishes.
    public static let deviceUID = "com.mac-sir.audio.device"

    /// The push property, four character code apcm.
    public static let pushSelector = AudioObjectPropertySelector(0x6170636D)

    /// The statistics property, four character code asts.
    public static let statisticsSelector = AudioObjectPropertySelector(0x61737473)

    /// How a property list custom property is handed over.  The host marshals
    /// it for us, and the two shapes below are the ones it can use.
    public enum Marshalling: String, Sendable {
        /// A CFPropertyList reference, which is what the installed driver of
        /// the reference implementation answers with.
        case propertyListObject
        /// Serialized property list bytes.
        case serializedBytes
    }

    private let lock = NSLock()
    private var cachedDeviceID: AudioObjectID

    /// The object id coreaudiod currently uses for the device.
    ///
    /// It is not stable: every restart of the audio server hands out a new
    /// one, and a cached id stops working without a word.  `refresh()` looks
    /// it up again, and a write that fails does that by itself.
    public var deviceID: AudioObjectID {
        lock.lock()
        defer { lock.unlock() }
        return cachedDeviceID
    }

    /// The push property is always handed over as a property list reference;
    /// the shape only varies for reading the statistics.
    public let pushMarshalling: Marshalling = .propertyListObject
    public private(set) var statisticsMarshalling: Marshalling = .propertyListObject

    public init() throws {
        guard let identifier = Self.lookupDevice() else { throw VirtualMicrophoneError.notInstalled }
        cachedDeviceID = identifier
    }

    /// Looks the device up again and keeps the id it has now.
    @discardableResult
    public func refresh() -> Bool {
        guard let identifier = Self.lookupDevice() else { return false }
        lock.lock()
        cachedDeviceID = identifier
        lock.unlock()
        return true
    }

    /// Whether the plug-in is installed and loaded.
    public static func isInstalled() -> Bool {
        lookupDevice() != nil
    }

    /// How long the answer of `isInstalledCached()` is reused: enumerating
    /// the audio devices is not cheap, and the dashboard asks while it
    /// repaints.
    public static let isInstalledCacheLifetime: TimeInterval = 2.0

    private static var isInstalledCache: (date: Date, value: Bool)?
    private static let isInstalledLock = NSLock()

    /// Whether the plug-in is installed, read at most once per
    /// `isInstalledCacheLifetime`.
    public static func isInstalledCached(now: Date = Date()) -> Bool {
        isInstalledLock.lock()
        defer { isInstalledLock.unlock() }
        if let cached = isInstalledCache, now.timeIntervalSince(cached.date) < isInstalledCacheLifetime {
            return cached.value
        }
        let value = isInstalled()
        isInstalledCache = (now, value)
        return value
    }

    /// Forgets the cached answer, so the next read enumerates the devices.
    public static func invalidateIsInstalledCache() {
        isInstalledLock.lock()
        isInstalledCache = nil
        isInstalledLock.unlock()
    }

    // MARK: - Device

    public var nominalSampleRate: Double {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate)
        return status == noErr ? rate : 0
    }

    public var sampleRate: Double {
        let rate = nominalSampleRate
        return rate > 0 ? rate : 48_000
    }

    // MARK: - Audio

    /// Pushes mono Float32 frames at the current nominal rate of the device.
    ///
    /// The plug-in writes every frame into both channels of its stream and
    /// drops the frames that do not fit, which its statistics report.
    public func push(frames: [Float]) throws -> Int {
        guard !frames.isEmpty else { return 0 }
        let payload: CFData = frames.withUnsafeBytes { raw in
            CFDataCreate(kCFAllocatorDefault, raw.bindMemory(to: UInt8.self).baseAddress, raw.count)!
        }
        try set(payload)
        return frames.count
    }

    /// Drops whatever is still buffered in the plug-in.
    public func clear() throws {
        let empty = CFDataCreate(kCFAllocatorDefault, nil, 0)!
        try set(empty)
    }

    // MARK: - Statistics

    public func statistics() throws -> VirtualMicrophoneStatistics {
        var address = AudioObjectPropertyAddress(mSelector: Self.statisticsSelector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let order: [Marshalling] = statisticsMarshalling == .propertyListObject
            ? [.propertyListObject, .serializedBytes]
            : [.serializedBytes, .propertyListObject]

        var lastStatus: OSStatus = noErr

        for marshalling in order {
            switch marshalling {
            case .propertyListObject:
                var value: CFPropertyList?
                var size = UInt32(MemoryLayout<CFPropertyList?>.size)
                let status = withUnsafeMutablePointer(to: &value) { pointer in
                    AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size,
                                               UnsafeMutableRawPointer(pointer))
                }
                if status == noErr, let value, let dictionary = value as? [String: Any] {
                    statisticsMarshalling = .propertyListObject
                    return VirtualMicrophoneStatistics(dictionary: dictionary)
                }
                lastStatus = status == noErr ? OSStatus(-1) : status

            case .serializedBytes:
                var size: UInt32 = 0
                var status = AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size)
                guard status == noErr, size > 0 else {
                    lastStatus = status == noErr ? OSStatus(-1) : status
                    continue
                }
                let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
                defer { buffer.deallocate() }
                var actual = size
                status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &actual, buffer)
                guard status == noErr else {
                    lastStatus = status
                    continue
                }
                let data = CFDataCreate(kCFAllocatorDefault,
                                        buffer.assumingMemoryBound(to: UInt8.self),
                                        CFIndex(actual))!
                if let unmanaged = CFPropertyListCreateWithData(kCFAllocatorDefault, data, 0, nil, nil),
                   let dictionary = unmanaged.takeRetainedValue() as? [String: Any] {
                    statisticsMarshalling = .serializedBytes
                    return VirtualMicrophoneStatistics(dictionary: dictionary)
                }
                lastStatus = OSStatus(-1)
            }
        }

        throw VirtualMicrophoneError.audio(lastStatus)
    }

    // MARK: - Internals

    private static func lookupDevice() -> AudioObjectID? {
        var uid = deviceUID as CFString
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var identifier: AudioObjectID = 0
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        // The qualifier is the address of a slot that holds the string
        // reference, not the address of the string itself.
        let status = withUnsafePointer(to: &uid) { slot in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), UnsafeRawPointer(slot),
                                       &size, &identifier)
        }
        // kAudioObjectUnknown is zero.
        guard status == noErr, identifier != 0 else { return nil }
        return identifier
    }

    /// Writes the push property.
    ///
    /// The property is declared as a CFPropertyList, and the host hands the
    /// plug-in a property list reference - the installed driver of the
    /// original answers a read with an 8 byte reference as well.  There is
    /// deliberately **no** fallback that passes serialized bytes: the host
    /// would read them as a pointer, and the result would be a wild pointer
    /// inside coreaudiod.  A wrong assumption has to fail with a status, not
    /// crash the audio server.
    private func set(_ payload: CFData) throws {
        let status = write(payload, to: deviceID)
        guard status != noErr else { return }
        // The audio server hands out a new object id every time it restarts,
        // so a cached one fails with a bad object.  Look the device up again
        // and write once more before giving up.
        guard refresh() else { throw VirtualMicrophoneError.audio(status) }
        let retry = write(payload, to: deviceID)
        guard retry == noErr else { throw VirtualMicrophoneError.audio(retry) }
    }

    private func write(_ payload: CFData, to object: AudioObjectID) -> OSStatus {
        var address = AudioObjectPropertyAddress(mSelector: Self.pushSelector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: CFData = payload
        return withUnsafePointer(to: &value) { pointer in
            AudioObjectSetPropertyData(object, &address, 0, nil,
                                       UInt32(MemoryLayout<CFData>.size),
                                       UnsafeRawPointer(pointer))
        }
    }
}
