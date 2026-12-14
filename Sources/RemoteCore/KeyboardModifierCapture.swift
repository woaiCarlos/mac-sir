import CoreGraphics

/// The modifier rules of the reference's shortcut recorder (feature E11).
///
/// macOS sets the function flag implicitly on 25 key codes; the reference drops
/// it for those keys and keeps it for every other one, so a recorded shortcut
/// does not claim an Fn the user never pressed.  It also removes a function
/// modifier it has already recorded when one of those keys arrives - the key
/// itself is kept.
public enum KeyboardModifierCapture {

    /// The 25 key codes macOS marks with an implicit function flag: F1 to F16,
    /// Home, End, PageUp, PageDown, ForwardDelete and the four arrow keys.
    ///
    /// The list is the static table of the reference: 96 97 98
    /// 99 100 101 103 105 106 107 109 111 113 115 116 117 118 119 120 121 122
    /// 123 124 125 126.
    public static let keysWithImplicitFunctionFlag: Set<CGKeyCode> = [
        96, 97, 98, 99, 100, 101, 103, 105, 106, 107, 109, 111, 113,
        115, 116, 117, 118, 119, 120, 121, 122, 123, 124, 125, 126,
    ]

    /// Whether a recorded function modifier has to be removed for this key.
    public static func shouldDiscardRecordedFunctionKey(forKeyCode code: CGKeyCode) -> Bool {
        keysWithImplicitFunctionFlag.contains(code)
    }

    /// The modifiers of a key event, in the order macOS shows them.
    ///
    /// The function flag is dropped for the keys macOS marks implicitly and
    /// kept for every other key.
    public static func modifiers(forKeyCode code: CGKeyCode, flags: CGEventFlags) -> [ModifierKey] {
        var result: [ModifierKey] = []
        if flags.contains(.maskControl) { result.append(.control) }
        if flags.contains(.maskAlternate) { result.append(.option) }
        if flags.contains(.maskShift) { result.append(.shift) }
        if flags.contains(.maskCommand) { result.append(.command) }
        if flags.contains(.maskSecondaryFn), !shouldDiscardRecordedFunctionKey(forKeyCode: code) {
            result.append(.function)
        }
        return ModifierKey.displayOrder.filter { result.contains($0) }
    }

    /// The modifiers that were recorded before the key arrived.
    ///
    /// The reference removes the function modifier it already has for the 25
    /// keys; every other modifier and the key itself stay.
    public static func modifiers(_ recorded: [ModifierKey], forKeyCode code: CGKeyCode) -> [ModifierKey] {
        ModifierKey.displayOrder.filter { recorded.contains($0) }
            .filter { !($0 == .function && shouldDiscardRecordedFunctionKey(forKeyCode: code)) }
    }

    /// The modifiers of a key that arrives after modifiers were recorded.
    ///
    /// The flags of the event and what the recording has collected are merged,
    /// and the function modifier is removed for the 25 keys macOS marks
    /// itself - the rule of `shouldDiscardRecordedFunctionKey`.
    public static func modifiers(forKeyCode code: CGKeyCode,
                                  flags: CGEventFlags,
                                  recorded: [ModifierKey]) -> [ModifierKey] {
        let fromFlags = modifiers(forKeyCode: code, flags: flags)
        let merged = ModifierKey.displayOrder.filter { fromFlags.contains($0) || recorded.contains($0) }
        return modifiers(merged, forKeyCode: code)
    }

    /// The modifier a virtual key code stands for, or nil when the key is not
    /// a modifier key.
    ///
    /// The codes are the ANSI virtual key codes of the left and right modifier
    /// keys and of Fn; the reference maps them the same way
    /// (`KeyboardShortcutModifiers.modifier(forKeyCode:)`).
    public static func modifier(forKeyCode code: CGKeyCode) -> ModifierKey? {
        switch code {
        case 0x37, 0x36: return .command   // kVK_Command, kVK_RightCommand
        case 0x38, 0x3C: return .shift     // kVK_Shift, kVK_RightShift
        case 0x3A, 0x3D: return .option    // kVK_Option, kVK_RightOption
        case 0x3B, 0x3E: return .control   // kVK_Control, kVK_RightControl
        case 0x3F: return .function        // kVK_Function
        default: return nil
        }
    }

