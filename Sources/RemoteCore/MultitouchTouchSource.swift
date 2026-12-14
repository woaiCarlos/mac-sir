import CoreFoundation
import Darwin
import Foundation

/// One contact as MultitouchSupport reports it.
///
/// The offsets are the ones the reference reads in the touch handling
///: the state at 0x14, the position at 0x20, the two radii whose
/// product is the contact area at 0x3c and 0x40, and the pressure at 0x5c.
/// The stride between two contacts of one frame is 0x60.
///
/// An earlier version of this struct stopped at 0x4c and had a stride of 0x50,
/// so in a frame with more than one contact every contact after the first was
/// read sixteen bytes too early: the pointer followed garbage positions, and
/// what the code called the pressure was in fact the density of the contact
/// before it.  Reading the position at 0x20 out of the word at 0x1c gave 0 for
/// the first axis, which is why the real position sits at 0x20 and 0x24.
public struct MTTouch {

    public var frame: Int32 = 0
    public var timestamp: Double = 0
    public var pathIndex: Int32 = 0
    public var state: Int32 = 0
    public var fingerID: Int32 = 0
    public var handID: Int32 = 0
    public var normalizedPositionX: Float = 0
    public var normalizedPositionY: Float = 0
    public var velocityX: Float = 0
    public var velocityY: Float = 0
    public var angle: Float = 0
    public var majorAxis: Float = 0
    public var minorAxis: Float = 0
    public var majorRadius: Float = 0
    public var minorRadius: Float = 0
    /// A quantity that rises with the horizontal position of the contact:
    /// about -16 at the left edge, 0 in the middle and +16 at the right edge.
    /// It is not a density.  A gate on it once dropped every contact of the
    /// right edge and of the top right corner.
    public var unknown68: Float = 0
    public var unknown72: Float = 0
    public var unknown76: Float = 0
    public var unknown80: Float = 0
    public var unknown84: Float = 0
    public var unknown88: Float = 0
    public var pressure: Float = 0

    /// An empty contact, for the tests.
    public init() {}

    /// The stride the framework uses between two contacts of one frame.
    public static let expectedStride = 96

    /// The pressure the reference derives from the contact: clamped to 1, and
    /// nil when the contact reports none.  A finger that only hovers above the
    /// surface reports no pressure at all.
    public var normalizedPressure: Double? {
        pressure > 0 ? Double(min(pressure, 1)) : nil
    }

    /// The contact area the reference derives from the two radii: nil when the
    /// contact reports none.
    public var contactArea: Double? {
        let area = abs(Double(majorRadius) * Double(minorRadius))
        return area == 0 || area.isNaN ? nil : area
    }
}

/// The callback MultitouchSupport calls for every contact frame.
///
/// Six parameters, in the order the reference uses
///
///     device, touches, numTouches, timestamp, frame, refcon
///
/// An earlier version of this file left the device out, so the refcon was
/// read out of the frame number and the app crashed inside swift_retain.
public typealias MTContactCallback = @convention(c) (UnsafeMutableRawPointer?,
                                                    UnsafeMutableRawPointer?,
                                                    Int32,
                                                    Double,
                                                    Int32,
                                                    UnsafeMutableRawPointer?) -> Void

/// The counters of the touch frames, for the log.
///
/// The three counters are keyed by small numbers - the state of a contact,
/// the rounded unknown68 and the rounded pressure - and every contact of
/// every frame is counted in them.  The keys are counted in a fixed array
/// instead of a dictionary: a write into an array is cheaper than a write
/// into a dictionary, and the frames arrive eighty a second.  A key that is
/// outside of the range of the array is counted in a dictionary, so the log
/// still reports every key it reported before.
public struct MultitouchTouchCounters {

    /// One counter of the touch frames.
    private struct KeyCounter {
        /// The counts of the keys that are in the range of the array.
        private var counts: [Int]
        /// The counts of the keys that are outside of it.
        private var overflow: [Int: Int] = [:]
        /// The key the first entry of the array belongs to.
        private let lowerBound: Int

        init(lowerBound: Int, count: Int) {
            self.lowerBound = lowerBound
            self.counts = [Int](repeating: 0, count: count)
        }

        mutating func count(_ key: Int) {
            let index = key - lowerBound
            if index >= 0 && index < counts.count {
                counts[index] += 1
            } else {
                overflow[key, default: 0] += 1
            }
        }

