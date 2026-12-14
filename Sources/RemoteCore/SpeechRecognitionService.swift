import AVFoundation
import Foundation
import Speech

/// Why speech recognition could not run.
public enum SpeechRecognitionError: Error, Equatable, CustomStringConvertible {

    /// The user has not granted speech recognition, or has denied it.
    case notAuthorized
    /// No recognizer for the locale, or the recognizer is not available now.
    case unavailable
    /// The recognizer reported an error.
    case failed(String)

    public var description: String {
        switch self {
        case .notAuthorized: return L("没有语音识别授权")
        case .unavailable: return L("这个语言暂时无法识别")
        case .failed(let message): return L("识别失败：%@", message)
        }
    }
}

/// Turns captured audio into text with the system Speech framework.
///
/// The reference uses the same framework and ships no speech model of its own.
/// Audio is fed in from `MicrophoneCapture`, so the recognizer itself never
/// touches the microphone and can run for a whole Typeless session while the
/// user speaks in several holds.
public final class SpeechRecognitionService {

    /// Whether speech recognition may be used.
    public static func authorizationStatus() -> VoiceAuthorization {
        VoiceAuthorization(speech: SFSpeechRecognizer.authorizationStatus())
    }

    /// Asks for the permission once; the answer arrives on the main queue.
    public static func requestAuthorization(_ completion: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async { completion(status == .authorized) }
        }
    }

    private let recognizer: SFSpeechRecognizer?
    private let preferOnDevice: Bool
    /// The audio thread appends buffers while the main thread starts and
    /// cancels sessions, so every mutable property is behind this lock.
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var onText: ((String, Bool) -> Void)?
    private var onError: ((SpeechRecognitionError) -> Void)?
    private var isFinishing = false
    /// Counts the sessions.  A callback that belongs to a session that is
    /// not the current one is dropped.
    private var generation: UInt64 = 0

    public init(locale: Locale = Locale(identifier: "zh-CN"), preferOnDevice: Bool = true) {
        self.recognizer = SFSpeechRecognizer(locale: locale)
        self.preferOnDevice = preferOnDevice
    }

    deinit {
        // The task has to be thrown away when the service is gone, so it
        // does not keep on recognizing in the background.
        cancel()
    }

    /// Whether a recognizer exists for the locale and is usable right now.
    public var isAvailable: Bool {
        recognizer?.isAvailable ?? false
    }

    /// Starts a recognition session.  `onText` is called on the main queue
    /// with the transcript so far and whether it is final.
    public func start(onText: @escaping (String, Bool) -> Void,
                      onError: @escaping (SpeechRecognitionError) -> Void) throws {
        guard Self.authorizationStatus() == .authorized else { throw SpeechRecognitionError.notAuthorized }
        guard let recognizer, recognizer.isAvailable else { throw SpeechRecognitionError.unavailable }

        cancel()

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        // Keeping the audio on the machine is a privacy choice; not every
        // locale offers it, so it is only a preference.
        if preferOnDevice, recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        lock.lock()
        // The number of this session:  a callback that arrives after the
        // session was replaced belongs to a task that is not wanted any
        // more, so it is dropped instead of reaching the new session.
        generation += 1
        let generation = generation
        self.request = request
        self.onText = onText
        self.onError = onError
        self.isFinishing = false
        lock.unlock()

        // The task is created without the lock:  the call into the system
        // may take a moment, and the audio thread must not wait for it.
        let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            if let result {
                let text = result.bestTranscription.formattedString
                let isFinal = result.isFinal
                DispatchQueue.main.async { self.deliverText(text, isFinal: isFinal, generation: generation) }
            }
            if let error {
                let failure = SpeechRecognitionError.failed(error.localizedDescription)
                DispatchQueue.main.async { self.deliverError(failure, generation: generation) }
            }
        }

        lock.lock()
        if generation == self.generation {
            self.task = task
            lock.unlock()
        } else {
            // The session was cancelled while the task was being created.
            lock.unlock()
            task.cancel()
            request.endAudio()
        }
    }

    private func deliverText(_ text: String, isFinal: Bool, generation: UInt64) {
        lock.lock()
        // The callback of a task that was replaced is dropped:  it would
        // otherwise write the state of the old session into the new one.
        guard generation == self.generation else {
            lock.unlock()
            return
        }
        let handler = onText
        lock.unlock()
        handler?(text, isFinal)
    }

    private func deliverError(_ error: SpeechRecognitionError, generation: UInt64) {
        lock.lock()
        guard generation == self.generation else {
            lock.unlock()
            return
        }
        let handler = onError
        lock.unlock()
        handler?(error)
    }

    /// Feeds one captured buffer; call from the audio thread.
    public func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let request = self.request
        lock.unlock()
        request?.append(buffer)
    }

    /// Asks for the final transcript; `onText` receives it.
    public func finish() {
        lock.lock()
        guard let request, !isFinishing else {
            lock.unlock()
            return
        }
        isFinishing = true
        lock.unlock()
        request.endAudio()
    }

    /// Throws the session away without a result.
    public func cancel() {
        lock.lock()
        // A new number:  the callbacks of the task that is thrown away must
        // not reach the next session.
        generation += 1
        let task = self.task
        let request = self.request
        self.task = nil
        self.request = nil
        self.onText = nil
        self.onError = nil
        self.isFinishing = false
        lock.unlock()
        task?.cancel()
        request?.endAudio()
    }
}