    /// The event flags of a set of modifier key codes.
    public static func flags(forKeyCodes codes: [CGKeyCode]) -> CGEventFlags {
        ModifierKey.eventFlags(for: codes.compactMap { modifier(forKeyCode: $0) })
    }

    // MARK: - The key event planner of the reference

    /// One modifier key the reference resolves for a chord: the flag it stands
    /// for and the key code it injects.
    public struct ResolvedModifierKey: Equatable, Sendable {

        public let flag: CGEventFlags
        public let keyCode: CGKeyCode

        public init(flag: CGEventFlags, keyCode: CGKeyCode) {
            self.flag = flag
            self.keyCode = keyCode
        }
    }

    /// One key event the reference plans for a chord.
    public struct PlannedKeyboardEvent: Equatable, Sendable {

        public let keyCode: CGKeyCode
        public let flags: CGEventFlags
        public let isKeyDown: Bool

        public init(keyCode: CGKeyCode, flags: CGEventFlags, isKeyDown: Bool) {
            self.keyCode = keyCode
            self.flags = flags
            self.isKeyDown = isKeyDown
        }
    }

    /// The modifier flags in the order the reference presses them, each with
    /// the key code it falls back to when no key code was recorded for the
    /// flag: the static array at ` `.
    public static let modifierKeyOrder: [(flag: CGEventFlags, keyCode: CGKeyCode)] = [
        (.maskControl, 0x3B),
        (.maskAlternate, 0x3A),
        (.maskShift, 0x38),
        (.maskCommand, 0x37),
        (.maskSecondaryFn, 0x3F),
    ]

    /// The device dependent flags of the modifier key codes, indexed by key
    /// code − 0x36: the static table of the reference at ` `.
    static let physicalSideFlags: [UInt64] = [0x10, 0x08, 0x02, 0x00, 0x20, 0x01, 0x04, 0x40, 0x2000]

    /// The event flag a modifier key code stands for, or an empty set.
    public static func eventFlag(forKeyCode code: CGKeyCode) -> CGEventFlags {
        switch code {
        case 0x36, 0x37: return .maskCommand
        case 0x38, 0x3C: return .maskShift
        case 0x3A, 0x3D: return .maskAlternate
        case 0x3B, 0x3E: return .maskControl
        case 0x3F: return .maskSecondaryFn
        default: return []
        }
    }

    /// The key code the reference injects for a modifier that has no recorded
    /// key code: the left key.
    public static func canonicalKeyCode(for modifier: ModifierKey) -> CGKeyCode {
        switch modifier {
        case .control: return 0x3B
        case .option: return 0x3A
        case .shift: return 0x38
        case .command: return 0x37
        case .function: return 0x3F
        }
    }

    /// The event type the reference gives a key event.
    ///
    /// It creates the event with `CGEventCreateKeyboardEvent` and then sets
    /// the type itself: the nine
    /// modifier key codes of the mask `0x3f7` - 0x36 … 0x3F without caps
    /// lock - become `flagsChanged`, every other key code `keyDown` or
    /// `keyUp`.  Caps lock is the one modifier key code that stays a key
    /// down / key up event.
    public static func eventType(forKeyCode code: CGKeyCode, isKeyDown: Bool) -> CGEventType {
        let index = Int(code) - 0x36
        if index >= 0, index < 10, (0x3f7 >> index) & 1 == 1 { return .flagsChanged }
        return isKeyDown ? .keyDown : .keyUp
    }

    /// The device dependent flag of a modifier key code, from the table of
    /// the reference; empty for every other key code.
    public static func physicalSideFlag(forKeyCode code: CGKeyCode) -> CGEventFlags {
        let index = Int(code) - 0x36
        guard index >= 0, index < physicalSideFlags.count else { return [] }
        return CGEventFlags(rawValue: physicalSideFlags[index])
    }

