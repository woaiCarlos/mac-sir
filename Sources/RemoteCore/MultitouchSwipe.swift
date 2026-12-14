import CoreGraphics
import Foundation
import ObjectiveC

/// The private pieces the reference uses to post a real multitouch gesture.
///
/// A posted scroll event carries the phases of a two finger scroll (see
/// `ScrollGesture`), but a navigation swipe - what a browser turns into back
/// or forward - is a different event, and no scroll event is one.  The
/// original therefore builds a `HIDEvent` (a private IOKit class), wraps it in
/// a CGEvent with the private `SLEventSetIOHIDEvent` and posts that.
///
/// Every name and constant below was read from the reference's own
/// `_MTMCreateHIDEvent` - the framework
/// stopped exporting the real one, so the reference reimplemented it.
public enum MultitouchSupport {

    /// The private IOKit class the reference builds its events with.
    public static let eventClassName = "HIDEvent"

    /// The type the reference gives the HID event.
    public static let hidEventType: UInt32 = 0x10

    /// The type the reference gives the CGEvent it wraps the HID event in.
    public static let wrapperEventType: UInt32 = 0x1d

    /// The private function that attaches a HID event to a CGEvent.
    public static let attachSymbol = "SLEventSetIOHIDEvent"

    private typealias AllocFn = @convention(c) (AnyObject, Selector) -> AnyObject
    private typealias InitFn = @convention(c) (AnyObject, Selector, UInt32, UInt64, UInt64) -> AnyObject?
    private typealias SetOptionsFn = @convention(c) (AnyObject, Selector, UInt32) -> Void
    private typealias SetIntegerFn = @convention(c) (AnyObject, Selector, Int, UInt32) -> Void
    private typealias SetDoubleFn = @convention(c) (AnyObject, Selector, Double, UInt32) -> Void
    private typealias AttachFn = @convention(c) (CGEvent, AnyObject) -> Void
    private typealias SetTypeFn = @convention(c) (CGEvent, UInt32) -> Void

    private static let eventClass: AnyClass? = NSClassFromString(eventClassName)

    private static func symbol(_ name: String) -> UnsafeMutableRawPointer? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)   // RTLD_DEFAULT
    }

    private static let attach: AttachFn? = {
        guard let raw = symbol(attachSymbol) else { return nil }
        return unsafeBitCast(raw, to: AttachFn.self)
    }()

    private static let setType: SetTypeFn? = {
        guard let raw = symbol("CGEventSetType") else { return nil }
        return unsafeBitCast(raw, to: SetTypeFn.self)
    }()

    /// Whether every private piece is there.
    public static var isAvailable: Bool {
        guard let cls = eventClass, attach != nil, setType != nil else { return false }
        for name in ["initWithType:timestamp:senderID:", "setOptions:",
                     "setIntegerValue:forField:", "setDoubleValue:forField:"] {
            guard class_getInstanceMethod(cls, Selector(name)) != nil else { return false }
        }
        return true
    }

    /// Builds the CGEvent the reference's `postGesture` returns.
    ///
    /// - Parameters:
    ///   - options: the options of the gesture, written with `setOptions:`.
    ///   - fields: the fields of the gesture.  A value whose type encoding is
    ///     exactly `d` or `f` is written as a double field, every other one as
    ///     an integer field - the rule of the reference's `buildHID` block.
    public static func makeEvent(options: UInt32, fields: [UInt32: NSNumber]) -> CGEvent? {
        guard let cls = eventClass, let attach, let setType,
              let allocMethod = class_getClassMethod(cls, Selector("alloc")),
              let initMethod = class_getInstanceMethod(cls, Selector("initWithType:timestamp:senderID:")),
              let optionsMethod = class_getInstanceMethod(cls, Selector("setOptions:")),
              let integerMethod = class_getInstanceMethod(cls, Selector("setIntegerValue:forField:")),
              let doubleMethod = class_getInstanceMethod(cls, Selector("setDoubleValue:forField:")) else {
            return nil
        }
        let alloc = unsafeBitCast(method_getImplementation(allocMethod), to: AllocFn.self)
        let initialize = unsafeBitCast(method_getImplementation(initMethod), to: InitFn.self)
        let setOptions = unsafeBitCast(method_getImplementation(optionsMethod), to: SetOptionsFn.self)
        let setInteger = unsafeBitCast(method_getImplementation(integerMethod), to: SetIntegerFn.self)
        let setDouble = unsafeBitCast(method_getImplementation(doubleMethod), to: SetDoubleFn.self)

        let instance = alloc(cls as AnyObject, Selector("alloc"))
        guard let root = initialize(instance,
                                    Selector("initWithType:timestamp:senderID:"),
                                    hidEventType,
                                    mach_absolute_time(),
                                    0) else { return nil }
        setOptions(root, Selector("setOptions:"), options)

        for (field, value) in fields {
            let encoding = String(cString: value.objCType)
            if encoding == "d" || encoding == "f" {
                setDouble(root, Selector("setDoubleValue:forField:"), value.doubleValue, field)
            } else {
                setInteger(root, Selector("setIntegerValue:forField:"), value.intValue, field)
            }
        }

        guard let wrapper = CGEvent(source: nil) else { return nil }
        setType(wrapper, wrapperEventType)
        attach(wrapper, root)
        return wrapper
    }
}

