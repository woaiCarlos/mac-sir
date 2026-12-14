import Foundation

/// Which gesture of a button delivered the action, in the terms of the model
/// this app used before every gesture had its own action and delivery.
///
/// It is still read when an older configuration is loaded, and the
/// initialiser that takes it converts to the current shape.
public enum ButtonTrigger: String, CaseIterable, Codable, Sendable {

    /// Straight through: the action starts on the press edge and ends on
    /// the release edge, so a held key repeats in the focused app.
    case press

    /// A tap that starts when the button is released again.
    case click

    /// The action starts once the button was held long enough.
    case hold

    /// The action starts on the second press of a double click.
    case doubleClick
}

/// What the recogniser saw.
public enum ButtonGesture: String, Sendable, Equatable {
    /// The button went down.
    case press
    /// The button went up.
    case release
    /// A short press was released.
    case click
    /// The button was held long enough.
    case longPress
    /// A second press shortly after a release.
    case doubleClick
    /// A third press shortly after the second release.
    case tripleClick
}

/// How the action of one gesture of a button is delivered.
public enum ActionDelivery: String, CaseIterable, Codable, Sendable {

    /// The action is pressed and released at once when the gesture is
    /// recognised.
    case once

    /// The action goes down when the gesture is recognised and up when the
    /// remote button is released again.
    case hold

    /// The action follows the button itself: down on its press edge, up on
    /// its release edge, like a key of a real keyboard - a held key repeats
    /// in the focused app.  It waits for nothing: no gesture timing and no
    /// debounce.
    case direct

    public var title: String {
        switch self {
        case .once: return L("单次触发")
        case .hold: return L("松开触发")
        case .direct: return L("直接映射")
        }
    }
}

/// What one gesture of a button does.
public struct GestureMapping: Codable, Equatable, Sendable {

    public var action: RemoteAction
    public var delivery: ActionDelivery

    public init(action: RemoteAction = .none, delivery: ActionDelivery = .once) {
        self.action = action
        self.delivery = delivery
    }

    /// True when the gesture does nothing.
    public var isEmpty: Bool { action == .none }
}

/// Everything one button of the remote can do.
///
/// Every gesture has its own action and its own delivery: a tap, a long
/// press, a double click and a triple click can do four different things.
public struct ButtonMapping: Codable, Equatable, Sendable {

    /// What a tap does: a short press that is released again.
    public var tap: GestureMapping

    /// What a long press does.
    public var longPress: GestureMapping

    /// What a double click does.
    public var doubleClick: GestureMapping

    /// What a triple click does.
    public var tripleClick: GestureMapping

    public init(tap: GestureMapping = GestureMapping(),
                longPress: GestureMapping = GestureMapping(),
                doubleClick: GestureMapping = GestureMapping(),
                tripleClick: GestureMapping = GestureMapping()) {
        self.tap = tap
        self.longPress = longPress
        self.doubleClick = doubleClick
        self.tripleClick = tripleClick
    }

    /// The mapping in the shape this app used before every gesture had its
    /// own delivery: one action, the gesture that delivered it, and the
    /// actions of the two other gestures.
    public init(action: RemoteAction,
                trigger: ButtonTrigger = .press,
                longPressAction: RemoteAction = .none,
                doubleClickAction: RemoteAction = .none,
                tripleClickAction: RemoteAction = .none) {
        var tap = GestureMapping()
        var longPress = GestureMapping(action: longPressAction)
        var doubleClick = GestureMapping(action: doubleClickAction)
        let tripleClick = GestureMapping(action: tripleClickAction)
        switch trigger {
        case .press:
            tap = GestureMapping(action: action, delivery: .hold)
        case .click:
            tap = GestureMapping(action: action, delivery: .once)
        case .hold:
            longPress = GestureMapping(action: action)
        case .doubleClick:
            doubleClick = GestureMapping(action: action)
        }
        self.tap = tap
        self.longPress = longPress
        self.doubleClick = doubleClick
        self.tripleClick = tripleClick
    }

    /// The mapping every button starts with: the default action, held down
    /// while the button is held.
    public static func `default`(for button: RemoteButton) -> ButtonMapping {
        ButtonMapping(action: DefaultActionMap.action(for: button))
    }

    /// True when nothing differs from the default mapping.
    public func isDefault(for button: RemoteButton) -> Bool {
        self == ButtonMapping.default(for: button)
    }

    /// True when the button does more than its default tap.
    public var hasGestures: Bool {
        !longPress.isEmpty || !doubleClick.isEmpty || !tripleClick.isEmpty || tap.delivery != .hold
    }

    /// True when a click of this button has to wait for a second press before
    /// it counts: the button does something on a double or a triple click.
    public var waitsForDoubleClick: Bool {
        !doubleClick.isEmpty || !tripleClick.isEmpty
    }

    /// True when a double click of this button has to wait for a third press.
    public var waitsForTripleClick: Bool {
        !tripleClick.isEmpty
    }

    // MARK: Codable, with the older shape

