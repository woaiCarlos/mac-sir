import Foundation
import AVFoundation
import AudioToolbox

/// Why a voice packet could not be decoded.
public enum A1962OpusDecoderError: Error, Equatable {

    /// The system cannot decode Opus: no format or no converter.
    case unavailable

    /// The packet is empty or larger than the decoder accepts.
    case invalidPacket

    /// The converter refused the packet.
    case conversionFailed(String)
}

/// Decodes the Opus packets of the A1962 voice stream into PCM.
///
/// The remote encodes CELT wideband at 16 kHz, 20 ms per packet, mono, so one
/// packet is 320 samples.  Decoding goes through `AVAudioConverter`, which is
/// what the reference implementation uses as well; no decoder is bundled.
///
/// The decoder is a stream, not a function: Opus keeps state between packets,
/// so one decoder has to see every packet of a session in order.  The first
/// packet of a stream returns fewer samples than the others (the converter
/// drops its priming frames - 280 instead of 320 in the measured run).
///
/// The class is not thread safe: use it from one queue.
public final class A1962OpusDecoder {

    /// The rate the PCM comes out at.
    public let sampleRate: Double

    /// How many samples one packet carries.
    public let frameSamples: Int

    private let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat
    private let converter: AVAudioConverter
    private let outputCapacity: AVAudioFrameCount
    private let maximumPacketSize = 4096

    public init(sampleRate: Double = 16_000, frameSamples: Int = 320) throws {
        self.sampleRate = sampleRate
        self.frameSamples = frameSamples

        var description = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatOpus,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(frameSamples),
            mBytesPerFrame: 0,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 0,
            mReserved: 0)
        guard let inputFormat = AVAudioFormat(streamDescription: &description),
              let outputFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw A1962OpusDecoderError.unavailable
        }
        self.inputFormat = inputFormat
        self.outputFormat = outputFormat
        self.converter = converter
        self.outputCapacity = AVAudioFrameCount(max(frameSamples * 4, 1920))
    }

    /// Decodes one packet into mono samples in -1...1.
    ///
    /// Returns an empty array when the converter produced no output for the
    /// packet, which happens for a packet it accepts but has nothing to say
    /// about.
    public func decode(_ packet: [UInt8]) throws -> [Float] {
        guard !packet.isEmpty, packet.count <= maximumPacketSize else {
            throw A1962OpusDecoderError.invalidPacket
        }

        let input = AVAudioCompressedBuffer(format: inputFormat,
                                            packetCapacity: 1,
                                            maximumPacketSize: maximumPacketSize)
        input.packetCount = 1
        packet.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress {
                input.data.copyMemory(from: base, byteCount: packet.count)
            }
        }
        input.byteLength = UInt32(packet.count)
        input.packetDescriptions?[0] = AudioStreamPacketDescription(
            mStartOffset: 0,
            mVariableFramesInPacket: 0,
            mDataByteSize: UInt32(packet.count))

        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat,
                                            frameCapacity: outputCapacity) else {
            throw A1962OpusDecoderError.unavailable
        }

        var error: NSError?
        var delivered = false
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if delivered {
                // More input is on its way: a stream, not the end of one.
                inputStatus.pointee = .noDataNow
                return nil
            }
            delivered = true
            inputStatus.pointee = .haveData
            return input
        }
        if status == .error {
            throw A1962OpusDecoderError.conversionFailed(
                error?.localizedDescription ?? "status \(status.rawValue)")
        }

        let frames = Int(output.frameLength)
        guard frames > 0, let channel = output.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: frames))
    }

    /// Drops the buffers of the converter.
    ///
    /// This does **not** reset the Opus decoder behind it: measured on this
    /// machine, the first packet of a fresh decoder returns 280 samples while
    /// the first packet after `reset()` returns 320 - the decoder keeps its
    /// state.  A new session therefore needs a new decoder, not a reset.
    public func reset() {
        converter.reset()
    }
}