/// A real two finger horizontal swipe.
///
/// This is the gesture the reference posts for its navigate action when its
/// keyboard switch is off; with the switch on it sends ⌘+[ and ⌘+] instead.
/// The constants come from `Injector.navigate` (` `, 469
/// instructions): a swipe is two events, one that begins it and one that ends
/// it.
public enum MultitouchSwipe {

    /// The HID type of a swipe that goes back / forward.
    ///
    /// The reference picks 4 for the direction it also sends ⌘+[ for, and 8 for
    /// the one it sends ⌘+] for.
    public static let backHIDType: UInt32 = 4
    public static let forwardHIDType: UInt32 = 8

    /// The options of the first and the second event of a swipe.
    public static let beganOptions: UInt32 = 0x1000000
    public static let endedOptions: UInt32 = 0x4000000

    /// The two fields the reference writes on both events, with the values of
    /// the beginning (1) and of the end (4).
    public static let phaseField: UInt32 = 0x84
    public static let secondPhaseField: UInt32 = 0x86
    public static let beganValue: Int64 = 1
    public static let endedValue: Int64 = 4

    /// The legacy fields: 110 carries 16 on both events, 115 carries the HID
    /// type on the first one.  110 is an integer field and 115 a double field,
    /// following the reference's table of integer fields
    /// (110, 123, 132, 134, 138, 143, 144).
    public static let legacyField: UInt32 = 110
    public static let legacyValue: Int64 = 16
    public static let hidTypeField: UInt32 = 115

    /// The field of the gesture that carries the HID type.
    public static let gestureField: UInt32 = 0x100000

    private static func field(_ raw: UInt32) -> CGEventField {
        CGEventField(rawValue: raw)!
    }

    /// Writes the fields the reference writes on the CGEvent of a swipe.
    private static func write(_ event: CGEvent, phase: Int64, hidType: UInt32?) {
        event.setIntegerValueField(field(phaseField), value: phase)
        event.setIntegerValueField(field(secondPhaseField), value: phase)
        event.setIntegerValueField(field(legacyField), value: legacyValue)
        if let hidType {
            event.setDoubleValueField(field(hidTypeField), value: Double(hidType))
        }
    }

    /// Posts one event at the place the pointer is right now, the way the
    /// original reads the location from a fresh event.
    private static func post(_ event: CGEvent) {
        if let fresh = CGEvent(source: nil) { event.location = fresh.location }
        event.post(tap: .cghidEventTap)
    }

    /// Posts a two finger horizontal swipe.
    ///
    /// - Parameter back: whether the swipe goes back (the previous page) or
    ///   forward.
    /// - Returns: whether both events could be built and posted.
    @discardableResult
    public static func post(back: Bool) -> Bool {
        guard MultitouchSupport.isAvailable else { return false }
        let hidType = back ? backHIDType : forwardHIDType

        guard let began = MultitouchSupport.makeEvent(
            options: beganOptions,
            fields: [gestureField: NSNumber(value: hidType)]) else { return false }
        write(began, phase: beganValue, hidType: hidType)
        post(began)

        guard let ended = MultitouchSupport.makeEvent(options: endedOptions, fields: [:]) else { return false }
        write(ended, phase: endedValue, hidType: nil)
        post(ended)
        return true
    }
}