    private enum CodingKeys: String, CodingKey {
        case tap, longPress, doubleClick, tripleClick
        case action, trigger, longPressAction, doubleClickAction
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.tap) {
            self.init(tap: try container.decode(GestureMapping.self, forKey: .tap),
                      longPress: try container.decode(GestureMapping.self, forKey: .longPress),
                      doubleClick: try container.decode(GestureMapping.self, forKey: .doubleClick),
                      // Configurations written before the triple click carry
                      // no entry for it.
                      tripleClick: try container.decodeIfPresent(GestureMapping.self, forKey: .tripleClick)
                        ?? GestureMapping())
        } else {
            // The shape before every gesture had its own delivery.
            let action = try container.decode(RemoteAction.self, forKey: .action)
            let trigger = try container.decodeIfPresent(ButtonTrigger.self, forKey: .trigger) ?? .press
            let longPressAction = try container.decodeIfPresent(RemoteAction.self, forKey: .longPressAction) ?? .none
            let doubleClickAction = try container.decodeIfPresent(RemoteAction.self, forKey: .doubleClickAction) ?? .none
            self.init(action: action,
                      trigger: trigger,
                      longPressAction: longPressAction,
                      doubleClickAction: doubleClickAction)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(tap, forKey: .tap)
        try container.encode(longPress, forKey: .longPress)
        try container.encode(doubleClick, forKey: .doubleClick)
        try container.encode(tripleClick, forKey: .tripleClick)
    }
}

/// Turns the press and release edges of a button into gestures.
///
/// A button that does something on a double or a triple click does not
/// deliver its click on the first release: the click waits for the window
/// and is delivered only when no further press came - that is the debounce.
/// A double click that waits for a triple click is held back the same way.
public struct ButtonGestureRecognizer {

    public struct Configuration: Equatable, Sendable {

        /// How long a button has to be held before it counts as a long press.
        public var holdThreshold: TimeInterval

        /// The longest pause between a release and the next press that
        /// still counts as a double click.
        public var doubleClickWindow: TimeInterval

        /// The longest pause between the second release and the third press
        /// that still counts as a triple click.
        public var tripleClickWindow: TimeInterval

        public init(holdThreshold: TimeInterval = 0.5,
                    doubleClickWindow: TimeInterval = 0.35,
                    tripleClickWindow: TimeInterval = 0.35) {
            self.holdThreshold = holdThreshold
            self.doubleClickWindow = doubleClickWindow
            self.tripleClickWindow = tripleClickWindow
        }
    }

    /// What the mapping of a button asks the recogniser to wait for.
    public struct Expectation: Equatable, Sendable {

        /// A click has to wait for a second press before it counts.
        public var waitsForDoubleClick: Bool

        /// A double click has to wait for a third press before it counts.
        public var waitsForTripleClick: Bool

        public init(waitsForDoubleClick: Bool = false, waitsForTripleClick: Bool = false) {
            self.waitsForDoubleClick = waitsForDoubleClick
            self.waitsForTripleClick = waitsForTripleClick
        }
    }

    private struct State {
        var pressedAt: TimeInterval?
        var longPressFired = false
        /// The press itself delivered a double or a triple click; its release
        /// must not count as a click of its own.
        var consumed = false
        /// The short presses the open sequence has completed.
        var completed = 0
        /// When the last short press ended: the window of the next press
        /// counts from here.
        var lastReleaseAt: TimeInterval?
        /// The gesture that waits for its window: a click while a second
        /// press may still come, a double click while a third may.
        var pending: ButtonGesture?
    }

    public var configuration: Configuration
    private var states: [RemoteButton: State] = [:]

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// Feeds one button edge into the recogniser and returns the gestures
    /// it saw, in the order they happened.
    public mutating func handle(pressed: Bool,
                                for button: RemoteButton,
                                at time: TimeInterval,
                                expecting: Expectation = Expectation()) -> [ButtonGesture] {
        var state = states[button] ?? State()
        var gestures: [ButtonGesture] = []

        if pressed {
            state.consumed = false
            if let lastRelease = state.lastReleaseAt {
                let window = state.pending == .doubleClick
                    ? configuration.tripleClickWindow
                    : configuration.doubleClickWindow
                if time - lastRelease <= window {
                    if state.pending == .doubleClick {
                        // The third press of a sequence that waited for it.
                        gestures.append(.tripleClick)
                        state.consumed = true
                        state.completed = 0
                        state.pending = nil
                        state.lastReleaseAt = nil
                    } else if expecting.waitsForTripleClick {
                        // The double click waits for a third press; it is
                        // decided when this second press ends.
                        state.pending = nil
                    } else {
                        // A second press inside the window: the double click
                        // is delivered on the press edge.
                        gestures.append(.doubleClick)
                        state.consumed = true
                        state.completed = 0
                        state.pending = nil
                        state.lastReleaseAt = nil
                    }
                } else {
                    // The window passed before the timer delivered what was
                    // waiting; it is delivered now and a new sequence starts.
                    if let pending = state.pending { gestures.append(pending) }
                    state.completed = 0
                    state.pending = nil
                    state.lastReleaseAt = nil
                }
            } else {
                state.completed = 0
                state.pending = nil
            }
            state.pressedAt = time
            state.longPressFired = false
            gestures.append(.press)
        } else {
            guard let pressedAt = state.pressedAt else { return [] }
            gestures.append(.release)
            if state.longPressFired {
                // The long press already fired while the button was held; a
                // click now would repeat it.
            } else if time - pressedAt >= configuration.holdThreshold {
                gestures.append(.longPress)
                state.completed = 0
                state.pending = nil
                state.lastReleaseAt = nil
            } else if state.consumed {
                // The press itself delivered the double or the triple click.
            } else {
                state.completed += 1
                state.lastReleaseAt = time
                switch state.completed {
                case 1:
                    if expecting.waitsForDoubleClick || expecting.waitsForTripleClick {
                        // The debounce: the click waits for the window.
                        state.pending = .click
                    } else {
                        gestures.append(.click)
                    }
                case 2:
                    if expecting.waitsForTripleClick {
                        state.pending = .doubleClick
                    } else {
                        gestures.append(.doubleClick)
                        state.completed = 0
                        state.pending = nil
                        state.lastReleaseAt = nil
                    }
                default:
                    gestures.append(.tripleClick)
                    state.completed = 0
                    state.pending = nil
                    state.lastReleaseAt = nil
                }
            }
            state.pressedAt = nil
            state.longPressFired = false
            state.consumed = false
        }

        states[button] = state
        return gestures
    }