        /// The keys that were seen, with their counts, in the order of the
        /// key.
        var pairs: [(key: Int, count: Int)] {
            var result: [(key: Int, count: Int)] = []
            result.reserveCapacity(counts.count + overflow.count)
            for (index, count) in counts.enumerated() where count > 0 {
                result.append((lowerBound + index, count))
            }
            for (key, count) in overflow where count > 0 {
                result.append((key, count))
            }
            return result.sorted { $0.key < $1.key }
        }
    }

    /// The states of the contacts.  The state of a contact is a small
    /// number, but it is read out of the report of the framework, so a
    /// state outside of the range is counted apart.
    private var states = KeyCounter(lowerBound: 0, count: 64)
    /// The unknown68 of the contacts, rounded.  It is about -16 at the left
    /// edge and +16 at the right one, so it can be negative.
    private var densities = KeyCounter(lowerBound: -64, count: 128)
    /// The pressure of the contacts, in tenths, rounded.
    private var pressures = KeyCounter(lowerBound: 0, count: 64)

    public init() {}

    /// Counts one contact of a frame.
    public mutating func note(_ touch: MTTouch) {
        states.count(Int(touch.state))
        densities.count(Int(touch.unknown68.rounded()))
        pressures.count(Int((touch.pressure * 10).rounded()))
    }

    /// The states of the contacts, as the log reports them.
    public var stateSection: String {
        states.pairs.map { "state \($0.key)=\($0.count)" }.joined(separator: " ")
    }

    /// The unknown68 of the contacts, as the log reports them.
    public var densitySection: String {
        densities.pairs.map { "u68\($0.key)=\($0.count)" }.joined(separator: " ")
    }

    /// The pressure of the contacts, as the log reports them.
    public var pressureSection: String {
        pressures.pairs.map {
            String(format: "p%.1f=%d", Double($0.key) / 10, $0.count)
        }.joined(separator: " ")
    }
}

/// Reads the touch surface of the remote through MultitouchSupport, the way
/// the reference does.
///
/// The reference imports exactly these nine symbols (nm -u of its binary):
///
///     MTDeviceCreateList, MTDeviceGetDeviceID, MTDeviceGetFamilyID,
///     MTDeviceGetSensorSurfaceDimensions, MTDeviceIsBuiltIn,
///     MTDeviceIsRunning, MTDeviceStart, MTDeviceStop,
///     MTRegisterContactFrameCallbackWithRefcon
///
/// and its the touch handling carries multitouchDeviceID and multitouchContactActive
/// next to the A1962 fields.  MultitouchSupport owns the digitizer collection
/// of the remote, which is why an IOHID input report callback registered on
/// that collection never fires: the data goes to MultitouchSupport instead.
public final class MultitouchTouchSource {

    public enum SourceError: Error, CustomStringConvertible {
        case frameworkNotFound
        case symbolMissing(String)
        case noDevice

        public var description: String {
            switch self {
            case .frameworkNotFound: return L("MultitouchSupport 无法加载")
            case let .symbolMissing(name): return L("MultitouchSupport 缺少符号 ") + name
            case .noDevice: return L("没有找到可用的多点触控设备")
            }
        }
    }

    private typealias CreateList = @convention(c) () -> CFArray?
    private typealias GetInt = @convention(c) (UnsafeRawPointer) -> Int32
    private typealias GetDimensions = @convention(c) (UnsafeRawPointer,
                                                       UnsafeMutablePointer<Int32>,
                                                       UnsafeMutablePointer<Int32>) -> Void
    private typealias GetBool = @convention(c) (UnsafeRawPointer) -> Bool
    private typealias Start = @convention(c) (UnsafeRawPointer, Int32) -> Void
    private typealias Stop = @convention(c) (UnsafeRawPointer) -> Void
    private typealias Register = @convention(c) (UnsafeRawPointer,
                                                  MTContactCallback?,
                                                  UnsafeMutableRawPointer?) -> Void

    private static let frameworkPath =
        "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"

    private var handle: UnsafeMutableRawPointer?
    private var createList: CreateList?
    private var getDeviceID: GetInt?
    private var getFamilyID: GetInt?
    private var getDimensions: GetDimensions?
    private var isBuiltIn: GetBool?
    private var isRunning: GetBool?
    private var startDevice: Start?
    private var stopDevice: Stop?
    private var register: Register?

    private var device: UnsafeRawPointer?
    private var frameCount = 0
    private var liftCount = 0

    /// How often the device list is looked at again while the remote is not
    /// in it yet: the remote shows up only after its HID collections were
    /// opened, which takes a moment after the app started.
    public static let maximumAttachAttempts = 20

