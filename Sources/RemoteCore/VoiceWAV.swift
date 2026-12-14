import Foundation

/// Writes mono samples as a 16 bit PCM WAV file.
///
/// The voice pipeline is verified by ear and by the speech recogniser, and
/// both want a file: this is the smallest writer that produces one every tool
/// can read.
public enum VoiceWAV {

    /// The bytes of a WAV file that holds `samples` at `sampleRate`.
    public static func data(samples: [Float], sampleRate: Double) -> Data {
        let rate = UInt32(max(1, sampleRate.rounded()))
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let bytesPerSample = Int(bitsPerSample / 8)
        let dataLength = samples.count * bytesPerSample
        let byteRate = rate * UInt32(channels) * UInt32(bytesPerSample)
        let blockAlign = channels * bitsPerSample / 8

        var data = Data(capacity: 44 + dataLength)
        data.append(contentsOf: Array("RIFF".utf8))
        data.append(littleEndian: UInt32(36 + dataLength))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        data.append(littleEndian: UInt32(16))
        data.append(littleEndian: UInt16(1))          // PCM
        data.append(littleEndian: channels)
        data.append(littleEndian: rate)
        data.append(littleEndian: byteRate)
        data.append(littleEndian: blockAlign)
        data.append(littleEndian: bitsPerSample)
        data.append(contentsOf: Array("data".utf8))
        data.append(littleEndian: UInt32(dataLength))

        for sample in samples {
            let clamped = min(max(sample, -1), 1)
            let value = Int16((clamped * 32_767).rounded())
            data.append(littleEndian: UInt16(bitPattern: value))
        }
        return data
    }

    /// Writes the samples to `path`.
    public static func write(samples: [Float], sampleRate: Double, to path: String) throws {
        try data(samples: samples, sampleRate: sampleRate).write(to: URL(fileURLWithPath: path))
    }
}

private extension Data {
    mutating func append(littleEndian value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func append(littleEndian value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}
