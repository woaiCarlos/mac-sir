import Foundation

/// A source of voice audio at a fixed sample rate.
///
/// The real source is the microphone of the A1962.  That needs the HCI voice
/// path of the remote, which has not been reverse engineered yet (feature D2
/// of feature-list.md), so for now the tone source below is what the pipeline
/// can be verified with.
public protocol VoiceAudioSource {

    /// The rate the source renders at.
    var sampleRate: Double { get }

    /// Fills `count` frames into `buffer` and returns how many were written.
    /// `buffer` must hold at least `count` frames.
    mutating func render(into buffer: inout [Float], count: Int) -> Int
}

/// A sine wave, used to verify the whole pipeline end to end.
public struct ToneVoiceSource: VoiceAudioSource {

    public var sampleRate: Double
    public var frequency: Double
    public var amplitude: Float

    private var phase: Double = 0

    public init(sampleRate: Double = 16_000, frequency: Double = 440, amplitude: Float = 0.5) {
        self.sampleRate = sampleRate
        self.frequency = frequency
        self.amplitude = amplitude
    }

    public mutating func render(into buffer: inout [Float], count: Int) -> Int {
        guard count > 0 else { return 0 }
        if buffer.count < count {
            buffer.append(contentsOf: repeatElement(Float(0), count: count - buffer.count))
        }
        let step = 2 * Double.pi * frequency / sampleRate
        for index in 0..<count {
            buffer[index] = amplitude * Float(sin(phase))
            phase += step
            if phase >= 2 * Double.pi { phase -= 2 * Double.pi }
        }
        return count
    }
}

/// Linear interpolation between two sample rates.
///
/// The remote renders 16 kHz and the virtual microphone publishes 44.1 or
/// 48 kHz, so every chunk has to be resampled on the way.
public struct LinearResampler {

    public let inputRate: Double
    public let outputRate: Double

    /// Input frames per output frame.
    private let ratio: Double
    /// Read position inside the carried over samples.
    private var position: Double = 0
    /// Input samples that were not consumed yet.
    private var history: [Float] = []

    public init(inputRate: Double, outputRate: Double) {
        self.inputRate = inputRate
        self.outputRate = outputRate
        self.ratio = inputRate / outputRate
    }

    public mutating func process(_ input: [Float]) -> [Float] {
        guard ratio != 1 else { return input }
        guard !input.isEmpty else { return [] }

        var buffer = history
        buffer.append(contentsOf: input)

        var output: [Float] = []
        output.reserveCapacity(Int(Double(input.count) / ratio) + 2)

        var cursor = position
        while cursor + 1 < Double(buffer.count) {
            let lower = Int(cursor)
            let fraction = Float(cursor - Double(lower))
            let first = buffer[lower]
            let second = buffer[lower + 1]
            output.append(first + (second - first) * fraction)
            cursor += ratio
        }

        let consumed = Int(cursor)
        if consumed >= buffer.count {
            history = []
            position = 0
        } else {
            history = Array(buffer[consumed...])
            position = cursor - Double(consumed)
        }
        return output
    }
}

/// Something that accepts voice audio, in practice the virtual microphone.
public protocol VoiceAudioSink: AnyObject {

    /// The rate the sink expects.
    var sampleRate: Double { get }

    /// Hands frames at `sampleRate` to the sink and returns how many were
    /// accepted.  A sink may drop frames when it is full.
    func push(frames: [Float]) throws -> Int

    /// Drops whatever the sink still holds from an earlier run.
    ///
    /// A sink that buffers audio would otherwise start a new run with the
    /// tail of the previous one, and a listener that was not reading would
    /// hear the end of the last sentence before the first word of this one.
    func clear() throws
}

extension VoiceAudioSink {

    /// A sink that holds nothing has nothing to drop.
    public func clear() throws {}
}

/// What one run of `VoicePusher` did.
public struct VoicePushReport: Sendable, Equatable {

