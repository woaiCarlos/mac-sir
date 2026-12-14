import Accelerate
import Foundation

/// The 64 band spectrum the voice overlay shows.
///
/// The reference describes its waveform as 64 band capsules that fill the
/// width of the component, so this is a real spectrum and not a scrolling
/// level history:  a Hann window, an FFT, log spaced bands from 80 Hz to
/// 8 kHz, a decibel curve and a fast attack / slow decay.
public final class VoiceSpectrumMeter {

    public let bandCount: Int
    public let fftSize: Int
    public let sampleRate: Double

    /// The current level of every band, 0...1.
    public private(set) var bands: [Float]

    private let lowestFrequency: Double
    private let highestFrequency: Double
    private let hop: Int
    private let setup: FFTSetup
    /// The number of steps of the FFT.  It never changes while the meter
    /// lives, so it is calculated once instead of once per frame.
    private let log2n: vDSP_Length
    private var window: [Float]
    private var pending: [Float] = []
    private var realBuffer: [Float]
    private var imaginaryBuffer: [Float]
    private var magnitudeBuffer: [Float]
    private var bandRanges: [ClosedRange<Int>]
    /// The frame that was multiplied with the window.  It is used again and
    /// again instead of a new array for every frame.
    private var windowed: [Float]

    /// - Parameters:
    ///   - bandCount: how many capsules the overlay draws.
    ///   - fftSize: has to be a power of two; 2048 is 43 Hz per bin at 48 kHz.
    ///   - sampleRate: the rate the captured audio arrives at.
    public init(bandCount: Int = 64,
                fftSize: Int = 2048,
                sampleRate: Double = 48_000,
                lowestFrequency: Double = 80,
                highestFrequency: Double = 8_000) {
        precondition(bandCount > 0, "a spectrum needs bands")
        precondition(fftSize > 1 && (fftSize & (fftSize - 1)) == 0, "the FFT size has to be a power of two")

        self.bandCount = bandCount
        self.fftSize = fftSize
        self.sampleRate = sampleRate
        self.lowestFrequency = lowestFrequency
        self.highestFrequency = min(highestFrequency, sampleRate / 2)
        self.hop = max(1, fftSize / 2)
        self.bands = [Float](repeating: 0, count: bandCount)

        let log2n = vDSP_Length(log2(Double(fftSize)).rounded())
        guard let created = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            preconditionFailure("the FFT setup could not be created")
        }
        self.setup = created
        self.log2n = log2n

        var hann = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&hann, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        self.window = hann

        self.realBuffer = [Float](repeating: 0, count: fftSize / 2)
        self.imaginaryBuffer = [Float](repeating: 0, count: fftSize / 2)
        self.magnitudeBuffer = [Float](repeating: 0, count: fftSize / 2)
        self.windowed = [Float](repeating: 0, count: fftSize)

