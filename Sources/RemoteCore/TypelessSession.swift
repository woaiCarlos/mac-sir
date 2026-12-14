import AppKit
import AVFoundation
import Combine
import Foundation

/// What a session needs from the microphone, so the flow can be tested
/// without a microphone.
public protocol VoiceAudioCapturing: AnyObject {
    var isRunning: Bool { get }
    func start(onBuffer: @escaping (AVAudioPCMBuffer) -> Void,
               onLevel: @escaping (Float) -> Void,
               onError: @escaping (MicrophoneCaptureError) -> Void) throws
    func stop()
}

extension MicrophoneCapture: VoiceAudioCapturing {}

/// What a session needs from the recognizer, so the flow can be tested
/// without a permission.
///
/// The implementation calls `onText` and `onError` on the main queue:  the
/// session writes its published properties from them, so the callbacks must
/// not come from another thread.
public protocol SpeechRecognizing: AnyObject {
    var isAvailable: Bool { get }
    func start(onText: @escaping (String, Bool) -> Void,
               onError: @escaping (SpeechRecognitionError) -> Void) throws
    func append(_ buffer: AVAudioPCMBuffer)
    func finish()
    func cancel()
}

extension SpeechRecognitionService: SpeechRecognizing {}

/// Where the session asks whether it may capture and recognise.
public struct VoiceAuthorizations {

    public var microphone: () -> VoiceAuthorization
    public var speech: () -> VoiceAuthorization

    public init(microphone: @escaping () -> VoiceAuthorization,
                speech: @escaping () -> VoiceAuthorization) {
        self.microphone = microphone
        self.speech = speech
    }

    /// The real permissions of the system.
    public static let live = VoiceAuthorizations(microphone: Permissions.microphoneAuthorization,
                                                 speech: Permissions.speechRecognitionAuthorization)
}

/// One Typeless session: the interaction, the microphone, the recognizer and
/// what the overlay shows.
///
/// The object is used from the main thread only.  The audio callback is the
/// one exception:  it touches the recognizer (which locks its own state) and
/// the spectrum meter (guarded by `meterLock`), and never the published
/// properties.
public final class TypelessSession: ObservableObject {

    @Published public private(set) var phase: TypelessController.Phase = .idle
    @Published public private(set) var mode: TypelessMode?
    @Published public private(set) var title: String = ""
    @Published public private(set) var transcript: String = ""
    @Published public private(set) var bands: [Float] = []
    @Published public private(set) var message: String?
    @Published public private(set) var isVisible = false
    /// Whether the overlay draws the spectrum; the settings window owns it.
    @Published public var showsSpectrum = true

    /// Called on the main thread with the text that has to reach the app that
    /// was in front when the session started.
    public var onCommit: ((String) -> Void)?

    private var controller = TypelessController()
    private let capture: VoiceAudioCapturing
    private let recognizer: SpeechRecognizing
    private let authorizations: VoiceAuthorizations
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    private let activate: (NSRunningApplication) -> Void
    private let frontmost: () -> NSRunningApplication?
    private let targetProvider: () -> NSRunningApplication?
    private let meter = VoiceSpectrumMeter(bandCount: 64, fftSize: 2_048, sampleRate: 48_000)
    private let meterLock = NSLock()
    private var latestBands: [Float] = []
    private var targetApp: NSRunningApplication?
    /// Bumped whenever a scheduled close must not fire any more.
    private var closeGeneration = 0
    private var pendingCommit = false
    private var commitDeadline: TimeInterval = 0
    private var receivedFinalText = false
    private var pendingPaste: String?
    private var pasteDeadline: TimeInterval = 0

