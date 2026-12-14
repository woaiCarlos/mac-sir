import AVFoundation
import Foundation

/// Feeds the virtual microphone with the audio of the remote while Siri is
/// held.
///
/// The packets of the A1962 arrive on the queue that reads the Bluetooth
/// capture, at 16 kHz; the plug-in publishes a device at 44.1 or 48 kHz and
/// wants frames at its own rate.  The bridge queues what the capture decoded,
/// resamples it and pushes it in real time - silence while the remote has not
/// started to stream, so the device never runs dry.
///
/// The audio is pushed, never pulled: a microphone that waits for its reader
/// would replay yesterday's samples.
public final class RemoteMicrophoneBridge {

    /// How long one pushed chunk is.
    public static let chunkDuration: TimeInterval = 0.01

    /// How much audio may wait before the oldest is dropped: a second of it.
    public static let maximumBacklog: TimeInterval = 1.0

    private let sink: VoiceAudioSink
    private let inputRate: Double
    private let chunk: Int
    private let maximumPending: Int

    /// Called with the peak of every pushed chunk, 0...1, on the pushing thread.
    public var onLevel: ((Float) -> Void)?

    /// Called when a chunk could not be handed to the microphone.  A push
    /// that fails has to say so: the listener only hears silence either way.
    public var onError: ((Error) -> Void)?

    /// Called with the number of samples that waited longer than the backlog
    /// allows and were dropped, so a run that lost words says so.
    public var onDrop: ((Int) -> Void)?

    /// How long the audio of the remote may be missing before the gap is
    /// reported.  The remote sends a packet every 20 ms, so three of them
    /// missing in a row is a hole a listener can hear.
    public static let lateThreshold: TimeInterval = 0.06

    /// Called with the length of a gap in the audio of the remote, in seconds.
    ///
    /// A late packet is not a dropped sample: the bridge keeps pushing and
    /// fills the hole with silence, so nothing is lost on the way and nothing
    /// would ever say so.  The gap is what a listener hears as a missing word.
    public var onLate: ((TimeInterval) -> Void)?

    private let lock = NSLock()
    /// The resampler keeps the samples it did not consume, so it is state
    /// that a push reads and writes at the same time.  It gets a lock of its
    /// own: a restart must not replace it while a push works on it, and two
    /// pushes must not work on the same one at the same time.
    private let resamplerLock = NSLock()
    private var pending: [Float] = []
    private var running = false
    private var thread: Thread?
    private var resampler: WindowedSincResampler
    /// When the last chunk of the remote arrived, for the gap check.
    private var lastAppend: TimeInterval = 0
    private var failures = 0

    /// - Parameters:
    ///   - sink: the virtual microphone.
    ///   - inputRate: the rate the capture decodes at; the A1962 renders
    ///     16 kHz.
    public init(sink: VoiceAudioSink, inputRate: Double = 16_000) {
        self.sink = sink
        self.inputRate = inputRate
        self.chunk = max(1, Int((inputRate * Self.chunkDuration).rounded()))
        self.maximumPending = max(chunk, Int((inputRate * Self.maximumBacklog).rounded()))
        self.resampler = WindowedSincResampler(inputRate: inputRate, outputRate: sink.sampleRate)
    }

    /// Whether the bridge is pushing.
    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    /// How many frames are waiting to be pushed.
    public var backlog: Int {
        lock.lock()
        defer { lock.unlock() }
        return pending.count
    }

    /// Starts pushing; a run that is already going is left alone.
    public func start() {
        lock.lock()
        guard !running else {
            // The run that is already going keeps the thread it has: waiting
            // for that thread here would hold the caller up for as long as
            // the run lasts - the caller is the main thread - and would drop
            // the reference the next stop needs to join it.
            lock.unlock()
            return
        }
        lock.unlock()

        // The previous run may still be inside a push: wait for it, or two
        // threads would interleave their chunks.
        waitForThreadToFinish()

        lock.lock()
        running = true
        failures = 0
        pending.removeAll(keepingCapacity: true)
        lastAppend = 0
        lock.unlock()

        // A new run must not start with what the sink still holds from the
        // previous one: the plug-in keeps up to a second of audio, and a
        // listener that was not reading would hear the tail of the last
        // sentence before the first word of this one.
        do {
            try sink.clear()
        } catch {
            onError?(error)
        }
        // The resampler carries the samples it did not consume; they belong to
        // the previous run as well.  The new one is built outside the lock -
        // it is the most expensive thing here - and put in place under it, so
        // a push that is still running cannot work on the old one while it is
        // replaced.
        let fresh = WindowedSincResampler(inputRate: inputRate, outputRate: sink.sampleRate)
        resamplerLock.lock()
        resampler = fresh
        resamplerLock.unlock()

        let thread = Thread { [weak self] in self?.pushLoop() }
        thread.name = "mac-sir.MicrophoneBridge"
        thread.qualityOfService = .userInteractive
        lock.lock()
        self.thread = thread
        lock.unlock()
        thread.start()
    }

