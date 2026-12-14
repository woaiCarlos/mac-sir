import AVFoundation
import Foundation

/// Why the microphone could not be captured.
public enum MicrophoneCaptureError: Error, Equatable, CustomStringConvertible {

    case notAuthorized
    case noInput
    case failed(String)

    public var description: String {
        switch self {
        case .notAuthorized: return L("没有麦克风授权")
        case .noInput: return L("这台 Mac 没有可用的输入设备")
        case .failed(let message): return L("麦克风启动失败：%@", message)
        }
    }
}

/// Captures the microphone of the Mac while the user holds the Siri button.
///
/// The reference prefers the audio of the remote and falls back to the Mac
/// microphone when it is not available.  The remote audio needs the HCI voice
/// path (feature D2), which is not implemented, so this is the source the
/// Typeless mode uses today.
public final class MicrophoneCapture {

    private let engine = AVAudioEngine()
    private var isTapInstalled = false

    public init() {}

    public var isRunning: Bool {
        engine.isRunning
    }

    /// Starts capturing.  `onBuffer` and `onLevel` are called on the audio
    /// thread, so the caller has to hop to the main queue itself.
    public func start(onBuffer: @escaping (AVAudioPCMBuffer) -> Void,
                      onLevel: @escaping (Float) -> Void,
                      onError: @escaping (MicrophoneCaptureError) -> Void) throws {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw MicrophoneCaptureError.notAuthorized
        }

        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw MicrophoneCaptureError.noInput
        }

        if isTapInstalled {
            input.removeTap(onBus: 0)
            isTapInstalled = false
        }

        input.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
            onBuffer(buffer)
            onLevel(Self.level(of: buffer))
        }
        isTapInstalled = true

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            isTapInstalled = false
            let failure = MicrophoneCaptureError.failed(error.localizedDescription)
            onError(failure)
            throw failure
        }
    }

    public func stop() {
        if isTapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            isTapInstalled = false
        }
        if engine.isRunning {
            engine.stop()
        }
    }

    /// The level of a buffer as 0...1, with 60 dB of range.
    static func level(of buffer: AVAudioPCMBuffer) -> Float {
        guard let channel = buffer.floatChannelData?[0] else { return 0 }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }
        var sum: Float = 0
        for index in 0..<count {
            sum += channel[index] * channel[index]
        }
        let rms = (sum / Float(count)).squareRoot()
        let decibels = 20 * log10(max(rms, 1e-6))
        return min(1, max(0, (decibels + 60) / 60))
    }
}
