import AVFoundation
import Foundation

/// What the capture needs from a voice decoder, so it can be tested without
/// AudioToolbox.
public protocol VoicePacketDecoding: AnyObject {

    /// The rate the decoded samples come out at.
    var sampleRate: Double { get }

    /// Decodes one Opus packet into mono samples in -1...1.
    func decode(_ packet: [UInt8]) throws -> [Float]

    /// Forgets the state of the stream.
    func reset()
}

extension A1962OpusDecoder: VoicePacketDecoding {}

/// Captures the microphone of the A1962 while the user holds the Siri button.
///
/// The remote sends its audio as Opus packets on the ATT handle of the touch
/// surface (see `A1962VoiceParser`); this class turns them into the
/// `AVAudioPCMBuffer`s the Typeless session feeds to the recognizer and the
/// spectrum meter.
///
/// It is a *preference*, not a replacement: the reference implementation prefers
/// the audio of the remote and falls back to the microphone of the Mac when it
/// is not available, and so does this class:
///
///   * `prefersRemote` is asked at every `start`; when it says no, the Mac
///     microphone starts immediately and no packet is looked at,
///   * when it says yes, the capture waits for the first voice frame.  The
///     remote only streams while Siri is held, so a frame that does not arrive
///     within `firstFrameTimeout` means the remote audio is not available -
///     the Mac microphone takes over for this run,
///   * once the Mac microphone has taken over, the run stays on it: mixing two
///     microphones would double every syllable.
///
/// A voice frame that arrives after the timeout is therefore ignored, and so is
/// everything that arrives while the capture is not running.
/// How long a voice run waits for its first frame, given how long the
/// capture tool needed to deliver its first packet the last time.
///
/// With on-demand capture the tool has to come up before a frame can arrive,
/// so a fixed timeout is either too short for a slow start or too long for a
/// failure to show.
public enum VoiceFirstFrameTimeout {

    /// The timeout while the start of the tool was never measured.
    public static let unknownStartup: TimeInterval = 4

    /// Twice the time the tool needed, plus a second, kept between 1.5 and 15
    /// seconds.
    public static func forStartup(milliseconds: Int?) -> TimeInterval {
        guard let milliseconds, milliseconds > 0 else { return unknownStartup }
        let startup = Double(milliseconds) / 1000
        return min(max(startup * 2 + 1, 1.5), 15)
    }
}

public final class A1962VoiceCapture: VoiceAudioCapturing {

    /// What the capture is doing right now.
    public enum State: String, Sendable, Equatable {
        /// Not capturing.
        case idle
        /// The remote was asked for; no voice frame has arrived yet.
        case waitingForFirstFrame
        /// Voice frames are being decoded.
        case streaming
        /// The microphone of the Mac is capturing.
        case fallback
    }

    private let lock = NSLock()
    private let prefersRemote: () -> Bool
    private let decoderFactory: () throws -> VoicePacketDecoding
    private let fallback: VoiceAudioCapturing?
    /// How long a run waits for the very first voice frame.
    ///
    /// It is written before a run starts, so the app can measure it against
    /// the time the capture tool needed the last time it was started.
    public var firstFrameTimeout: TimeInterval
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void

    private var state: State = .idle
    private var decoder: VoicePacketDecoding?
    private var format: AVAudioFormat?
    private var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    private var onLevel: ((Float) -> Void)?
    private var onError: ((MicrophoneCaptureError) -> Void)?
    private var fallbackStarted = false
    /// Bumped by every start and stop, so a timeout that was scheduled for an
    /// earlier run cannot fire into a later one - and so a buffer that was
    /// decoded just before a stop is not delivered after it.
    private var generation = 0
    private var packetCount = 0

    /// Called whenever the state changes, on the queue that changed it.
    public var onStateChange: ((State) -> Void)?

    /// Called when something was lost without ending the run: a packet that
    /// could not be decoded is a hole in the audio, and a hole has to say so.
    public var onWarning: ((String) -> Void)?

    /// - Parameters:
    ///   - prefersRemote: whether this run should ask the remote first.  It is
    ///     called without the internal lock held, so it may read the capture.
    ///   - decoderFactory: builds the decoder of a run; it throws when the
    ///     system cannot decode Opus, which sends the run to the fallback.
    /// The largest hole in the sequence numbers that is still filled: beyond
    /// it the remote started a new session and nothing is missing.
    public static let maximumHole = 64