    /// Stops pushing.
    public func stop() {
        lock.lock()
        guard running else {
            lock.unlock()
            return
        }
        running = false
        pending.removeAll(keepingCapacity: true)
        lock.unlock()
        waitForThreadToFinish()
    }

    /// Waits until the push thread of the previous run has left its loop.
    private func waitForThreadToFinish() {
        lock.lock()
        let thread = self.thread
        lock.unlock()
        guard let thread else { return }
        let deadline = CFAbsoluteTimeGetCurrent() + 0.5
        while !thread.isFinished, CFAbsoluteTimeGetCurrent() < deadline {
            Thread.sleep(forTimeInterval: 0.004)
        }
        // The reference is only dropped when the thread has really left its
        // loop: a thread that is still pushing has to be joined by the stop
        // that follows, or two threads would push at the same time.
        lock.lock()
        if thread.isFinished, self.thread === thread {
            self.thread = nil
        }
        lock.unlock()
    }

    /// Queues the samples of one decoded packet.
    public func append(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        // The moment of the last packet is read and written under the same
        // lock as the queue: the capture reads it on its own thread and the
        // run resets it on the main thread.
        let previous = lastAppend
        lastAppend = now
        pending.append(contentsOf: samples)
        var dropped = 0
        if pending.count > maximumPending {
            // The remote renders in real time: what waits longer than a
            // second is older than the listener can bear.
            dropped = pending.count - maximumPending
            pending.removeFirst(dropped)
        }
        lock.unlock()
        // The gap is told outside the lock: the listener must not be able to
        // hold the capture up.
        if previous > 0 {
            let gap = now - previous
            if gap > Self.lateThreshold { onLate?(gap) }
        }
        if dropped > 0 { onDrop?(dropped) }
    }

    /// Queues one buffer of the capture.
    public func append(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return }
        append(Array(UnsafeBufferPointer(start: channel, count: count)))
    }

    /// Pushes one chunk and returns the frames handed to the sink; the
    /// caller owns the pacing.  Exposed so the pacing can be tested without
    /// a thread.
    @discardableResult
    public func pushChunk() -> Int {
        let samples: [Float]
        lock.lock()
        let take = min(chunk, pending.count)
        samples = take > 0 ? Array(pending.prefix(take)) : []
        if take > 0 { pending.removeFirst(take) }
        lock.unlock()

        // Nothing is added: a chunk that is short is pushed short, and a
        // queue that is empty pushes nothing at all.  The plug-in fills what
        // it did not get, so the audio is never longer than what was decoded
        // and a gap in the stream of the remote is not stretched here.
        guard !samples.isEmpty else { return 0 }
        onLevel?(samples.reduce(Float(0)) { max($0, abs($1)) })
        // The resampler keeps what it did not consume, so it is read and
        // written here.  The lock keeps two pushes from working on the same
        // one at the same time, and a restart from replacing it while a push
        // is inside it.
        resamplerLock.lock()
        let output = resampler.process(samples)
        resamplerLock.unlock()
        guard !output.isEmpty else { return 0 }
        do {
            _ = try sink.push(frames: output)
        } catch {
            // A run that fails every ten milliseconds reports the first few
            // and then every hundredth, so the log shows what is wrong
            // without drowning in it.
            lock.lock()
            failures += 1
            let count = failures
            lock.unlock()
            if count <= 3 || count % 100 == 0 { onError?(error) }
        }
        return output.count
    }

    private func pushLoop() {
        let started = CFAbsoluteTimeGetCurrent()
        var sent = 0
        while true {
            lock.lock()
            let keepGoing = running
            lock.unlock()
            guard keepGoing else { break }

            pushChunk()
            sent += 1

            let due = Double(sent) * Self.chunkDuration
            let delay = due - (CFAbsoluteTimeGetCurrent() - started)
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        }
    }
}
