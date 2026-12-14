import Foundation

/// The three modes the reference implementation selects with one, two or three
/// short presses of the Siri button: dictate, translate, ask anything.
public enum TypelessMode: String, Sendable, Equatable, CaseIterable {

    case dictate
    case translate
    case ask

    public var title: String {
        switch self {
        case .dictate: return L("口述")
        case .translate: return L("翻译")
        case .ask: return L("问任何问题")
        }
    }

    /// Whether this implementation can run the mode.
    public enum Availability: Equatable, Sendable {
        case available
        case unavailable(reason: String)
    }

    /// Dictation is implemented.  Translation would need the system
    /// translation framework and "ask anything" needs a cloud service, which
    /// is outside the scope of this project.
    public var availability: Availability {
        switch self {
        case .dictate:
            return .available
        case .translate:
            return .unavailable(reason: L("翻译需要系统翻译框架，这一版没有接"))
        case .ask:
            return .unavailable(reason: L("「问任何问题」需要云端服务，按范围不做"))
        }
    }
}

/// The interaction of the Typeless mode, as the reference describes it:
///
///   * one, two or three **short** presses of the Siri button select the mode
///     and start a session,
///   * **holding** the button captures audio,
///   * one more short press **finishes** the session and commits the text.
///
/// The controller is pure:  it takes press and release edges plus a clock and
/// returns the effects the application has to perform, so the whole
/// interaction can be tested without a remote, a microphone or a timer.
public struct TypelessController {

    public enum Phase: Equatable, Sendable {
        /// Nothing is going on.
        case idle
        /// Short presses are being counted.
        case counting(presses: Int)
        /// A mode is selected, waiting for the user to hold the button.
        case active(TypelessMode)
        /// The button is held and audio is captured.
        case listening(TypelessMode)
        /// The button was released, waiting for the press that finishes.
        case pendingFinish(TypelessMode)
    }

    public enum Event: Equatable, Sendable {
        case press(at: TimeInterval)
        case release(at: TimeInterval)
        case tick(at: TimeInterval)
    }

    public enum Reason: Equatable, Sendable {
        case timedOut
        case userCancelled
        case heldTooLong
    }

    public enum Effect: Equatable, Sendable {
        /// The counted presses selected this mode.
        case modeSelected(TypelessMode)
        /// A session for the mode started; the overlay shows it.
        case sessionStarted(TypelessMode)
        /// Audio has to be captured from now on.
        case captureBegan(TypelessMode)
        /// Capture has to stop; the text so far is kept for the commit.
        case captureEnded(TypelessMode)
        /// The session is over and the text has to be inserted.
        case commit(TypelessMode)
        /// The session ended without a result.
        case cancelled(Reason)
    }

    public struct Configuration: Sendable, Equatable {

        /// How long the controller waits for the next short press.
        public var countingWindow: TimeInterval
        /// How long a press has to last to count as "hold to speak".
        public var holdThreshold: TimeInterval
        /// How long a started session waits for the user to speak.
        public var idleTimeout: TimeInterval
        /// How long a released session waits for the finishing press.
        public var finishTimeout: TimeInterval
        /// A stuck button must not keep the microphone open forever.
        public var maximumHold: TimeInterval

        public init(countingWindow: TimeInterval = 0.45,
                    holdThreshold: TimeInterval = 0.35,
                    idleTimeout: TimeInterval = 10,
                    finishTimeout: TimeInterval = 10,
                    maximumHold: TimeInterval = 120) {
            self.countingWindow = countingWindow
            self.holdThreshold = holdThreshold
            self.idleTimeout = idleTimeout
            self.finishTimeout = finishTimeout
            self.maximumHold = maximumHold
        }
    }

    public private(set) var phase: Phase = .idle
    public var configuration: Configuration

    private var isDown = false
    private var downSince: TimeInterval = 0
    private var presses = 0
    private var countingDeadline: TimeInterval = 0
    private var phaseDeadline: TimeInterval = 0
    private var listeningSince: TimeInterval = 0

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// Whether a session is open, so the overlay belongs on screen.
    public var isSessionOpen: Bool {
        switch phase {
        case .idle, .counting: return false
        case .active, .listening, .pendingFinish: return true
        }
    }

    /// What the overlay says about the current phase.
    public var phaseTitle: String {
        switch phase {
        case .idle:
            return ""
        case .counting(let presses):
            return L("已按 %lld 次，继续按选择模式", presses)
        case .active(let mode):
            return L("%@已启动，请按住 Siri 说话", mode.title)
        case .listening(let mode):
            return L("%@：正在听…", mode.title)
        case .pendingFinish(let mode):
            return L("%@：等待单击 Siri 结束", mode.title)
        }
    }

    /// The mode a number of short presses stands for.
    public static func mode(for presses: Int) -> TypelessMode {
        switch presses {
        case ..<2: return .dictate
        case 2: return .translate
        default: return .ask
        }
    }