    /// Every contact frame, already turned into the frame of this app.
    public var onFrame: ((TouchFrame, TimeInterval) -> Void)?
    /// Every device MultitouchSupport knows, and the raw first contacts.
    public var onLog: ((String) -> Void)?

    public init() {}

    public func start() throws {
        guard let handle = dlopen(Self.frameworkPath, RTLD_LAZY | RTLD_LOCAL) else {
            throw SourceError.frameworkNotFound
        }
        self.handle = handle
        createList = try cast(symbol("MTDeviceCreateList", handle), CreateList.self)
        getDeviceID = try cast(symbol("MTDeviceGetDeviceID", handle), GetInt.self)
        getFamilyID = try cast(symbol("MTDeviceGetFamilyID", handle), GetInt.self)
        getDimensions = try cast(symbol("MTDeviceGetSensorSurfaceDimensions", handle), GetDimensions.self)
        isBuiltIn = try cast(symbol("MTDeviceIsBuiltIn", handle), GetBool.self)
        isRunning = try cast(symbol("MTDeviceIsRunning", handle), GetBool.self)
        startDevice = try cast(symbol("MTDeviceStart", handle), Start.self)
        stopDevice = try cast(symbol("MTDeviceStop", handle), Stop.self)
        register = try cast(symbol("MTRegisterContactFrameCallbackWithRefcon", handle), Register.self)

        let size = MemoryLayout<MTTouch>.size
        let stride = MemoryLayout<MTTouch>.stride
        onLog?("multitouch: MTTouch size=\(size) stride=\(stride)")
        if stride != MTTouch.expectedStride {
            onLog?("multitouch: 结构体步长是 \(stride)，不是 \(MTTouch.expectedStride)：多指帧会读错位")
        }
        attach(attempt: 0)
    }

