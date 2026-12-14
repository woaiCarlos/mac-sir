import AppKit
import SwiftUI
import OSLog
import ServiceManagement
import RemoteCore

/// The app runs as a menu bar item, so its stderr is thrown away by launch
/// services - the unified log is the only way to see what it does.
private let appLog = Logger(subsystem: "com.mac-sir.app", category: "driver")

/// Menu bar presence for the A1962 remote driver.
///
/// The delegate lives on the main thread; the input sources call back from
/// arbitrary queues, so their handlers hop onto the main actor.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    private var statusItem: NSStatusItem?

    /// The decoded menu bar logo.
    ///
    /// `updateStatusItem()` runs on every button event and whenever the
    /// connection changes, so the 1024x1024 PNG is decoded once and then
    /// reused.
    private static var cachedMenuBarIcon: NSImage?

    /// The part of an image that is not transparent.
    ///
    /// The logo carries a transparent margin around its rounded square:
    /// drawn whole into an 18 point icon the visible logo would be about 11
    /// points, and the remote inside it unrecognisable.
    private static func opaqueRect(of image: NSImage) -> NSRect? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        guard let context = CGContext(data: &pixels,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: bytesPerRow,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1
        for row in 0..<height {
            let base = row * bytesPerRow
            for column in 0..<width where pixels[base + column * 4 + 3] > 8 {
                if column < minX { minX = column }
                if column > maxX { maxX = column }
                if row < minY { minY = row }
                if row > maxY { maxY = row }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        // The bitmap rows run top down, NSImage's origin is its bottom left.
        let scaleX = image.size.width / CGFloat(width)
        let scaleY = image.size.height / CGFloat(height)
        return NSRect(x: CGFloat(minX) * scaleX,
                      y: CGFloat(height - 1 - maxY) * scaleY,
                      width: CGFloat(maxX - minX + 1) * scaleX,
                      height: CGFloat(maxY - minY + 1) * scaleY)
    }

    /// The logo, drawn at the size the menu bar uses.
    ///
    /// The icon keeps its colours: a template image would turn the whole
    /// logo into a flat silhouette in the menu bar's tint.
    private static func menuBarIcon() -> NSImage? {
        if let cached = cachedMenuBarIcon { return cached }
        guard let url = Bundle.main.url(forResource: "mac-sir-logo", withExtension: "png"),
              let logo = NSImage(contentsOf: url) else {
            // A build without the logo still has to show something.
            return NSImage(systemSymbolName: "tv", accessibilityDescription: "mac-sir")
        }
        let side: CGFloat = 18
        let source = Self.opaqueRect(of: logo) ?? NSRect(origin: .zero, size: logo.size)
        let icon = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            logo.draw(in: rect,
                      from: source,
                      operation: .sourceOver,
                      fraction: 1,
                      respectFlipped: true,
                      hints: [.interpolation: NSImageInterpolation.high.rawValue])
            return true
        }
        icon.isTemplate = false
        icon.accessibilityDescription = "mac-sir"
        cachedMenuBarIcon = icon
        return icon
    }

    private var panel: NSPanel?
    /// The floating island that reports a remote that just connected.
    private let island = ConnectionIslandController()
    private var settingsWindow: NSWindow?
    private var clickMonitor: Any?

    /// The user defined key mapping.
    private let mappings = MappingStore()
    private let profiles = AppProfileStore()
    /// Keeps the A1962 remote's sensor awake, when asked to.
    private let remoteKeepAwake = RemoteKeepAwake()
    /// The application in front, which decides the mapping profile.
    private var activeBundleID: String?
    /// The pointer calibration wizard, and the things the settings ask for.
    private let calibration = CalibrationSession()
    private let actions = AppActions()
    private var calibrationWindow: NSWindow?
    /// The observer of the calibration window being closed.
    private var calibrationWindowObserver: NSObjectProtocol?
    /// The largest step the calibration wizard counts as a movement.
    ///
    /// It is the threshold of `PointerCalibration` itself - the same 0.15
    /// its progress and its own checks use.  The largest step a pointer
    /// frame may carry is the whole surface (1.0), and a jump filter that
    /// wide is no filter at all: one jumped frame would end a step of the
    /// wizard and the axis it guessed would be written into the pointer
    /// settings.
    private static let calibrationAllowedStep: Double = 0.15
    /// What the system is playing, and the first run guide.
    private let nowPlaying = NowPlaying()
    private var guideWindow: NSWindow?
    private var releaseNotesWindow: NSWindow?
    /// The pointer settings.
    private let pointerSettings = PointerSettingsStore()
    /// The inertia of an edge scroll.
    private let momentumSettings = ScrollMomentumSettingsStore()
    /// The acceleration curve of the trackpad.
    private let accelerationSettings = TrackpadAccelerationSettingsStore()
    /// The parameters of the pointer the settings window exposes.
    private let tuningSettings = PointerTuningStore()
    /// The pointer pipeline of the reference: the adaptive filter, the gesture
    /// arbiter and the 60 Hz delivery, and the settings it reads.
    private let originalSettings = OriginalPointerSettingsStore()
    private let originalTiers = PointerSpeedTierSettingsStore()
    private let originalPointer = OriginalPointerPipeline()
    /// The click freeze of the reference; it follows the physical press of the
    /// surface and the clicks this app posts.
    private var originalSuppression = OriginalPointerSuppression()
    /// How many movements the pipeline of the reference delivered.
    private var originalMoveCount = 0
    /// The page the settings window was opened on.
    private var settingsTab: SettingsView.Tab = .dashboard
    /// The button detection wizard.
    private let learn = ButtonLearnModel()
    private var learnWindow: NSWindow?
    /// The list of configuration backups.
    private let backups = BackupListModel()
    private var backupWindow: NSWindow?
    /// The live HCI traffic of the capture daemon.
    private let hciPanel = HCIPanelModel()
    private var hciPanelWindow: NSWindow?
    /// The last wake recovery, so a second one within a second is skipped.
    private var lastWakeRecovery: TimeInterval?
    /// When the input sources were last started again after a reconnect.
    private var lastSourceRestart: TimeInterval = 0
    /// Bumped by every recovery: the attempts of an older wake stop when it
    /// changes, the way the reference checks its generation counter.
    private var wakeGeneration = 0
    private var momentumDriver = ScrollMomentumDriver()
    private var lastScrollTime: TimeInterval = 0
    private var lastTouchFrameTime: TimeInterval = 0
    /// Whether the surface reported the lift of the finger since the last
    /// frame that carried a contact.
    ///
    /// On a route that reports the lift a pause is not a lift: the contact
    /// goes on, and the subsystems must not treat the next frame as a new
    /// contact.
    private var sawLiftSinceLastContact = true
    /// How many pauses longer than the gesture timeout were bridged, because
    /// the contact was known to go on.
    private var bridgedGaps = 0
    /// Runs the inertia: a timer that follows the display, like the reference.
    private var momentumTimer: DispatchSourceTimer?
    /// When the last frame of the inertia ran, so a frame carries the time
    /// that really passed and a stalled main thread does not stretch it.
    private var lastMomentumFrameTime: TimeInterval?
    /// The frame time of the inertia.  The reference clamps the refresh rate of
    /// the screen to 60...120 and falls back to 60.
    private lazy var momentumFrameInterval: TimeInterval = {
        let frames = NSScreen.main?.maximumFramesPerSecond ?? 60
        return 1.0 / Double(min(max(frames, 60), 120))
    }()
    /// The Typeless voice mode: its settings, its session and its overlay.
    private let typelessSettings = TypelessSettingsStore()
    /// Where the audio of a voice run comes from: the microphone of the remote
    /// when the user asks for it, the microphone of the Mac otherwise.
    private lazy var voiceCapture: A1962VoiceCapture = {
        let capture = A1962VoiceCapture(prefersRemote: { [weak self] in
            self?.typelessSettings.settings.prefersRemoteMicrophone ?? false
        },
        // On demand the capture tool has to start before the first frame of
        // the remote arrives, and that takes longer than the old timeout.
        // The timeout is measured again at the start of every session.
        firstFrameTimeout: 4.0)
        capture.onStateChange = { state in
            appLog.info("voice capture: \(state.rawValue, privacy: .public)")
        }
        return capture
    }()
    private lazy var typeless = TypelessSession(capture: voiceCapture)
    /// The audio of the remote on its way to the virtual microphone: the
    /// remote only streams while Siri is held, and the plug-in publishes a
    /// device the whole system can hear.
    private lazy var microphoneCapture: A1962VoiceCapture = {
        // On demand the capture tool has to start before the first frame of
        // the remote arrives, and that takes longer than the old timeout.
        // The timeout is measured again at the start of every session.
        // There is no fallback microphone here: the timeout ends the run.
        let capture = A1962VoiceCapture(prefersRemote: { true }, fallback: nil, firstFrameTimeout: 4.0)
        capture.onStateChange = { state in
            appLog.info("microphone: \(state.rawValue, privacy: .public)")
        }
        return capture
    }()
    private var microphoneBridge: RemoteMicrophoneBridge?
    /// The virtual microphone itself, for the statistics it publishes.
    private var virtualMicrophone: VirtualMicrophone?
    /// The level of the audio that goes into the virtual microphone.
    private let voiceLevel = VoiceLevelModel()
    /// The battery of the remote, read over BLE when the user asks for it.
    private let batterySettings = BatterySettingsStore()
    /// Which remote drives the Mac when several are connected (feature A16).
    private let devicePreference = RemoteDevicePreferenceStore()
    /// A tap on the touch surface as a left click (feature A13).
    private let tapSettings = TouchTapSettingsStore()
    private var tapDetector = TouchTapDetector()
    /// Counts the taps of a sequence, the way the reference does.
    private var tapSequence = TapSequenceRecognizer()
    /// A finger that rests on the surface without pressing it: a right click.
    private let holdSettings = TouchHoldSettingsStore()
    private var holdDetector = TouchHoldDetector()
    /// A press of the touch surface that is kept down: the left button goes
    /// down and stays down, and the surface drags until it is pressed again.
    private let pressHoldSettings = TouchPressHoldSettingsStore()
    private var pressHold = SurfacePressHoldTracker()
    /// Whether a press hold is holding the left button down.
    private var surfaceDrag = false
    /// Cancels the timer of a press hold that is no longer wanted.
    private var pressHoldGeneration = 0
    /// The strip at the top of the surface: a horizontal movement there
    /// scrolls horizontally, the way a two finger swipe on a trackpad does.
    private let topScrollSettings = TopScrollStripStore()
    /// Whether a live scroll is posted as a two finger gesture, with the
    /// phases an application reads from the scroll phase field.
    private let scrollPhaseSettings = ScrollPhaseSettingsStore()
    /// Whether the pointer stays on the screen it is on.
    private let confinement = PointerConfinementStore()
    /// Whether the app shows in the Dock and has a main window.
    private let presence = AppPresenceStore()
    /// The value of the switch that was applied last.
    private var appliedShowsInDock: Bool?
    /// Keeps this app out of the way of the remote while it is being used.
    private let inputGuard = RemoteInputGuard()
    /// Repeats a key that a 直接映射 holds down.
    private var keyRepeat = KeyRepeatDriver()
    /// Drives the Typeless application from a button mapped to it.
    private var typelessShortcut = TypelessShortcutController()
    /// The hint next to the pointer that names the running mode.
    private let typelessHint = PointerHintController()
    /// The hint next to the pointer that says the drag lock is on or off.
    private let dragHint = PointerHintController()

    /// Steps out of the way for the moment of an injection.
    private func installInjectionHook() {
        injector.onInjection = { [weak self] in
            Task { @MainActor in
                self?.inputGuard.noteInjection(at: ProcessInfo.processInfo.systemUptime)
            }
        }
        injector.onDiagnostic = { message in
            appLog.info("\(message, privacy: .public)")
        }
    }
    /// How key events are injected (features E5 / E11).
    private let injectionSettings = InjectionSettingsStore()
    private var topScroll = TopScrollStrip()
    /// Which region of the surface owns the contact: the strip at the top, one
    /// of the two side bands, or the pointer.
    private var regionArbiter = TouchRegionArbiter()
    private let islandSettings = ConnectionIslandSettingsStore()
    /// Swallows the system events the keys of the remote trigger themselves
    /// (feature B8): the event tap that does it.
    private let interceptor = SystemEventInterceptor()
    /// Set once the capture was found to name its devices differently than
    /// the HID stack does, so the warning does not repeat every two seconds.
    private var captureNameMismatchReported = false
    /// The preference the sources were set up with, so a change can restart
    /// them.
    private var appliedDevicePreference: RemoteDevicePreference?
    /// Whether the battery probe was started, so it is not created just to be
    /// stopped again.
    private var batteryProbeStarted = false
    private lazy var batteryProbe: BatteryProbe = {
        let probe = BatteryProbe(nameFilter: { [weak self] name in
            guard let self else { return BatteryProbe.looksLikeRemote(name) }
            // An A1962 answers to its product name over Bluetooth, so the
            // name alone is not enough: the remotes the HID stack knows are
            // adopted as well.
            return BatteryProbe.looksLikeRemote(name)
                || BatteryProbe.matchesKnownRemote(name, devices: self.status.availableDevices)
        })
        probe.onReading = { [weak self] reading in
            Task { @MainActor in
                self?.status.battery = reading
                self?.status.append(L("电量 %@", reading.summary))
            }
        }
        probe.onLog = { message in appLog.info("battery: \(message, privacy: .public)") }
        probe.onForget = { [weak self] in
            Task { @MainActor in self?.status.battery = nil }
        }
        return probe
    }()
    private lazy var typelessOverlay = TypelessOverlayController(session: typeless)
    /// What is happening right now - read by the panel and the settings.
    private let status = RemoteStatus()

    /// The pointer that follows the finger on the touch surface.
    ///
    /// There is one pointer for both routes: the same frame can arrive
    /// twice, and the pointer may only follow it once.
    private var pointer = TouchPointer()
    /// Scrolls while the finger is inside the edge band of the surface.
    private var edgeScroll = EdgeScroll()
    /// How wide the top band is; the side bands keep the width of the pointer
    /// settings.
    private let edgeScrollTopWidth = EdgeScrollTopWidthStore()
    /// A drag that a long press started.
    private var dragLock = DragLock()
    /// The click sequence of every mouse button a mapping stands for, and the
    /// press whose count and anchor the release has to repeat.
    private var mappedClickSequences: [MouseButton: MappedClickSequence] = [:]
    private var pendingMappedClicks: [MouseButton: (anchor: CGPoint, clickCount: Int)] = [:]
    private var scrollFrameCount = 0
    /// Whether a live two finger scroll is in front of the application: the
    /// first frame begins it, every later one continues it, and the finger
    /// leaving the band ends it.
    private var scrollAccumulator = ScrollAccumulator()
    /// The phases of the live scroll: one frame begins the gesture, every
    /// frame of the finger continues it, and exactly one frame ends it.
    private var scrollGesture = ScrollGesture()
    private var pointerAccumulator = PointerAccumulator()
    /// The position the CursorController of the reference keeps for its
    /// movements: the position it posted last, used while it is younger than
    /// 0.25 seconds.
    /// Posts the movements of the delivery on the queue of the delivery.
    private let cursorDriver = OriginalCursorDriver()
    /// The contact that is on the surface right now.
    ///
    /// The published status only catches up once the frames have stopped, so
    /// the corner press - which reads the contact while the finger rests in
    /// a corner - cannot use it.
    private var currentContact: TouchContact?
    /// How many pointer events have been posted; the event level diagnostic
    /// prints the first forty and then every thirtieth.
    private var pointerEventCount = 0
    /// Turns the press and release edges of a button into gestures.
    private var gestures = ButtonGestureRecognizer()
    /// The actions that are down for a button, so the release of the remote
    /// button can release exactly those again.
    private var heldActions: [RemoteButton: [RemoteAction]] = [:]
    /// The double click window, which the reference offers as a slider.
    private let buttonGestureSettings = ButtonGestureSettingsStore()
    /// The independent mapping of the two top corners of the touch surface.
    private let cornerSettings = TouchCornerSettingsStore()
    /// The top corner a press of the touch surface started in, while the
    /// corner mapping is on.
    private var cornerPress: TouchCorner?
    /// What a corner press put down, so its release can lift it again even
    /// when the mapping was changed while the button was held.
    private var cornerPressed: (action: RemoteAction, delivery: ActionDelivery)?
    /// Whether the contact that is on the surface started in an enabled top
    /// corner.  The corner owns such a contact for as long as it lasts: the
    /// surface neither moves the pointer nor scrolls nor swipes nor taps for
    /// it, so a corner press cannot come out of the same contact as a slide.
    private var cornerOwnsContact = false
    /// Drives the long presses that fire while a button is still held.
    private var gestureTimer: Timer?
    /// Which of the two touch routes is followed: the HID route wins while it
    /// delivers, the capture only fills in while the HID route is silent.
    private var routeArbiter = TouchRouteArbiter()
    /// Counts the touch frames - they arrive at 60 Hz, so every single one
    /// of them in the log would drown the rest.
    private var touchFrameCount = 0
    /// The gaps between the touch frames, so the stutter can be measured.
    private var gapStatistics = TouchGapStatistics()

    /// Polls the status file of the capture daemon.
    private var captureStatusTimer: Timer?

    private var injector = InputInjector()

    /// The app runs as a menu bar item, so its stderr is thrown away by
    /// launch services - the unified log is the only way to see what it does.
    private let log = Logger(subsystem: "com.mac-sir.app", category: "driver")

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureOriginalPointer()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem?.button?.image = Self.menuBarIcon()
        statusItem?.button?.target = self
        statusItem?.button?.action = #selector(togglePanel)
        updateStatusItem()
        installInjectionHook()
        applyPresence()

        appLog.info("accessibility trusted=\(Permissions.accessibilityTrusted()) inputMonitoring=\(Permissions.inputMonitoringGranted())")
        gestureTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.fireDueGestures()
                self?.tickTypeless()
                self?.tickTypelessShortcut()
                self?.tickScrollMomentum()
                self?.tickScrollGesture()
                self?.inputGuard.tick(at: ProcessInfo.processInfo.systemUptime)
                // The reference never confines the pointer to a display, so
                // this app does not either: the pointer crosses screens the
                // way it does in the reference.
                self?.injector.confinesPointerToDisplay = false
                self?.applyPresence()
                self?.tapDetector.configuration.minimumPressure =
                    self?.tapSettings.settings.clampedMinimumPressure ?? 0
                self?.tickKeyRepeat()
                self?.voiceLevel.decay(recording: self?.microphoneBridge?.isRunning == true)
                self?.tickTap()
                self?.tickPressHold()
                self?.tickInterception()
            }
        }
        injector.onScriptError = { message in appLog.error("script failed: \(message, privacy: .public)") }
        injector.usesOriginalModifierKeyEvents = injectionSettings.settings.usesOriginalModifierKeyEvents
        injectionSettings.onChange = { [weak self] settings in
            self?.injector.usesOriginalModifierKeyEvents = settings.usesOriginalModifierKeyEvents
        }
        interceptor.onSuppress = { [weak self] summary in
            Task { @MainActor in
                self?.status.append(L("拦截系统事件：%@", summary))
                appLog.info("suppressed system event: \(summary, privacy: .public)")
            }
        }
        interceptor.onLog = { message in appLog.info("interceptor: \(message, privacy: .public)") }
        actions.openCalibration = { [weak self] in self?.openCalibration() }
        actions.openGuide = { [weak self] in self?.openGuide() }
        actions.openReleaseNotes = { [weak self] in self?.openReleaseNotes() }
        actions.openLearn = { [weak self] in self?.openLearn() }
        actions.openBackups = { [weak self] in self?.openBackups() }
        actions.openHCIPanel = { [weak self] in self?.openHCIPanel() }
        actions.openPermissions = { [weak self] in self?.openSettingsWindow(tab: .permissions) }
        actions.rebuildVirtualMicrophone = { [weak self] in self?.rebuildRemoteMicrophone() }
        actions.reconnectCapture = { [weak self] in self?.reconnectCapture() }
        typeless.onCommit = { [weak self] text in
            guard let self else { return }
            appLog.info("typeless commits \(text.count) characters")
            // The text goes through the clipboard, like every other paste.
            self.injector.perform(.paste(text), pressed: true)
            self.injector.perform(.paste(text), pressed: false)
        }
        // The now playing information is polled only while something
        // observes it, and nothing observes it today.

        // The application in front decides which mapping profile is used.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            Task { @MainActor in self?.activeBundleID = bundleID }
        }
        // After a sleep the remote often stops streaming and the state built
        // from the stream is stale.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.remoteKeepAwake.screenIsAwake = true
                self?.recoverAfterWake()
            }
        }
        // The reference suspends the remote's sensor while the screen sleeps and
        // turns it on again when it wakes (setSensorSuspended(!screenIsAwake)).
        for (name, awake) in [(NSWorkspace.screensDidSleepNotification, false),
                              (NSWorkspace.screensDidWakeNotification, true),
                              (NSWorkspace.willSleepNotification, false)] {
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.remoteKeepAwake.screenIsAwake = awake }
            }
        }
        // The keep awake writes to the remote every sixty seconds.  Only the vendor
        // interface is written to: that is what the measurement used (three
        // successful writes per ping), while writing to all eight interfaces
        // kept the serial work queue busy for longer than the interval.  The
        // button source is the fallback when no vendor device is open.
        remoteKeepAwake.ping = { [weak self] in
            guard let self else { return }
            // A voice session streams audio over the same link: writing the
            // input-enable report to the remote while it does interrupts the
            // stream, and the stream itself is what keeps the link alive.  The
            // ping therefore waits until the session is over.
            if self.microphoneCapture.isRunning {
                appLog.info("keep awake: skipped, a voice session is streaming")
                return
            }
            if (self.reportSource?.connectedDeviceCount ?? 0) > 0 {
                self.reportSource?.enableInputStreaming()
            } else {
                self.source?.enableInputStreaming()
            }
        }
        startButtonSource()
        startTouchSource()
        // MultitouchSupport first: whether the capture is the only route the
        // touch frames arrive over decides if the capture tool has to run at
        // all, and the capture source connects to the daemon right after.
        startMultitouchSource()
        updateCaptureDemand()
        startCaptureSource()

        // Launch arguments, used to open a window for verification.
        if CommandLine.arguments.contains("--open-settings") { openSettings() }
        if CommandLine.arguments.contains("--open-settings-pointer") { openSettingsWindow(tab: .pointer) }
        if CommandLine.arguments.contains("--open-panel") { togglePanel() }
        if CommandLine.arguments.contains("--render-ui") {
            renderUIToDisk()
            return
        }
        if CommandLine.arguments.contains("--verify-launch-at-login") {
            verifyLaunchAtLogin()
            return
        }

        // The guide shows once, on the first launch.  The marker is set
        // after the guide is on the screen: an app that is quit in the
        // first seconds would show the guide again the next time.
        if !UserDefaults.standard.bool(forKey: "mac-sir.firstRunDone") {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 800_000_000)
                self.openGuide()
                UserDefaults.standard.set(true, forKey: "mac-sir.firstRunDone")
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        remoteKeepAwake.stop()
        nowPlaying.stop()
        interceptor.stop()
        gestureTimer?.invalidate()
        source?.stop()
        reportSource?.stop()
        hciSource?.stop()
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
    }

    /// Registers and unregisters the login item once, so the round trip can
    /// be checked without leaving the app registered.
    @MainActor
    private func verifyLaunchAtLogin() {
        let service = SMAppService.mainApp
        let before = service.status
        do {
            try service.register()
            let registered = service.status
            try service.unregister()
            appLog.error("launch at login: before=\(String(describing: before), privacy: .public) registered=\(String(describing: registered), privacy: .public) unregistered=\(String(describing: service.status), privacy: .public)")
        } catch {
            // Never leave the app registered after a failed round trip.
            try? service.unregister()
            appLog.error("launch at login failed: \(error.localizedDescription, privacy: .public)")
        }
        NSApp.terminate(nil)
    }

    /// Renders the user interface to PNG files.
    ///
    /// A helper for verifying the interface without a screen recording
    /// permission: the views are rendered offscreen and written to the
    /// temporary directory.
    private func renderUIToDisk() {
        Task { @MainActor in
            renderUINow()
        }
    }

    @MainActor
    private func renderUINow() {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mac-sir-ui", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let panel = StatusPanelView(openSettings: {})
            .environmentObject(status)
            .environmentObject(mappings)
            .environmentObject(pointerSettings)
            .environmentObject(nowPlaying)
            .frame(width: 320)

        // The TabView itself cannot be rasterised offscreen, so every tab is
        // rendered on its own.
        let hciPreview = HCIPanelModel()
        hciPreview.setConnected(true)
        hciPreview.note(HCIPacket(direction: .recv,
                                  connectionHandle: 0x004B,
                                  deviceName: "Siri Remote",
                                  bytes: [0x02, 0x4B, 0x20, 0x14, 0x00, 0x10, 0x00, 0x04, 0x00, 0x1B],
                                  timeOfDay: 3_723.456))
        hciPreview.note(HCIPacket(direction: .send,
                                  connectionHandle: 0x004B,
                                  deviceName: "Siri Remote",
                                  bytes: [0x01, 0x02, 0x03],
                                  timeOfDay: 3_723.500))
        // The panel shows the newest twenty packets, which is its normal
        // state once the daemon runs: the render has to show that many.
        for index in 0..<18 {
            hciPreview.note(HCIPacket(direction: index.isMultiple(of: 2) ? .recv : .send,
                                      connectionHandle: 0x004B,
                                      deviceName: "Siri Remote",
                                      bytes: [0x02, 0x4B, UInt8(index), 0x14, 0x00, 0x10, 0x00, 0x04, 0x00, 0x1B],
                                      timeOfDay: 3_723.600 + Double(index) * 0.01))
        }

        // The panel without a daemon and without a packet: the install
        // buttons sit outside the log's scroll view, so an offscreen
        // render can show them - a scroll view is never rasterised.
        let hciEmptyPreview = HCIPanelModel()

        // The list at its cap: twelve backups, the most the window shows.
        // An empty preview never showed that the fixed window was too short
        // for them.
        let backupPreviewStore = BackupStore(directory: directory.appendingPathComponent("backups-preview",
                                                                                          isDirectory: true))
        let backupPreviewConfiguration = mappings.exportConfiguration(pointer: pointerSettings.settings,
                                                                      profiles: profiles.profiles)
        for index in 0..<12 {
            _ = try? backupPreviewStore.write(backupPreviewConfiguration,
                                              at: Date(timeIntervalSince1970: 1_794_000_000 + Double(index) * 3600))
        }
        let backupPreview = BackupListModel(store: backupPreviewStore)
        backupPreview.refresh()

        let learnPreview = ButtonLearnModel()
        learnPreview.note(button: .select, pressed: true,
                          usage: HIDUsageKey(usagePage: 0x0C, usage: 0x80), at: 0)
        learnPreview.note(button: .volumeUp, pressed: true,
                          usage: HIDUsageKey(usagePage: 0x0C, usage: 0xE9), at: 1)
        learnPreview.note(button: .unknown, pressed: true,
                          usage: HIDUsageKey(usagePage: 0x0C, usage: 0x61), at: 2)

        // A fourth one with the tap switched on, so its action picker is
        // rendered as well.
        let expandedTap = TouchTapSettingsStore(
            defaults: UserDefaults(suiteName: "mac-sir.render.preview.tap") ?? .standard)
        expandedTap.settings.isEnabled = true

        let views: [(String, AnyView)] = [
            ("panel", AnyView(panel)),
            ("dashboard", AnyView(DashboardView(selection: .constant(.dashboard))
                .frame(width: 900, height: 620)
                .background(Glass.background)
                .environmentObject(status)
                .environmentObject(mappings)
                .environmentObject(pointerSettings)
                .environmentObject(typelessSettings)
                .environmentObject(accelerationSettings)
                .environmentObject(tuningSettings))),
            ("settings-mapping", AnyView(SettingsTabPreview(tab: .mapping, status: status, mappings: mappings, pointer: pointerSettings, profiles: profiles).frame(width: 1320, height: 2400))),
            ("settings-pointer", AnyView(SettingsTabPreview(tab: .pointer, status: status, mappings: mappings, pointer: pointerSettings, profiles: profiles).frame(width: 580, height: 2400))),
            ("button-learn", AnyView(ButtonLearnView(model: learnPreview, onClose: {}).frame(width: 560, height: 540))),
            ("backups", AnyView(BackupListView(model: backupPreview, onClose: {}).frame(width: 520, height: 720))),
            ("hci-panel", AnyView(HCIPanelView(model: hciPreview, actions: actions, onClose: {}).frame(width: 640, height: 460))),
            ("hci-panel-empty", AnyView(HCIPanelView(model: hciEmptyPreview, actions: actions, onClose: {}).frame(width: 640, height: 460))),
            ("settings-scroll", AnyView(SettingsTabPreview(tab: .scroll, status: status, mappings: mappings, pointer: pointerSettings, profiles: profiles, momentum: momentumSettings).frame(width: 580, height: 2000))),
            ("settings-permissions", AnyView(SettingsTabPreview(tab: .permissions, status: status, mappings: mappings, pointer: pointerSettings, profiles: profiles).frame(width: 580, height: 1700))),
            ("settings-diagnostics", AnyView(SettingsTabPreview(tab: .diagnostics, status: status, mappings: mappings, pointer: pointerSettings, profiles: profiles).frame(width: 580, height: 1150))),
            ("button-states", AnyView(ThemeButtonStatesPreview().frame(width: 420, height: 160))),
            ("action-recording", AnyView(ActionPickerRow(selection: .constant(.mouse(.left)),
                                                          compact: true,
                                                          previewRecording: true)
                .frame(width: 520, height: 64))),
            ("calibration", AnyView(CalibrationView(session: calibration, allowedStep: Self.calibrationAllowedStep, onClose: {}).frame(width: 420, height: 300))),
            ("guide", AnyView(GuideView(onClose: {}).frame(width: 480, height: 700))),
            ("release-notes", AnyView(ReleaseNotesView(onClose: {}).frame(width: 520, height: 700))),
            ("settings-voice", AnyView(SettingsTabPreview(tab: .voice, status: status, mappings: mappings, pointer: pointerSettings, profiles: profiles, typeless: typelessSettings).frame(width: 580, height: 760))),
            ("typeless-overlay", AnyView(TypelessOverlayView(session: TypelessSession.preview(mode: .dictate, title: L("口述：正在听…"), bands: (0..<64).map { Float($0 % 17) / 17 }, transcript: L("这是一段识别出来的文字"), message: nil)).frame(width: 380, height: 240))),
            ("authorization-drag", AnyView(AuthorizationDragPanelView(onClose: {})
                .frame(width: 360, height: 110))),
        ].map { name, view in
            (name, AnyView(view.environmentObject(status)
                .environmentObject(mappings)
                .environmentObject(pointerSettings)
                .environmentObject(profiles)
                .environmentObject(remoteKeepAwake)
                .environmentObject(actions)
                .environmentObject(typelessSettings)
                .environmentObject(momentumSettings)
                .environmentObject(accelerationSettings)
                .environmentObject(batterySettings)
                .environmentObject(devicePreference)
                .environmentObject(tapSettings)
                .environmentObject(holdSettings)
                .environmentObject(pressHoldSettings)
                .environmentObject(edgeScrollTopWidth)
                .environmentObject(topScrollSettings)
                .environmentObject(scrollPhaseSettings)
                .environmentObject(confinement)
                .environmentObject(presence)
                .environmentObject(originalSettings)
                .environmentObject(originalTiers)
            .environmentObject(voiceLevel)
                .environmentObject(voiceLevel)
            .environmentObject(injectionSettings)
                .environmentObject(islandSettings)
                .environmentObject(buttonGestureSettings)
                .environmentObject(cornerSettings)))
        }

        // The real settings window, so the tab bar and the window layout are
        // visible as well.  It renders without the scroll view, which an
        // offscreen renderer cannot rasterise.
        let windowRoot = SettingsView(scrollable: false)
            .environmentObject(status)
            .environmentObject(mappings)
            .environmentObject(pointerSettings)
            .environmentObject(profiles)
            .environmentObject(remoteKeepAwake)
            .environmentObject(actions)
            .environmentObject(typelessSettings)
            .environmentObject(momentumSettings)
            .environmentObject(accelerationSettings)
            .environmentObject(tuningSettings)
            .environmentObject(batterySettings)
            .environmentObject(devicePreference)
            .environmentObject(tapSettings)
            .environmentObject(holdSettings)
            .environmentObject(pressHoldSettings)
            .environmentObject(edgeScrollTopWidth)
            .environmentObject(topScrollSettings)
            .environmentObject(scrollPhaseSettings)
            .environmentObject(confinement)
            .environmentObject(presence)
            .environmentObject(voiceLevel)
            .environmentObject(injectionSettings)
            .environmentObject(islandSettings)
            .environmentObject(originalSettings)
            .environmentObject(originalTiers)
        let windowRenderer = ImageRenderer(content: windowRoot)
        windowRenderer.scale = 2
        if let cg = windowRenderer.cgImage {
            let rep = NSBitmapImageRep(cgImage: cg)
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: directory.appendingPathComponent("settings-window.png"))
            }
        }

        for (name, view) in views {
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let image = renderer.cgImage else { continue }
            let rep = NSBitmapImageRep(cgImage: image)
            guard let data = rep.representation(using: .png, properties: [:]) else { continue }
            try? data.write(to: directory.appendingPathComponent("\(name).png"))
        }
        appLog.error("rendered the interface to \(directory.path, privacy: .public)")
        NSApp.terminate(nil)
    }

    /// Closes the panel when the user clicks anywhere else.
    private func installClickMonitor() {
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.panel?.orderOut(nil)
        }
    }

    // MARK: - Sources

    private var source: A1962HIDSource?
    private var reportSource: A1962InputReportSource?
    private var hciSource: HCISocketSource?
    /// Whether a voice session asked for the capture.
    private var voiceSessionActive = false
    /// Until when the capture stays on after a voice session ended.
    private var voiceGraceUntil: TimeInterval = 0
    /// How long the capture stays on after a voice session ended: the last
    /// frames of the stream and the end of the session still arrive.
    private static let captureGrace: TimeInterval = 2

    /// The buttons of the remote.
    private func startButtonSource() {
        let source = A1962HIDSource { [weak self] event in
            // The moment of arrival is taken here, before the hop onto the
            // main actor: the gesture recogniser measures how long a button
            // was held.
            let timestamp = ProcessInfo.processInfo.systemUptime
            // The interceptor has to know the button before the system event
            // of the same key reaches its tap, so this must not wait for the
            // hop onto the main actor.
            if case let .button(button, _, _) = event {
                self?.interceptor.note(button: button, at: timestamp)
            }
            Task { @MainActor in
                guard let self else { return }
                switch event {
                case let .button(button, pressed, usage):
                    appLog.info("button \(button.rawValue, privacy: .public) pressed=\(pressed) usage=\(usage.description, privacy: .public)")
                    // A button that drives the Typeless application has its
                    // own interaction: short presses select the mode and
                    // press its shortcut, a hold is the user speaking and the
                    // release of that hold finishes the session.  The
                    // microphone follows the hold, not every press.
                    if self.profiles.resolve(self.mappings.mapping(for: button),
                                             for: button,
                                             bundleID: self.activeBundleID).tap.action == .typeless {
                        self.handleTypeless(pressed: pressed, at: timestamp)
                        self.status.note(button: button)
                        self.learn.note(button: button, pressed: pressed, usage: usage, at: timestamp)
                        self.updateStatusItem()
                        return
                    }
                    // The remote streams its microphone only while Siri is
                    // held: that is when the audio goes into the virtual
                    // microphone.
                    if button == .siri {
                        if pressed { self.startRemoteMicrophone() } else { self.stopRemoteMicrophone() }
                    }
                    self.status.note(button: button)
                    self.learn.note(button: button, pressed: pressed, usage: usage, at: timestamp)
                    // The Siri button used to belong to the Typeless session, which
                    // recognised the speech on the Mac.  That is gone: the
                    // audio of the remote goes into the virtual microphone
                    // now, and every button - Siri included - follows its
                    // mapping.
                    // A press that starts in a top corner of the touch surface
                    // does the action of that corner instead of the confirm
                    // button's - unless the drag lock of the surface is on:
                    // then the press is what ends the lock.  A corner without
                    // an action takes nothing over: the press goes on as the
                    // confirm button's own.
                    if button == .select, self.cornerSettings.settings.isEnabled,
                       !self.pressHold.isLocked {
                        if pressed {
                            if self.cornerPress == nil {
                                let contact = self.currentContact
                                self.cornerPress = contact.flatMap { self.cornerSettings.settings.owningCorner(for: $0) }
                            }
                            if let corner = self.cornerPress {
                                self.performCorner(corner, pressed: true)
                                self.updateStatusItem()
                                return
                            }
                        } else if let corner = self.cornerPress {
                            self.cornerPress = nil
                            self.performCorner(corner, pressed: false)
                            self.updateStatusItem()
                            return
                        }
                    }
                    let mapping = self.profiles.resolve(self.mappings.mapping(for: button),
                                                       for: button,
                                                       bundleID: self.activeBundleID)
                    self.gestures.configuration.doubleClickWindow =
                        self.buttonGestureSettings.settings.clampedDoubleClickWindow
                    self.gestures.configuration.tripleClickWindow =
                        self.buttonGestureSettings.settings.clampedTripleClickWindow
                    // A button that does something on a double or a triple
                    // click does not deliver its click on the first press.
                    let gestures = self.gestures.handle(
                        pressed: pressed,
                        for: button,
                        at: timestamp,
                        expecting: ButtonGestureRecognizer.Expectation(
                            waitsForDoubleClick: mapping.waitsForDoubleClick,
                            waitsForTripleClick: mapping.waitsForTripleClick))
                    // The press hold of the touch surface follows the edges
                    // of the confirm button; what it owns never reaches the
                    // mapping of that button.
                    var pressHoldOutcome = SurfacePressHoldTracker.Outcome.pass
                    if button == .select {
                        self.applyPressHoldSettings()
                        pressHoldOutcome = pressed ? self.pressHold.press(at: timestamp)
                                                   : self.pressHold.release(at: timestamp)
                        if pressHoldOutcome == .unlock { self.releaseSurfaceDrag() }
                        self.schedulePressHold()
                    }
                    if pressHoldOutcome == .pass {
                        for gesture in gestures {
                            self.perform(gesture, mapping: mapping, button: button)
                        }
                    }
                    self.updateStatusItem()
                case let .unrecognizedButton(usage, pressed):
                    appLog.error("unknown usage \(usage.description, privacy: .public) \(pressed ? "down" : "up", privacy: .public)")
                case let .touch(frame):
                    // The button source never produces touch frames - the
                    // touch surface arrives through the vendor HID source.
                    appLog.error("unexpected touch frame contacts=\(frame.contacts.count)")
                }
            }
        }
        source.onDeviceChange = { [weak self, weak source] connected in
            Task { @MainActor in
                guard let self else { return }
                self.remoteKeepAwake.connectedProductIDs = source?.connectedProductIDs() ?? []
                let wasConnected = self.status.isConnected
                self.status.isConnected = connected
                // The vendor HID channel of the remote stops delivering its
                // touch reports after the remote has been away, and only a
                // fresh source brings it back: without this the whole surface
                // falls back to the packet capture, which delivers frames in
                // bursts - the pointer stutters and a tap needs several tries.
                // The pause keeps a restart from feeding itself.
                if connected, !wasConnected,
                   ProcessInfo.processInfo.systemUptime - self.lastSourceRestart > 5 {
                    self.lastSourceRestart = ProcessInfo.processInfo.systemUptime
                    self.restartInputSources()
                }
                if !connected {
                    self.status.lastButton = nil
                    // A button that was held when the remote went away
                    // must not fire a long press later.
                    self.gestures.reset()
                    self.typelessShortcut.reset()
                    self.typelessHint.hide()
                    // Nothing it left pressed may stay pressed: a mouse
                    // button that stays down swallows every later click.
                    self.releaseAllHeldInputs(reason: "the remote disconnected")
                    // Neither may a voice session stay open.
                    self.typeless.reset()
                    self.typelessOverlay.sync()
                    // Nor may the capture stay on: the voice frames of a
                    // remote that is gone will never arrive, so the capture
                    // tool would run for nothing.
                    self.stopRemoteMicrophone()
                    // Nor may the touch surface keep anything in flight: an
                    // inertia, a held control, a sequence of taps or a swipe
                    // at the top edge would fire or jump afterwards.
                    self.resetTouchState()
                }
                // The connection island of the reference: it reports the
                // model and the battery and folds away after 5.2 seconds.
                //
                // Only a remote that was not there before is a new
                // connection: a device that is added while another one is
                // still there is not one, and the restart of the sources
                // after a reconnect adds every device again.  Without the
                // check one reconnect popped the island once per device -
                // eleven times for the disconnect of 2026-12-14.
                if connected, !wasConnected, self.islandSettings.settings.isEnabled {
                    self.island.present(model: self.status.deviceName,
                                        battery: self.status.battery?.level)
                } else if !connected {
                    self.island.hideImmediately()
                }
                // `.notice` and not `.info`: info lines are rotated out of
                // the log store within the hour, and a disconnect that cannot
                // be looked up afterwards is worth nothing.  The uptime is
                // the same clock the system log prints.
                appLog.notice("remote \(connected ? "connected" : "disconnected", privacy: .public) uptime=\(Int(ProcessInfo.processInfo.systemUptime))")
                self.updateStatusItem()
            }
        }
        source.onEnableAttempt = { attempt in
            appLog.info("enable \(attempt.isOutput ? "output" : "feature", privacy: .public) report=0x\(String(format: "%02X", attempt.reportID), privacy: .public) len=\(attempt.payloadLength) result=0x\(String(format: "%X", attempt.result), privacy: .public)")
        }
        // Every matched remote is reported, also the ones the preference
        // refuses: the settings offer the choice between them.
        source.onDeviceSeen = { [weak self, weak source] identity in
            Task { @MainActor in
                guard let self, let source else { return }
                self.status.availableDevices = source.availableDevices()
                appLog.info("remote seen: \(identity.title, privacy: .public)")
            }
        }
        source.onDeviceGone = { [weak self, weak source] identity in
            Task { @MainActor in
                guard let self, let source else { return }
                self.status.availableDevices = source.availableDevices()
                appLog.info("remote gone: \(identity.title, privacy: .public)")
            }
        }
        self.source = source

        do {
            try source.start()
            source.enableInputStreaming()
        } catch {
            appLog.error("failed to start: \(String(describing: error), privacy: .public)")
        }
    }

    /// The touch surface, read from the vendor HID collection.
    private func startTouchSource() {
        let reportSource = A1962InputReportSource()
        // The vendor input reports are logged only: their first axis reads
        // as zero, and a contact at x = 0 belongs to the edge ring, so the
        // pointer stopped moving while this route was feeding it.  The
        // MultitouchSupport route carries the same touches with both axes.
        // The touch frames arrive about eighty a second, so the line about
        // the contact is written for the first one and then every fiftieth.
        var vendorContactCount = 0
        reportSource.onEvent = { [weak self] event in
            guard let self else { return }
            if case let .touch(frame) = event, let contact = frame.primary {
                vendorContactCount += 1
                guard (vendorContactCount - 1) % 50 == 0 else { return }
                appLog.info("vendor: contact (\(contact.horizontal, privacy: .public), \(contact.vertical, privacy: .public)) state=\(contact.state, privacy: .public)")
            }
        }
        // The vendor reports arrive at 80 Hz, so only a counter and the
        // first few reports are logged.  The route has one raw report
        // handler: the two counters below are kept apart, so both lines
        // are written.
        var vendorReportCount = 0
        // The first reports of the vendor route, so a collection that
        // delivers nothing can be told apart from one that delivers
        // something this app does not decode.
        var rawReportCount = 0
        reportSource.onRawReport = { report in
            vendorReportCount += 1
            if vendorReportCount <= 5 || vendorReportCount % 50 == 0 {
                appLog.info("vendor report #\(vendorReportCount) id=0x\(String(format: "%02X", report.reportID), privacy: .public) len=\(report.bytes.count) bytes=\(report.hex, privacy: .public)")
            }
            rawReportCount += 1
            if rawReportCount <= 20 || rawReportCount % 200 == 0 {
                appLog.info("vendor: raw report #\(rawReportCount) id=0x\(String(format: "%02X", report.reportID), privacy: .public) type=\(report.type, privacy: .public) len=\(report.bytes.count, privacy: .public) bytes=\(report.hex, privacy: .public)")
            }
        }
        // The enable writes of a keep awake ping run on the work queue; logging
        // them makes the cadence visible.
        reportSource.onLog = { message in appLog.info("vendor: \(message, privacy: .public)") }
        reportSource.onDeviceChange = { [weak self] connected in
            Task { @MainActor in
                appLog.info("vendor HID collection \(connected ? "attached" : "detached", privacy: .public)")
                // The vendor collection can go away while the button source
                // stays connected: nothing the surface had in flight may fire
                // or jump afterwards.
                if !connected { self?.resetTouchState() }
                self?.updateStatusItem()
            }
        }
        do {
            try reportSource.start()
            self.reportSource = reportSource
        } catch {
            appLog.error("no vendor HID collection: \(String(describing: error), privacy: .public)")
        }
    }

    /// The touch surface through MultitouchSupport, the way the reference
    /// reads it.  It owns the digitizer collection of the remote, so the IOHID
    /// input report and value callbacks registered on that collection never
    /// fire.
    private var multitouchSource: MultitouchTouchSource?

    private func startMultitouchSource() {
        let source = MultitouchTouchSource()
        source.onLog = { message in appLog.info("\(message, privacy: .public)") }
        source.onFrame = { [weak self] frame, timestamp in
            Task { @MainActor in
                guard let self else { return }
                self.handleTouch(frame, route: .hid, timestamp: timestamp, hasLiftFrames: true)
            }
        }
        do {
            try source.start()
            multitouchSource = source
        } catch {
            appLog.error("multitouch: \(String(describing: error), privacy: .public)")
        }
    }

    /// Whether a reconnect after an install is already running.
    private var isReconnectingCapture = false

    /// Connects to the capture daemon again after it was installed.
    ///
    /// startCaptureSource gives up when the socket is not there yet, and the
    /// object it built is not kept, so nothing retries on its own.  The
    /// install takes a few seconds to bring the socket up, so this tries
    /// once a second for ten seconds.
    private func reconnectCapture() {
        guard !isReconnectingCapture else { return }
        // A source that is already there reconnects on its own: the socket
        // source retries the daemon for as long as it lives, so it has to
        // be left alone.  Stopping it would trade that endless retry for
        // the ten seconds below, and a source that comes back after being
        // stopped would read the same socket as a new one - every packet
        // twice, every injected input twice.
        guard hciSource == nil else { return }
        isReconnectingCapture = true
        Task { @MainActor in
            for _ in 0..<10 {
                if self.hciSource == nil { self.startCaptureSource() }
                if self.hciSource != nil || self.status.captureDaemonConnected {
                    self.isReconnectingCapture = false
                    self.actions.captureReconnectFinished(true)
                    return
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            self.isReconnectingCapture = false
            appLog.error("capture: the daemon did not answer after the install")
            // The row of the settings window said "正在连接守护进程…" for
            // ever when the daemon never answered; it is told now.
            self.actions.captureReconnectFinished(false)
        }
    }

    /// The privileged capture daemon, when it is installed.
    private func startCaptureSource() {
        let hciSource = HCISocketSource()
        // The demand is known before the connection is made: the source
        // sends it as its first command, so the daemon does not run the
        // capture tool once and stop it again right after.
        hciSource.setCaptureWanted(captureWanted)
        hciSource.onEvent = { [weak self] event in
            let timestamp = ProcessInfo.processInfo.systemUptime
            Task { @MainActor in
                guard let self else { return }
                if case let .touch(frame) = event {
                    self.handleTouch(frame, route: .hci, timestamp: timestamp, hasLiftFrames: false)
                }
            }
        }
        hciSource.onLog = { message in appLog.info("hci: \(message, privacy: .public)") }
        hciSource.onPacket = { [weak self] packet in
            Task { @MainActor in self?.hciPanel.note(packet) }
        }
        // The voice frames are L2CAP fragmented notifications on the touch
        // handle and the event path only carries the touch frames, so the
        // voice stream takes its events from the reports the source delivers
        // after its own reassembler - and after the device filter, so the
        // picked remote is the only one that can speak.  The capture object is
        // captured here and used on the read queue of the socket; it does not
        // touch the main actor.
        let voiceCapture = self.voiceCapture
        let microphoneCapture = self.microphoneCapture
        hciSource.onReport = { report in
            if let event = A1962VoiceParser.event(for: report) {
                voiceCapture.consume(event)
                microphoneCapture.consume(event)
            } else if let reason = A1962VoiceParser.rejection(of: report) {
                appLog.error("voice: a frame of the remote was refused: \(reason, privacy: .public)")
            }
        }
        hciSource.onConnectionChange = { [weak self] connected in
            Task { @MainActor in
                self?.status.captureDaemonConnected = connected
                self?.hciPanel.setConnected(connected)
            }
        }
        do {
            try hciSource.start()
            self.hciSource = hciSource
            status.captureDaemonConnected = true
        } catch {
            appLog.error("no capture daemon: \(String(describing: error), privacy: .public)")
            status.captureDaemonConnected = false
        }
        refreshCaptureStatus()
        // A second call must not leave the first timer running.
        captureStatusTimer?.invalidate()
        captureStatusTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshCaptureStatus()
                self?.applyBatterySetting()
                self?.applyDevicePreference()
                // The demand is recomputed every two seconds as well: it is
                // idempotent, and it catches the edges that were missed.
                self?.updateCaptureDemand()
            }
        }
        applyBatterySetting()
        applyDevicePreference()
        updateCaptureDemand()
    }

    /// What the daemon is asked for: whether the capture tool has to run
    /// right now.
    ///
    /// The daemon stays up; only Apple's packetlogger is started and
    /// stopped, because that tool is what slows the Bluetooth controller
    /// down.
    private var captureWanted: Bool {
        let now = ProcessInfo.processInfo.systemUptime
        let policy = CaptureDemandPolicy(
            isOnDemand: CaptureSettingsStorage.load().isOnDemand,
            voiceSession: voiceSessionActive
                || now < voiceGraceUntil
                || microphoneCapture.isRunning
                || voiceCapture.isRunning,
            // The window object outlives a click on its close button, so the
            // panel only counts as open while it is on screen: closing it with
            // the red button has to release the capture just like its own
            // button does.
            hciPanelOpen: hciPanelWindow?.isVisible == true,
            multitouchAvailable: multitouchSource != nil)
        return policy.wantsCapture
    }

    /// Tells the daemon whether its capture tool has to run right now.
    ///
    /// The daemon stays up; only Apple's packetlogger is started and stopped,
    /// because that tool is what slows the Bluetooth controller down.
    @MainActor
    private func updateCaptureDemand() {
        hciSource?.setCaptureWanted(captureWanted)
    }

    /// A voice session begins: the capture has to be there before the first
    /// frame of the remote arrives.
    @MainActor
    private func beginVoiceSession() {
        voiceSessionActive = true
        updateCaptureDemand()
    }

    /// A voice session ends.  The capture stays on for a moment, so the last
    /// frames and the end of the session still arrive.
    @MainActor
    private func endVoiceSession() {
        voiceSessionActive = false
        voiceGraceUntil = ProcessInfo.processInfo.systemUptime + Self.captureGrace
        updateCaptureDemand()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.captureGrace) { [weak self] in
            Task { @MainActor in self?.updateCaptureDemand() }
        }
    }

    /// Applies the device preference to every input source.
    ///
    /// All three routes have to agree, or the buttons of one remote would
    /// drive the Mac while the touch surface of another one moves the
    /// pointer: the button source, the vendor report source and the capture
    /// channel, which names the device it captured.
    private func applyDevicePreference() {
        let preference = devicePreference.settings
        // A remote that was refused when it appeared was never opened, and the
        // HID manager reports a device only once: a change of the preference
        // therefore has to start the two HID sources again.
        if let applied = appliedDevicePreference, applied != preference {
            restartInputSources()
        }
        appliedDevicePreference = preference

        let accepts: (RemoteDeviceIdentity) -> Bool = { identity in
            RemoteDeviceSelection.accepts(identity, preference: preference)
        }
        // The filters of the two HID sources are read on the main thread as
        // well (the managers are scheduled on this run loop), so assigning
        // them here is safe.  The capture source is read on its own thread and
        // guards its filter itself.
        source?.deviceFilter = accepts
        reportSource?.deviceFilter = accepts
        if preference.isAutomatic {
            hciSource?.deviceFilter = nil
        } else {
            let preferred = preference.preferredDeviceID ?? ""
            // The capture names the device; which of the HID properties that
            // name is was not verified, so every name of the picked remote is
            // accepted.
            let names = Set([preferred] + status.availableDevices
                .filter { $0.id == preferred }
                .flatMap { [$0.serialNumber, $0.productName, $0.uniqueID] })
                .filter { !$0.isEmpty }
            let seen = hciSource?.seenDeviceNames() ?? []
            if !seen.isEmpty, names.isDisjoint(with: seen) {
                // Filtering would silence the whole capture channel - touch and
                // voice alike - so it stays open, and says so once.
                if !captureNameMismatchReported {
                    captureNameMismatchReported = true
                    appLog.error("the capture names its devices \(seen.sorted().joined(separator: ", "), privacy: .public), which does not match the picked remote; the capture channel stays unfiltered")
                }
                hciSource?.deviceFilter = nil
            } else {
                hciSource?.deviceFilter = { names.contains($0) }
            }
        }
        status.availableDevices = source?.availableDevices() ?? []
    }

    /// Starts the two HID sources again, so every connected remote is offered
    /// to the current filter.
    private func restartInputSources() {
        appLog.notice("restarting the HID sources")
        // Both sources go away and come back: nothing the surface had in
        // flight may fire or jump afterwards.
        resetTouchState()
        if let source {
            source.stop()
            do {
                try source.start()
                source.enableInputStreaming()
            } catch {
                appLog.error("could not restart the button source: \(String(describing: error), privacy: .public)")
            }
        }
        if let reportSource {
            reportSource.stop()
            do {
                try reportSource.start()
            } catch {
                appLog.error("could not restart the touch source: \(String(describing: error), privacy: .public)")
            }
        }
        // MultitouchSupport holds the device it was started on: after the
        // remote has been away and come back, that device is gone and the
        // callback registered on it never fires again.  A build that did not
        // restart this source delivered no touch frame at all for half an
        // hour after a reconnect, and the surface was simply dead.
        if let multitouchSource {
            multitouchSource.stop()
            do {
                try multitouchSource.start()
                appLog.info("multitouch: restarted with the HID sources")
            } catch {
                appLog.error("could not restart the multitouch source: \(String(describing: error), privacy: .public)")
            }
        }
        updateRemoteKeepAwake()
    }

    /// The open remotes decide whether the sensor can be kept awake.
    @MainActor
    private func updateRemoteKeepAwake() {
        remoteKeepAwake.connectedProductIDs = source?.connectedProductIDs() ?? []
    }

    /// Forgets everything the touch surface had in flight.
    ///
    /// The vendor collection can go away while the button source stays
    /// connected, and switching the preferred remote restarts both sources: a
    /// pending tap, a pending swipe in the top strip, an inertia, a held control
    /// or a stale pointer position must not fire or jump afterwards.
    private func resetTouchState() {
        releaseSurfaceDrag()
        pressHold.reset()
        pressHoldGeneration += 1
        resetScrollAccumulator()
        pointerAccumulator.reset()
        resetPointer()
        edgeScroll.reset()
        topScroll.reset()
        regionArbiter.reset()
        tapDetector.reset()
        holdDetector.reset()
        tapSequence.reset()
        routeArbiter.reset()
        resetMomentum()
        lastScrollTime = 0
        cornerPress = nil
        cornerPressed = nil
        cornerOwnsContact = false
        // The contact of the surface is gone with the remote as well: the
        // corner press must not use the one of the last contact.
        currentContact = nil
        // A contact that was in flight is gone with the remote: the next
        // frame starts a new one, and the counter belongs to this connection.
        sawLiftSinceLastContact = true
        bridgedGaps = 0
    }

    /// Starts or stops the battery probe, following the setting.
    ///
    /// The probe is only created when the setting is on: creating the central
    /// manager is what makes the system ask for the Bluetooth permission, and
    /// an upgrade must not ask for it.  It also waits until the HID stack has
    /// named a remote: the probe tells remotes apart by those names, and a
    /// probe that looks before the stack has enumerated them rejects the very
    /// remote it is meant to read.  The price is that the Bluetooth prompt
    /// appears when the first remote shows up, not when the switch is turned
    /// on.
    private func applyBatterySetting() {
        let wanted = batterySettings.settings.isEnabled
        if wanted {
            // The probe tells the remotes apart by the names the HID stack
            // knows, and the stack has not enumerated them when the app
            // starts: a probe that looks too early rejects the very remote
            // it is meant to read.  It waits for the first remote the stack
            // has named - the timer asks every two seconds, so it starts as
            // soon as one shows up.
            if !status.availableDevices.isEmpty, !batteryProbe.isProbing {
                batteryProbe.start()
                batteryProbeStarted = true
            }
        } else if batteryProbeStarted {
            batteryProbe.stop()
            batteryProbeStarted = false
            status.battery = nil
        }
    }

    /// Reads the status file the capture daemon writes.
    ///
    /// The socket connection alone does not say whether the capture works:
    /// the daemon keeps accepting clients when its packetlogger failed to
    /// start, so the tool state has to be read separately.
    private func refreshCaptureStatus() {
        let loaded = HCIDaemonStatus.load()
        // The daemon rewrites the timestamp of its status file every two
        // seconds.  Publishing that would repaint every view that reads the
        // status and write a log line for nothing.
        if let loaded, let current = status.captureStatus, loaded.hasSameContent(as: current) {
            return
        }
        if loaded != status.captureStatus {
            status.captureStatus = loaded
            if let loaded {
                appLog.info("capture status: \(loaded.summary, privacy: .public)")
            }
        }
    }

    /// Performs what a button gesture stands for.
    ///
    /// A gesture whose delivery is 按住 / 松开 keeps its key down until the
    /// remote button is released, so a held key repeats in the focused app;
    /// every other gesture is a tap: down and up right away.
    private func perform(_ gesture: ButtonGesture, mapping: ButtonMapping, button: RemoteButton) {
        // A long press on a mouse button with the drag lock on holds the
        // button down: the touch surface drags until the remote button is
        // released.
        if gesture == .longPress, pointerSettings.settings.dragLockEnabled,
           case let .mouse(mouse) = mapping.longPress.action {
            if let previous = dragLock.reset() {
                click(previous, pressed: false)
            }
            dragLock.begin(button: button, mouseButton: mouse)
            appLog.info("drag lock holds \(mouse.title, privacy: .public) for \(button.rawValue, privacy: .public)")
            click(mouse, pressed: true)
            return
        }
        for injection in ButtonActionResolver.injections(for: gesture, mapping: mapping) {
            switch injection {
            case .down(let action):
                appLog.info("inject \(String(describing: action), privacy: .public) down for \(button.rawValue, privacy: .public)")
                press(action, button: button)
            case .up(let action):
                // Only what went down for this button is released again.
                guard release(action, button: button) else { continue }
                appLog.info("inject \(String(describing: action), privacy: .public) up for \(button.rawValue, privacy: .public)")
            case .tap(let action):
                tap(action, gesture: gesture, button: button)
            }
        }
        if gesture == .release {
            // A drag that a long press started ends with the release of the
            // remote button that started it.
            if let mouse = dragLock.end(button: button) {
                appLog.info("drag lock releases \(mouse.title, privacy: .public) for \(button.rawValue, privacy: .public)")
                click(mouse, pressed: false)
            }
        }
    }

    /// Presses an action down and remembers it, so the release of the remote
    /// button can release it again.
    private func press(_ action: RemoteAction, button: RemoteButton) {
        if case let .mouse(mouse) = action {
            mappedClick(mouse, pressed: true)
        } else {
            injector.perform(action, pressed: true)
            // A held key repeats, the way the keyboard of the Mac does: the
            // system repeats real hardware, not what an app posts.
            keyRepeat.begin(action, at: ProcessInfo.processInfo.systemUptime)
        }
        heldActions[button, default: []].append(action)
    }

    /// Releases an action that is down for this button; false when it is not.
    @discardableResult
    private func release(_ action: RemoteAction, button: RemoteButton) -> Bool {
        guard var held = heldActions[button], let index = held.firstIndex(of: action) else { return false }
        held.remove(at: index)
        heldActions[button] = held.isEmpty ? nil : held
        keyRepeat.end(action)
        if case let .mouse(mouse) = action {
            mappedClick(mouse, pressed: false)
        } else {
            injector.perform(action, pressed: false)
        }
        return true
    }

    /// The action of a top corner of the touch surface.
    private func performCorner(_ corner: TouchCorner, pressed: Bool) {
        let mapping = cornerSettings.settings.mapping(for: corner)
        if pressed {
            guard !mapping.isEmpty else {
                // A corner without an action does not take the confirm button
                // over, so nothing is pressed for it.
                appLog.info("corner \(corner.rawValue, privacy: .public) has no action: the confirm button keeps its own")
                return
            }
            switch mapping.delivery {
            case .hold, .direct:
                appLog.info("corner \(corner.rawValue, privacy: .public) down")
                press(mapping.action, button: .select)
                cornerPressed = (mapping.action, mapping.delivery)
            case .once:
                appLog.info("corner \(corner.rawValue, privacy: .public) tap")
                tap(mapping.action, gesture: .click, button: .select)
            }
            return
        }
        // The release lifts what the press put down, even when the action was
        // changed or taken away while the button was held: a key that stays
        // down would repeat for ever.
        guard let down = cornerPressed else { return }
        cornerPressed = nil
        switch down.delivery {
        case .hold, .direct:
            appLog.info("corner \(corner.rawValue, privacy: .public) up")
            if !release(down.action, button: .select) {
                appLog.error("corner \(corner.rawValue, privacy: .public) up: nothing was held for the confirm button")
            }
        case .once:
            break
        }
    }

    private func tap(_ action: RemoteAction, gesture: ButtonGesture, button: RemoteButton) {
        appLog.info("inject \(String(describing: action), privacy: .public) tap for \(gesture.rawValue, privacy: .public) of \(button.rawValue, privacy: .public)")
        if case let .mouse(mouse) = action {
            mappedClick(mouse, pressed: true)
            Thread.sleep(forTimeInterval: InputInjector.clickPairGap)
            mappedClick(mouse, pressed: false)
        } else {
            injector.perform(action, pressed: true)
            injector.perform(action, pressed: false)
        }
    }

    /// Presses or releases a mouse button a mapping stands for.
    ///
    /// The reference counts the presses of a mapped mouse button: a second
    /// press inside half a second and ten points is posted with a click state
    /// of 2, so the system sees a double click, and every click of a sequence
    /// lands on the point of its first press.  The release repeats the count
    /// and the anchor of its press.
    private func mappedClick(_ button: MouseButton, pressed: Bool) {
        let point = InputInjector.pointerLocation()
        if pressed {
            var sequence = mappedClickSequences[button] ?? MappedClickSequence()
            let next = sequence.nextClick(at: point, timestamp: ProcessInfo.processInfo.systemUptime)
            mappedClickSequences[button] = sequence
            // A press of an earlier click whose release never came would
            // swallow this one; see `releaseStalePress`.
            if !holdsMouseButton(button) {
                injector.releaseStalePress(of: button, at: next.anchor)
            }
            if !holdsModifier() {
                injector.releaseStuckModifiers()
            }
            pendingMappedClicks[button] = next
            injector.click(button, pressed: true, clickCount: next.clickCount, at: next.anchor)
        } else {
            let pending = pendingMappedClicks.removeValue(forKey: button)
            injector.click(button, pressed: false,
                           clickCount: pending?.clickCount ?? 1,
                           at: pending?.anchor ?? point)
        }
    }

    /// Releases every input a button left pressed.
    ///
    /// A mouse button that stays down makes every later click a no-op: the
    /// system sees a press on a button that is already down and a release
    /// that only ends the stale one, so a tap does nothing until a real
    /// click has cleared it.  A keyboard action that stays down leaves its
    /// modifiers down, which turns the next click into a modified one.
    private func releaseAllHeldInputs(reason: String) {
        let buttons = heldActions.keys.map(\.rawValue).sorted()
        for (button, actions) in heldActions {
            for action in actions {
                keyRepeat.end(action)
                if case let .mouse(mouse) = action {
                    mappedClick(mouse, pressed: false)
                } else {
                    injector.perform(action, pressed: false)
                }
            }
        }
        heldActions.removeAll()
        // A press whose release never came: it is not in heldActions any more.
        let stale = pendingMappedClicks.keys.map(\.rawValue).sorted()
        for (button, pending) in pendingMappedClicks {
            injector.click(button, pressed: false, clickCount: pending.clickCount, at: pending.anchor)
        }
        pendingMappedClicks.removeAll()
        let drag = dragLock.reset()
        if let drag { click(drag, pressed: false) }
        releaseSurfaceDrag()
        pressHold.reset()
        pressHoldGeneration += 1
        keyRepeat.endAll()
        if !buttons.isEmpty || !stale.isEmpty || drag != nil {
            appLog.info("released the held inputs (\(reason, privacy: .public)): buttons=\(buttons, privacy: .public) staleMouse=\(stale, privacy: .public) drag=\(drag?.rawValue ?? "none", privacy: .public)")
        }
    }

    /// Starts the inertia when the finger was lifted inside a band; the
    /// frames themselves run on the display timer.
    private func tickScrollMomentum() {
        guard momentumSettings.settings.isEnabled else {
            resetMomentum()
            return
        }
        guard !momentumDriver.isRunning else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if momentumDriver.beginAfterLift(at: now, lastTouch: lastTouchFrameTime) {
            resetScrollAccumulator()
            endScrollGesture()
            startMomentum()
        }
    }

    /// Runs the inertia on a timer that follows the display, like the reference:
    /// one frame every 1/60 to 1/120 of a second, with 500 microseconds of
    /// leeway.  The timer fires on its own queue and the frame runs on the main
    /// actor, so a stalled main thread queues frames instead of stretching the
    /// inertia: every frame carries the time that really passed.
    private func startMomentum() {
        stopMomentumTimer()
        lastMomentumFrameTime = nil
        let interval = momentumFrameInterval
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInteractive))
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .microseconds(500))
        timer.setEventHandler { [weak self] in
            Task { @MainActor in self?.advanceMomentum() }
        }
        momentumTimer = timer
        timer.resume()
    }

    private func stopMomentumTimer() {
        momentumTimer?.cancel()
        momentumTimer = nil
    }

    /// One frame of the inertia, for the time that really passed.
    private func advanceMomentum() {
        guard momentumSettings.settings.isEnabled else {
            resetMomentum()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let interval = lastMomentumFrameTime.map { now - $0 } ?? momentumFrameInterval
        lastMomentumFrameTime = now
        switch momentumDriver.advance(interval: interval) {
        case .quiet:
            // A step too short to post keeps the timer running.
            return
        case let .post(frame):
            injector.scrollMomentum(dx: frame.dx, dy: frame.dy, phase: frame.phase)
        case .finished:
            endMomentum()
        }
    }

    /// Ends the inertia, telling the application in front that it is over.
    private func endMomentum() {
        post(momentumDriver.end())
        stopMomentumTimer()
        lastMomentumFrameTime = nil
    }

    /// Ends the inertia and forgets the tracked scroll.
    private func resetMomentum() {
        post(momentumDriver.reset())
        stopMomentumTimer()
        lastMomentumFrameTime = nil
    }

    private func post(_ frame: ScrollMomentumDriver.Frame?) {
        guard let frame else { return }
        injector.scrollMomentum(dx: frame.dx, dy: frame.dy, phase: frame.phase)
    }

    /// Posts one frame of a live scroll.
    ///
    /// With the phases switched on the frame belongs to a gesture: the first
    /// movement of a contact begins it, every later one continues it, and the
    /// gesture ends when the finger rests, leaves its region or lifts.
    private func postScroll(dx: Double, dy: Double, at timestamp: TimeInterval) {
        guard scrollPhaseSettings.settings.isEnabled else {
            injector.scrollContinuous(dx: dx, dy: dy)
            return
        }
        for frame in scrollGesture.move(dx: dx, dy: dy, at: timestamp) {
            injector.scrollContinuous(dx: frame.dx, dy: frame.dy, phase: frame.phase)
        }
    }

    /// Posts one frame of the gesture of a live scroll.
    private func post(_ frame: ScrollGesture.Frame?) {
        guard let frame else { return }
        injector.scrollContinuous(dx: frame.dx, dy: frame.dy, phase: frame.phase)
    }

    /// Ends the gesture of the live scroll.
    private func endScrollGesture() {
        post(scrollGesture.end())
    }

    /// Cancels the gesture of the live scroll: the contact was claimed by
    /// something else, so the application in front must not be left with a
    /// gesture that is still open.
    private func cancelScrollGesture() {
        post(scrollGesture.cancel())
    }

    /// Repeats the key a 直接映射 is holding, at the rate of the system.
    private func tickKeyRepeat() {
        guard let action = keyRepeat.tick(at: ProcessInfo.processInfo.systemUptime) else { return }
        injector.repeatKey(action)
    }

    /// Ends the gesture when the finger has rested for a moment.
    private func tickScrollGesture() {
        let now = ProcessInfo.processInfo.systemUptime
        // With the phases switched off nothing opens a gesture; one that is
        // still open - the switch was turned off while the finger scrolled -
        // is ended here, so the application in front is not left with a
        // gesture that never finishes.
        let frame = scrollPhaseSettings.settings.isEnabled ? scrollGesture.rest(at: now) : scrollGesture.end()
        post(frame)
    }

    /// Runs the wake recovery: after a sleep the remote often stops streaming
    /// until the input-enable report is written again, and everything built
    /// from the stream before the sleep is stale.
    private func recoverAfterWake() {
        let now = ProcessInfo.processInfo.systemUptime
        guard WakeRecovery.shouldStart(now: now, last: lastWakeRecovery) else {
            appLog.info("wake: a recovery ran less than a second ago, skipped")
            return
        }
        lastWakeRecovery = now
        wakeGeneration += 1
        let generation = wakeGeneration
        let connected = status.isConnected
        appLog.info("wake: recovering, remote connected=\(connected)")
        // The system may have switched the event tap off across the sleep.
        interceptor.reenable()
        // A button that was held when the Mac went to sleep left its press
        // behind; a mouse button that stays down swallows every later click.
        releaseAllHeldInputs(reason: "the Mac woke")
        for step in WakeRecovery.steps(isConnected: connected) {
            switch step {
            case .resetGestures:
                gestures.reset()
                keyRepeat.endAll()
            case .releaseDrag:
                if let mouse = dragLock.reset() { click(mouse, pressed: false) }
            case .resetPointer:
                resetPointer()
                edgeScroll.reset()
                resetMomentum()
                cancelScrollGesture()
                lastScrollTime = 0
                        tapDetector.reset()
                holdDetector.reset()
                pressHold.reset()
                pressHoldGeneration += 1
                tapSequence.reset()
                topScroll.reset()
                regionArbiter.reset()
            case .resetVoice:
                typeless.reset()
                typelessOverlay.sync()
            case .enableInputStream:
                // The reference writes the input-enable report once per delay,
                // because the remote often needs more than one attempt to come
                // back; an attempt of an older wake stops when a newer one
                // started.
                for delay in WakeRecovery.attempts(isConnected: connected) {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                        guard self.wakeGeneration == generation else { return }
                        self.source?.enableInputStreaming()
                        self.reportSource?.enableInputStreaming()
                        appLog.info("wake: input stream enabled again after \(delay, privacy: .public) s")
                    }
                }
            }
        }
    }

    /// Fires a tap that has completed: the surface has been quiet long enough
    /// for the finger to count as lifted.
    private func tickTap() {
        // The switch is read here as well: a tap that is still waiting must
        // not fire after the user turned the feature off.
        tapDetector.isEnabled = tapSettings.settings.isEnabled
        guard tapDetector.isEnabled else { return }
        let fired = tapDetector.tick(at: ProcessInfo.processInfo.systemUptime)
        logEndedContact(tap: fired)
        guard fired else { return }
        // Nothing may reach the pointer between the press and the release of
        // the click this fires.
        originalPointer.cancel()
        fireTap()
    }

    /// Writes the pressure of a contact that ended into the log, so the
    /// threshold of the tap can be tuned from real touches.
    private func logEndedContact(tap: Bool) {
        guard let pressure = tapDetector.takeEndedPressure() else { return }
        let line = String(format: "contact ended pressure=%.3f tap=%@ travel=%.4f duration=%.3f "
                          + "frames=%d pressedFrames=%d merged=%@ reason=%@",
                          pressure, tap ? "true" : "false", self.tapDetector.endedTravel,
                          self.tapDetector.endedDuration, self.tapDetector.endedFrames,
                          self.tapDetector.endedPressedFrames,
                          self.tapDetector.endedMerged ? "true" : "false",
                          self.tapDetector.lastRejection ?? "none")
        appLog.info("\(line, privacy: .public)")
    }

    /// Keeps the interceptor of the system events running.
    private func tickInterception() {
        interceptor.apply()
    }

    /// The remote reported contacts that are not a finger: the touch ended.
    ///
    /// The reference ends the scroll phase, stops the pointer and decides the
    /// tap at this moment.
    private func handleTouchEnd(timestamp: TimeInterval) {
        // The surface reported the lift of the finger: the contact is over,
        // so the next frame that carries one starts a new contact.
        sawLiftSinceLastContact = true
        appLog.info("touch end: every contact was filtered out")
        // A drag lock stays locked when the finger lifts: it ends when the
        // surface is pressed again, not when the contact does.
        gapStatistics.note(frameAt: timestamp, hasContact: false,
                           gestureTimeout: pointerSettings.settings.clampedGestureTimeout)
        // A contact a corner owned ends here: nothing it did may fire now.
        let cornerOwned = cornerOwnsContact
        cornerOwnsContact = false
        // The delivery of the reference is left alone here: the contact may
        // still turn out to be a tap, and only then is what it holds dropped.
        pointer.reset()
        edgeScroll.reset()
        topScroll.reset()
        regionArbiter.reset()
        // The contact is over: the gesture ends before the inertia, which the
        // application in front reads as the movement that follows the lift.
        endScrollGesture()
        if !cornerOwned, momentumSettings.settings.isEnabled, momentumDriver.begin(at: timestamp) {
            startMomentum()
        }
        tapDetector.isEnabled = tapSettings.settings.isEnabled
        let tapped = !cornerOwned && tapDetector.endTouch(at: timestamp)
        logEndedContact(tap: tapped)
        // The reference delivers what the delivery still holds when the touch
        // ends - unless the contact was a tap: then it drops it.  The delivery is
        // stopped before the click goes out: what it still holds would otherwise
        // reach the pointer between the press and the release of that click and
        // tear the pair apart, so the click would land on nothing.
        if tapped { originalPointer.cancel() } else { originalPointer.finish() }
        if tapped { fireTap() }
        tapDetector.reset()
        holdDetector.reset()
        resetScrollAccumulator()
        // The contact is over: the contact of the surface is gone with it,
        // and the corner press must not use the one of the last contact.
        currentContact = nil
    }

    /// Forgets the part of a scroll that was smaller than a pixel.
    ///
    /// What has to stop is the remainder of `ScrollAccumulator`, or the next
    /// contact would start with the movement of the last one.  The gesture of
    /// the live scroll is ended by its own calls.
    private func resetScrollAccumulator() {
        scrollAccumulator.reset()
    }

    /// Injects the right click a resting finger stands for.
    ///
    /// The contact is claimed, so the lift that follows does not also tap.
    private func fireHold() {
        tapDetector.claim()
        tapSequence.reset()
        appLog.info("hold → 鼠标右键")
        clickPair(.right, clickCount: 1)
    }

    /// Locks the left button down: a surface that was pressed for a while
    /// stands for a button that stays down.
    ///
    /// The lock outlives the press - letting go of the surface does not end
    /// it, the surface keeps dragging - and it ends when the surface is
    /// pressed again.  The contact is claimed, so the lift that follows does
    /// not also tap, and the pointer posts drag events instead of movements
    /// from here on.
    private func firePressHold() {
        tapDetector.claim()
        holdDetector.claim()
        tapSequence.reset()
        // Whatever the mapping of the confirm button is holding goes up: from
        // here on the left button is the one that stays down, and the release
        // of that press is consumed, so nothing lifts it again.
        for action in heldActions[.select] ?? [] {
            keyRepeat.end(action)
            if case let .mouse(mouse) = action {
                // The left button is the one the hold wants down.
                if mouse != .left { mappedClick(mouse, pressed: false) }
            } else {
                injector.perform(action, pressed: false)
            }
        }
        heldActions[.select] = nil
        // A drag that a long press of the mapping started is over as well.
        if let mouse = dragLock.reset() { click(mouse, pressed: false) }
        surfaceDrag = true
        appLog.info("press hold → 左键锁定，移动触摸面即可拖动，再按一下退出")
        dragHint.show(L("拖动已锁定 · 再按一下退出"))
        if pendingMappedClicks[.left] != nil {
            // The mapping already put the left button down; the lock owns it
            // from here on, so the books must not keep the press of the
            // mapping.
            pendingMappedClicks[.left] = nil
        } else {
            // The press must not freeze the pointer the way a click does, or
            // the first tenth of a second of the drag would be lost.
            click(.left, pressed: true, freezesPointer: false)
        }
    }

    /// Releases the button a press hold locked.
    private func releaseSurfaceDrag() {
        guard surfaceDrag else { return }
        surfaceDrag = false
        appLog.info("press hold → 左键解锁")
        dragHint.show(L("已退出拖动"))
        click(.left, pressed: false)
    }

    /// Copies the settings into the tracker.
    private func applyPressHoldSettings() {
        pressHold.isEnabled = pressHoldSettings.settings.isEnabled
        pressHold.configuration.holdDuration = pressHoldSettings.settings.holdDuration
    }

    /// Arms the timer of the press that is going on, and cancels the one that
    /// is no longer wanted.
    private func schedulePressHold() {
        pressHoldGeneration += 1
        let generation = pressHoldGeneration
        guard let deadline = pressHold.deadline else { return }
        let delay = max(deadline - ProcessInfo.processInfo.systemUptime, 0)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, self.pressHoldGeneration == generation else { return }
            self.applyPressHoldSettings()
            guard self.pressHold.fireIfDue(at: ProcessInfo.processInfo.systemUptime) else { return }
            self.firePressHold()
        }
    }

    /// Lifts the button when the switch was turned off while the lock was on.
    private func tickPressHold() {
        applyPressHoldSettings()
        guard !pressHold.isEnabled, surfaceDrag else { return }
        pressHold.reset()
        pressHoldGeneration += 1
        releaseSurfaceDrag()
    }

    /// Injects what a tap stands for: a left click.
    ///
    /// A double tap is a double click: the click count comes from the tap
    /// sequence, the way the reference does it.
    private func fireTap() {
        let count = tapSequence.registerTap(at: tapDetector.firedAt,
                                           timestamp: ProcessInfo.processInfo.systemUptime)
        appLog.info("tap #\(count) → 左键 pressure=\(self.tapDetector.firedPressure, privacy: .public)")
        clickPair(.left, clickCount: count)
    }

    /// Sends what a fast flick in the top strip stands for: the page goes
    /// back or forward.
    ///
    /// A swipe to the right pulls the previous page in from the left, the way
    /// a trackpad does.  The shortcut ⌘+← / ⌘+→ is public API and every
    /// browser, Finder and Preview knows it; the real two finger swipe needs
    /// the private HIDEvent and is the alternative.
    private func fireTopSwipe(_ direction: TopSwipeDirection) {
        // The scroll stops here: the gesture has to end before the swipe, or
        // the application in front would be left with a gesture that is open.
        endScrollGesture()
        inputGuard.noteInjection(at: ProcessInfo.processInfo.systemUptime)
        let back = direction == .right
        let settings = topScrollSettings.settings
        // A keyboard event goes to the application in front, not to the one
        // under the pointer: the log names it, so a shortcut that seems to do
        // nothing can be told apart from one that went somewhere else.
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
        appLog.info("top swipe \(direction.rawValue, privacy: .public) → \(back ? "后退" : "前进", privacy: .public) shortcut=\(settings.useShortcut, privacy: .public) front=\(front, privacy: .public)")
        if settings.useShortcut {
            // The command key goes down first: an application that looks at
            // the modifier keys themselves - a browser does, for its menu
            // shortcut - then sees a real ⌘+← instead of a key that only
            // carries the flag.  ⌘+← is back and ⌘+→ is forward, the pair
            // Tabbit binds; the arrow keys are 123 and 124.
            let code: CGKeyCode = back ? 123 : 124
            for pressed in [true, false] {
                for event in InputInjector.keyEvents(code: code,
                                                     modifiers: [.command],
                                                     pressed: pressed,
                                                     originalModifierKeys: true) {
                    event.post(tap: CGEventTapLocation.cghidEventTap)
                }
            }
        } else if !MultitouchSwipe.post(back: back) {
            appLog.error("top swipe: the two finger swipe could not be posted")
        }
    }

    /// How often the level of the microphone reaches the model.
    ///
    /// The bridge pushes a chunk every ten milliseconds and used to hand every
    /// one of them to the main actor, where three published values made every
    /// view that observes the model re-evaluate its body a hundred times a
    /// second - and the touch frames are handled on the same thread, so the
    /// surface stuttered and clicks were late while Siri was held.
    static let voiceLevelInterval: TimeInterval = 0.05
    private var lastVoiceLevelTime: TimeInterval = 0

    private func noteVoiceLevel(peak: Float) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastVoiceLevelTime >= Self.voiceLevelInterval else { return }
        lastVoiceLevelTime = now
        voiceLevel.note(peak: peak, recording: true)
    }

    /// Builds the bridge that pushes the audio of the remote into the plug-in.
    private func makeMicrophoneBridge() throws -> (VirtualMicrophone, RemoteMicrophoneBridge) {
        let microphone = try VirtualMicrophone()
        let bridge = RemoteMicrophoneBridge(sink: microphone, inputRate: 16_000)
        bridge.onLevel = { [weak self] peak in
            Task { @MainActor in self?.noteVoiceLevel(peak: peak) }
        }
        bridge.onError = { error in
            appLog.error("microphone: \(String(describing: error), privacy: .public)")
        }
        bridge.onDrop = { count in
            appLog.error("microphone: \(count) samples waited longer than the backlog allows and were dropped")
        }
        bridge.onLate = { gap in
            appLog.error("microphone: no audio for \(Int(gap * 1000), privacy: .public) ms, the gap was filled with silence")
        }
        return (microphone, bridge)
    }

    /// Starts pushing the audio of the remote into the virtual microphone.
    private func startRemoteMicrophone() {
        guard VirtualMicrophone.isInstalledCached() else { return }
        // The capture has to run before the first frame of the remote
        // arrives, so the demand is raised before the session starts.
        beginVoiceSession()
        // The remote sends its audio over the link the input-enable writes go
        // out on: a write in the middle of a session costs a block of frames.
        // A device that attaches while the session runs must not write either.
        source?.suppressEnableWrites = true
        reportSource?.suppressEnableWrites = true
        do {
            if microphoneBridge == nil {
                let (microphone, bridge) = try makeMicrophoneBridge()
                virtualMicrophone = microphone
                microphoneBridge = bridge
            }
            microphoneCapture.onWarning = { message in
                appLog.error("microphone: \(message, privacy: .public)")
            }
            microphoneBridge?.start()
            // The capture tool has to come up before the first voice frame can
            // arrive: the timeout follows the time it needed the last time.
            microphoneCapture.firstFrameTimeout = VoiceFirstFrameTimeout.forStartup(
                milliseconds: status.captureStatus?.lastStartupMs)
            try microphoneCapture.start(onBuffer: { [weak self] buffer in
                self?.microphoneBridge?.append(buffer)
            }, onLevel: { _ in }, onError: { error in
                appLog.error("microphone: \(String(describing: error), privacy: .public)")
            })
            appLog.info("microphone: pushing the audio of the remote")
        } catch {
            appLog.error("microphone: \(String(describing: error), privacy: .public)")
            // The session never began: the capture must not be held for it.
            endVoiceSession()
        }
    }

    /// Stops pushing the audio of the remote.
    private func stopRemoteMicrophone() {
        // The voice session is over before anything else: the capture stays
        // on for a moment, so the last frames of the stream still arrive.
        endVoiceSession()
        source?.suppressEnableWrites = false
        reportSource?.suppressEnableWrites = false
        guard microphoneCapture.isRunning || microphoneBridge?.isRunning == true else { return }
        microphoneCapture.stop()
        microphoneBridge?.stop()
        // What the plug-in did with this run: frames it had to drop, audio it
        // skipped because nobody was reading, and what it still holds.
        if let microphone = virtualMicrophone, let statistics = try? microphone.statistics() {
            appLog.info("microphone statistics: pushed=\(statistics.pushedFrames, privacy: .public) dropped=\(statistics.droppedFrames, privacy: .public) read=\(statistics.readFrames, privacy: .public) underrun=\(statistics.underrunFrames, privacy: .public)/\(statistics.underrunCount, privacy: .public) staleSkipped=\(statistics.staleSkippedFrames, privacy: .public) buffered=\(statistics.bufferedFrames, privacy: .public) rate=\(statistics.nominalSampleRate, privacy: .public)")
        }
        appLog.info("microphone: voice frames that never arrived=\(self.microphoneCapture.lostVoiceFrames, privacy: .public)")
        appLog.info("microphone: stopped")
    }

    /// Throws the virtual microphone away and builds it again.
    ///
    /// Installing the plug-in restarts coreaudiod, and every device id the
    /// audio server hands out changes with it.  The objects this app holds
    /// were built on the old id, so they keep writing to a device that is
    /// gone until they are rebuilt.
    private func rebuildRemoteMicrophone() {
        let wasRunning = microphoneBridge?.isRunning == true
        if wasRunning { stopRemoteMicrophone() }
        microphoneBridge = nil
        virtualMicrophone = nil
        VirtualMicrophone.invalidateIsInstalledCache()
        guard VirtualMicrophone.isInstalled() else {
            appLog.info("microphone: rebuilt, but the plug-in is not installed")
            return
        }
        do {
            let (microphone, bridge) = try makeMicrophoneBridge()
            virtualMicrophone = microphone
            microphoneBridge = bridge
            appLog.info("microphone: rebuilt on the device id coreaudiod uses now")
            if wasRunning { startRemoteMicrophone() }
        } catch {
            appLog.error("microphone: could not rebuild: \(String(describing: error), privacy: .public)")
        }
    }

    /// Feeds one edge of a button that drives the Typeless application.
    private func handleTypeless(pressed: Bool, at time: TimeInterval) {
        applyTypeless(typelessShortcut.handle(pressed ? .press(at: time) : .release(at: time)))
    }

    /// Lets the Typeless interaction run without another edge of its button:
    /// the window that decides the mode, and the hold that turns a press into
    /// speaking.
    private func tickTypelessShortcut() {
        applyTypeless(typelessShortcut.handle(.tick(at: ProcessInfo.processInfo.systemUptime)))
    }

    private func applyTypeless(_ effects: [TypelessShortcutController.Effect]) {
        for effect in effects {
            switch effect {
            case let .invoke(mode):
                typelessHint.show(mode.title)
                postTypeless(TypelessShortcut.pressEvents(for: mode) + TypelessShortcut.releaseEvents(for: mode),
                             "pressed the shortcut of \(mode.title)")
            case .captureBegan:
                startRemoteMicrophone()
            case .captureEnded:
                stopRemoteMicrophone()
            case .commit:
                postTypeless(TypelessShortcut.finishEvents(),
                             "pressed the main shortcut to finish")
            }
        }
    }

    private func postTypeless(_ events: [CGEvent], _ what: String) {
        inputGuard.noteInjection(at: ProcessInfo.processInfo.systemUptime)
        for event in events { event.post(tap: CGEventTapLocation.cghidEventTap) }
        appLog.info("typeless: \(what, privacy: .public)")
    }

    /// Drives the Typeless interaction and keeps the overlay in step with it.
    private func tickTypeless() {
        // A @Published property announces every assignment, the same value
        // included: assigning it twenty times a second invalidated whatever
        // observes the session twenty times a second.
        let showsSpectrum = typelessSettings.settings.showsSpectrum
        if typeless.showsSpectrum != showsSpectrum { typeless.showsSpectrum = showsSpectrum }
        typeless.tick(at: ProcessInfo.processInfo.systemUptime)
        typelessOverlay.sync()
    }

    /// Fires the gestures that are due without another edge of their button:
    /// the long presses whose threshold has passed while the button is still
    /// held, and the clicks and double clicks whose debounce window passed
    /// without the next press.
    private func fireDueGestures() {
        let due = gestures.fireDue(at: ProcessInfo.processInfo.systemUptime)
        for entry in due {
            // The press hold of the touch surface owns the confirm button
            // while it is locked or timing a press.
            if entry.button == .select, pressHold.ownsButton { continue }
            let mapping = profiles.resolve(mappings.mapping(for: entry.button),
                                           for: entry.button,
                                           bundleID: activeBundleID)
            perform(entry.gesture, mapping: mapping, button: entry.button)
        }
    }

    /// The delivery of the reference runs on its own queue and posts the
    /// movement it computed; the pointer itself is moved on the main actor,
    /// the way CursorController.moveCursor dispatches its work.
    private func configureOriginalPointer() {
        // The delivery runs on its own serial queue and posts from there, the
        // way CursorController.moveCursor dispatches its work to a queue of
        // its own.
        let driver = cursorDriver
        driver.onLog = { line in appLog.info("\(line, privacy: .public)") }
        originalPointer.onDiagnostic = { line in appLog.info("\(line, privacy: .public)") }
        originalPointer.delivery.onMove = { [weak driver] dx, dy, at, gain in
            driver?.deliver(dx: dx, dy: dy, at: at, dragging: gain.draggingButton,
                            interpolationSteps: gain.interpolationSteps)
        }
    }

    /// The pointer is suppressed: forget it and drop what the delivery of the
    /// original still holds.
    private func resetPointer() {
        pointer.reset()
        originalPointer.cancel()
    }

    /// One frame for the pointer pipeline of the reference.
    ///
    /// The reference filters the contacts by their state byte before it looks
    /// at them: a frame whose contacts are all dropped is the lift of the
    /// finger.  The pointer follows that rule strictly; the other subsystems
    /// of this app do not filter by the contact state any more.
    private func feedOriginalPointer(_ frame: TouchFrame, at timestamp: TimeInterval) {
        guard pointerSettings.settings.isEnabled else {
            originalPointer.cancel()
            return
        }
        let settings = originalSettings.settings
        // The slider of the settings window writes this key; reading it per
        // frame keeps the pointer in step with the slider while a gesture
        // is running.
        originalPointer.delivery.interpolationSteps = PointerInterpolationStorage.load().clampedSteps
        originalPointer.deadzone = settings.deadzone
        originalPointer.response = settings.response
        originalPointer.delivery.setGain(OriginalPointerGain(
            curve: settings.curve,
            speed: originalTiers.settings.tier.speed,
            sensitivity: settings.sensitivity,
            isDragLockActive: dragLock.isActive,
            invertX: pointerSettings.settings.invertHorizontal,
            invertY: pointerSettings.settings.invertVertical,
            draggingButton: dragLock.mouseButton ?? (surfaceDrag ? .left : nil),
            interpolationSteps: originalPointer.delivery.interpolationSteps))
        if frame.isPressed != originalSuppression.isTouchSurfacePressed {
            // updateA1962PhysicalPress passes false: the press of the surface
            // does not suppress the pointer on the A1962.
            originalSuppression.setTouchSurfacePressed(frame.isPressed,
                                                       suppressesPointerMovement: false,
                                                       at: timestamp)
        }
        originalSuppression.postClickFreezeDuration = settings.postClickFreeze
        originalPointer.delivery.setSuppression(originalSuppression)

        guard let contact = TouchContactFilter(rule: .strict).firstKept(frame.contacts) else {
            originalPointer.finish()
            return
        }
        // The reference has no axis swap: the two axes of the report are the
        // two axes of the screen, and only the two invert switches flip them.
        let position = CGPoint(x: contact.horizontal, y: contact.vertical)
        originalPointer.process(OriginalPointerPipeline.Frame(position: position,
                                                             pressure: contact.pressure,
                                                             state: contact.state),
                                at: timestamp)
    }

    /// Moves the pointer with the finger on the touch surface.
    ///
    /// The finger does not have to press the surface: the position is
    /// reported either way and the press state (bit 7 of the state byte)
    /// is only used to show it in the panel.
    private func handleTouch(_ raw: TouchFrame,
                             route: RemoteStatus.TouchRoute,
                             timestamp: TimeInterval,
                             hasLiftFrames: Bool) {
        // MultitouchSupport reports the lift of the finger as a frame without
        // a contact; the capture does not - its stream simply stops, so a
        // contact that goes quiet has to be decided by the tap detector.
        tapDetector.hasLiftFrames = hasLiftFrames
        // The same frame can arrive through both routes.  The HID route is the
        // one the reference uses and the one with the least latency, so it wins
        // whenever it is delivering; the capture only fills in while the HID
        // route is silent.  Following whichever route arrived first made the
        // capture win every time, and the pointer stutters on it.
        let kind: TouchRouteKind = route == .hci ? .capture : .hid
        // The capture is the fallback for a remote whose vendor collection is
        // gone.  While MultitouchSupport is attached it is the authoritative
        // route, and it drops the contact the surface keeps reporting after
        // the finger has left by itself.  The capture has no way of telling
        // that contact from a finger and reports it at the far corner of the
        // surface, so following the capture here moved the pointer to that
        // corner every time the MultitouchSupport route was silent for longer
        // than the preference window.  A light touch does that all the time -
        // its frames below the pressure of a finger are dropped - and the
        // pointer jumped to the corner and back.
        if kind == .capture, multitouchSource != nil { return }
        guard routeArbiter.accepts(kind, at: timestamp) else { return }

        // The contact filter of the reference: a contact whose state byte is
        // too low is not a finger, and a frame that carries none says that
        // the finger is gone.
        // A frame without a contact is the finger leaving the surface: the
        // touch ends.  The contacts are not filtered by their state here;
        // that rule belongs to the pointer pipeline.
        if raw.contacts.isEmpty {
            handleTouchEnd(timestamp: timestamp)
            return
        }
        let frame = raw

        // A route that reports the lift knows whether the finger is still
        // down; a route that does not can only guess from the pause.
        let gap = timestamp - lastTouchFrameTime
        let continues = hasLiftFrames
            ? !sawLiftSinceLastContact
            : gap <= pointerSettings.settings.clampedGestureTimeout
        if continues, gap > pointerSettings.settings.clampedGestureTimeout {
            bridgedGaps += 1
        }
        // This frame carries a contact, so from now on no lift has been seen
        // since the contact before it.
        sawLiftSinceLastContact = false

        currentContact = frame.primary
        gapStatistics.note(frameAt: timestamp,
                           hasContact: frame.primary != nil,
                           gestureTimeout: pointerSettings.settings.clampedGestureTimeout)
        if gapStatistics.isFull, let summary = gapStatistics.take() {
            let line = String(format: "touch gaps: n=%d p50=%.1fms p95=%.1fms p99=%.1fms max=%.1fms "
                              + "splits=%d lifts=%d jumpsTotal=%d bridged=%d",
                              summary.count, summary.median * 1000, summary.p95 * 1000,
                              summary.p99 * 1000, summary.maximum * 1000, summary.splits,
                              summary.lifts, self.pointer.droppedJumps, self.bridgedGaps)
            appLog.info("\(line, privacy: .public)")
        }

        touchFrameCount += 1
        if touchFrameCount % 30 == 1 {
            let point = frame.primary.map {
                String(format: "(%.3f, %.3f) state=%d size=%d/%d", $0.horizontal, $0.vertical, Int($0.state), Int($0.size1), Int($0.size2))
            } ?? "-"
            let rawStates = raw.contacts.map { String(format: "state=%d", Int($0.state)) }.joined(separator: ",")
            appLog.info("touch route=\(route.rawValue, privacy: .public) #\(self.touchFrameCount) contacts=\(frame.contacts.count) pressed=\(frame.isPressed) at \(point, privacy: .public) raw=[\(rawStates, privacy: .public)]")
        }

        // A press that started in a top corner belongs to that corner: the
        // surface neither moves the pointer nor drags for it.  The scroll
        // bands and the swipes are stopped as well, so nothing the contact
        // had started can still fire when it ends.
        if cornerPress != nil {
            resetScrollAccumulator()
            tapDetector.claim()
            holdDetector.claim()
            tapSequence.reset()
            edgeScroll.reset()
            topScroll.reset()
            regionArbiter.reset()
            cancelScrollGesture()
            if momentumDriver.isRunning { endMomentum() }
            lastTouchFrameTime = timestamp
            status.note(touch: frame, route: route)
            // The corner owns the surface while its press is down: the pointer
            // stays where it is.  The reference lets the pointer keep following
            // the contact here - updateA1962PhysicalPress never
            // writes pointerMovementSuppressed - but a finger that rests in a
            // corner to press select must not drag the pointer off its target.
            resetPointer()
            return
        }

        // The first frame of a contact decides whether a top corner owns it.
        //
        // The corner owns a contact that starts in it, the way it always did:
        // the contact the surface keeps reporting after the finger has gone
        // used to sit in the top right corner and froze the pointer there, and
        // that one is now dropped by the pressure threshold of the touch
        // source instead.
        if !continues, timestamp - lastTouchFrameTime > pointerSettings.settings.clampedGestureTimeout {
            cornerOwnsContact = false
            // A corner without an action does not take the contact over
            // either: the finger there is an ordinary one.
            if let contact = frame.primary,
               cornerSettings.settings.owningCorner(for: contact) != nil {
                cornerOwnsContact = true
                appLog.info("contact start in a top corner: the corner owns this contact")
            }
        }
        // A contact a corner owns is a place to rest a finger until select is
        // pressed: no pointer, no tap and no hold.  The strip and the side
        // bands still see it, though - the corner needs the select button and
        // a scroll needs a movement along an axis, so the two do not use the
        // same thing.  Pressing select resets everything (the branch above).
        if cornerOwnsContact {
            tapDetector.claim()
            holdDetector.claim()
            tapSequence.reset()
            if momentumDriver.isRunning { endMomentum() }
            edgeScroll.settings = pointerSettings.settings
            topScroll.speed = topScrollSettings.settings.clampedSpeed
            topScroll.swipeSpeed = topScrollSettings.settings.clampedSwipeSpeed
            // While the finger rests in the corner it is waiting for the press,
            // so neither band may scroll: a contact that has not left the
            // corner yet owns nothing, and the region is not decided until it
            // does.  The bands keep their whole length - the scroll starts as
            // soon as the finger leaves the corner.
            let stillInCorner = frame.primary.flatMap { cornerSettings.settings.owningCorner(for: $0) } != nil
            if stillInCorner {
                regionArbiter.reset()
                edgeScroll.reset()
                topScroll.reset()
                resetScrollAccumulator()
                endScrollGesture()
                // A contact that started in a corner does not move the pointer:
                // the finger rests there until select is pressed, and the
                // pointer has to stay on what the corner's action is aimed at.
                resetPointer()
            } else {
                let cornerRegion = regionArbiter.feed(frame,
                                                      at: timestamp,
                                                      stripWidth: edgeScrollTopWidth.settings.clampedTopWidth,
                                                      sideEdgeDistance: pointerSettings.settings.clampedRingEdgeDistance,
                                                      stripEnabled: topScrollSettings.settings.isEnabled,
                                                      continues: continues)
                if cornerRegion == .strip {
                    edgeScroll.reset()
                    if let dx = topScroll.scroll(for: frame, at: timestamp, settings: pointerSettings.settings,
                                                 continues: continues) {
                        let whole = scrollAccumulator.take(dx: dx, dy: 0)
                        postScroll(dx: whole.dx, dy: 0, at: timestamp)
                    }
                    if let direction = topScroll.takeSwipe() { fireTopSwipe(direction) }
                } else if cornerRegion == .side {
                    topScroll.reset()
                    if let movement = edgeScroll.update(for: frame, at: timestamp,
                                                          continues: continues).delta {
                        let whole = scrollAccumulator.take(dx: movement.dx, dy: movement.dy)
                        postScroll(dx: whole.dx, dy: whole.dy, at: timestamp)
                    }
                } else {
                    edgeScroll.reset()
                    topScroll.reset()
                    resetScrollAccumulator()
                    endScrollGesture()
                    feedOriginalPointer(frame, at: timestamp)
                }
            }
            lastTouchFrameTime = timestamp
            status.note(touch: frame, route: route)
            if calibrationWindow != nil, let contact = frame.primary {
                calibration.feed(x: contact.horizontal, y: contact.vertical)
            }
            return
        }

        // Diagnostic: the first frame of a contact decides which band owns it,
        // so a misfire shows up as a start outside every band.
        if pointerSettings.settings.edgeScrollEnabled,
           !continues,
           timestamp - lastTouchFrameTime > pointerSettings.settings.clampedGestureTimeout,
           let contact = frame.primary {
            let band = edgeScroll.band(horizontal: contact.horizontal, vertical: contact.vertical)
            appLog.info("contact start at (\(contact.horizontal, privacy: .public), \(contact.vertical, privacy: .public)) band=\(band?.rawValue ?? "none", privacy: .public)")
        }
        lastTouchFrameTime = timestamp
        // The strip at the top and the two side bands overlap at the top
        // corners, so the first movement that is clearly horizontal or clearly
        // vertical decides which region owns the contact; a movement along the
        // axis no region of the contact wants belongs to the pointer.
        let region = regionArbiter.feed(frame,
                                        at: timestamp,
                                        stripWidth: edgeScrollTopWidth.settings.clampedTopWidth,
                                        sideEdgeDistance: pointerSettings.settings.clampedRingEdgeDistance,
                                        stripEnabled: topScrollSettings.settings.isEnabled,
                                        continues: continues)
        // A contact that starts in a region never taps: a finger that rests
        // there must not click.
        if regionArbiter.startsInRegion {
            tapDetector.claim()
            holdDetector.claim()
        }
        tapDetector.isEnabled = tapSettings.settings.isEnabled
        // A contact that arrives before the tick fired the previous one
        // flushes it: a double tap must not lose its first click.
        _ = tapDetector.feed(frame, at: timestamp)
        holdDetector.isEnabled = true
        holdDetector.configuration.holdDuration = holdSettings.settings.clampedHoldDuration
        if holdDetector.feed(frame, at: timestamp, continues: continues) { fireHold() }
        let tuning = tuningSettings.settings
        if pointerSettings.settings.gestureTimeout != tuning.gestureTimeout {
            pointerSettings.settings.gestureTimeout = tuning.gestureTimeout
        }
        edgeScroll.settings = pointerSettings.settings
        topScroll.speed = topScrollSettings.settings.clampedSpeed
        topScroll.swipeSpeed = topScrollSettings.settings.clampedSwipeSpeed
        status.note(touch: frame, route: route)
        if calibrationWindow != nil, let contact = frame.primary {
            calibration.feed(x: contact.horizontal, y: contact.vertical)
        }
        if dragLock.mouseButton != nil || surfaceDrag {
            // A drag owns the surface: the pointer moves as a drag, the edge
            // band does not scroll and a resting finger must not click.
            resetScrollAccumulator()
            tapDetector.claim()
            holdDetector.claim()
            // A scroll in the strip or a band cannot go on under a drag.
            topScroll.reset()
            regionArbiter.reset()
            cancelScrollGesture()
            feedOriginalPointer(frame, at: timestamp)
            return
        }
        switch region {
        case .strip:
            // The strip scrolls horizontally; the pointer and the bands stay
            // out of this contact.
            resetPointer()
            edgeScroll.reset()
            if momentumDriver.isRunning { endMomentum() }
            if let dx = topScroll.scroll(for: frame, at: timestamp, settings: pointerSettings.settings,
                                         continues: continues) {
                // A frame that moves less than a pixel would move nothing at
                // all in the application in front; the remainder goes into the
                // next frame.
                let whole = scrollAccumulator.take(dx: dx, dy: 0)
                postScroll(dx: whole.dx, dy: 0, at: timestamp)
                scrollFrameCount += 1
                if scrollFrameCount % 30 == 1 {
                    appLog.info("top scroll #\(self.scrollFrameCount, privacy: .public) dx=\(whole.dx, privacy: .public)")
                }
            }
            if let direction = topScroll.takeSwipe() { fireTopSwipe(direction) }
        case .side:
            let scroll = edgeScroll.update(for: frame, at: timestamp, continues: continues)
            if let movement = scroll.delta {
                // The band owns the finger: the pointer must not keep a stale
                // position, or it would jump when the finger leaves the band.
                resetPointer()
                // A finger that scrolls again takes over from the inertia.
                if momentumDriver.isRunning { endMomentum() }
                momentumDriver.record(dx: movement.dx, dy: movement.dy, at: timestamp)
                lastScrollTime = timestamp
                let whole = scrollAccumulator.take(dx: movement.dx, dy: movement.dy)
                postScroll(dx: whole.dx, dy: whole.dy, at: timestamp)
                scrollFrameCount += 1
                if scrollFrameCount % 30 == 1 {
                    appLog.info("scroll #\(self.scrollFrameCount, privacy: .public) dx=\(movement.dx, privacy: .public) dy=\(movement.dy, privacy: .public)")
                }
            } else {
                resetPointer()
                if !scroll.inBand {
                    resetScrollAccumulator()
                    endScrollGesture()
                }
                if momentumSettings.settings.isEnabled, !scroll.inBand,
                   momentumDriver.begin(at: timestamp) {
                    // The finger left the band while it was still moving.
                    startMomentum()
                }
            }
        case .undecided, .none:
            // No region owns the contact - or the finger has not moved along
            // an axis yet: the pointer moves as usual.  A scroll that was
            // going on ends here.
            endScrollGesture()
            feedOriginalPointer(frame, at: timestamp)
        }
    }

    /// The bounds of every active display, in the coordinates of the events.
    private static func activeDisplayBounds() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map { CGDisplayBounds($0) }
    }

    /// CursorController.displayBounds(containing:): the display
    /// whose bounds - grown by one point, the way the reference grows them
    /// before it tests the point - contain the point.
    private static func displayBounds(containing point: CGPoint) -> CGRect? {
        activeDisplayBounds().first { $0.insetBy(dx: -1, dy: -1).contains(point) }
    }

    /// Moves the pointer the way the closure of CursorController.moveCursor
    /// does.
    ///
    /// Five rules the movement of the delivery runs into here:
    ///
    ///   1. the base is the position this app posted last while that position
    ///      is younger than 0.25 seconds, and the position of the system only
    ///      when the cache is unusable or stale;
    ///   2. a movement smaller than 0.75 points is raised to 0.75 while the
    ///      pointer is inside a display;
    /// Presses or releases a mouse button.
    ///
    /// Returns what the press had to do about the application under the
    /// pointer, so a caller that posts a whole pair can deliver the click a
    /// second time when the first one was swallowed to activate the window.
    @discardableResult
    private func click(_ button: MouseButton,
                       pressed: Bool,
                       clickCount: Int = 1,
                       freezesPointer: Bool = true) -> InputInjector.ActivationOutcome? {
        // The reference watches the clicks the system reports and keeps the
        // pointer still for 0.09 seconds after one; the clicks this app posts
        // are seen by that watch as well.  A press that begins a drag must not
        // freeze anything: the finger is about to move.
        if pressed, freezesPointer {
            originalSuppression.noteClick(at: ProcessInfo.processInfo.systemUptime)
            // The delivery keeps a copy of the suppression that only a touch frame
            // refreshes, so the freeze after a click has to be handed over here -
            // no frame arrives between the press and the release.
            originalPointer.delivery.setSuppression(originalSuppression)
        }
        let target = InputInjector.pointerLocation()
        // A press of an earlier click whose release never came keeps the button
        // down in the state of the system: the press that follows is a press
        // on a button that is already down and its release only ends the stale
        // one, so a click does nothing until a real click has cleared it.
        // Nothing is done while this app holds the button itself - a drag lock
        // or a mapped button that is still down.
        if pressed, !holdsMouseButton(button) {
            injector.releaseStalePress(of: button, at: target)
        }
        // A modifier this app left down would turn this into a modified click:
        // a Command click does not bring a window to the front, so the click
        // looks dead.  A modifier the app holds on purpose - a button mapped
        // to one that is down right now - is left alone.
        if pressed, !holdsModifier() {
            injector.releaseStuckModifiers()
        }
        // Where the click lands, how many clicks it counts as, which
        // application is in front and which buttons the system believes to be
        // down: a click that reaches the window behind shows up here as a
        // position that is not over ours, and a click that was swallowed
        // leaves the state of the system untouched.  Both edges are written,
        // so a pair that lost its release can be told from one that never
        // left the app.
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
        let pointer = InputInjector.pointerLocation()
        let line = String(format: "click %@ %@ count=%d at (%.1f,%.1f) pointer (%.1f,%.1f) front=%@ sysDown=%@ flags=%@",
                          button.rawValue, pressed ? "down" : "up", clickCount, target.x, target.y,
                          pointer.x, pointer.y, front, InputInjector.systemButtonsDown(),
                          InputInjector.systemModifiersDown())
        appLog.info("\(line, privacy: .public)")
        return injector.click(button, pressed: pressed, clickCount: clickCount)
    }

    /// Whether this app holds a mouse button down right now.
    private func holdsMouseButton(_ button: MouseButton) -> Bool {
        if dragLock.mouseButton == button { return true }
        if surfaceDrag, button == .left { return true }
        if pendingMappedClicks[button] != nil { return true }
        let action = RemoteAction.mouse(button)
        return heldActions.values.contains { $0.contains(action) }
    }

    /// Whether this app holds a modifier down right now.
    private func holdsModifier() -> Bool {
        for actions in heldActions.values {
            for action in actions {
                switch action {
                case .modifierKeys: return true
                case let .key(_, modifier) where modifier != nil: return true
                case let .shortcut(_, modifiers) where !modifiers.isEmpty: return true
                default: break
                }
            }
        }
        return false
    }

    /// How long a click that was swallowed to activate a window is followed
    /// by the one that delivers it.
    static let swallowedClickDelay: TimeInterval = 0.15

    /// Presses and releases a mouse button, and delivers the click a second
    /// time when the first one was swallowed to activate the window.
    ///
    /// macOS activates a window of an application that is not in front with
    /// the first click and does not deliver it; a Command click is delivered
    /// without activating, which is why holding Command made a click work.
    /// The press says whether the activation took; when it did not, the
    /// window is in front after the first pair and a second one delivers what
    /// the user asked for.
    private func clickPair(_ button: MouseButton, clickCount: Int) {
        let outcome = click(button, pressed: true, clickCount: clickCount)
        Thread.sleep(forTimeInterval: InputInjector.clickPairGap)
        click(button, pressed: false, clickCount: clickCount)
        guard let outcome, outcome.decision == .activate, !outcome.reachedFront,
              let pid = outcome.pid else { return }
        Thread.sleep(forTimeInterval: Self.swallowedClickDelay)
        guard InputInjector.isFrontmost(pid) else { return }
        appLog.info("the first click was swallowed to activate \(outcome.bundleID ?? "the window", privacy: .public), a second one delivers it")
        click(button, pressed: true, clickCount: clickCount)
        Thread.sleep(forTimeInterval: InputInjector.clickPairGap)
        click(button, pressed: false, clickCount: clickCount)
    }


    // MARK: - Menu bar

    @objc private func togglePanel() {
        if let panel, panel.isVisible {
            panel.orderOut(nil)
            return
        }
        installClickMonitor()
        let panel = self.panel ?? makePanel()
        self.panel = panel
        positionPanel()
        panel.makeKeyAndOrderFront(nil)
    }

    private func makePanel() -> NSPanel {
        let root = StatusPanelView(openSettings: { [weak self] in
            self?.panel?.orderOut(nil)
            self?.openSettings()
        }, openPermissions: { [weak self] in
            self?.panel?.orderOut(nil)
            self?.openSettingsWindow(tab: .permissions)
        })
        .environmentObject(status)
        .environmentObject(mappings)
        .environmentObject(pointerSettings)
        .environmentObject(nowPlaying)
        let hosting = NSHostingView(rootView: root)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 420),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.contentView = hosting
        panel.setContentSize(NSSize(width: 320, height: hosting.fittingSize.height))
        return panel
    }

    private func positionPanel() {
        guard let panel, let button = statusItem?.button else { return }
        let size = panel.frame.size
        let frame = button.window?.frame ?? .zero
        let x = frame.maxX - size.width
        let y = frame.minY - size.height - 6
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        // The logo is the icon now.  The `tv` symbol only comes back when the
        // bundle carries no logo, and the tint still colours that fallback.
        button.image = Self.menuBarIcon()
        button.contentTintColor = status.isConnected ? .controlAccentColor : .tertiaryLabelColor
    }

    // MARK: - Presence

    /// Whether the app is in the Dock with a main window, or a menu bar item
    /// only.  The switch in the settings takes effect at once.
    private func applyPresence() {
        let showsInDock = presence.settings.showsInDock
        // Called from a timer: everything below is skipped unless the switch
        // really changed.
        guard appliedShowsInDock != showsInDock else { return }
        appliedShowsInDock = showsInDock
        let wanted: NSApplication.ActivationPolicy = showsInDock ? .regular : .accessory
        guard NSApp.activationPolicy() != wanted else { return }
        NSApp.setActivationPolicy(wanted)
        appLog.info("presence: showsInDock=\(self.presence.settings.showsInDock, privacy: .public)")
        if wanted == .regular {
            installMainMenu()
            if settingsWindow == nil { openSettings() }
        }
    }

    /// The menu of a regular app: without one the menu bar shows nothing
    /// useful once the app is in the Dock.
    private func installMainMenu() {
        guard NSApp.mainMenu == nil else { return }
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L("关于 mac-sir"),
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                        keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("退出 mac-sir"),
                        action: #selector(NSApplication.terminate(_:)),
                        keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: L("窗口"))
        let main = windowMenu.addItem(withTitle: L("主窗口"), action: #selector(openSettings), keyEquivalent: "0")
        main.target = self
        windowMenu.addItem(.separator())
        // The two standard items every Mac app has.  They were missing:
        // AppKit only adds "Close All" to a windows menu, so ⌘M did nothing
        // even though the settings window can be miniaturized.  No target:
        // the action goes down the responder chain to the key window.
        windowMenu.addItem(withTitle: L("最小化"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: L("缩放"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: L("关闭"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    /// Clicking the icon in the Dock brings the main window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { openSettings() }
        return true
    }

    /// Closing the main window leaves the app running: the remote keeps
    /// working from the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // MARK: - Settings window

    @objc private func openSettings() {
        openSettingsWindow(tab: .dashboard)
    }

    private func openSettingsWindow(tab: SettingsView.Tab) {
        if let settingsWindow, settingsTab == tab {
            NSApp.activate(ignoringOtherApps: true)
            settingsWindow.makeKeyAndOrderFront(nil)
            return
        }
        // A window that is already open on another page is replaced, so a
        // verification launch argument really shows the page it names.
        settingsWindow?.orderOut(nil)
        settingsWindow = nil
        settingsTab = tab
        let root = SettingsView(initialTab: tab)
            .environmentObject(status)
            .environmentObject(mappings)
            .environmentObject(pointerSettings)
            .environmentObject(originalSettings)
            .environmentObject(originalTiers)
            .environmentObject(profiles)
            .environmentObject(remoteKeepAwake)
            .environmentObject(actions)
            .environmentObject(typelessSettings)
            .environmentObject(momentumSettings)
            .environmentObject(accelerationSettings)
            .environmentObject(tuningSettings)
            .environmentObject(batterySettings)
            .environmentObject(devicePreference)
            .environmentObject(tapSettings)
            .environmentObject(holdSettings)
            .environmentObject(pressHoldSettings)
            .environmentObject(edgeScrollTopWidth)
            .environmentObject(topScrollSettings)
            .environmentObject(scrollPhaseSettings)
            .environmentObject(confinement)
            .environmentObject(presence)
            .environmentObject(voiceLevel)
            .environmentObject(injectionSettings)
            .environmentObject(islandSettings)
            .environmentObject(buttonGestureSettings)
            .environmentObject(cornerSettings)
        let hosting = NSHostingView(rootView: root)
        // The dashboard wants room - its cards sit two per row beside the rail -
        // and so does the mapping table, which puts the tap mapping and the
        // long press and double click rows side by side.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 780),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered,
                              defer: false)
        // The window is kept in a property, so AppKit must not release
        // it when the user closes it: the next open would then read a
        // dangling pointer and crash in objc_retain.
        window.isReleasedWhenClosed = false
        window.title = "mac-sir"
        // The glass look: the content paints its own background and runs
        // under a transparent title bar.  The window itself stays opaque -
        // a non opaque window makes the compositor blend the whole window
        // with the desktop on every frame it changes.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = NSColor(Glass.base)
        window.isOpaque = true
        // The window keeps its height: the content scrolls under a top bar that
        // does not move, and a page shorter than the window leaves the space
        // below it empty.
        window.contentMinSize = NSSize(width: 1120, height: 780)
        window.contentMaxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: 780)
        window.contentView = hosting
        centerOnPointerScreen(window)
        settingsWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Puts a window in the middle of the screen the pointer is on.
    ///
    /// NSWindow.center() centres on the screen the window happens to be on,
    /// which on a desk with two screens can be the other one - the window then
    /// opens where nobody is looking.
    private func centerOnPointerScreen(_ window: NSWindow) {
        let point = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main else {
            window.center()
            return
        }
        let visible = screen.visibleFrame
        let size = window.frame.size
        window.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2,
                                      y: visible.midY - size.height / 2))
    }

    /// Opens the button detection wizard.
    @objc private func openLearn() {
        if let learnWindow {
            NSApp.activate(ignoringOtherApps: true)
            learnWindow.makeKeyAndOrderFront(nil)
            return
        }
        let root = ButtonLearnView(model: learn) { [weak self] in
            self?.learnWindow?.orderOut(nil)
            self?.learnWindow = nil
        }
        let hosting = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 540),
                              styleMask: [.titled, .closable],
                              backing: .buffered,
                              defer: false)
        // The window is kept in a property, so AppKit must not release
        // it when the user closes it: the next open would then read a
        // dangling pointer and crash in objc_retain.
        window.isReleasedWhenClosed = false
        window.title = L("按键检测")
        window.contentView = hosting
        centerOnPointerScreen(window)
        learnWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Opens the list of configuration backups.
    @objc private func openBackups() {
        if let backupWindow {
            NSApp.activate(ignoringOtherApps: true)
            backupWindow.makeKeyAndOrderFront(nil)
            backups.refresh()
            return
        }
        let root = BackupListView(model: backups) { [weak self] in
            self?.backupWindow?.orderOut(nil)
            self?.backupWindow = nil
        }
        .environmentObject(mappings)
        .environmentObject(profiles)
        .environmentObject(pointerSettings)
        let hosting = NSHostingView(rootView: root)
        // Twelve rows need about 574 pt; at 420 the header and the caption
        // were clipped away once that many backups existed.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 720),
                              styleMask: [.titled, .closable],
                              backing: .buffered,
                              defer: false)
        // The window is kept in a property, so AppKit must not release
        // it when the user closes it: the next open would then read a
        // dangling pointer and crash in objc_retain.
        window.isReleasedWhenClosed = false
        window.title = L("配置备份")
        window.contentView = hosting
        centerOnPointerScreen(window)
        backupWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Opens the live HCI traffic of the capture daemon.
    @objc private func openHCIPanel() {
        if let hciPanelWindow {
            NSApp.activate(ignoringOtherApps: true)
            hciPanelWindow.makeKeyAndOrderFront(nil)
            // A window that was closed with its close button is on screen
            // again: it needs the capture.
            updateCaptureDemand()
            return
        }
        let root = HCIPanelView(model: hciPanel, actions: actions) { [weak self] in
            self?.hciPanelWindow?.orderOut(nil)
            self?.hciPanelWindow = nil
            // The panel is closed: the live packets are not wanted any more.
            self?.updateCaptureDemand()
        }
        let hosting = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 460),
                              styleMask: [.titled, .closable],
                              backing: .buffered,
                              defer: false)
        // The window is kept in a property, so AppKit must not release
        // it when the user closes it: the next open would then read a
        // dangling pointer and crash in objc_retain.
        window.isReleasedWhenClosed = false
        window.title = L("HCI 面板")
        window.contentView = hosting
        centerOnPointerScreen(window)
        hciPanelWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        // The panel shows the live packets, so it needs the capture.  The
        // demand is computed once the window is on screen: only then does it
        // count as open.
        updateCaptureDemand()
    }

    /// Opens the pointer calibration wizard.
    @objc private func openCalibration() {
        if let calibrationWindow {
            NSApp.activate(ignoringOtherApps: true)
            calibrationWindow.makeKeyAndOrderFront(nil)
            return
        }
        calibration.begin(allowedStep: Self.calibrationAllowedStep)
        calibration.onApply = { [weak self] result in
            guard let self else { return }
            var settings = self.pointerSettings.settings
            settings.swapAxes = result.swapAxes
            settings.invertHorizontal = result.invertHorizontal
            settings.invertVertical = result.invertVertical
            self.pointerSettings.settings = settings
        }
        let root = CalibrationView(session: calibration,
                                   allowedStep: Self.calibrationAllowedStep) { [weak self] in
            // The button of the wizard only orders the window out, and an
            // ordered out window does not close: the run has to end here
            // as well, or the session keeps the state of this run.
            self?.calibrationWindow?.orderOut(nil)
            self?.endCalibrationRun()
        }
        let hosting = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 300),
                              styleMask: [.titled, .closable],
                              backing: .buffered,
                              defer: false)
        // The window is kept in a property, so AppKit must not release
        // it when the user closes it: the next open would then read a
        // dangling pointer and crash in objc_retain.
        window.isReleasedWhenClosed = false
        window.title = L("指针校准")
        window.contentView = hosting
        centerOnPointerScreen(window)
        calibrationWindow = window
        // The red button of the window closes it without the button of
        // the wizard, so the run has to end with the window.
        if let observer = calibrationWindowObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        calibrationWindowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.endCalibrationRun()
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// The calibration window was closed: the run it collected is over.
    ///
    /// The window can be closed with the red button, which does not go
    /// through the button of the wizard: the session has to start over,
    /// or the next run would show the state of this one and the surface
    /// would keep feeding a run nobody watches.
    private func endCalibrationRun() {
        if let observer = calibrationWindowObserver {
            NotificationCenter.default.removeObserver(observer)
            calibrationWindowObserver = nil
        }
        calibrationWindow = nil
        calibration.begin(allowedStep: Self.calibrationAllowedStep)
    }

    /// Opens the first run guide.
    @objc private func openGuide() {
        if let guideWindow {
            NSApp.activate(ignoringOtherApps: true)
            guideWindow.makeKeyAndOrderFront(nil)
            return
        }
        let root = GuideView { [weak self] in
            self?.guideWindow?.orderOut(nil)
            self?.guideWindow = nil
        }
        let hosting = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 700),
                              styleMask: [.titled, .closable],
                              backing: .buffered,
                              defer: false)
        // The window is kept in a property, so AppKit must not release
        // it when the user closes it: the next open would then read a
        // dangling pointer and crash in objc_retain.
        window.isReleasedWhenClosed = false
        window.title = L("使用指南")
        window.contentView = hosting
        centerOnPointerScreen(window)
        guideWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Opens the release notes.
    @objc private func openReleaseNotes() {
        if let releaseNotesWindow {
            NSApp.activate(ignoringOtherApps: true)
            releaseNotesWindow.makeKeyAndOrderFront(nil)
            return
        }
        let root = ReleaseNotesView { [weak self] in
            self?.releaseNotesWindow?.orderOut(nil)
            self?.releaseNotesWindow = nil
        }
        let hosting = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 700),
                              styleMask: [.titled, .closable],
                              backing: .buffered,
                              defer: false)
        // The window is kept in a property, so AppKit must not release
        // it when the user closes it: the next open would then read a
        // dangling pointer and crash in objc_retain.
        window.isReleasedWhenClosed = false
        window.title = L("版本说明")
        window.contentView = hosting
        centerOnPointerScreen(window)
        releaseNotesWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