    /// The gestures that are due without another edge of their button: the
    /// long presses whose threshold has passed while the button is still
    /// held, and the clicks and double clicks whose window passed without
    /// the next press.  The caller drives this from a timer.
    public mutating func fireDue(at time: TimeInterval) -> [(button: RemoteButton, gesture: ButtonGesture)] {
        var due: [(button: RemoteButton, gesture: ButtonGesture)] = []
        for (button, state) in states {
            var updated = state
            if let pressedAt = state.pressedAt, !state.longPressFired,
               time - pressedAt >= configuration.holdThreshold {
                updated.longPressFired = true
                due.append((button: button, gesture: .longPress))
            }
            if let pending = state.pending, let lastRelease = state.lastReleaseAt {
                let window = pending == .doubleClick
                    ? configuration.tripleClickWindow
                    : configuration.doubleClickWindow
                if time - lastRelease > window {
                    due.append((button: button, gesture: pending))
                    updated.pending = nil
                    updated.completed = 0
                    updated.lastReleaseAt = nil
                }
            }
            states[button] = updated
        }
        return due
    }

    /// Forgets every button, for example when the remote disconnects.
    public mutating func reset() {
        states.removeAll()
    }
}

/// What the app has to inject for one gesture of a mapping.
public enum ButtonInjection: Equatable, Sendable {
    /// Press the action down.
    case down(RemoteAction)
    /// Release the action again.
    case up(RemoteAction)
    /// Press and release the action at once.
    case tap(RemoteAction)
}

/// Decides what a gesture does for a mapping.
public enum ButtonActionResolver {

    /// What a gesture injects.
    ///
    /// An empty list means the gesture does nothing for this mapping.  The
    /// release carries the end of every action that can be held down; the
    /// app releases only the ones it really pressed.
    public static func injections(for gesture: ButtonGesture, mapping: ButtonMapping) -> [ButtonInjection] {
        let rows = [mapping.tap, mapping.longPress, mapping.doubleClick, mapping.tripleClick]
        var result: [ButtonInjection] = []
        switch gesture {
        case .press:
            // 直接映射 follows the button itself, whatever gesture it sits on.
            for row in rows where row.delivery == .direct && !row.isEmpty {
                result.append(.down(row.action))
            }
            // 松开触发 of the tap goes down on the press - unless the click
            // is held back by the debounce, in which case the click gesture
            // carries it once the window has passed.
            if !mapping.tap.isEmpty, mapping.tap.delivery == .hold, !mapping.waitsForDoubleClick {
                result.append(.down(mapping.tap.action))
            }
        case .release:
            for row in rows where !row.isEmpty && (row.delivery == .hold || row.delivery == .direct) {
                result.append(.up(row.action))
            }
        case .click:
            guard !mapping.tap.isEmpty else { return result }
            switch mapping.tap.delivery {
            case .once:
                result.append(.tap(mapping.tap.action))
            case .hold:
                // A deferred click arrives when the button is already up, so
                // there is nothing left to hold: it is a tap.
                if mapping.waitsForDoubleClick { result.append(.tap(mapping.tap.action)) }
            case .direct:
                break
            }
        case .longPress:
            append(&result, mapping.longPress)
        case .doubleClick:
            append(&result, mapping.doubleClick)
        case .tripleClick:
            append(&result, mapping.tripleClick)
        }
        return result
    }

    /// What a gesture of a row delivers: 直接映射 was already injected on
    /// the press edge.
    private static func append(_ result: inout [ButtonInjection], _ row: GestureMapping) {
        guard !row.isEmpty, row.delivery != .direct else { return }
        result.append(row.delivery == .hold ? .down(row.action) : .tap(row.action))
    }
}
