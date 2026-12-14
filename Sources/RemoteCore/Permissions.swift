import Foundation
import AppKit
import ApplicationServices
import AVFoundation
import IOKit.hid
import Speech


/// The state of a privacy grant.
public enum VoiceAuthorization: String, Sendable, Equatable {

    case notDetermined
    case denied
    case restricted
    case authorized

    /// The mapping of `SFSpeechRecognizerAuthorizationStatus`, whose raw
    /// values are not the ones of `AVAuthorizationStatus`.
    public init(speech status: SFSpeechRecognizerAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .notDetermined
        case .denied: self = .denied
        case .restricted: self = .restricted
        case .authorized: self = .authorized
        @unknown default: self = .notDetermined
        }
    }

    /// The mapping of `AVAuthorizationStatus`, where restricted and denied
    /// are the other way round.
    public init(capture status: AVAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .notDetermined
        case .restricted: self = .restricted
        case .denied: self = .denied
        case .authorized: self = .authorized
        @unknown default: self = .notDetermined
        }
    }

    public var title: String {
        switch self {
        case .notDetermined: return L("未询问")
        case .denied: return L("已拒绝")
        case .restricted: return L("受限制")
        case .authorized: return L("已授权")
        }
    }
}

/// Permission checks the app needs on macOS.
///
/// Two independent grants are required:
///  * Input Monitoring - to read HID reports from the remote
///  * Accessibility - to inject synthetic key / mouse events
///
/// Both can be granted in the system settings. The deep links below open the
/// exact row, so the user does not have to hunt for it:
/// the "Input Monitoring" row lives in Privacy & Security, the "Accessibility"
/// row in the same pane.
public enum Permissions {

    public enum Status: String {
        case granted = "已授权"
        case denied = "未授权"
        case unknown = "未知"
    }

    // MARK: - State

    /// Accessibility (辅助功能) - required for CGEvent injection.
    public static func accessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    /// Input Monitoring (输入监控) - required for reading HID reports.
    public static func inputMonitoringGranted() -> Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    /// How long the two states are reused before the system is asked again.
    ///
    /// The dashboard repaints while the finger moves; asking the system for
    /// the same answer ten times a second is wasted work.
    public static let snapshotLifetime: TimeInterval = 5.0

    private static var snapshotCache: (date: Date, inputMonitoring: Bool, accessibility: Bool)?
    private static let snapshotLock = NSLock()

    /// Both permission states, read from the system at most once per
    /// `snapshotLifetime`.
    public static func snapshot(now: Date = Date()) -> (inputMonitoring: Bool, accessibility: Bool) {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        if let cached = snapshotCache, now.timeIntervalSince(cached.date) < snapshotLifetime {
            return (cached.inputMonitoring, cached.accessibility)
        }
        let fresh = (inputMonitoring: inputMonitoringGranted(), accessibility: accessibilityTrusted())
        snapshotCache = (now, fresh.inputMonitoring, fresh.accessibility)
        return fresh
    }

    /// Forgets the cached states, so the next read asks the system again.
    public static func invalidateSnapshot() {
        snapshotLock.lock()
        snapshotCache = nil
        snapshotLock.unlock()
    }

    // MARK: - Prompts

    /// Triggers the system prompt for Input Monitoring.
    @discardableResult
    public static func requestInputMonitoring() -> Bool {
        invalidateSnapshot()
        return IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    /// Triggers the system prompt for Accessibility.
    ///
    /// macOS shows a dialog that offers to open the settings directly.
    @discardableResult
    public static func requestAccessibility() -> Bool {
        invalidateSnapshot()
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    // MARK: - Microphone and speech recognition

    /// Whether the app may capture the microphone of the Mac.
    public static func microphoneAuthorization() -> VoiceAuthorization {
        VoiceAuthorization(capture: AVCaptureDevice.authorizationStatus(for: .audio))
    }

    /// Whether the app may use speech recognition.
    public static func speechRecognitionAuthorization() -> VoiceAuthorization {
        VoiceAuthorization(speech: SFSpeechRecognizer.authorizationStatus())
    }

    /// Asks for the microphone; the answer arrives on the main queue.
    public static func requestMicrophone(_ completion: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            DispatchQueue.main.async { completion(granted) }
        }
    }

    /// Asks for speech recognition; the answer arrives on the main queue.
    public static func requestSpeechRecognition(_ completion: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async { completion(status == .authorized) }
        }
    }