    private func attach(attempt: Int) {
        do {
            try attachNow()
        } catch SourceError.noDevice where attempt + 1 < Self.maximumAttachAttempts {
            onLog?("multitouch: 没有外置设备，第 \(attempt + 1) 次重试")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.attach(attempt: attempt + 1)
            }
        } catch {
            onLog?("multitouch: \(String(describing: error))")
        }
    }

    private func attachNow() throws {
        guard let list = createList?() else { throw SourceError.noDevice }
        let count = CFArrayGetCount(list)
        onLog?("multitouch: \(count) devices")
        var chosen: UnsafeRawPointer?
        for index in 0..<count {
            guard let raw = CFArrayGetValueAtIndex(list, index) else { continue }
            let device = UnsafeRawPointer(raw)
            var width: Int32 = 0
            var height: Int32 = 0
            getDimensions?(device, &width, &height)
            let id = getDeviceID?(device) ?? -1
            let family = getFamilyID?(device) ?? -1
            let builtIn = isBuiltIn?(device) ?? false
            let running = isRunning?(device) ?? false
            onLog?("multitouch: device #\(index) id=\(id) family=\(family) builtIn=\(builtIn) "
                   + "running=\(running) surface=\(width)x\(height)")
            if chosen == nil, !builtIn { chosen = device }
            // No callback is registered on the other devices: the built in
            // trackpad delivers frames of its own, and a second callback
            // there crashed the app while the user was typing.
        }
        guard let device = chosen else { throw SourceError.noDevice }
        self.device = device

        let context = Unmanaged.passUnretained(self).toOpaque()
        register?(device, { _, raw, count, timestamp, _, refcon in
            guard let refcon, let raw else { return }
            let source = Unmanaged<MultitouchTouchSource>.fromOpaque(refcon).takeUnretainedValue()
            let touches = raw.assumingMemoryBound(to: MTTouch.self)
            source.handle(touches: touches, count: Int(count), timestamp: timestamp)
        }, context)
        startDevice?(device, 0)
        onLog?("multitouch: started")
    }

    public func stop() {
        if let device { stopDevice?(device) }
        device = nil
        // A source that comes back must not hand the app a lift for a finger
        // it never reported.
        hadFinger = false
    }

    private func symbol(_ name: String, _ handle: UnsafeMutableRawPointer) throws -> UnsafeMutableRawPointer {
        guard let pointer = dlsym(handle, name) else { throw SourceError.symbolMissing(name) }
        return pointer
    }

    private func cast<T>(_ pointer: UnsafeMutableRawPointer, _ type: T.Type) throws -> T {
        unsafeBitCast(pointer, to: type)
    }

    // MARK: - What counts as a finger

    /// The pressure every contact is reported with.
    ///
    /// The pointer is fed a constant: the pressure MultitouchSupport reports
    /// swings from frame to frame and drives the jitter radius of the filter,
    /// so a swinging pressure made the pointer alternate between responsive
    /// and sticky.  0.25 is the middle of the range where the radius is at its
    /// smallest.
    public static let contactPressure: Double = 0.25

    // No gate on unknown68.  It rises with the horizontal position of the
    // contact, so a threshold on it drops the whole right edge: a build that
    // gated it at 10 dropped 677 of the 702 contacts at the right edge and
    // 632 of the 637 in the top right corner, which killed both the scroll
    // band and the corner mapping there.

    /// The pressure below which a contact is not a finger on the surface.
    ///
    /// Measured on the remote over 1942 sampled contacts, with the angle of
    /// the contact as a second witness:
    ///
    ///     a finger that hovers             pressure 0.07 to 0.38, angle 0.00 to 0.32
    ///     a finger that hovers very close  pressure 0.45 to 0.85, angle 0.32 to 0.68
    ///     a finger that touches            pressure 0.85 to 2.50, angle 0.64 to 2.12
    ///
    /// and 84% of all contacts are above 1.25.  The first two rows are what
    /// the pointer has to stay out of.  A threshold of 0.45 kept the first row
    /// out but let the state 4 frames of the second row through, and that is
    /// what was left of the hover.
    ///
    /// The gate is per frame and not per contact.  An earlier version armed a
    /// contact as soon as it reported any pressure at all and kept it armed
    /// for the rest of its life, so a finger that hovered very close - and
    /// touched for a frame or two - moved the pointer for as long as it
    /// hovered.
    public static let minimumContactPressure: Float = 0.85

    /// How many contacts began (state 3), and how many of them reached the
    /// pressure of a finger.  When no contact ever does, this remote reports
    /// its pressure on another scale and the gate would drop every finger: it
    /// is switched off after this many contacts so the surface keeps working.
    private var beganContacts = 0
    private var beganContactsWithPressure = 0
    private static let pressureGateContactLimit = 24
    private var pressureGateDisabled = false

    /// Whether a finger has been reported since the last lift.
    ///
    /// MultitouchSupport reports the lift of the finger itself, as a frame
    /// without a contact, so a frame whose contacts were all dropped is not a
    /// lift: it is a finger that is near the surface but not on it, or a
    /// contact the surface keeps reporting after the finger has gone.  Such a
    /// frame is skipped, and only the lift MultitouchSupport reports ends the
    /// touch.
    ///
    /// Turning a dropped frame into a lift chopped every gesture into pieces:
    /// the state of a contact that moves flickers between 4 and 6, and every
    /// frame with a 6 ended the touch and started a new one - 134 times in
    /// half a minute of real use.
    private var hadFinger = false

    /// How many contacts of each state, of each rounded unknown68 and of
    /// each rounded pressure arrived, for the log.
    private var counters = MultitouchTouchCounters()
    /// How many frames carried more than one contact, and how many carried
    /// none that counted as a finger.
    private var multiContactFrames = 0
    private var emptyFrames = 0

    private func handle(touches: UnsafeMutablePointer<MTTouch>, count: Int, timestamp: Double) {
        guard count >= 0, count < 32 else { return }
        // A frame without contacts is the finger leaving the surface.  It used
        // to be dropped here, and the app then had no way of telling a lift
        // from a finger that rests on the surface - which is what turned a
        // pause while the pointer was being moved into a click.
        if count == 0 {
            liftCount += 1
            if liftCount <= 5 || liftCount % 200 == 0 {
                onLog?("multitouch: lift #\(liftCount)")
            }
            guard hadFinger else { return }
            hadFinger = false
            onFrame?(TouchFrame(contacts: [], isPressed: false),
                     ProcessInfo.processInfo.systemUptime)
            return
        }
        frameCount += 1
        if count >= 2 {
            multiContactFrames += 1
            if multiContactFrames <= 5 || multiContactFrames % 100 == 0 {
                onLog?("multitouch: \(count) contacts in frame #\(frameCount) (#\(multiContactFrames))")
            }
        }
        if frameCount <= 5 || frameCount % 200 == 0 {
            let first = touches.pointee
            let raw = UnsafeRawPointer(touches)
            let bytes = (0..<MemoryLayout<MTTouch>.size).map {
                String(format: "%02X", raw.load(fromByteOffset: $0, as: UInt8.self))
            }.joined(separator: " ")
            onLog?("multitouch: frame #\(frameCount) count=\(count) t=\(String(format: "%.3f", timestamp)) "
                   + "first path=\(first.pathIndex) finger=\(first.fingerID) state=\(first.state) "
                   + "pos=(\(String(format: "%.3f", first.normalizedPositionX)),\(String(format: "%.3f", first.normalizedPositionY))) "
                   + "pressure=\(String(format: "%.3f", first.pressure)) "
                   + "area=\(String(format: "%.3f", first.majorRadius * first.minorRadius))")
            onLog?("multitouch: raw #\(frameCount) \(bytes)")
        }

        var contacts: [TouchContact] = []
        for index in 0..<count {
            let touch = touches[index]
            counters.note(touch)

            // The reference keeps a contact only while its state is 3 or 4:
            // the touch handling reads the state at 0x14,
            // subtracts 3 and drops everything above 1.  A state of 2 is a
            // finger that is near the surface but not on it.
            guard touch.state == 3 || touch.state == 4 else { continue }

            let pressing = touch.pressure >= Self.minimumContactPressure
            if touch.state == 3 {
                beganContacts += 1
                if pressing { beganContactsWithPressure += 1 }
            }

            // A finger that is near the surface but not on it.  The frame is
            // skipped and not turned into a lift: the pointer picks the
            // movement up again on the next frame that carries a finger, and
            // the step limit of the pointer is 1, so nothing of a real touch
            // is lost.
            guard pressureGateDisabled || pressing else { continue }

            // A constant pressure: MultitouchSupport does not report a usable
            // pressure for this remote - the size field swings between 0
            // and 0.9 from frame to frame, and the pressure drives the
            // jitter radius of the filter, so a swinging pressure made the
            // pointer alternate between responsive and sticky.  0.25 is the
            // middle of the range where the radius is at its smallest.
            let constant = MultitouchTouchSource.contactPressure
            let size = UInt8(clamping: Int((constant * 255).rounded()))
            contacts.append(TouchContact(horizontal: Double(touch.normalizedPositionX),
                                         vertical: Double(touch.normalizedPositionY),
                                         contactID: UInt32(bitPattern: touch.pathIndex),
                                         state: 5,
                                         size1: size,
                                         size2: size))
        }
        if !pressureGateDisabled,
           beganContacts >= Self.pressureGateContactLimit,
           beganContactsWithPressure == 0 {
            pressureGateDisabled = true
            onLog?("multitouch: \(beganContacts) 个接触里没有一个达到过手指的压力，压力门槛已关闭")
        }

        if frameCount % 200 == 0 {
            let counts = counters.stateSection
            let densities = counters.densitySection
            let pressures = counters.pressureSection
            onLog?("multitouch: so far \(counts) | \(densities) | \(pressures) | "
                   + "multi=\(multiContactFrames) empty=\(emptyFrames) "
                   + "began=\(beganContacts) withPressure=\(beganContactsWithPressure) "
                   + "gate=\(pressureGateDisabled ? "off" : "on")")
        }
        // Every fiftieth frame in full: the pressure of a finger that hovers
        // and of one that touches differ by a factor of two at most, so the
        // threshold between them has to be measured, not guessed.
        if frameCount % 50 == 0 {
            let first = touches[0]
            onLog?("multitouch: sample #\(frameCount) n=\(count) path=\(first.pathIndex) finger=\(first.fingerID) "
                   + "state=\(first.state) "
                   + "pos=(\(String(format: "%.3f", first.normalizedPositionX)),\(String(format: "%.3f", first.normalizedPositionY))) "
                   + "vel=(\(String(format: "%.3f", first.velocityX)),\(String(format: "%.3f", first.velocityY))) "
                   + "pressure=\(String(format: "%.3f", first.pressure)) "
                   + "radius=\(String(format: "%.3f", first.majorRadius))x\(String(format: "%.3f", first.minorRadius)) "
                   + "u68=\(String(format: "%.3f", first.unknown68)) "
                   + "angle=\(String(format: "%.3f", first.angle)) "
                   + "pressing=\(first.pressure >= Self.minimumContactPressure)")
        }

        if contacts.isEmpty {
            emptyFrames += 1
            if emptyFrames <= 5 || emptyFrames % 200 == 0 {
                onLog?("multitouch: no finger in frame #\(frameCount) (#\(emptyFrames))")
            }
            return
        }
        hadFinger = true
        // The pipeline of this app measures time with systemUptime; the
        // timestamp of MultitouchSupport is only used for the log.
        onFrame?(TouchFrame(contacts: contacts, isPressed: false),
                 ProcessInfo.processInfo.systemUptime)
    }
}