    /// The sequence number of the last voice frame of this run.
    private var lastSequence: UInt16?

    /// How many voice frames of this run never arrived.
    private var lostFrames = 0

    ///   - fallback: the microphone of the Mac.
    ///   - firstFrameTimeout: how long to wait for the first voice frame.
    ///   - schedule: how the timeout is arranged.
    public init(prefersRemote: @escaping () -> Bool = { false },
                decoderFactory: @escaping () throws -> VoicePacketDecoding = { try A1962OpusDecoder() },
                fallback: VoiceAudioCapturing? = MicrophoneCapture(),
                firstFrameTimeout: TimeInterval = 1.5,
                schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
                }) {
        self.prefersRemote = prefersRemote
        self.decoderFactory = decoderFactory
        self.fallback = fallback
        self.firstFrameTimeout = firstFrameTimeout
        self.schedule = schedule
    }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return state != .idle
    }

    /// The state of the capture.
    public var currentState: State {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    /// How many voice packets this run has decoded.
    public var decodedPackets: Int {
        lock.lock()
        defer { lock.unlock() }
        return packetCount
    }

    /// How many voice frames of this run never arrived.
    public var lostVoiceFrames: Int {
        lock.lock()
        defer { lock.unlock() }
        return lostFrames
    }

    public func start(onBuffer: @escaping (AVAudioPCMBuffer) -> Void,
                      onLevel: @escaping (Float) -> Void,
                      onError: @escaping (MicrophoneCaptureError) -> Void) throws {
        // A run that is still open is closed first: two microphones would
        // otherwise capture at the same time.
        if isRunning { stop() }

        // Asked before the lock is taken: the closure may read this capture.
        let wantsRemote = prefersRemote()

        lock.lock()
        generation += 1
        let run = generation
        lastSequence = nil
        lostFrames = 0
        self.onBuffer = onBuffer
        self.onLevel = onLevel
        self.onError = onError
        fallbackStarted = false
        packetCount = 0
        decoder = nil
        format = nil

        guard wantsRemote else {
            lock.unlock()
            try startFallback(run: run)
            return
        }
        do {
            decoder = try decoderFactory()
        } catch {
            lock.unlock()
            try startFallback(run: run)
            return
        }
        state = .waitingForFirstFrame
        lock.unlock()
        publish(.waitingForFirstFrame)

        schedule(firstFrameTimeout) { [weak self] in
            self?.timeout(generation: run)
        }
    }

    public func stop() {
        lock.lock()
        generation += 1
        let wasFallback = fallbackStarted
        state = .idle
        decoder = nil
        format = nil
        onBuffer = nil
        onLevel = nil
        onError = nil
        fallbackStarted = false
        lock.unlock()

        if wasFallback { fallback?.stop() }
        publish(.idle)
    }

    /// Feeds one voice event of the remote.
    ///
    /// Call it from the queue that reads the Bluetooth capture; the decoder is
    /// only touched here, so that queue must always be the same one.
    public func consume(_ event: A1962VoiceEvent) {
        lock.lock()
        guard state == .waitingForFirstFrame || state == .streaming else {
            lock.unlock()
            return
        }
        let run = generation

        switch event {
        case .start:
            // A new session is a new stream.  Resetting a converter only drops
            // its buffers - the Opus decoder keeps its state - so the next
            // session gets a decoder of its own.  It is built outside the
            // lock: creating a converter is not cheap, and a factory that
            // fails must not leave the decoder of the previous session behind.
            lock.unlock()
            let fresh = try? decoderFactory()
            lock.lock()
            lastSequence = nil
            guard generation == run, state != .idle else {
                lock.unlock()
                return
            }
            if let fresh {
                decoder = fresh
                format = nil
                lock.unlock()
                return
            }
            // A decoder that cannot be built would leave this run without
            // audio, and the first frame timeout only covers a run that has
            // not started streaming yet: hand the run to the microphone.
            let streaming = state == .streaming
            decoder = nil
            lock.unlock()
            if streaming {
                do {
                    try startFallback(run: run)
                } catch {
                    report(error)
                }
            }
            return

        case .end, .status:
            lock.unlock()
            return

        case let .packet(packet):
            guard let decoder else {
                lock.unlock()
                return
            }
            // The sequence number counts up by one per frame, so a jump says
            // how many frames never arrived.  Nothing is added here: the
            // bridge pushes one chunk per tick and pads a gap in the stream
            // with silence by itself, so the hole is already where it belongs
            // and a second fill would push everything after it later.
            var missing = 0
            if let last = lastSequence, packet.sequence > last {
                let step = Int(packet.sequence - last)
                if step > 1, step <= Self.maximumHole { missing = step - 1 }
            }
            lastSequence = packet.sequence
            lostFrames += missing

            let samples: [Float]
            do {
                samples = try decoder.decode(packet.opus)
            } catch {
                let failure = String(describing: error)
                lock.unlock()
                onWarning?("a voice packet could not be decoded: \(failure)")
                return
            }
            let sampleRate = decoder.sampleRate
            let buffer = Self.buffer(from: samples, sampleRate: sampleRate, format: &format)
            let becameStreaming = state == .waitingForFirstFrame
            state = .streaming
            packetCount += 1
            lock.unlock()

            if becameStreaming { publish(.streaming) }
            if missing > 0 {
                onWarning?("lost \(missing) voice frame(s) before sequence \(packet.sequence)")
            }

            // The run may have been stopped while the packet was decoded: a
            // buffer that reaches a session which already ended is worse than
            // one that never arrives.
            guard isCurrent(run), let buffer else { return }
            deliver(buffer: buffer, level: MicrophoneCapture.level(of: buffer), run: run)
        }
    }

    /// Feeds one report of the capture and keeps the voice events.
    public func consume(_ report: HIDReport) {
        guard let event = A1962VoiceParser.event(for: report) else { return }
        consume(event)
    }

    // MARK: - Delivery

    /// Whether a run is still the current one.
    private func isCurrent(_ run: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == run && state != .idle
    }

    private func deliver(buffer: AVAudioPCMBuffer, level: Float, run: Int) {
        lock.lock()
        let onBuffer = self.onBuffer
        let onLevel = self.onLevel
        lock.unlock()
        guard isCurrent(run) else { return }
        onBuffer?(buffer)
        onLevel?(level)
    }

    // MARK: - Fallback

    private func timeout(generation run: Int) {
        lock.lock()
        guard generation == run, state == .waitingForFirstFrame else {
            lock.unlock()
            return
        }
        decoder = nil
        lock.unlock()

        do {
            try startFallback(run: run)
        } catch {
            // The session shows the message of the microphone itself; there is
            // nothing left to capture with.
            report(error)
            publish(.idle)
        }
    }

    /// Hands an error to the session, so it can show what went wrong.
    private func report(_ error: Error) {
        lock.lock()
        let deliver = onError
        lock.unlock()
        deliver?((error as? MicrophoneCaptureError) ?? .failed(String(describing: error)))
    }

    private func startFallback(run: Int) throws {
        guard let fallback else {
            throw MicrophoneCaptureError.failed(L("遥控器语音不可用，也没有可用的麦克风"))
        }
        lock.lock()
        fallbackStarted = true
        state = .fallback
        lock.unlock()

        do {
            try fallback.start(onBuffer: { [weak self] buffer in
                guard let self, self.isCurrent(run) else { return }
                self.deliver(buffer: buffer, level: MicrophoneCapture.level(of: buffer), run: run)
            }, onLevel: { _ in }, onError: { [weak self] error in
                guard let self, self.isCurrent(run) else { return }
                self.lock.lock()
                let report = self.onError
                self.lock.unlock()
                report?(error)
            })
            // The run may have been stopped while the microphone was starting:
            // a microphone that is left running would capture for a session
            // that no longer exists.
            if !isCurrent(run) {
                fallback.stop()
                return
            }
        } catch {
            // A microphone that refuses to start leaves nothing running; the
            // caller reports the error.
            lock.lock()
            state = .idle
            fallbackStarted = false
            lock.unlock()
            throw error
        }
        publish(.fallback)
    }

    private func publish(_ newState: State) {
        onStateChange?(newState)
    }

    // MARK: - Buffers

    /// Wraps samples into a mono buffer of the given rate.
    ///
    /// The format is cached per run: creating one for every 20 ms packet would
    /// be wasteful, and the rate never changes inside a run.
    private static func buffer(from samples: [Float],
                               sampleRate: Double,
                               format: inout AVAudioFormat?) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty else { return nil }
        if format == nil {
            format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)
        }
        guard let format,
              let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        for (index, sample) in samples.enumerated() {
            channel[index] = sample
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        return buffer
    }
}