    /// - Parameters:
    ///   - capture: the microphone; the real one when nothing is passed.
    ///   - recognizer: the recognizer; the real one when nothing is passed.
    ///   - authorizations: where the permissions come from.
    ///   - schedule: how a delayed close is arranged.
    public init(locale: Locale = Locale(identifier: "zh-CN"),
                capture: VoiceAudioCapturing? = nil,
                recognizer: SpeechRecognizing? = nil,
                authorizations: VoiceAuthorizations = .live,
                schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
                },
                activate: @escaping (NSRunningApplication) -> Void = { $0.activate(options: []) },
                frontmost: @escaping () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication },
                targetProvider: @escaping () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication }) {
        self.capture = capture ?? MicrophoneCapture()
        self.recognizer = recognizer ?? SpeechRecognitionService(locale: locale)
        self.authorizations = authorizations
        self.schedule = schedule
        self.activate = activate
        self.frontmost = frontmost
        self.targetProvider = targetProvider
    }

    /// Whether a session is open, so the Siri button belongs to it.
    public var isSessionOpen: Bool {
        controller.isSessionOpen
    }

    /// A session that only carries the given state, so the overlay can be
    /// rendered offscreen without a microphone.
    public static func preview(mode: TypelessMode?,
                               title: String,
                               bands: [Float],
                               transcript: String,
                               message: String?) -> TypelessSession {
        let session = TypelessSession()
        session.mode = mode
        session.title = title
        session.bands = bands
        session.transcript = transcript
        session.message = message
        session.isVisible = true
        return session
    }

    deinit {
        // The microphone must not keep running when the session is gone.
        stopCapture()
    }

    // MARK: - Input

    public func handle(pressed: Bool, at time: TimeInterval) {
        apply(controller.handle(pressed ? .press(at: time) : .release(at: time)), at: time)
    }

    public func tick(at time: TimeInterval) {
        apply(controller.handle(.tick(at: time)), at: time)
        publishBands()
        finishPendingCommit(at: time)
        finishPendingPaste(at: time)
    }

    /// Ends the session without a result.
    public func cancel() {
        apply(controller.cancel(), at: ProcessInfo.processInfo.systemUptime)
    }

    /// Forgets everything, for example when the remote goes away.
    public func reset() {
        controller.reset()
        stopCapture()
        recognizer.cancel()
        pendingCommit = false
        pendingPaste = nil
        closeGeneration += 1
        hide()
    }

    // MARK: - Effects

    private func apply(_ effects: [TypelessController.Effect], at time: TimeInterval) {
        for effect in effects {
            switch effect {
            case .modeSelected(let mode):
                self.mode = mode
                if case .unavailable(let reason) = mode.availability {
                    message = reason
                } else {
                    message = nil
                }

            case .sessionStarted(let mode):
                isVisible = true
                transcript = ""
                receivedFinalText = false
                pendingCommit = false
                targetApp = targetProvider()
                if case .unavailable = mode.availability {
                    // The overlay explains why, then closes itself.
                    scheduleClose(after: 4)
                } else {
                    startRecognition()
                }

            case .captureBegan(let mode):
                guard mode.availability == .available else { break }
                startCapture()

            case .captureEnded:
                stopCapture()

            case .commit:
                beginCommit(at: time)

            case .cancelled:
                stopCapture()
                recognizer.cancel()
                pendingCommit = false
                closeGeneration += 1
                hide()
            }
        }
        // The phase and the title are published only when they change:
        //  a tick that changes nothing must not tell the overlay to redraw.
        let newPhase = controller.phase
        if newPhase != phase { phase = newPhase }
        let newTitle = controller.phaseTitle
        if newTitle != title { title = newTitle }
    }

    // MARK: - Recognition

    private func startRecognition() {
        guard authorizations.speech() == .authorized else {
            message = L("需要语音识别授权：在「设置 → 语音」页点「请求授权」")
            return
        }
        do {
            try recognizer.start(onText: { [weak self] text, isFinal in
                guard let self else { return }
                self.transcript = text
                if isFinal { self.receivedFinalText = true }
            }, onError: { [weak self] error in
                self?.message = error.description
            })
        } catch {
            message = (error as? SpeechRecognitionError)?.description ?? L("语音识别无法启动")
        }
    }

    private func startCapture() {
        guard authorizations.microphone() == .authorized else {
            message = L("需要麦克风授权：在「设置 → 语音」页点「请求授权」")
            return
        }
        do {
            try capture.start(onBuffer: { [weak self] buffer in
                self?.recognizer.append(buffer)
                self?.feedMeter(buffer)
            }, onLevel: { _ in }, onError: { [weak self] error in
                DispatchQueue.main.async { self?.message = error.description }
            })
        } catch {
            message = (error as? MicrophoneCaptureError)?.description ?? L("麦克风无法启动")
        }
    }

    private func stopCapture() {
        guard capture.isRunning else { return }
        capture.stop()
    }

    // MARK: - Commit

    private func beginCommit(at time: TimeInterval) {
        stopCapture()
        pendingCommit = true
        commitDeadline = time + 1.5
        recognizer.finish()
    }

    private func finishPendingCommit(at time: TimeInterval) {
        guard pendingCommit else { return }
        guard receivedFinalText || time >= commitDeadline else { return }
        pendingCommit = false
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        recognizer.cancel()
        closeGeneration += 1
        hide()
        guard !text.isEmpty else { return }
        // The overlay never took the focus, but a click somewhere else may
        // have.  Activation is asynchronous, so the paste has to wait until
        // the app that was in front when the session began really is in
        // front again - otherwise the text lands in the wrong application.
        guard let target = targetApp else {
            onCommit?(text)
            return
        }
        if frontmost()?.processIdentifier == target.processIdentifier {
            onCommit?(text)
            return
        }
        activate(target)
        pendingPaste = text
        pasteDeadline = time + 1
    }

    private func finishPendingPaste(at time: TimeInterval) {
        guard let text = pendingPaste else { return }
        let isFront = targetApp.map { frontmost()?.processIdentifier == $0.processIdentifier } ?? true
        guard isFront || time >= pasteDeadline else { return }
        pendingPaste = nil
        onCommit?(text)
    }

    private func scheduleClose(after seconds: TimeInterval) {
        closeGeneration += 1
        let generation = closeGeneration
        schedule(seconds) { [weak self] in
            guard let self, self.closeGeneration == generation else { return }
            self.cancel()
        }
    }

    private func hide() {
        isVisible = false
        phase = controller.phase
        title = ""
        mode = nil
        transcript = ""
        message = nil
        bands = []
        resetMeter()
    }

    // MARK: - Spectrum

    private func feedMeter(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        meterLock.lock()
        // The meter writes the levels of the bands into the buffer of the
        // session, so the samples are not copied into an array first and
        // the levels do not have to be copied out of the meter.
        if latestBands.count != meter.bandCount {
            latestBands = [Float](repeating: 0, count: meter.bandCount)
        }
        let samples = UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
        latestBands.withUnsafeMutableBufferPointer { levels in
            meter.process(samples, into: levels)
        }
        meterLock.unlock()
    }

    private func resetMeter() {
        meterLock.lock()
        meter.reset()
        latestBands = [Float](repeating: 0, count: meter.bandCount)
        meterLock.unlock()
    }

    private func publishBands() {
        meterLock.lock()
        let snapshot = latestBands
        meterLock.unlock()
        // The published array must not share its storage with the buffer the
        // meter writes into:  a shared buffer would change the published
        // value without a notification, and the overlay would not repaint.
        if snapshot != bands { bands = Array(snapshot) }
    }
}