        // Log spaced bands, every band owning at least one bin.
        let binWidth = sampleRate / Double(fftSize)
        let ratio = self.highestFrequency / self.lowestFrequency
        var ranges: [ClosedRange<Int>] = []
        ranges.reserveCapacity(bandCount)
        for index in 0..<bandCount {
            let lower = self.lowestFrequency * pow(ratio, Double(index) / Double(bandCount))
            let upper = self.lowestFrequency * pow(ratio, Double(index + 1) / Double(bandCount))
            let firstBin = max(1, Int((lower / binWidth).rounded(.down)))
            let lastBin = max(firstBin, min(fftSize / 2 - 1, Int((upper / binWidth).rounded(.down))))
            ranges.append(firstBin...lastBin)
        }
        self.bandRanges = ranges
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
    }

    /// The band a frequency falls into, or nil when it is outside the range.
    public func bandIndex(for frequency: Double) -> Int? {
        guard frequency >= lowestFrequency, frequency <= highestFrequency else { return nil }
        let ratio = highestFrequency / lowestFrequency
        let position = log(frequency / lowestFrequency) / log(ratio)
        return min(bandCount - 1, max(0, Int(position * Double(bandCount))))
    }

    /// Feeds captured mono samples.  A frame is analysed every half FFT size,
    /// so a 1024 sample callback still updates the display.
    public func process(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        samples.withUnsafeBufferPointer { samples in
            bands.withUnsafeMutableBufferPointer { levels in
                process(samples, into: levels)
            }
        }
    }

    /// Feeds captured mono samples straight from the buffer of the audio
    /// callback, so no array is copied for every callback.
    public func process(_ samples: UnsafeBufferPointer<Float>) {
        guard !samples.isEmpty else { return }
        bands.withUnsafeMutableBufferPointer { levels in
            process(samples, into: levels)
        }
    }

    /// Feeds captured mono samples and writes the level of every band into
    /// `levels`.
    ///
    /// `levels` holds the levels of the last frame and is the base of the
    /// decay, so the caller has to keep it between the calls.  The meter
    /// writes into it, so the caller owns the storage and the levels do
    /// not have to be copied out of the meter.  The levels of `bands` are
    /// the ones of the two overloads above; this one leaves them alone.
    public func process(_ samples: UnsafeBufferPointer<Float>,
                        into levels: UnsafeMutableBufferPointer<Float>) {
        guard !samples.isEmpty else { return }
        guard levels.count >= bandCount else { return }
        pending.reserveCapacity(pending.count + samples.count)
        pending.append(contentsOf: samples)
        while pending.count >= fftSize {
            pending.withUnsafeBufferPointer { pending in
                guard let base = pending.baseAddress else { return }
                analyse(UnsafeBufferPointer(start: base, count: fftSize), levels: levels)
            }
            pending.removeFirst(min(hop, pending.count))
        }
    }

    /// Clears the levels and the samples that were not analysed yet.
    public func reset() {
        bands = [Float](repeating: 0, count: bandCount)
        pending.removeAll(keepingCapacity: true)
    }

    private func analyse(_ frame: UnsafeBufferPointer<Float>,
                         levels: UnsafeMutableBufferPointer<Float>) {
        // The frame is multiplied with the window into the buffer that is
        // used again and again, so no array is created for every frame.
        windowed.withUnsafeMutableBufferPointer { windowed in
            guard let windowedBase = windowed.baseAddress,
                  let frameBase = frame.baseAddress else { return }
            window.withUnsafeBufferPointer { window in
                guard let windowBase = window.baseAddress else { return }
                vDSP_vmul(frameBase, 1, windowBase, 1, windowedBase, 1, vDSP_Length(fftSize))
            }

            // The split complex has to point at storage that outlives every
            // call below, so the whole analysis runs inside the buffer
            // pointers.
            realBuffer.withUnsafeMutableBufferPointer { real in
                imaginaryBuffer.withUnsafeMutableBufferPointer { imaginary in
                    guard let realBase = real.baseAddress, let imaginaryBase = imaginary.baseAddress else { return }
                    vDSP_vclr(realBase, 1, vDSP_Length(real.count))
                    vDSP_vclr(imaginaryBase, 1, vDSP_Length(imaginary.count))
                    var split = DSPSplitComplex(realp: realBase, imagp: imaginaryBase)

                    windowedBase.withMemoryRebound(to: DSPComplex.self, capacity: fftSize / 2) { complex in
                        vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(fftSize / 2))
                    }

                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))

                    magnitudeBuffer.withUnsafeMutableBufferPointer { magnitudes in
                        guard let magnitudeBase = magnitudes.baseAddress else { return }
                        vDSP_zvmags(&split, 1, magnitudeBase, 1, vDSP_Length(fftSize / 2))

                        for index in 0..<bandCount {
                            // The loudest bin of the band, not the mean: a formant
                            // in a wide band would otherwise be diluted away.
                            var peak: Float = 0
                            for bin in bandRanges[index] where bin < magnitudes.count {
                                peak = max(peak, magnitudes[bin])
                            }
                            // A full scale sine lands near 60 dB here, so 60 dB of
                            // range covers silence to full scale.
                            let decibels = 10 * log10(max(peak, 1e-12))
                            let normalized = min(1, max(0, decibels / 60))
                            // Fast attack, slow decay: a syllable shows at once and
                            // fades instead of flickering.
                            levels[index] = max(normalized, levels[index] * 0.82)
                        }
                    }
                }
            }
        }
    }
}