    /// What the run was asked to do.
    public var requestedSeconds: Double
    /// How long the run really took.
    public var elapsedSeconds: Double
    /// Frames rendered from the source, at the rate of the source.
    public var sourceFrames: Int
    /// Frames handed to the sink, at the rate of the sink.
    public var pushedFrames: Int
    /// Frames rendered but dropped for being late, at the rate of the sink.
    public var discardedFrames: Int
    public var chunks: Int
    public var discardedChunks: Int
    public var acceptedFrames: Int
    public var rejectedFrames: Int

    public init(requestedSeconds: Double = 0,
                elapsedSeconds: Double = 0,
                sourceFrames: Int = 0,
                pushedFrames: Int = 0,
                discardedFrames: Int = 0,
                chunks: Int = 0,
                discardedChunks: Int = 0,
                acceptedFrames: Int = 0,
                rejectedFrames: Int = 0) {
        self.requestedSeconds = requestedSeconds
        self.elapsedSeconds = elapsedSeconds
        self.sourceFrames = sourceFrames
        self.pushedFrames = pushedFrames
        self.discardedFrames = discardedFrames
        self.chunks = chunks
        self.discardedChunks = discardedChunks
        self.acceptedFrames = acceptedFrames
        self.rejectedFrames = rejectedFrames
    }
}

/// Renders a source and pushes it into a sink at real time.
///
/// Audio that arrives late is dropped instead of being delivered late:  a
/// microphone that replays yesterday's samples is worse than one that drops
/// them.  The clock and the sleeper are injectable so the pacing can be tested
/// without waiting.
public final class VoicePusher {

    public typealias Clock = () -> Double
    public typealias Sleeper = (Double) -> Void

    private var source: VoiceAudioSource
    private let sink: VoiceAudioSink
    private let chunkDuration: Double
    private let maximumLateness: Double
    private let clock: Clock
    private let sleeper: Sleeper

    public init(source: VoiceAudioSource,
                sink: VoiceAudioSink,
                chunkDuration: Double = 0.01,
                maximumLateness: Double = 0.05,
                clock: @escaping Clock = { CFAbsoluteTimeGetCurrent() },
                sleeper: @escaping Sleeper = { Thread.sleep(forTimeInterval: $0) }) {
        self.source = source
        self.sink = sink
        self.chunkDuration = chunkDuration
        self.maximumLateness = maximumLateness
        self.clock = clock
        self.sleeper = sleeper
    }

    public func run(seconds: Double) throws -> VoicePushReport {
        var report = VoicePushReport(requestedSeconds: seconds)
        guard seconds > 0 else { return report }

        let sourceRate = source.sampleRate
        let outputRate = sink.sampleRate
        let sourceChunk = max(1, Int((sourceRate * chunkDuration).rounded()))
        let maximumLateChunks = max(1, Int((maximumLateness / chunkDuration).rounded()))
        let minimumSleep = chunkDuration / 20

        var resampler = WindowedSincResampler(inputRate: sourceRate, outputRate: outputRate)
        var sourceBuffer = [Float](repeating: 0, count: sourceChunk)

        let started = clock()
        var sentChunks = 0

        while true {
            let elapsed = clock() - started
            if elapsed >= seconds {
                report.elapsedSeconds = elapsed
                break
            }
            let dueChunks = Int(elapsed / chunkDuration)

            while sentChunks < dueChunks {
                let backlog = dueChunks - sentChunks
                let rendered = source.render(into: &sourceBuffer, count: sourceChunk)
                report.sourceFrames += rendered
                let output = resampler.process(Array(sourceBuffer[0..<rendered]))
                sentChunks += 1
                report.chunks += 1

                if backlog > maximumLateChunks {
                    report.discardedChunks += 1
                    report.discardedFrames += output.count
                    continue
                }

                let accepted = try sink.push(frames: output)
                report.pushedFrames += output.count
                report.acceptedFrames += accepted
                report.rejectedFrames += max(0, output.count - accepted)
            }

            let nextDue = Double(sentChunks) * chunkDuration
            let delay = nextDue - (clock() - started)
            sleeper(delay > minimumSleep ? delay : minimumSleep)
        }

        return report
    }
}