    /// The modifier keys of a chord, in the order the reference presses them.
    ///
    /// A flag that `flags` does not carry is skipped.  A flag whose key codes
    /// were recorded contributes one entry per key code, in the order they
    /// were recorded and without duplicates; a flag without a recorded key
    /// code contributes the canonical key.
    public static func resolvedModifierKeys(flags: CGEventFlags,
                                            modifierKeyCodes: [CGKeyCode]) -> [ResolvedModifierKey] {
        var result: [ResolvedModifierKey] = []
        for (flag, canonical) in modifierKeyOrder where flags.contains(flag) {
            var seen: Set<CGKeyCode> = []
            var matched: [CGKeyCode] = []
            for code in modifierKeyCodes where eventFlag(forKeyCode: code) == flag && !seen.contains(code) {
                seen.insert(code)
                matched.append(code)
            }
            if matched.isEmpty {
                result.append(ResolvedModifierKey(flag: flag, keyCode: canonical))
            } else {
                result.append(contentsOf: matched.map { ResolvedModifierKey(flag: flag, keyCode: $0) })
            }
        }
        return result
    }

    /// The key down events of a chord: the modifier keys first, in flag
    /// order, the flags accumulating and the side flag of every recorded key
    /// on top; then the other keys.
    public static func chordPress(keyCodes: [CGKeyCode],
                                  flags: CGEventFlags,
                                  modifierKeyCodes: [CGKeyCode]) -> [PlannedKeyboardEvent] {
        var events: [PlannedKeyboardEvent] = []
        var accumulated: CGEventFlags = []
        for key in resolvedModifierKeys(flags: flags, modifierKeyCodes: modifierKeyCodes) {
            accumulated.insert(key.flag)
            if modifierKeyCodes.contains(key.keyCode) {
                accumulated.insert(physicalSideFlag(forKeyCode: key.keyCode))
            }
            events.append(PlannedKeyboardEvent(keyCode: key.keyCode, flags: accumulated, isKeyDown: true))
        }
        for code in keyCodes {
            events.append(PlannedKeyboardEvent(keyCode: code, flags: accumulated, isKeyDown: true))
        }
        return events
    }

    /// The key up events of a chord: the other keys first, backwards, then
    /// the modifier keys backwards.
    ///
    /// A recorded key loses its side flag.  Every modifier key loses its flag
    /// once no other key of the same flag is left - recorded or not: the
    /// original restores the flag of the popped key after the side flag
    /// lookup and removes it in both branches.
    public static func chordRelease(keyCodes: [CGKeyCode],
                                    flags: CGEventFlags,
                                    modifierKeyCodes: [CGKeyCode]) -> [PlannedKeyboardEvent] {
        var resolved = resolvedModifierKeys(flags: flags, modifierKeyCodes: modifierKeyCodes)
        var current = flags
        for key in resolved where modifierKeyCodes.contains(key.keyCode) {
            current.insert(physicalSideFlag(forKeyCode: key.keyCode))
        }
        var events: [PlannedKeyboardEvent] = []
        for code in keyCodes.reversed() {
            events.append(PlannedKeyboardEvent(keyCode: code, flags: current, isKeyDown: false))
        }
        while let key = resolved.popLast() {
            if modifierKeyCodes.contains(key.keyCode) {
                current.remove(physicalSideFlag(forKeyCode: key.keyCode))
            }
            if !resolved.contains(where: { $0.flag == key.flag }) {
                current.remove(key.flag)
            }
            events.append(PlannedKeyboardEvent(keyCode: key.keyCode, flags: current, isKeyDown: false))
        }
        return events
    }
}

/// What a recording collects while only modifier keys are pressed.
///
/// This mirrors the reference's `KeyboardShortcutCaptureState`: it keeps the
/// modifiers and the key codes of the modifier keys that were pressed, and
/// hands the key codes back when every modifier was released without a key
/// having been pressed in between - that is a shortcut which consists of
/// modifiers only.
public struct ModifierCaptureState {

    /// How many modifier keys may take part: the reference refuses more than
    /// four physical modifiers.
    public static let maximumPhysicalModifiers = 4

    /// The modifiers that were seen, in the order macOS shows them.
    public private(set) var modifiers: [ModifierKey] = []

