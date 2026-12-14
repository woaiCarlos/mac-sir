import Foundation

/// The 1€ filter: a low-pass whose cutoff follows the speed of the signal.
///
/// A slow movement gets a low cutoff, which removes the jitter of a coarse
/// sensor; a fast movement gets a high cutoff, so the pointer does not trail
/// the finger.  Casiez, Roussel and Vogel, CHI 2012 - see
/// https://gery.casiez.net/1euro/ for the paper and the tuning procedure:
/// lower minCutoff to remove more jitter at rest (and accept more lag), raise
/// beta to cut the lag of fast movements.
public struct OneEuroFilter: Sendable, Equatable {

    /// The cutoff at rest, in hertz.
    public var minCutoff: Double
    /// How much the cutoff follows the speed.
    public var beta: Double
    /// The cutoff of the speed estimate itself, in hertz.
    public var derivativeCutoff: Double

    private var lastValue: Double?
    private var lastDerivative: Double = 0
    private var lastTimestamp: TimeInterval?

    public init(minCutoff: Double = 1.0, beta: Double = 0.0, derivativeCutoff: Double = 1.0) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.derivativeCutoff = derivativeCutoff
    }

    /// Forgets the history: the next sample is taken as it is.
    public mutating func reset() {
        lastValue = nil
        lastDerivative = 0
        lastTimestamp = nil
    }

    /// Filters one sample taken at timestamp.
    public mutating func filter(_ value: Double, at timestamp: TimeInterval) -> Double {
        guard let lastValue, let lastTimestamp else {
            self.lastValue = value
            self.lastTimestamp = timestamp
            return value
        }
        let dt = timestamp - lastTimestamp
        guard dt > 0 else { return lastValue }

        let derivative = (value - lastValue) / dt
        let smoothedDerivative = Self.lowpass(derivative,
                                              alpha: Self.alpha(cutoff: derivativeCutoff, dt: dt),
                                              previous: lastDerivative)
        let cutoff = minCutoff + beta * abs(smoothedDerivative)
        let filtered = Self.lowpass(value,
                                    alpha: Self.alpha(cutoff: cutoff, dt: dt),
                                    previous: lastValue)

        self.lastValue = filtered
        self.lastDerivative = smoothedDerivative
        self.lastTimestamp = timestamp
        return filtered
    }

    /// The smoothing factor of a first order low-pass with that cutoff.
    static func alpha(cutoff: Double, dt: Double) -> Double {
        let tau = 1.0 / (2.0 * Double.pi * max(cutoff, 0.0001))
        return 1.0 / (1.0 + tau / dt)
    }

    private static func lowpass(_ value: Double, alpha: Double, previous: Double) -> Double {
        alpha * value + (1.0 - alpha) * previous
    }
}
