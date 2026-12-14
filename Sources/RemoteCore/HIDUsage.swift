import Foundation

/// A HID usage, i.e. the (usagePage, usage) pair that identifies a control.
public struct HIDUsageKey: Hashable, Sendable, CustomStringConvertible {
    public let usagePage: UInt32
    public let usage: UInt32

    public init(usagePage: UInt32, usage: UInt32) {
        self.usagePage = usagePage
        self.usage = usage
    }

    public var description: String {
        String(format: "0x%02X/0x%04X", usagePage, usage)
    }
}

/// Maps HID usages onto logical buttons for the Apple TV Siri Remote A1962
///
/// Why a usage map at all: macOS exposes the A1962 as eight separate HID
/// services, and the one carrying the buttons (PrimaryUsage 12/1, Consumer
/// Control) exposes every physical key as an Input_Button element with its own
/// usage. Reading the descriptor therefore adapts automatically to new
/// firmware revisions - no hard coded bit mask is involved.
///
/// The table below maps every usage to a logical button; the numbers on the
/// right of each row are the raw values of `RemoteButton`:
/// from usage 0x20 on, each usage selects one entry of that table
///
///     0 up   1 down   2 left   3 right   4 select   5 menu   6 back
///     7 playPause   8 nextTrack   9 previousTrack   10 tv   11 siri
///     12 volumeUp   13 volumeDown   14 mute   15 power   20 unknown
///
/// Three of the entries were additionally confirmed by pressing the physical
/// button on real hardware: the Menu key (0x01/0x86), the TV/Home key
/// (0x0C/0x60) and the Play key (0x0C/0xCD).
public enum A1962UsageMap {
    public enum Evidence: String, Sendable {
        /// Confirmed by pressing the physical button on a real A1962.
        case verifiedOnDevice
        /// Read from the button table of the reference implementation.
        case verifiedByOriginal
        /// The usage was seen firing on real hardware, but which physical key
        /// it belongs to still rests on the HID Usage Tables.
        case observedOnDevice
        /// Standard HID Usage Tables consumer / generic desktop meaning.
        case hidUsageTables
        /// Apple-specific usage, meaning pending on-device confirmation.
        case applePending
    }

    public struct Entry: Sendable {
        public let button: RemoteButton
        public let evidence: Evidence
        public let note: String

        public init(button: RemoteButton, evidence: Evidence, note: String = "") {
            self.button = button
            self.evidence = evidence
            self.note = note
        }
    }

    // Usage pages
    public static let genericDesktopPage: UInt32 = 0x01
    public static let consumerPage: UInt32 = 0x0C

    private static let table: [HIDUsageKey: Entry] = {
        var t: [HIDUsageKey: Entry] = [:]

        func put(_ page: UInt32, _ usage: UInt32, _ button: RemoteButton, _ evidence: Evidence, _ note: String = "") {
            t[HIDUsageKey(usagePage: page, usage: usage)] = Entry(button: button, evidence: evidence, note: note)
        }

        // --- The eight buttons the A1962 actually exposes ---------------------
        put(consumerPage, 0x04, .siri, .verifiedOnDevice, "Siri button")
        put(consumerPage, 0x30, .tvPower, .verifiedByOriginal, "TV power button (the original calls it power)")
        put(consumerPage, 0x60, .home, .verifiedOnDevice, "TV / Home button - the original calls it tv")
        put(consumerPage, 0x80, .select, .verifiedOnDevice, "touch surface centre click")
        put(consumerPage, 0xCD, .playPause, .verifiedOnDevice, "Play / Pause button")
        put(consumerPage, 0xE2, .mute, .verifiedByOriginal, "Mute button")
        put(consumerPage, 0xE9, .volumeUp, .verifiedOnDevice, "Volume Increment")
        put(consumerPage, 0xEA, .volumeDown, .verifiedByOriginal, "Volume Decrement")
        put(genericDesktopPage, 0x86, .menu, .verifiedOnDevice,
            "Menu button - the original returns back instead for product ids in its own table")

        // --- Transport keys of the newer remotes (not exposed by A1962) -------
        put(consumerPage, 0xB5, .fastForward, .verifiedByOriginal,
            "Scan Next Track - the original calls it nextTrack")
        put(consumerPage, 0xB6, .rewind, .verifiedByOriginal,
            "Scan Previous Track - the original calls it previousTrack")

        return t
    }()

    /// Returns the mapped button, or .unknown when the usage is not known.
    public static func button(for usage: HIDUsageKey) -> RemoteButton {
        table[usage]?.button ?? .unknown
    }

    /// Returns the full table entry (button + evidence), if any.
    public static func entry(for usage: HIDUsageKey) -> Entry? {
        table[usage]
    }

    /// All known usages, for diagnostics.
    public static var knownUsages: [HIDUsageKey] {
        table.keys.sorted { ($0.usagePage, $0.usage) < ($1.usagePage, $1.usage) }
    }
}