    /// The key codes of the modifier keys that were pressed, in that order.
    public private(set) var keyCodes: [CGKeyCode] = []

    /// How many keys that are not modifiers were pressed meanwhile.
    public private(set) var pressedKeyCount = 0

    public init() {}

    /// Notes a key that is not a modifier: a shortcut with a key is never a
    /// shortcut of modifiers only.
    public mutating func noteKeyPressed() {
        pressedKeyCount += 1
    }

    /// Notes one modifier event, a press or a release of a modifier key.
    ///
    /// Returns false once more than `maximumPhysicalModifiers` modifier keys
    /// are held: the reference then leaves its state untouched.
    @discardableResult
    public mutating func observeModifierEvent(keyCode: CGKeyCode, flags: CGEventFlags) -> Bool {
        var next = self
        let current = Self.modifiers(forFlags: flags)
        // The key code joins the list only while its modifier is held, so a
        // release does not add it a second time - and an event of the Fn key
        // that carries no function flag records nothing: the reference writes
        // the flag of the event into its normalizer, not a constant.
        if let modifier = KeyboardModifierCapture.modifier(forKeyCode: keyCode),
           current.contains(modifier),
           !next.keyCodes.contains(keyCode) {
            next.keyCodes.append(keyCode)
        }
        for modifier in current where !next.modifiers.contains(modifier) {
            next.modifiers.append(modifier)
        }
        next.modifiers = ModifierKey.displayOrder.filter { next.modifiers.contains($0) }
        // The reference refuses more than four keys in all: the modifier keys
        // and the keys that were pressed.
        guard next.physicalModifierCount(held: next.modifiers) + next.pressedKeyCount
            <= Self.maximumPhysicalModifiers else { return false }
        self = next
        return true
    }

    /// Whether one more key may still be recorded.
    ///
    /// The reference counts the modifier keys and the keys that were pressed
    /// together and refuses more than four.
    public func canAcceptKey() -> Bool {
        physicalModifierCount(held: modifiers) + pressedKeyCount + 1 <= Self.maximumPhysicalModifiers
    }

    /// How many modifier keys are physically held right now.
    ///
    /// A modifier that is held counts once, and twice when both of its keys
    /// are down - which is why the key codes are kept and not only the flags.
    private func physicalModifierCount(held: [ModifierKey]) -> Int {
        var count = 0
        for modifier in held {
            let codes = keyCodes.filter { KeyboardModifierCapture.modifier(forKeyCode: $0) == modifier }.count
            count += max(codes, 1)
        }
        return count
    }

    /// The key codes of a shortcut that consists of modifiers only, or nil.
    ///
    /// The reference needs all three: no key was pressed, every modifier was
    /// released - the flags of the event carry none - and the recording has
    /// seen a modifier at all.
    public mutating func releaseModifiers(flags: CGEventFlags) -> [CGKeyCode]? {
        guard pressedKeyCount == 0, !modifiers.isEmpty else { return nil }
        guard Self.modifiers(forFlags: flags).isEmpty else { return nil }
        // The reference keeps the mask next to the key codes and injects a
        // canonical key for a modifier that has none - one that was already
        // held when the recording started.  The action here carries key codes
        // only, so the canonical ones are added here.
        var result = keyCodes
        for modifier in modifiers
        where !result.contains(where: { KeyboardModifierCapture.modifier(forKeyCode: $0) == modifier }) {
            result.append(KeyboardModifierCapture.canonicalKeyCode(for: modifier))
        }
        reset()
        return result
    }

    /// Forgets everything that was collected.
    public mutating func reset() {
        modifiers = []
        keyCodes = []
        pressedKeyCount = 0
    }

    private static func modifiers(forFlags flags: CGEventFlags) -> [ModifierKey] {
        var result: [ModifierKey] = []
        if flags.contains(.maskControl) { result.append(.control) }
        if flags.contains(.maskAlternate) { result.append(.option) }
        if flags.contains(.maskShift) { result.append(.shift) }
        if flags.contains(.maskCommand) { result.append(.command) }
        if flags.contains(.maskSecondaryFn) { result.append(.function) }
        return result
    }
}