    public mutating func handle(_ event: Event) -> [Effect] {
        var effects: [Effect] = []

        switch event {
        case let .press(at: time):
            // A repeated press edge while the button is down is not a press.
            guard !isDown else { return [] }
            isDown = true
            downSince = time

            switch phase {
            case .idle:
                presses = 1
                phase = .counting(presses: 1)
                countingDeadline = time + configuration.countingWindow
            case .counting:
                // Three presses are the last mode; a fourth changes nothing.
                presses = min(presses + 1, 3)
                phase = .counting(presses: presses)
                countingDeadline = time + configuration.countingWindow
            case .active, .listening, .pendingFinish:
                // Decided by the duration of the press, on the next tick or
                // on the release.
                break
            }

        case let .release(at: time):
            guard isDown else { return [] }
            isDown = false
            let held = time - downSince

            switch phase {
            case .idle:
                break
            case .counting:
                // The hold is only detected on a tick.  A press that was
                // held past the threshold and released before the next tick
                // starts a session, but the capture it asks for opens and
                // closes again in the same step, so no audio is captured.
                if held >= configuration.holdThreshold {
                    let mode = Self.mode(for: presses)
                    phase = .pendingFinish(mode)
                    phaseDeadline = time + configuration.finishTimeout
                    effects.append(.modeSelected(mode))
                    effects.append(.sessionStarted(mode))
                    effects.append(.captureBegan(mode))
                    effects.append(.captureEnded(mode))
                }
            case .active(let mode):
                if held >= configuration.holdThreshold {
                    phase = .pendingFinish(mode)
                    phaseDeadline = time + configuration.finishTimeout
                    effects.append(.captureBegan(mode))
                    effects.append(.captureEnded(mode))
                } else {
                    // A short press while a session waits: choose again.
                    presses = 1
                    phase = .counting(presses: 1)
                    countingDeadline = time + configuration.countingWindow
                }
            case .listening(let mode):
                phase = .pendingFinish(mode)
                phaseDeadline = time + configuration.finishTimeout
                effects.append(.captureEnded(mode))
            case .pendingFinish(let mode):
                if held >= configuration.holdThreshold {
                    // A second hold that ended between two ticks.
                    phaseDeadline = time + configuration.finishTimeout
                    effects.append(.captureBegan(mode))
                    effects.append(.captureEnded(mode))
                } else {
                    phase = .idle
                    presses = 0
                    effects.append(.commit(mode))
                }
            }

        case let .tick(at: time):
            switch phase {
            case .idle:
                break

            case .counting:
                if isDown, time - downSince >= configuration.holdThreshold {
                    // The press that is still down turned into a hold: finish
                    // counting and start speaking in one step.
                    let mode = Self.mode(for: presses)
                    phase = .listening(mode)
                    listeningSince = time
                    effects.append(.modeSelected(mode))
                    effects.append(.sessionStarted(mode))
                    effects.append(.captureBegan(mode))
                } else if time >= countingDeadline {
                    let mode = Self.mode(for: presses)
                    phase = .active(mode)
                    phaseDeadline = time + configuration.idleTimeout
                    effects.append(.modeSelected(mode))
                    effects.append(.sessionStarted(mode))
                }

            case .active(let mode):
                if isDown, time - downSince >= configuration.holdThreshold {
                    phase = .listening(mode)
                    listeningSince = time
                    effects.append(.captureBegan(mode))
                } else if time >= phaseDeadline {
                    phase = .idle
                    presses = 0
                    // Known limitation:  `isDown` is not reset here, so a
                    // button that is still down is not seen as a new press
                    // after the timeout.  Resetting it would change the
                    // interaction, so it is left as it is.
                    effects.append(.cancelled(.timedOut))
                }

            case .listening(let mode):
                if time - listeningSince >= configuration.maximumHold {
                    isDown = false
                    phase = .idle
                    presses = 0
                    effects.append(.captureEnded(mode))
                    effects.append(.cancelled(.heldTooLong))
                }

            case .pendingFinish(let mode):
                if isDown, time - downSince >= configuration.holdThreshold {
                    // Holding again continues the same session.
                    phase = .listening(mode)
                    listeningSince = time
                    effects.append(.captureBegan(mode))
                } else if time >= phaseDeadline {
                    phase = .idle
                    presses = 0
                    // Known limitation:  `isDown` is not reset here, so a
                    // button that is still down is not seen as a new press
                    // after the timeout.  Resetting it would change the
                    // interaction, so it is left as it is.
                    effects.append(.cancelled(.timedOut))
                }
            }
        }

        return effects
    }

    /// Ends the session without a result, for example when the remote goes
    /// away or the user closes the overlay.
    public mutating func cancel() -> [Effect] {
        var effects: [Effect] = []
        if case .listening(let mode) = phase {
            effects.append(.captureEnded(mode))
        }
        if phase != .idle {
            effects.append(.cancelled(.userCancelled))
        }
        phase = .idle
        presses = 0
        isDown = false
        return effects
    }

    /// Forgets everything without reporting anything.
    public mutating func reset() {
        phase = .idle
        presses = 0
        isDown = false
    }
}
