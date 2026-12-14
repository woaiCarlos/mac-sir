import Foundation

/// Resamples with a windowed sinc, the way a polyphase filter does.
///
/// The remote renders at 16 kHz and the virtual microphone publishes 44.1 or
/// 48 kHz, so every chunk is upsampled on the way.  Linear interpolation was
/// good enough to be heard, but its frequency response is a sinc squared:
/// the top of the speech band rolls off and the images of the band land only
/// about 21 dB below it.  A windowed sinc keeps the passband flat and pushes
/// the images out of earshot.
///
/// Every phase of the filter is computed once and sums to one, so the inner
/// loop is a plain dot product and the gain does not ripple with the position
/// of the output sample.  While the step is a whole number the phase is an
/// integer counter that walks 0, 1, … and carries into the read position: a
/// position kept as a double drifts, and a phase derived from it lands a whole
/// sample off now and then, which is audible as a level that is not there.
public struct WindowedSincResampler {

    /// How many taps each side of the centre the filter reaches while
    /// upsampling.  A Blackman window is wide, so a short filter starts to
    /// roll off inside the speech band; 32 keep it flat.
    public static let defaultHalfWidth = 32

    public let inputRate: Double
    public let outputRate: Double

    /// Input samples per output sample.
    private let ratio: Double
    /// The cutoff of the filter relative to the input Nyquist: 1 while
    /// upsampling, 1/ratio while downsampling, so nothing above the output
    /// Nyquist is left in.
    private let cutoff: Double
    /// How many taps each side of the centre the filter reaches, in input
    /// samples: the window has to be wider when the filter is narrower.
    private let halfWidth: Int
    /// How many distinct positions an output sample can land on.
    private let phaseCount: Int
    /// Whether one output sample advances the phase by exactly one, which is
    /// the case when the output rate is a whole multiple of the input rate.
    private let wholeStep: Bool
    /// The taps of every phase, oldest first; each phase sums to one.
    private let taps: [[Float]]

    /// The input samples that are still needed, oldest first.  It starts with
    /// twice the reach of the filter in zeros: a causal filter cannot produce
    /// the sample of time zero before it has seen the samples after it, and
    /// with only one reach the first chunk of a stream would come out short.
    private var history: [Float]
    /// The whole part of the read position inside `history`.
    private var centre: Int
    /// The phase the next output sample lands on.
    private var phase: Int
    /// The read position inside `history`, kept for a step that is not whole.
    private var position: Double

    public init(inputRate: Double,
                outputRate: Double,
                halfWidth: Int = WindowedSincResampler.defaultHalfWidth) {
        self.inputRate = inputRate
        self.outputRate = outputRate
        let ratio = inputRate / outputRate
        self.ratio = ratio
        let cutoff = min(1, 1 / ratio)
        self.cutoff = cutoff
        let reach = max(1, Int((Double(max(1, halfWidth)) / cutoff).rounded(.up)))
        self.halfWidth = reach
        let step = outputRate / inputRate
        if step >= 1, step == step.rounded(), Int(step) <= 256 {
            self.phaseCount = Int(step)
            self.wholeStep = true
        } else {
            // Quantised finely enough that the error stays far below a sample.
            self.phaseCount = 256
            self.wholeStep = false
        }
        self.history = [Float](repeating: 0, count: reach * 2)
        self.centre = reach
        self.phase = 0
        self.position = Double(reach)

        let count = reach * 2
        var table: [[Float]] = []
        table.reserveCapacity(self.phaseCount)
        for phase in 0..<self.phaseCount {
            let fraction = Double(phase) / Double(self.phaseCount)
            var row = [Float](repeating: 0, count: count)
            var sum = 0.0
            for index in 0..<count {
                let offset = fraction - Double(index - (reach - 1))
                let value = Self.kernel(offset, cutoff: cutoff, halfWidth: reach)
                row[index] = Float(value)
                sum += value
            }
            // A phase that sums to one carries a constant through unchanged.
            if sum != 0 {
                for index in 0..<count { row[index] = Float(Double(row[index]) / sum) }
            }
            table.append(row)
        }
        self.taps = table
    }

    /// The windowed sinc of one tap: `offset` input samples away from the
    /// centre, cut at `cutoff` and tapered by a Blackman window whose sidelobes
    /// are far below the ones of a rectangular cut.
    private static func kernel(_ offset: Double, cutoff: Double, halfWidth: Int) -> Double {
        let scaled = offset * cutoff
        let sinc = scaled == 0 ? 1 : sin(.pi * scaled) / (.pi * scaled)
        let t = min(max(offset / Double(halfWidth), -1), 1)
        let window = 0.42 + 0.5 * cos(.pi * t) + 0.08 * cos(2 * .pi * t)
        return sinc * window
    }

    /// Resamples one chunk and keeps what the next one needs.
    public mutating func process(_ input: [Float]) -> [Float] {
        guard ratio != 1 else { return input }
        guard !input.isEmpty else { return [] }
        history.append(contentsOf: input)

        var output: [Float] = []
        output.reserveCapacity(Int(Double(input.count) / ratio) + 2)

        while true {
            // Every tap has to be there: a sample computed from a truncated
            // filter is a click, not an edge.
            guard centre + halfWidth < history.count else { break }
            let row = taps[phase]
            var sum = 0.0
            for index in 0..<row.count {
                let slot = centre + index - (halfWidth - 1)
                guard slot >= 0, slot < history.count else { continue }
                sum += Double(history[slot]) * Double(row[index])
            }
            output.append(Float(sum))
            advance()
        }

        // Whatever no later output sample reaches any more is dropped, so the
        // history stays as long as the filter and no longer.
        let drop = max(0, centre - (halfWidth - 1))
        if drop > 0 {
            history.removeFirst(min(drop, history.count))
            centre -= drop
            position -= Double(drop)
        }
        return output
    }

    /// Moves the read position on by one output sample.
    private mutating func advance() {
        if wholeStep {
            phase += 1
            if phase == phaseCount {
                phase = 0
                centre += 1
            }
            position = Double(centre) + Double(phase) / Double(phaseCount)
            return
        }
        position += ratio
        let whole = Int(position)
        let fraction = position - Double(whole)
        // Rounded to the nearest phase, and a fraction that is a hair below
        // one belongs to the next whole position and not to phase zero.
        let scaled = fraction * Double(phaseCount)
        var next = Int(scaled.rounded())
        var centre = whole
        if next >= phaseCount {
            next = 0
            centre += 1
        }
        self.centre = centre
        self.phase = next
    }
}