    /// The "Microphone" row of the Privacy & Security pane.
    public static let microphonePaneURL = deepLink("Privacy_Microphone")

    /// The "Speech Recognition" row of the Privacy & Security pane.
    public static let speechRecognitionPaneURL = deepLink("Privacy_SpeechRecognition")

    /// The dictation page of the Keyboard settings.
    public static let dictationPaneURL = URL(string: "x-apple.systempreferences:com.apple.preference.keyboard?Dictation")
        ?? URL(fileURLWithPath: "/System/Library/PreferencePanes/Keyboard.prefPane")

    public static func openMicrophonePane() {
        open(microphonePaneURL)
    }

    public static func openSpeechRecognitionPane() {
        open(speechRecognitionPaneURL)
    }

    public static func openDictationPane() {
        open(dictationPaneURL)
    }

    /// Drops the microphone grant of this app, so a stuck permission can be
    /// granted again.  The reference offers the same repair.
    @discardableResult
    public static func resetMicrophonePermission(bundleID: String) -> (succeeded: Bool, message: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", "Microphone", bundleID]
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        do {
            try process.run()
        } catch {
            return (false, L("无法运行 tccutil：%@", error.localizedDescription))
        }
        // Read before waiting: a child that fills the pipe would block for
        // ever while the parent waits for it to exit.
        //
        // Both pipes are read at the same time: a child that writes more
        // than the buffer of a pipe (64 KB) into the error pipe waits for a
        // reader, and a parent that reads the pipes one after the other
        // only starts the second reader when the first one is through.  The
        // text is put together as it was: the output of the child first,
        // the errors after it.
        // The bytes of the error pipe are handed over in a box of their
        // own: a captured variable that a background closure writes is a
        // data race the compiler cannot see, and the semaphore only makes
        // it safe by the order it enforces.
        let errorBox = DataBox()
        let errorsRead = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            errorBox.set(errors.fileHandleForReading.readDataToEndOfFile())
            errorsRead.signal()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        errorsRead.wait()
        process.waitUntilExit()
        let text = String(decoding: data + errorBox.get(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let succeeded = process.terminationStatus == 0
        return (succeeded, text.isEmpty ? (succeeded ? L("已重置") : L("重置失败")) : text)
    }

    // MARK: - Deep links

    /// The "Input Monitoring" row of the Privacy & Security pane.
    public static let inputMonitoringPaneURL = deepLink("Privacy_ListenEvent")
    /// The "Accessibility" row of the Privacy & Security pane.
    public static let accessibilityPaneURL = deepLink("Privacy_Accessibility")
    /// The whole Privacy & Security pane, used when a row link does not work.
    public static let privacyPaneURL = deepLink("Privacy")

    /// Opens the exact "Input Monitoring" row.
    public static func openInputMonitoringPane() {
        open(inputMonitoringPaneURL)
    }

    /// Opens the exact "Accessibility" row.
    public static func openAccessibilityPane() {
        open(accessibilityPaneURL)
    }

    /// Opens the Privacy & Security pane.
    public static func openPrivacyPane() {
        open(privacyPaneURL)
    }

    private static func deepLink(_ anchor: String) -> URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")
            ?? URL(fileURLWithPath: "/System/Library/PreferencePanes/Security.prefPane")
    }

    private static func open(_ url: URL) {
        if NSWorkspace.shared.open(url) { return }
        // Systems without the deep link: the preference pane itself.
        let fallback = URL(fileURLWithPath: "/System/Library/PreferencePanes/Security.prefPane")
        _ = NSWorkspace.shared.open(fallback)
    }
}

/// The bytes one pipe handed over, guarded by a lock of its own.
private final class DataBox: @unchecked Sendable {

    private let lock = NSLock()
    private var storage = Data()

    func set(_ data: Data) {
        lock.lock()
        storage = data
        lock.unlock()
    }

    func get() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}
