import Foundation
import AppKit
import Accelerate
import AVFoundation
import Carbon.HIToolbox
import Combine
import RemoteCore

setvbuf(stdout, nil, _IOLBF, 0)

// Dependency free self check: run with
//   swift run remote-selftest
// Exits with 0 when every check passes, 1 otherwise.

// The interface strings are asserted in Chinese below. Pin the language so a
// run on an English machine checks the same text.
Localization.select(.simplifiedChinese)

var failures = 0
var checks = 0

func expect(_ condition: Bool, _ message: String) {
    checks += 1
    if condition {
        print("ok   - \(message)")
    } else {
        failures += 1
        print("FAIL - \(message)")
    }
}

func expectEqual<T: Equatable>(_ lhs: T, _ rhs: T, _ message: String) {
    expect(lhs == rhs, "\(message) (got \(lhs), expected \(rhs))")
}

// --- usage map -------------------------------------------------------------
// The table is transcribed from the reference implementation's mapper
// and cross checked against the
// physical keys of the remote.
expectEqual(A1962UsageMap.button(for: HIDUsageKey(usagePage: 0x0C, usage: 0x60)), .home, "0x0C/0x60 is TV / Home")
expectEqual(A1962UsageMap.button(for: HIDUsageKey(usagePage: 0x0C, usage: 0xCD)), .playPause, "0x0C/0xCD is Play / Pause")
expectEqual(A1962UsageMap.button(for: HIDUsageKey(usagePage: 0x01, usage: 0x86)), .menu, "0x01/0x86 is Menu")
expectEqual(A1962UsageMap.button(for: HIDUsageKey(usagePage: 0x0C, usage: 0x30)), .tvPower, "0x0C/0x30 is TV Power")
expectEqual(A1962UsageMap.button(for: HIDUsageKey(usagePage: 0x0C, usage: 0xE9)), .volumeUp, "0x0C/0xE9 is Volume Up")
expectEqual(A1962UsageMap.button(for: HIDUsageKey(usagePage: 0x0C, usage: 0xEA)), .volumeDown, "0x0C/0xEA is Volume Down")
expectEqual(A1962UsageMap.button(for: HIDUsageKey(usagePage: 0x0C, usage: 0xE2)), .mute, "0x0C/0xE2 is Mute")
expectEqual(A1962UsageMap.button(for: HIDUsageKey(usagePage: 0x0C, usage: 0x04)), .siri, "0x0C/0x04 is Siri")
expectEqual(A1962UsageMap.button(for: HIDUsageKey(usagePage: 0x0C, usage: 0x80)), .select, "0x0C/0x80 is Select")
expectEqual(A1962UsageMap.button(for: HIDUsageKey(usagePage: 0x0C, usage: 0xB5)), .fastForward, "0x0C/0xB5 is Next Track")
expectEqual(A1962UsageMap.button(for: HIDUsageKey(usagePage: 0x0C, usage: 0xB6)), .rewind, "0x0C/0xB6 is Previous Track")
// The reference does not map the remaining D-pad usages of the consumer page.
expectEqual(A1962UsageMap.button(for: HIDUsageKey(usagePage: 0x0C, usage: 0x61)), .unknown, "0x0C/0x61 is not mapped by the original")
expectEqual(A1962UsageMap.button(for: HIDUsageKey(usagePage: 0x0C, usage: 0x62)), .unknown, "0x0C/0x62 is not mapped by the original")
expectEqual(A1962UsageMap.button(for: HIDUsageKey(usagePage: 0x0C, usage: 0x63)), .unknown, "0x0C/0x63 is not mapped by the original")
expectEqual(A1962UsageMap.button(for: HIDUsageKey(usagePage: 0x0C, usage: 0x99)), .unknown, "unknown usage falls back")

// Every usage the real A1962 advertises must be mapped.
for usage in [UInt32(0x60), 0xE9, 0xEA, 0xCD, 0x04, 0x30, 0x80] {
    expect(A1962UsageMap.button(for: HIDUsageKey(usagePage: 0x0C, usage: usage)) != .unknown,
           "advertised consumer usage 0x\(String(format: "%02X", usage)) is mapped")
}
expect(A1962UsageMap.button(for: HIDUsageKey(usagePage: 0x01, usage: 0x86)) != .unknown,
       "advertised desktop usage 0x86 is mapped")

// --- permission deep links --------------------------------------------------
expect(Permissions.inputMonitoringPaneURL.scheme == "x-apple.systempreferences",
       "the input monitoring link opens the system settings")
expect(Permissions.inputMonitoringPaneURL.absoluteString.contains("Privacy_ListenEvent"),
       "the input monitoring link points at the input monitoring row")
expect(Permissions.accessibilityPaneURL.absoluteString.contains("Privacy_Accessibility"),
       "the accessibility link points at the accessibility row")
expect(Permissions.privacyPaneURL.absoluteString.contains("?Privacy"),
       "the fallback link points at the privacy pane")

// --- action map ------------------------------------------------------------
expectEqual(DefaultActionMap.action(for: .up), .key(code: 126, modifier: nil), "Up maps to arrow up")
expectEqual(DefaultActionMap.action(for: .down), .key(code: 125, modifier: nil), "Down maps to arrow down")
expectEqual(DefaultActionMap.action(for: .left), .key(code: 123, modifier: nil), "Left maps to arrow left")
expectEqual(DefaultActionMap.action(for: .right), .key(code: 124, modifier: nil), "Right maps to arrow right")
expectEqual(DefaultActionMap.action(for: .volumeUp), .media(.volumeUp), "Volume Up maps to the media key")
expectEqual(DefaultActionMap.action(for: .playPause), .media(.playPause), "Play/Pause maps to the media key")

// Every button must have a defined default action.
for button in RemoteButton.allCases {
    expect(!button.title.isEmpty, "\(button.rawValue) has a title")
    _ = DefaultActionMap.action(for: button)
}

// --- event equality --------------------------------------------------------
expect(RemoteEvent.button(.up, pressed: true, usage: HIDUsageKey(usagePage: 0x0C, usage: 0x60)) == .button(.up, pressed: true, usage: HIDUsageKey(usagePage: 0x0C, usage: 0x60)), "events compare by value")
expect(RemoteEvent.button(.up, pressed: true, usage: HIDUsageKey(usagePage: 0x0C, usage: 0x60)) != .button(.up, pressed: false, usage: HIDUsageKey(usagePage: 0x0C, usage: 0x60)), "press and release differ")

// --- media key construction ----------------------------------------------
// The media key path is NSEvent(systemDefined) -> cgEvent -> CGEventPost.
// Check that the bridge preserves the system defined event type; the actual
// delivery still needs the Accessibility grant, which cannot be checked here.
if let event = NSEvent.otherEvent(with: .systemDefined,
                                  location: .zero,
                                  modifierFlags: [],
                                  timestamp: 0,
                                  windowNumber: 0,
                                  context: nil,
                                  subtype: 8,
                                  data1: (0 << 16) | (0xA << 8),
                                  data2: -1),
   let cg = event.cgEvent {
    expect(cg.type.rawValue == 14, "media key CGEvent keeps the systemDefined type (got \(cg.type.rawValue))")
} else {
    expect(false, "media key CGEvent could be built")
}


// --- A1962 button mask order -------------------------------------------
// Bit i of the 0xFA report is the i-th Input_Button element of the
// consumer control instance. Cross checked against real captures.
let maskSelect = BluetoothGATTSource.buttons(inMask: 0x80)
expect(maskSelect.count == 1 && maskSelect.first?.button == .select,
       "mask 0x80 (bit 7) is the touchpad / Select button")
let maskSiri = BluetoothGATTSource.buttons(inMask: 0x10)
expect(maskSiri.count == 1 && maskSiri.first?.button == .siri,
       "mask 0x10 (bit 4) is the Siri button")
let maskMenu = BluetoothGATTSource.buttons(inMask: 0x20)
expect(maskMenu.count == 1 && maskMenu.first?.button == .menu,
       "mask 0x20 (bit 5) is the Menu button")
let maskTV = BluetoothGATTSource.buttons(inMask: 0x01)
expect(maskTV.count == 1 && maskTV.first?.button == .home,
       "mask 0x01 (bit 0) is the TV / Home button")
let maskPower = BluetoothGATTSource.buttons(inMask: 0x40)
expect(maskPower.count == 1 && maskPower.first?.button == .tvPower,
       "mask 0x40 (bit 6) is the TV Power button")

// --- vendor report decoders -------------------------------------------
// A real 13 byte touch report: one contact, finger down.
var touch = [UInt8](repeating: 0, count: 13)
touch[0] = 1                              // report id / contact count
touch[1] = 0x80                           // finger down
touch[2] = A1962ReportDecoder.touchMarker
touch[6] = 0x00                           // axis A
touch[7] = 0x04                           // axis B, low three bits refine axis A
touch[8] = 0xC0                           // second axis
touch[9] = 0x5B; touch[10] = 0x09; touch[11] = 0x04   // contact id
if let report = A1962ReportDecoder.decodeTouch(payload: touch) {
    expect(report.contacts.count == 1, "a 13 byte payload holds one contact")
    expect(report.isPressed, "bit 7 of byte 1 marks the finger as down")
    let contact = report.contacts[0]
    expect(abs(contact.horizontal - 790.0 / 1472.0) < 0.0001,
           "the first axis uses bias 230 and scale 1472")
    expect(abs(contact.vertical - 4.0 / 104.0) < 0.0001,
           "the second axis uses bias 188 and scale 104")
    // The reference combines the three identifier bytes as
    // window[5] | window[3] << 8 | window[4] << 16.
    expect(contact.contactID == UInt32(0x095B04), "the 24 bit contact id is decoded")
} else {
    expect(false, "the touch payload should decode into a report")
}
var badTouch = touch
badTouch[2] = 0x00
expect(A1962ReportDecoder.decodeTouch(payload: badTouch) == nil,
       "a touch payload without the marker byte is rejected")
expect(A1962ReportDecoder.maximumContactCount(forPayloadLength: 13) == 1,
       "a 13 byte payload can hold one contact")
expect(A1962ReportDecoder.maximumContactCount(forPayloadLength: 20) == 2,
       "a 20 byte payload can hold two contacts")
var touch2 = [UInt8](repeating: 0, count: 20)
touch2[0] = 2
touch2[2] = A1962ReportDecoder.touchMarker
touch2[6] = 0x00; touch2[7] = 0x04; touch2[8] = 0xC0
touch2[13] = 0x10; touch2[14] = 0x05; touch2[15] = 0xC8
if let report = A1962ReportDecoder.decodeTouch(payload: touch2) {
    expect(report.contacts.count == 2, "a 20 byte payload holds two contacts")
    expect(abs(report.contacts[1].horizontal - 1061.0 / 1472.0) < 0.0001,
           "the second contact has its own first axis")
} else {
    expect(false, "the two contact payload should decode")
}

// --- real frames from the capture ---------------------------------------
// Frames taken verbatim from the real capture of the remote (1377 ATT
// notifications, 1369 of them 13 bytes and 8 of them 20 bytes long).
let realTouchFrame: [UInt8] = [0x01, 0x00, 0x32, 0x76, 0x3B, 0x09,
                                0x40, 0x8F, 0xC4, 0x5B, 0x09, 0x04, 0x62]
let realPressedFrame: [UInt8] = [0x01, 0x80, 0x32, 0x11, 0x65, 0x00,
                                  0xF8, 0xAD, 0x0A, 0xCE, 0x9C, 0x3C, 0xA4]
let realTwoTouchFrame: [UInt8] = [0x02, 0x00, 0x32, 0x7A, 0x18, 0x10,
                                   0x54, 0x5B, 0xC0, 0x95, 0x43, 0x03, 0x09,
                                   0x49, 0x1D, 0x09, 0xC0, 0xB2, 0x2E, 0x84]

expectEqual(A1962ReportDecoder.candidateOffsets(reportID: 1, data: realTouchFrame), [0, 1],
             "the candidate offsets of a matching report are 0 and 1")
expectEqual(A1962ReportDecoder.candidateOffsets(reportID: 2, data: realTouchFrame), [],
             "a report whose first byte is not the report id has no candidate offset")

if let report = A1962ReportDecoder.decodeTouch(payload: realTouchFrame) {
    expectEqual(report.contacts.count, 1, "the captured frame holds one contact")
    expect(!report.isPressed, "the captured frame has no finger on the surface")
    let contact = report.contacts[0]
    expectEqual(contact.contactID, UInt32(0x095B04), "the captured contact id is decoded")
    expect(abs(contact.horizontal - 1.0) < 0.0001,
           "the first axis of the captured frame is clamped to 1")
    expect(abs(contact.vertical - 8.0 / 104.0) < 0.0001,
           "the second axis of the captured frame is 8/104")
} else {
    expect(false, "the captured touch frame should decode")
}

if let report = A1962ReportDecoder.decodeTouch(payload: realPressedFrame) {
    expect(report.isPressed, "bit 7 of byte 1 marks the captured frame as pressed")
    let contact = report.contacts[0]
    expectEqual(contact.contactID, UInt32(0x9CCE3C), "the captured pressed contact id is decoded")
    expect(abs(contact.horizontal - 1293.0 / 1472.0) < 0.0001,
           "the first axis of the captured frame uses bias 230 and scale 1472")
    expect(abs(contact.vertical - 77.0 / 104.0) < 0.0001,
           "the second axis of the captured frame uses bias 188 and scale 104")
} else {
    expect(false, "the captured pressed frame should decode")
}

if let report = A1962ReportDecoder.decodeTouch(payload: realTwoTouchFrame) {
    expectEqual(report.contacts.count, 2, "the captured two contact frame holds two contacts")
    let first = report.contacts[0]
    let second = report.contacts[1]
    expectEqual(first.contactID, UInt32(0x439503), "the first contact id is decoded")
    expectEqual(second.contactID, UInt32(0xB2C02E), "the second contact id is decoded")
    expect(abs(first.horizontal - 619.0 / 1472.0) < 0.0001, "the first contact has its own first axis")
    expect(abs(first.vertical - 4.0 / 104.0) < 0.0001, "the first contact has its own second axis")
    expect(abs(second.horizontal - 1118.0 / 1472.0) < 0.0001, "the second contact has its own first axis")
    expect(abs(second.vertical - 76.0 / 104.0) < 0.0001, "the second contact has its own second axis")
} else {
    expect(false, "the captured two contact frame should decode")
}

// The HID stack may hand the report id to the callback on its own, so the
// report value can arrive without its id byte.
if let report = A1962ReportDecoder.decodeTouch(reportID: 1, payload: Array(realTouchFrame.dropFirst())) {
    expectEqual(report.contacts.count, 1, "a report value without its id byte is decoded as well")
    expectEqual(report.contacts[0].contactID, UInt32(0x095B04), "the contact id survives the missing id byte")
} else {
    expect(false, "a report value without its id byte should decode")
}
// --- pointer -----------------------------------------------------------
// The touch surface does not have to be pressed: the position is reported
// either way, the press state (bit 7 of the state byte) is a separate
// thing.  Measured on the real remote: the frames of a plain drag follow
// the same smooth path as the frames of a press.
//
// The tests below are about the axes and the boundaries of a gesture, so the
// pointer runs without acceleration: a movement moves the pointer by exactly
// the movement.
var pointer = TouchPointer(settings: PointerSettings(maxStep: 0.15), tapWindowShare: 1)
pointer.acceleration = TrackpadAcceleration(index: 0)
let resting = TouchFrame(contacts: [TouchContact(horizontal: 0.412, vertical: 0.577, contactID: 1)],
                         isPressed: false)
expect(pointer.delta(for: resting, at: 100.0) == nil,
       "the first frame of a gesture has nothing to compare with")
let moved = TouchFrame(contacts: [TouchContact(horizontal: 0.500, vertical: 0.577, contactID: 1)],
                       isPressed: false)
if let delta = pointer.delta(for: moved, at: 100.015) {
    expect(abs(delta.dx - 0.088 * 1200.0) < 0.0001, "the pointer follows the finger horizontally")
    expect(abs(delta.dy) < 0.0001, "the pointer does not move on an unchanged axis")
} else {
    expect(false, "a frame without a press should move the pointer as well")
}
expect(pointer.delta(for: moved, at: 100.030) == nil,
       "a finger that does not move moves the pointer nowhere")
// The press state does not change anything.
let pressedMoved = TouchFrame(contacts: [TouchContact(horizontal: 0.520, vertical: 0.577, contactID: 1)],
                               isPressed: true)
if let delta = pointer.delta(for: pressedMoved, at: 100.045) {
    expect(abs(delta.dx - 0.020 * 1200.0) < 0.0001, "a pressed frame moves the pointer as well")
} else {
    expect(false, "a pressed frame should move the pointer")
}
// The remote stops the stream when the finger is lifted, so a pause means
// a new gesture: its first frame must not move the pointer.
expect(pointer.delta(for: resting, at: 100.200) == nil, "a new gesture starts from scratch")
// A frame that is too far away from the last one is not a movement.
let jumped = TouchFrame(contacts: [TouchContact(horizontal: 0.900, vertical: 0.577, contactID: 1)],
                        isPressed: false)
expect(pointer.delta(for: jumped, at: 100.215) == nil, "a jump does not move the pointer")
let afterJump = TouchFrame(contacts: [TouchContact(horizontal: 0.920, vertical: 0.577, contactID: 1)],
                           isPressed: false)
if let delta = pointer.delta(for: afterJump, at: 100.230) {
    expect(abs(delta.dx - 0.020 * 1200.0) < 0.0001, "the pointer continues from the new position")
} else {
    expect(false, "the pointer should continue after a jump")
}
// The single step limit is the same for every frame.
expect(abs(PointerSettings.defaults.allowedStep - 1.0) < 0.0001,
       "a frame may move the whole surface: a dropped frame loses its movement")
expect(PointerSettings.defaults.clampedMaxStep == 1.0, "the single step limit has a default")
expect(PointerSettings.defaults.clampedGestureTimeout == 0.12, "the gesture pause has a default")

// The three robustness values are constants now: the settings window has one
// slider for the pointer, and neither a stored nor an imported value can bring
// the old ones back.
expectEqual(PointerSettings.fixedMaxStep, 1.0, "the single step limit is a constant")
expectEqual(PointerSettings.fixedGestureTimeout, 0.12, "the gesture pause is a constant")
do {
    let forced = PointerSettings(maxStep: 1, gestureTimeout: 0.05).clamped
    expectEqual(forced.maxStep, PointerSettings.fixedMaxStep, "clamping forces the step limit")
    expectEqual(forced.gestureTimeout, PointerSettings.fixedGestureTimeout,
                "clamping forces the gesture pause")

    let suite = "mac-sir.selftest.pointerfixed"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    defaults.set(0.05, forKey: "mac-sir.pointer.gestureTimeout")
    defaults.set(1.0, forKey: "mac-sir.pointer.maxStep")
    let loaded = PointerSettingsStorage.load(from: defaults)
    expectEqual(loaded.gestureTimeout, PointerSettings.fixedGestureTimeout,
                "a stored gesture pause is ignored")
    expectEqual(loaded.maxStep, PointerSettings.fixedMaxStep, "a stored step limit is ignored")
    defaults.removePersistentDomain(forName: suite)
}

// --- the gaps between the touch frames --------------------------------------
do {
    var gaps = TouchGapStatistics()
    let timeout = 0.12
    for index in 0...TouchGapStatistics.capacity {
        gaps.note(frameAt: Double(index) * 0.015, hasContact: true, gestureTimeout: timeout)
    }
    expect(gaps.isFull, "the gap statistics fill up")
    if let summary = gaps.take() {
        expectEqual(summary.count, TouchGapStatistics.capacity, "every gap but the first counts")
        expect(abs(summary.median - 0.015) < 0.0001, "the median gap is the frame interval")
        expect(abs(summary.maximum - 0.015) < 0.0001, "the longest gap is the frame interval")
        expectEqual(summary.splits, 0, "no gap is longer than the gesture timeout")
    } else {
        expect(false, "a full statistics set has a summary")
    }
    expect(gaps.take() == nil, "taking the summary empties the statistics")

    var split = TouchGapStatistics()
    split.note(frameAt: 0.0, hasContact: true, gestureTimeout: timeout)
    split.note(frameAt: 0.015, hasContact: true, gestureTimeout: timeout)
    split.note(frameAt: 0.300, hasContact: true, gestureTimeout: timeout)
    split.note(frameAt: 0.315, hasContact: true, gestureTimeout: timeout)
    if let summary = split.take() {
        expectEqual(summary.count, 3, "three gaps were collected")
        expectEqual(summary.splits, 1, "the long gap counts as a split")
        expect(abs(summary.maximum - 0.285) < 0.0001, "the longest gap is the long one")
    } else {
        expect(false, "the gaps have a summary")
    }

    var lifted = TouchGapStatistics()
    lifted.note(frameAt: 0.0, hasContact: true, gestureTimeout: timeout)
    lifted.note(frameAt: 5.0, hasContact: false, gestureTimeout: timeout)
    lifted.note(frameAt: 5.5, hasContact: true, gestureTimeout: timeout)
    expect(lifted.take() == nil, "a lifted finger ends the contact, so no gap is counted")

    // A pause of half a second is a lifted finger, not a stall of the stream.
    var pause = TouchGapStatistics()
    pause.note(frameAt: 0.0, hasContact: true, gestureTimeout: timeout)
    pause.note(frameAt: 2.0, hasContact: true, gestureTimeout: timeout)
    if let summary = pause.take() {
        expectEqual(summary.count, 0, "a long pause is not counted as a gap")
        expectEqual(summary.lifts, 1, "it is counted as a lift")
    } else {
        expect(false, "the pause has a summary")
    }

    // The tracker counts what it drops.
    var counting = TouchTracker()
    let countingSettings = PointerSettings(speed: 1000, invertVertical: false, maxStep: 0.15)
    _ = counting.movement(for: TouchFrame(contacts: [TouchContact(horizontal: 0.5, vertical: 0.5, contactID: 1)],
                                            isPressed: false), at: 0.0, settings: countingSettings)
    _ = counting.movement(for: TouchFrame(contacts: [TouchContact(horizontal: 0.9, vertical: 0.5, contactID: 1)],
                                            isPressed: false), at: 0.015, settings: countingSettings)
    expectEqual(counting.droppedJumps, 1, "a frame that jumps is counted as dropped")
    _ = counting.movement(for: TouchFrame(contacts: [TouchContact(horizontal: 0.91, vertical: 0.5, contactID: 1)],
                                            isPressed: false), at: 1.0, settings: countingSettings)
    expectEqual(counting.droppedSplits, 1, "a frame after a pause is counted as a split")

    // A pause on a route that reports the lift is not a lift.
    var trackerGap = TouchTracker()
    let gapSettings = PointerSettings.defaults
    let before = TouchFrame(contacts: [TouchContact(horizontal: 0.30, vertical: 0.50, contactID: 1)],
                             isPressed: false)
    let after = TouchFrame(contacts: [TouchContact(horizontal: 0.32, vertical: 0.50, contactID: 1)],
                            isPressed: false)
    _ = trackerGap.movement(for: before, at: 100.0, settings: gapSettings)
    let splitMovement = trackerGap.movement(for: after, at: 100.5, settings: gapSettings)
    expect(splitMovement == nil, "a pause longer than the gesture timeout starts a new gesture")
    expect(trackerGap.startsNewGesture, "and says so")
    var trackerKept = TouchTracker()
    _ = trackerKept.movement(for: before, at: 100.0, settings: gapSettings)
    let keptMovement = trackerKept.movement(for: after, at: 100.5, settings: gapSettings, continues: true)
    expect(keptMovement != nil, "a pause the caller calls a continuation keeps the movement")
    expect(!trackerKept.startsNewGesture, "and does not start a new gesture")
}

// --- HCI capture: text parser -----------------------------------------
// A real line of Apple's nhdr capture, as produced by packetlogger.
let realLine = "Dec 04 09:43:53.433  C08X41ACJ90P  0x005C  RECV  5C 20 14 00 10 00 04 00 1B 23 00 01 00 32 76 3B 09 40 8F C4 5B 09 04 62"
let parsedLine = PacketLoggerTextParser.parse(line: realLine)
expect(parsedLine != nil, "a packetlogger text line is recognised")
expectEqual(parsedLine?.direction, .recv, "the direction column is read")
expectEqual(parsedLine?.connectionHandle, 0x005C, "the connection handle column is read")
expectEqual(parsedLine?.deviceName, "C08X41ACJ90P", "the device name column is read")
expectEqual(parsedLine?.bytes.first, 0x02, "the nhdr record becomes a plain HCI ACL packet")
expectEqual(parsedLine?.bytes.count, 25, "the L2CAP header stays inside the HCI payload")
expect(PacketLoggerTextParser.parse(line: "some unrelated log line") == nil, "a non packet line is ignored")
expect(PacketLoggerTextParser.parse(line: "") == nil, "an empty line is ignored")

let sendLine = PacketLoggerTextParser.parse(line: "Dec 04 09:43:53.433  C08X41ACJ90P  0x0011  SEND  5C 20 14 00 10 00 04 00 1B 23 00")
expectEqual(sendLine?.direction, .send, "SEND is read as send")
expectEqual(sendLine?.connectionHandle, 0x0011, "a second handle value is read")

// --- HCI capture: frame codec -------------------------------------------
let samplePacket = HCIPacket(direction: .recv, connectionHandle: 0x0040, bytes: [0x02, 0x01, 0x02])
let encoded = HCIFrameCodec.encode(samplePacket)
expectEqual(encoded.count, HCIFrameCodec.headerLength + 3, "the frame carries the header and the payload")
let decoded = HCIFrameCodec.decode(encoded)
expectEqual(decoded?.packet, samplePacket, "a frame survives the codec round trip")
expectEqual(decoded?.consumed, encoded.count, "the codec reports the consumed length")
expect(HCIFrameCodec.decode(encoded.prefix(3)) == nil, "an incomplete frame is not decoded")

// --- BLE reassembler -----------------------------------------------------
func makeACL(handle: UInt16, channelID: UInt16, attValue: [UInt8], boundary: UInt8) -> [UInt8] {
    var att: [UInt8] = [0x1B, 0x2A, 0x00]
    att.append(contentsOf: attValue)
    var l2cap: [UInt8] = [UInt8(att.count & 0xFF), UInt8((att.count >> 8) & 0xFF),
                          UInt8(channelID & 0xFF), UInt8((channelID >> 8) & 0xFF)]
    l2cap.append(contentsOf: att)
    var packet: [UInt8] = [0x02, UInt8(handle & 0xFF), UInt8((handle >> 8) & 0xFF) | (boundary << 4),
                           UInt8(l2cap.count & 0xFF), UInt8((l2cap.count >> 8) & 0xFF)]
    packet.append(contentsOf: l2cap)
    return packet
}

let reassembler = BLEHIDReassembler()
let buttonReport = makeACL(handle: 0x0040, channelID: BLEHIDReassembler.attChannelID,
                           attValue: [0xFA, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00], boundary: 0b10)
let extracted = reassembler.consume(buttonReport)
expectEqual(extracted.count, 1, "one ATT notification yields one HID report")
expectEqual(extracted.first?.reportID, 0xFA, "the report id is taken from the notification value")
expectEqual(extracted.first?.payload.count, 8, "the report value is kept including the report id")
expectEqual(extracted.first?.attributeHandle, 0x002A, "the ATT attribute handle is kept")

// A fragmented ACL PDU must be rebuilt before the report shows up.
let fragmented = BLEHIDReassembler()
let full = makeACL(handle: 0x0040, channelID: BLEHIDReassembler.attChannelID,
                   attValue: [0xFA, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00], boundary: 0b10)
let split = full.count / 2
var firstPart = Array(full[0..<split])
firstPart[3] = UInt8((split - 5) & 0xFF)
firstPart[4] = UInt8(((split - 5) >> 8) & 0xFF)
var secondPart: [UInt8] = [0x02, 0x40, 0x10, 0x00, 0x00]   // packet boundary flag 0b01 = continuation
secondPart.append(contentsOf: full[split...])
secondPart[3] = UInt8((secondPart.count - 5) & 0xFF)
secondPart[4] = UInt8(((secondPart.count - 5) >> 8) & 0xFF)
expect(fragmented.consume(firstPart).isEmpty, "a fragment alone yields no report")
expectEqual(fragmented.consume(secondPart).count, 1, "the second fragment completes the report")

// --- report mapping ------------------------------------------------------
// A 13 byte touch report must not be dropped: the reference also has a
// 25 byte report with the same report id 1, so the length is what tells
// the touch reports apart.
let touchEvent = A1962ReportMapper.event(for: HIDReport(reportID: 1,
                                                        payload: realTouchFrame,
                                                        attributeHandle: 0x0023))
if case let .touch(frame) = touchEvent {
    expectEqual(frame.contacts.count, 1, "a touch report becomes a touch event")
    expectEqual(frame.contacts[0].contactID, UInt32(0x095B04), "the mapped event carries the decoded contact")
} else {
    expect(false, "a touch report should become a touch event")
}
// End to end: the real capture line -> nhdr -> HCI -> ATT -> touch event.
let endToEnd = BLEHIDReassembler().consume(parsedLine!.bytes)
expectEqual(endToEnd.count, 1, "the captured line yields one reassembled report")
if let event = A1962ReportMapper.event(for: endToEnd[0]) {
    if case let .touch(frame) = event {
        expectEqual(frame.contacts.count, 1, "the captured line decodes into one contact")
        expectEqual(frame.contacts[0].contactID, UInt32(0x095B04), "the captured line carries the right contact id")
        expect(abs(frame.contacts[0].vertical - 8.0 / 104.0) < 0.0001, "the captured line decodes the second axis")
    } else {
        expect(false, "the captured line should decode into a touch event")
    }
} else {
    expect(false, "the captured line should produce an event")
}

// --- capture file --------------------------------------------------------
let fileRecords = HCIFrameCodec.encode(HCIPacket(direction: .send, connectionHandle: 0x0007, deviceName: "Remote", bytes: [0x01, 0x0C, 0x03]))
    + HCIFrameCodec.encode(HCIPacket(direction: .recv, connectionHandle: 0x0007, deviceName: "Remote", bytes: [0x04, 0x0E]))
expectEqual(HCICaptureFile.packets(in: fileRecords).count, 2, "a capture file yields every record")
expectEqual(HCICaptureFile.packets(in: fileRecords).first?.bytes, [0x01, 0x0C, 0x03], "the first record is intact")
expectEqual(HCICaptureFile.packets(in: fileRecords).first?.deviceName, "Remote", "the device name survives the round trip")

// The first record layout had no device name and no magic byte.
var legacy = Data([0x00, 0x07, 0x00, 0x03, 0x00, 0x00, 0x00, 0x01, 0x0C, 0x03])
legacy.append(contentsOf: [0x01, 0x07, 0x00, 0x02, 0x00, 0x00, 0x00, 0x04, 0x0E])
expectEqual(HCICaptureFile.packets(in: legacy).count, 2, "an older capture file is still readable")
expectEqual(HCICaptureFile.packets(in: legacy).first?.bytes, [0x01, 0x0C, 0x03], "the older layout keeps its payload")

// --- the first byte of an nhdr record is the connection handle ----------
// The first capture of the A1962 had the connection handle 0x5C, the next one
// 0x4B.  The first byte of an nhdr record is that handle, NOT a fixed record
// type - a parser that looks for 0x5C drops every record of the other
// session, which looks like "the capture runs but nothing arrives".
let handleRecord: [UInt8] = [
    0x4B,                             // connection handle
    0x20,                             // HCI packet boundary flags
    0x14, 0x00,                       // HCI data length (20)
    0x10, 0x00,                       // L2CAP length (16)
    0x04, 0x00,                       // L2CAP channel id (ATT)
    0x1B, 0x23, 0x00,                 // ATT handle value notification, handle
    0x01, 0x00, 0x32, 0x3E, 0xBD, 0x09, 0x06, 0x29, 0xE0, 0x88, 0x4C, 0x12, 0xA3,
]
let normalizedHandleRecord = PacketLoggerTextParser.normalize(handleRecord, connectionHandle: 0x004B)
expectEqual(normalizedHandleRecord.first, 0x02, "an nhdr record becomes a plain HCI ACL packet")
expectEqual(normalizedHandleRecord.count, 25, "the normalised record keeps its payload")
expectEqual(BLEHIDReassembler().consume(normalizedHandleRecord).count, 1,
            "a record with the connection handle 0x4B yields a report as well")
expectEqual(PacketLoggerTextParser.normalize(handleRecord).first, 0x02,
            "the record is recognised without the connection handle as well")

// The normalisation must not run twice: a plain HCI packet stays as it is.
expectEqual(PacketLoggerTextParser.normalize(normalizedHandleRecord, connectionHandle: 0x004B).count, 25,
            "normalising a plain HCI packet changes nothing")

// --- daemon status --------------------------------------------------------
let runningStatus = HCIDaemonStatus(toolState: .running, detail: "", packetCount: 1377, reportCount: 1377)
let statusEncoder = JSONEncoder()
statusEncoder.dateEncodingStrategy = .iso8601
if let statusData = try? statusEncoder.encode(runningStatus) {
    let statusDecoder = JSONDecoder()
    statusDecoder.dateDecodingStrategy = .iso8601
    let decoded = try? statusDecoder.decode(HCIDaemonStatus.self, from: statusData)
    expectEqual(decoded?.toolState, .running, "the daemon status survives the round trip")
    expectEqual(decoded?.packetCount, 1377, "the daemon status keeps the packet count")
    expect(decoded?.isBroken == false, "a running capture is not broken")
} else {
    expect(false, "the daemon status should be encodable")
}
expect(HCIDaemonStatus(toolState: .exited, detail: "missing framework").isBroken, "an exited capture is broken")
expect(HCIDaemonStatus(toolState: .missing).isBroken, "a missing capture tool is broken")
expect(!HCIDaemonStatus(toolState: .starting).isBroken, "a starting capture is not broken yet")

// --- on-demand capture ----------------------------------------------------
expectEqual(HCICaptureCommand.parse("capture on"), .on, "the daemon reads the capture on command")
expectEqual(HCICaptureCommand.parse("capture off\n"), .off, "a trailing newline is not part of the command")
expect(HCICaptureCommand.parse("capture") == nil, "a truncated line is not a command")
expect(HCICaptureCommand.parse("") == nil, "an empty line is not a command")
expectEqual(HCICaptureCommand.on.line, "capture on\n", "a command is one line on the wire")

let untouched = HCICaptureLeaseRegistry()
expect(untouched.apply(.on, from: 7), "a command of a client that is not connected changes nothing")
expect(!untouched.isManaged, "and does not move the daemon into the managed mode")
expectEqual(untouched.clientCount, 0, "nor is that client registered")
expectEqual(untouched.wantingCount, 0, "and it wants nothing")

let leases = HCICaptureLeaseRegistry()
expect(leases.shouldRun, "a daemon nobody has talked to captures, the way it always did")
expect(!leases.isManaged, "and is not managed yet")
leases.connect(1)
expect(leases.shouldRun, "a client that says nothing changes nothing")
expect(!leases.apply(.off, from: 1), "the first command moves the daemon into the managed mode and stops the tool")
expect(leases.isManaged, "the daemon is managed from the first command on")
expect(leases.apply(.on, from: 1), "a client that wants the capture gets it")
leases.connect(2)
expect(leases.apply(.on, from: 2), "a second client wants the capture as well")
expect(leases.apply(.off, from: 1), "one client releasing does not stop the tool another one wants")
expectEqual(leases.wantingCount, 1, "one client still wants the capture")
leases.disconnect(2)
expect(!leases.shouldRun, "the tool stops when the last client that wanted it is gone")
leases.disconnect(1)
expect(!leases.shouldRun, "and stays stopped when nobody is connected")
leases.connect(3)
expect(!leases.shouldRun, "a new client that says nothing does not bring the tool back")
expect(leases.apply(.on, from: 3), "until it asks for the capture")
expectEqual(leases.clientCount, 1, "the registry only holds the clients that are connected")

let standby = HCIDaemonStatus(toolState: .standby)
expect(!standby.isBroken, "standing by is not broken")
expect(standby.summary.contains("按需待命"), "standing by says so in the line for the panel")
let onDemandDecoder = JSONDecoder()
onDemandDecoder.dateDecodingStrategy = .iso8601
if let standbyData = try? statusEncoder.encode(standby),
   let decoded = try? onDemandDecoder.decode(HCIDaemonStatus.self, from: standbyData) {
    expectEqual(decoded.toolState, .standby, "the standby state survives the round trip")
    expectEqual(decoded.protocolVersion, HCIDaemonStatus.currentProtocolVersion,
                "a new daemon says which protocol it speaks")
} else {
    expect(false, "the standby status should be encodable")
}
let oldStatusJSON = Data("""
{"toolState":"running","detail":"","packetCount":12,"reportCount":3,"updatedAt":"2026-12-11T06:41:00Z"}
""".utf8)
let oldStatus = try? onDemandDecoder.decode(HCIDaemonStatus.self, from: oldStatusJSON)
expectEqual(oldStatus?.toolState, .running, "the status of an old daemon still decodes")
expect(oldStatus?.protocolVersion == nil, "and says nothing about a protocol, which is how an old daemon is recognised")

// --- the status the daemon writes -----------------------------------------
// The daemon says how long the capture tool needed to come up the last time:
// the app waits twice as long before it falls back to the Mac microphone.
let statusWithStartup = HCIDaemonStatus(toolState: .running, detail: "", packetCount: 5, reportCount: 4, lastStartupMs: 250)
if let startupData = try? statusEncoder.encode(statusWithStartup),
   let decodedStartup = try? onDemandDecoder.decode(HCIDaemonStatus.self, from: startupData) {
    expectEqual(decodedStartup.lastStartupMs, 250, "the status carries the time the capture tool needed")
} else {
    expect(false, "the status with a startup time should be encodable")
}
expect(oldStatus?.lastStartupMs == nil, "the status of an old daemon has no startup time")

// The daemon rewrites the timestamp of its status file every two seconds:
// a status that says the same thing must not look like a new one.
let contentBase = HCIDaemonStatus(toolState: .running,
                                   detail: "ok",
                                   packetCount: 7,
                                   reportCount: 3,
                                   protocolVersion: HCIDaemonStatus.currentProtocolVersion,
                                   updatedAt: Date(timeIntervalSince1970: 100))
let contentSame = HCIDaemonStatus(toolState: .running,
                                   detail: "ok",
                                   packetCount: 7,
                                   reportCount: 3,
                                   protocolVersion: HCIDaemonStatus.currentProtocolVersion,
                                   updatedAt: Date(timeIntervalSince1970: 9_999))
expect(contentBase.hasSameContent(as: contentSame),
       "a status that differs in nothing but its timestamp says the same thing")
expect(contentBase != contentSame, "but the two are not equal")
expect(!contentBase.hasSameContent(as: HCIDaemonStatus(toolState: .standby,
                                                        detail: "ok",
                                                        packetCount: 7,
                                                        reportCount: 3,
                                                        protocolVersion: HCIDaemonStatus.currentProtocolVersion)),
       "a different tool state is a different status")
expect(!contentBase.hasSameContent(as: HCIDaemonStatus(toolState: .running,
                                                        detail: "ok",
                                                        packetCount: 8,
                                                        reportCount: 3,
                                                        protocolVersion: HCIDaemonStatus.currentProtocolVersion)),
       "a different packet count is a different status")
expect(!contentBase.hasSameContent(as: HCIDaemonStatus(toolState: .running,
                                                        detail: "ok",
                                                        packetCount: 7,
                                                        reportCount: 3,
                                                        protocolVersion: HCIDaemonStatus.currentProtocolVersion,
                                                        lastStartupMs: 900)),
       "a different startup time is a different status")

// The timeout for the first voice frame is measured before every session.
do {
    var scheduled: [(TimeInterval, () -> Void)] = []
    let capture = A1962VoiceCapture(prefersRemote: { true },
                                    decoderFactory: { FakeVoiceDecoder() },
                                    fallback: nil,
                                    schedule: { delay, work in scheduled.append((delay, work)) })
    capture.firstFrameTimeout = 0.25
    try capture.start(onBuffer: { _ in }, onLevel: { _ in }, onError: { _ in })
    expectEqual(scheduled.first?.0, 0.25, "the first frame timeout can be set before the run starts")
    capture.stop()
}

// The timeout itself: twice the time the capture tool needed, plus a second.
expectEqual(VoiceFirstFrameTimeout.forStartup(milliseconds: nil), 4, "an unknown start of the tool waits four seconds")
expectEqual(VoiceFirstFrameTimeout.forStartup(milliseconds: 0), 4, "a start that was never measured waits four seconds")
expectEqual(VoiceFirstFrameTimeout.forStartup(milliseconds: 250), 1.5, "a quick start never waits less than a second and a half")
expectEqual(VoiceFirstFrameTimeout.forStartup(milliseconds: 3000), 7, "a start of three seconds waits seven")
expectEqual(VoiceFirstFrameTimeout.forStartup(milliseconds: 100_000), 15, "the wait is capped at fifteen seconds")

// --- capture on demand ----------------------------------------------------
expect(!CaptureDemandPolicy(isOnDemand: true, voiceSession: false, hciPanelOpen: false, multitouchAvailable: true).wantsCapture,
       "nothing needs the capture: the tool stays off")
expect(CaptureDemandPolicy(isOnDemand: true, voiceSession: true, hciPanelOpen: false, multitouchAvailable: true).wantsCapture,
       "a voice session needs the capture")
expect(CaptureDemandPolicy(isOnDemand: true, voiceSession: false, hciPanelOpen: true, multitouchAvailable: true).wantsCapture,
       "the HCI panel needs the capture")
expect(CaptureDemandPolicy(isOnDemand: true, voiceSession: false, hciPanelOpen: false, multitouchAvailable: false).wantsCapture,
       "without MultitouchSupport the capture is the route the touch frames arrive over")
expect(CaptureDemandPolicy(isOnDemand: false, voiceSession: false, hciPanelOpen: false, multitouchAvailable: true).wantsCapture,
       "with on-demand off the tool always runs")

let captureSuite = "mac-sir.selftest.capture"
let captureDefaults = UserDefaults(suiteName: captureSuite)!
captureDefaults.removePersistentDomain(forName: captureSuite)
expect(CaptureSettingsStorage.load(from: captureDefaults).isOnDemand, "capture on demand is on by default")
CaptureSettingsStorage.save(CaptureSettings(isOnDemand: false), to: captureDefaults)
expect(!CaptureSettingsStorage.load(from: captureDefaults).isOnDemand, "and the choice round trips")
captureDefaults.removePersistentDomain(forName: captureSuite)

// --- HCI frame codec: the offset read and the cursor ----------------------
// The decoder reads the record where it is: the same bytes have to give the
// same packets and the same consumed length, no matter whether the record is
// read from the start of a buffer or from the middle of one.

// The current layout, written out by hand:
//   direction, handle (u16 LE), magic, name length, name, length (u32 LE), payload
let knownFrame = Data([0x01, 0x34, 0x12, 0xA1, 0x02, 0x48, 0x69,
                       0x03, 0x00, 0x00, 0x00, 0xAA, 0xBB, 0xCC])
let knownDecoded = HCIFrameCodec.decode(knownFrame)
expectEqual(knownDecoded?.packet.direction, .send, "the known frame is a sent packet")
expectEqual(knownDecoded?.packet.connectionHandle, 0x1234, "the known frame carries its handle")
expectEqual(knownDecoded?.packet.deviceName, "Hi", "the known frame carries its name")
expectEqual(knownDecoded?.packet.bytes, [0xAA, 0xBB, 0xCC], "the known frame carries its payload")
expectEqual(knownDecoded?.consumed, 14, "the known frame is fourteen bytes long")

// The first layout, written out by hand: direction, handle, length (u32 LE), payload
let knownLegacy = Data([0x00, 0x07, 0x00, 0x03, 0x00, 0x00, 0x00, 0x01, 0x0C, 0x03])
let knownLegacyDecoded = HCIFrameCodec.decode(knownLegacy)
expectEqual(knownLegacyDecoded?.packet.direction, .recv, "the known old frame is a received packet")
expectEqual(knownLegacyDecoded?.packet.connectionHandle, 0x0007, "the known old frame carries its handle")
expectEqual(knownLegacyDecoded?.packet.deviceName, "", "the known old frame has no device name")
expectEqual(knownLegacyDecoded?.packet.bytes, [0x01, 0x0C, 0x03], "the known old frame carries its payload")
expectEqual(knownLegacyDecoded?.consumed, 10, "the known old frame is ten bytes long")

// Every prefix of a record is too short: the decoder asks for more bytes
// instead of reading past the end of the buffer.
for cut in 0..<knownFrame.count {
    expect(HCIFrameCodec.decode(knownFrame.prefix(cut)) == nil,
           "a frame that is cut after \(cut) bytes is not decoded")
}
for cut in 0..<knownLegacy.count {
    expect(HCIFrameCodec.decode(knownLegacy.prefix(cut)) == nil,
           "an old frame that is cut after \(cut) bytes is not decoded")
}
expect(HCIFrameCodec.decode(knownFrame, at: knownFrame.count) == nil,
       "a frame that starts behind the end of the buffer is not decoded")
expect(HCIFrameCodec.decode(knownFrame, at: knownFrame.count - 1) == nil,
       "a frame that starts one byte too late is not decoded")

// A buffer with several records is read with a cursor, and it gives the
// same packets as the records read one by one.
let cursorRecordOne = HCIFrameCodec.encode(HCIPacket(direction: .send,
                                                      connectionHandle: 0x0011,
                                                      deviceName: "A",
                                                      bytes: [0x01, 0x02]))
let cursorRecordTwo = knownLegacy
let cursorRecordThree = HCIFrameCodec.encode(HCIPacket(direction: .recv,
                                                        connectionHandle: 0x0022,
                                                        deviceName: "B",
                                                        bytes: [0x04, 0x05, 0x06, 0x07]))
let cursorBuffer = cursorRecordOne + cursorRecordTwo + cursorRecordThree

var cursorPackets: [HCIPacket] = []
var cursorConsumed: [Int] = []
var cursorOffset = 0
while true {
    guard let (packet, consumed) = HCIFrameCodec.decode(cursorBuffer, at: cursorOffset) else { break }
    cursorPackets.append(packet)
    cursorConsumed.append(consumed)
    cursorOffset += consumed
}
expectEqual(cursorPackets.count, 3, "the cursor reads every record of the buffer")
expectEqual(cursorOffset, cursorBuffer.count, "the cursor consumes the whole buffer")
expectEqual(cursorConsumed, [cursorRecordOne.count, cursorRecordTwo.count, cursorRecordThree.count],
            "the cursor reports the length of every record")
let oneByOne = [cursorRecordOne, cursorRecordTwo, cursorRecordThree].compactMap { HCIFrameCodec.decode($0)?.packet }
expectEqual(oneByOne.count, 3, "the records read one by one give three packets")
expectEqual(cursorPackets, oneByOne, "the cursor gives the same packets as the records read one by one")
expectEqual(HCICaptureFile.packets(in: cursorBuffer), cursorPackets,
            "the capture file gives the same packets as the cursor")

// The record behind the first one is read the same way from the buffer and
// from the suffix that starts there.
expectEqual(HCIFrameCodec.decode(cursorBuffer, at: cursorRecordOne.count)?.packet,
            HCIFrameCodec.decode(cursorRecordTwo + cursorRecordThree)?.packet,
            "the second record is the same with an offset and without one")
expectEqual(HCIFrameCodec.decode(cursorBuffer, at: cursorRecordOne.count)?.consumed,
            cursorRecordTwo.count,
            "the second record is as long with an offset and without one")

// A buffer whose last record is cut gives the records that are complete.
let cutBuffer = cursorBuffer.prefix(cursorBuffer.count - 3)
var cutPackets: [HCIPacket] = []
var cutOffset = 0
while true {
    guard let (packet, consumed) = HCIFrameCodec.decode(cutBuffer, at: cutOffset) else { break }
    cutPackets.append(packet)
    cutOffset += consumed
}
expectEqual(cutPackets.count, 2, "a buffer whose last record is cut gives the complete records")
expectEqual(cutPackets, Array(oneByOne.prefix(2)), "and they are the same packets")

// The line of a log entry is made when it is asked for; the text is the one
// of the formatter.
var packetLog = HCIPacketLog(limit: 4)
let loggedPacket = HCIPacket(direction: .recv,
                              connectionHandle: 0x004B,
                              deviceName: "Siri Remote",
                              bytes: [0x02, 0x4B, 0x20, 0x14, 0x00],
                              timeOfDay: 3_723.456)
packetLog.append(loggedPacket, at: 12.5)
expect(packetLog.entries.first?.line == HCIPacketFormatter.line(for: loggedPacket),
       "the line of an entry is the line of the formatter")
expectEqual(packetLog.entries.first?.at, 12.5, "the entry keeps the time it was made")
expectEqual(packetLog.entries.first?.packet, loggedPacket, "the entry keeps its packet")
let packetWithoutTime = HCIPacket(direction: .send, connectionHandle: 0x0001, bytes: [0x01, 0x02])
packetLog.append(packetWithoutTime, at: 13.0)
expect(packetLog.entries.first?.line == HCIPacketFormatter.line(for: packetWithoutTime),
       "the line of an entry without a time is the line of the formatter")
expect((packetLog.entries.first?.line ?? "").contains("--:--:--.---"),
       "a packet without a time shows the placeholder")
expectEqual(packetLog.entries.count, 2, "both packets are in the log")

// --- button gestures -----------------------------------------------------
// The recogniser turns the press and release edges of a button into
// gestures.  The times are seconds on an arbitrary clock, so every case
// below is fully deterministic.

func feed(_ recognizer: inout ButtonGestureRecognizer,
          _ edges: [(pressed: Bool, time: TimeInterval)],
          button: RemoteButton = .menu) -> [ButtonGesture] {
    var seen: [ButtonGesture] = []
    for edge in edges {
        seen.append(contentsOf: recognizer.handle(pressed: edge.pressed, for: button, at: edge.time))
    }
    return seen
}

var tapRecognizer = ButtonGestureRecognizer()
expectEqual(feed(&tapRecognizer, [(true, 0.0), (false, 0.1)]),
            [.press, .release, .click],
            "a short press is press, release and click")

// A release without a press is not a gesture.
var strayRecognizer = ButtonGestureRecognizer()
expect(strayRecognizer.handle(pressed: false, for: .menu, at: 0.0).isEmpty,
       "a release without a press is ignored")

// The threshold is inclusive and uses exact binary fractions.
var longRecognizer = ButtonGestureRecognizer()
expectEqual(feed(&longRecognizer, [(true, 0.0), (false, 0.25)]),
            [.press, .release, .click],
            "a press shorter than the threshold is a click")
var thresholdRecognizer = ButtonGestureRecognizer()
expectEqual(feed(&thresholdRecognizer, [(true, 0.0), (false, 0.5)]),
            [.press, .release, .longPress],
            "a press that reaches the threshold is a long press")
var longReleaseRecognizer = ButtonGestureRecognizer()
expectEqual(feed(&longReleaseRecognizer, [(true, 0.0), (false, 0.75)]),
            [.press, .release, .longPress],
            "a long press is recognised on the release edge as well")

// The timer fires a long press while the button is still held.
var heldRecognizer = ButtonGestureRecognizer()
_ = heldRecognizer.handle(pressed: true, for: .menu, at: 0.0)
expect(heldRecognizer.fireDue(at: 0.25).isEmpty,
       "a button held for less than the threshold has no long press yet")
let due = heldRecognizer.fireDue(at: 0.5)
expectEqual(due.count, 1, "one held button yields one long press")
expectEqual(due.first?.button, .menu, "the long press belongs to the held button")
expectEqual(due.first?.gesture, .longPress, "the due gesture is a long press")
expect(heldRecognizer.fireDue(at: 0.9).isEmpty, "a long press fires only once")
expectEqual(heldRecognizer.handle(pressed: false, for: .menu, at: 1.0), [.release],
            "a long press does not also deliver a click")

// Two buttons held at the same time: fireDue walks the whole table.
var twoButtons = ButtonGestureRecognizer()
_ = twoButtons.handle(pressed: true, for: .menu, at: 0.0)
_ = twoButtons.handle(pressed: true, for: .up, at: 0.125)
let bothDue = twoButtons.fireDue(at: 0.625)
expectEqual(bothDue.count, 2, "two held buttons yield two long presses")
expectEqual(Set(bothDue.map(\.button)), Set([.menu, .up]), "both held buttons are reported")
expectEqual(twoButtons.handle(pressed: false, for: .menu, at: 0.75), [.release],
            "the first button does not click after its long press")
expectEqual(twoButtons.handle(pressed: false, for: .up, at: 0.875), [.release],
            "the second button does not click after its long press")

// A disconnect while a button is held must not fire a long press later.
var resetRecognizer = ButtonGestureRecognizer()
_ = resetRecognizer.handle(pressed: true, for: .menu, at: 0.0)
resetRecognizer.reset()
expect(resetRecognizer.fireDue(at: 5.0).isEmpty, "a reset forgets a held button")
expect(resetRecognizer.handle(pressed: false, for: .menu, at: 5.125).isEmpty,
       "a reset forgets the press edge as well")

// Double click: the second press inside the window is a double click, and
// the click of the first tap is not delayed or swallowed.
var doubleRecognizer = ButtonGestureRecognizer()
expectEqual(feed(&doubleRecognizer, [(true, 0.0), (false, 0.125), (true, 0.25)]),
            [.press, .release, .click, .doubleClick, .press],
            "a second press inside the window is a double click")

// The window limit is inclusive; 0.25 and 0.375 are exact in binary.
let windowRecognizer = ButtonGestureRecognizer(configuration: .init(holdThreshold: 0.5,
                                                                    doubleClickWindow: 0.25))
var limitRecognizer = windowRecognizer
expectEqual(feed(&limitRecognizer, [(true, 0.0), (false, 0.25), (true, 0.5)]),
            [.press, .release, .click, .doubleClick, .press],
            "a second press exactly at the window limit is still a double click")
var pastLimitRecognizer = windowRecognizer
expectEqual(feed(&pastLimitRecognizer, [(true, 0.0), (false, 0.25), (true, 0.625)]),
            [.press, .release, .click, .press],
            "a second press past the window limit is a new press")

// Only a short press can be the first half of a double click.
var afterLongRecognizer = ButtonGestureRecognizer()
expectEqual(feed(&afterLongRecognizer, [(true, 0.0), (false, 0.75), (true, 0.875)]),
            [.press, .release, .longPress, .press],
            "a press after a long press is not a double click")


// A press that already delivered a double click does not click again on its
// release, and the third press opens a new sequence: three presses are one
// double click and one new press, not two double clicks.
var tripleRecognizer = ButtonGestureRecognizer()
expectEqual(feed(&tripleRecognizer, [(true, 0.0), (false, 0.125), (true, 0.25), (false, 0.375), (true, 0.5)]),
            [.press, .release, .click, .doubleClick, .press, .release, .press],
            "a press that delivered a double click does not click again")

// A tap whose delivery is 按住 / 松开 keeps its key down while the long press
// action fires: both are active at the same time.
let straightWithLongPress = ButtonMapping(action: returnAction, longPressAction: escapeAction)
expectEqual(ButtonActionResolver.injections(for: .press, mapping: straightWithLongPress), [.down(returnAction)],
            "a held tap still acts on the press when a long press action is set")
expectEqual(ButtonActionResolver.injections(for: .longPress, mapping: straightWithLongPress), [.tap(escapeAction)],
            "the long press action fires while the main key is still held")
expectEqual(ButtonActionResolver.injections(for: .release, mapping: straightWithLongPress), [.up(returnAction)],
            "the main key is released together with the button")
var straightRecognizer = ButtonGestureRecognizer()
_ = straightRecognizer.handle(pressed: true, for: .menu, at: 0.0)
expectEqual(straightRecognizer.fireDue(at: 0.5).count, 1,
            "a held tap reports its long press while it is held")
expectEqual(straightRecognizer.handle(pressed: false, for: .menu, at: 0.75), [.release],
            "the release of a held tap carries no click")

// --- gesture actions -----------------------------------------------------
let returnAction = RemoteAction.key(code: 36, modifier: nil)
let escapeAction = RemoteAction.key(code: 53, modifier: nil)

let straight = ButtonMapping(action: returnAction)
expectEqual(ButtonActionResolver.injections(for: .press, mapping: straight), [.down(returnAction)],
            "a held tap acts on the press")
expectEqual(ButtonActionResolver.injections(for: .release, mapping: straight), [.up(returnAction)],
            "a held tap ends on the release")
expect(ButtonActionResolver.injections(for: .click, mapping: straight).isEmpty,
       "a held tap ignores the click gesture")
expect(ButtonActionResolver.injections(for: .longPress, mapping: straight).isEmpty,
       "a mapping without a long press action does nothing on a long press")
expect(ButtonActionResolver.injections(for: .doubleClick, mapping: straight).isEmpty,
       "a mapping without a double click action does nothing on a double click")

let onClick = ButtonMapping(action: returnAction, trigger: .click)
expect(ButtonActionResolver.injections(for: .press, mapping: onClick).isEmpty,
       "a single trigger tap does not act on the press")
expect(ButtonActionResolver.injections(for: .release, mapping: onClick).isEmpty,
       "a single trigger tap does not hold the key down")
expectEqual(ButtonActionResolver.injections(for: .click, mapping: onClick), [.tap(returnAction)],
            "a single trigger tap acts on the click")

let onHold = ButtonMapping(action: returnAction, trigger: .hold)
expect(ButtonActionResolver.injections(for: .press, mapping: onHold).isEmpty,
       "a long press mapping does not act on the press")
expectEqual(ButtonActionResolver.injections(for: .longPress, mapping: onHold), [.tap(returnAction)],
            "a long press mapping acts on the long press")
expect(ButtonActionResolver.injections(for: .click, mapping: onHold).isEmpty,
       "a long press mapping ignores a short click")

let onDoubleClick = ButtonMapping(action: returnAction, trigger: .doubleClick)
expectEqual(ButtonActionResolver.injections(for: .doubleClick, mapping: onDoubleClick), [.tap(returnAction)],
            "a double click mapping acts on the double click")
expect(ButtonActionResolver.injections(for: .click, mapping: onDoubleClick).isEmpty,
       "a double click mapping ignores the first click")

// One button, three actions.
let layered = ButtonMapping(action: returnAction,
                            trigger: .click,
                            longPressAction: escapeAction,
                            doubleClickAction: .media(.playPause))
expectEqual(ButtonActionResolver.injections(for: .click, mapping: layered), [.tap(returnAction)],
            "a layered mapping keeps its tap action")
expectEqual(ButtonActionResolver.injections(for: .longPress, mapping: layered), [.tap(escapeAction)],
            "a long press has its own action")
expectEqual(ButtonActionResolver.injections(for: .doubleClick, mapping: layered), [.tap(.media(.playPause))],
            "a double click has its own action")

// Every gesture has its own delivery: a long press that is held down ends
// with the release of the remote button.
let heldLongPress = ButtonMapping(longPress: GestureMapping(action: escapeAction, delivery: .hold))
expectEqual(ButtonActionResolver.injections(for: .longPress, mapping: heldLongPress), [.down(escapeAction)],
            "a long press with 按住 / 松开 goes down when it is recognised")
expectEqual(ButtonActionResolver.injections(for: .release, mapping: heldLongPress), [.up(escapeAction)],
            "and comes up with the remote button")

// The older shape still converts: the configured trigger wins over the extra
// action of the same gesture.
let holdWins = ButtonMapping(action: returnAction, trigger: .hold, longPressAction: escapeAction)
expectEqual(ButtonActionResolver.injections(for: .longPress, mapping: holdWins), [.tap(returnAction)],
            "the configured trigger wins over the extra long press action")
let doubleWins = ButtonMapping(action: returnAction, trigger: .doubleClick,
                               doubleClickAction: escapeAction)
expectEqual(ButtonActionResolver.injections(for: .doubleClick, mapping: doubleWins), [.tap(returnAction)],
            "the configured trigger wins over the extra double click action")

// Every button starts with a held tap and no gestures.
for button in RemoteButton.allCases where button != .unknown {
    let mapping = ButtonMapping.default(for: button)
    expect(mapping.tap.delivery == .hold
           && mapping.longPress.action == .none
           && mapping.doubleClick.action == .none
           && mapping.isDefault(for: button)
           && !mapping.hasGestures,
           "\(button.rawValue) starts with a held tap and no gestures")
}
expect(!ButtonMapping(action: returnAction, trigger: .click).isDefault(for: .menu),
       "a changed delivery is not the default mapping")
expect(ButtonMapping(action: returnAction, longPressAction: escapeAction).hasGestures,
       "a long press action counts as a gesture")
expect(ButtonMapping(action: returnAction, doubleClickAction: escapeAction).hasGestures,
       "a double click action counts as a gesture")
expectEqual(ActionDelivery.allCases.count, 3, "there are three delivery modes")
expectEqual(ActionDelivery.direct.title, "直接映射", "直接映射 is one of them")
expectEqual(ActionDelivery.hold.title, "松开触发", "the held delivery is 松开触发")
expectEqual(ButtonTrigger.allCases.count, 4, "the older shape has four trigger modes")

// --- the debounce of the double and the triple click -----------------------
// A button that does something on a double click does not deliver its click
// on the first press: the click waits for the window.
let waitsForDouble = ButtonGestureRecognizer.Expectation(waitsForDoubleClick: true)
var debounced = ButtonGestureRecognizer()
expectEqual(debounced.handle(pressed: true, for: .menu, at: 0.0, expecting: waitsForDouble), [.press],
            "the first press of a debounced button is only a press")
expectEqual(debounced.handle(pressed: false, for: .menu, at: 0.125, expecting: waitsForDouble), [.release],
            "…and its release delivers no click yet")
expect(debounced.fireDue(at: 0.25).isEmpty, "…while the window is still open")
let dueClick = debounced.fireDue(at: 0.5)
expectEqual(dueClick.count, 1, "the window passed with one press")
expectEqual(dueClick.first?.gesture, .click, "…and the click is delivered")
expect(debounced.fireDue(at: 0.75).isEmpty, "…once")

// A second press inside the window cancels the click and is a double click.
var debouncedDouble = ButtonGestureRecognizer()
_ = debouncedDouble.handle(pressed: true, for: .menu, at: 0.0, expecting: waitsForDouble)
_ = debouncedDouble.handle(pressed: false, for: .menu, at: 0.125, expecting: waitsForDouble)
expectEqual(debouncedDouble.handle(pressed: true, for: .menu, at: 0.25, expecting: waitsForDouble),
            [.doubleClick, .press],
            "a second press inside the window is a double click")
expectEqual(debouncedDouble.handle(pressed: false, for: .menu, at: 0.375, expecting: waitsForDouble), [.release],
            "…and the click of the first press never arrives")
expect(debouncedDouble.fireDue(at: 1.0).isEmpty, "…and nothing is left waiting")

// A triple click: the double click waits for the third press.
let waitsForTriple = ButtonGestureRecognizer.Expectation(waitsForDoubleClick: true,
                                                         waitsForTripleClick: true)
var tripleWait = ButtonGestureRecognizer()
_ = tripleWait.handle(pressed: true, for: .menu, at: 0.0, expecting: waitsForTriple)
_ = tripleWait.handle(pressed: false, for: .menu, at: 0.125, expecting: waitsForTriple)
expectEqual(tripleWait.handle(pressed: true, for: .menu, at: 0.25, expecting: waitsForTriple), [.press],
            "the second press of a button with a triple click delivers nothing yet")
expectEqual(tripleWait.handle(pressed: false, for: .menu, at: 0.375, expecting: waitsForTriple), [.release],
            "…and its release neither")
expectEqual(tripleWait.handle(pressed: true, for: .menu, at: 0.5, expecting: waitsForTriple),
            [.tripleClick, .press],
            "the third press is a triple click")
expectEqual(tripleWait.handle(pressed: false, for: .menu, at: 0.625, expecting: waitsForTriple), [.release],
            "…and nothing follows it")

// Two presses only: the double click arrives when the triple window passed.
var twoPresses = ButtonGestureRecognizer()
_ = twoPresses.handle(pressed: true, for: .menu, at: 0.0, expecting: waitsForTriple)
_ = twoPresses.handle(pressed: false, for: .menu, at: 0.125, expecting: waitsForTriple)
_ = twoPresses.handle(pressed: true, for: .menu, at: 0.25, expecting: waitsForTriple)
_ = twoPresses.handle(pressed: false, for: .menu, at: 0.375, expecting: waitsForTriple)
expect(twoPresses.fireDue(at: 0.5).isEmpty, "the double click waits while the triple window is open")
expectEqual(twoPresses.fireDue(at: 0.8).first?.gesture, .doubleClick,
            "two presses deliver the double click after the triple window")

// A button nothing waits for clicks at once.
var plain = ButtonGestureRecognizer()
expectEqual(feed(&plain, [(true, 0.0), (false, 0.125)]), [.press, .release, .click],
            "a button without a double or triple click action is not debounced")

// 直接映射 follows the button itself: down on the press, up on the release,
// whatever gesture it sits on - and it is not held back by the debounce.
let directTap = ButtonMapping(tap: GestureMapping(action: returnAction, delivery: .direct))
expectEqual(ButtonActionResolver.injections(for: .press, mapping: directTap), [.down(returnAction)],
            "直接映射 goes down on the press")
expectEqual(ButtonActionResolver.injections(for: .release, mapping: directTap), [.up(returnAction)],
            "…and up on the release")
expect(ButtonActionResolver.injections(for: .click, mapping: directTap).isEmpty,
       "直接映射 ignores the click gesture")
let directWithDouble = ButtonMapping(tap: GestureMapping(action: returnAction, delivery: .direct),
                                     doubleClick: GestureMapping(action: escapeAction))
expectEqual(ButtonActionResolver.injections(for: .press, mapping: directWithDouble), [.down(returnAction)],
            "直接映射 is not held back by a double click action")
expectEqual(ButtonActionResolver.injections(for: .doubleClick, mapping: directWithDouble), [.tap(escapeAction)],
            "…while the double click still acts")

// 松开触发 of a button with a double click action: nothing on the press, the
// click carries it once the window has passed.
let heldWithDouble = ButtonMapping(tap: GestureMapping(action: returnAction, delivery: .hold),
                                   doubleClick: GestureMapping(action: escapeAction))
expect(ButtonActionResolver.injections(for: .press, mapping: heldWithDouble).isEmpty,
       "a held tap of a debounced button does not act on the press")
expectEqual(ButtonActionResolver.injections(for: .click, mapping: heldWithDouble), [.tap(returnAction)],
            "…the click carries it after the window")

// A triple click has its own action.
let tripleMapping = ButtonMapping(action: returnAction, trigger: .click, tripleClickAction: .media(.playPause))
expectEqual(ButtonActionResolver.injections(for: .tripleClick, mapping: tripleMapping), [.tap(.media(.playPause))],
            "a triple click has its own action")
expect(tripleMapping.waitsForDoubleClick && tripleMapping.waitsForTripleClick,
       "a button with a triple click action waits for both")

// --- the double and the triple click window --------------------------------
expectEqual(ButtonGestureSettings.defaults.doubleClickWindow, 0.35, "the double click window starts at 0.35 s")
expectEqual(ButtonGestureSettings.defaults.tripleClickWindow, 0.35, "the triple click window starts at 0.35 s")
let wideWindows = ButtonGestureSettings(doubleClickWindow: 5, tripleClickWindow: 0.1)
expectEqual(wideWindows.clampedDoubleClickWindow, 1.0, "the double click window is clamped into the slider range")
expectEqual(wideWindows.clampedTripleClickWindow, 0.2, "the triple click window is clamped into the slider range")

// A configuration written before the triple click carries no entry for it.
if let payload = try? JSONEncoder().encode(["menu": ButtonMapping(action: .none, trigger: .hold)]),
   var object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
   var menu = object["menu"] as? [String: Any] {
    menu.removeValue(forKey: "tripleClick")
    object["menu"] = menu
    if let stripped = try? JSONSerialization.data(withJSONObject: object),
       let decoded = try? JSONDecoder().decode([String: ButtonMapping].self, from: stripped) {
        expectEqual(decoded["menu"]?.tripleClick, GestureMapping(),
                    "a configuration without a triple click reads it as empty")
    } else {
        expect(false, "a payload without the triple click can be built")
    }
} else {
    expect(false, "a payload without the triple click can be built")
}

// --- mapping store -------------------------------------------------------
// The store is exercised on its own suites so the self check never reads or
// writes the settings of the installed app.
let gestureSuiteName = "com.mac-sir.selftest.gestures"
if let gestureSuite = UserDefaults(suiteName: gestureSuiteName) {
    gestureSuite.removePersistentDomain(forName: gestureSuiteName)
    let store = MappingStore(defaults: gestureSuite)
    expect(store.mappings.isEmpty, "a fresh store has no custom mappings")
    expectEqual(store.mapping(for: .menu), ButtonMapping.default(for: .menu),
                "a fresh store returns the default mapping")
    expect(!store.isCustomised(.menu), "a fresh store has nothing customised")

    let custom = ButtonMapping(action: returnAction, trigger: .click,
                               longPressAction: .media(.playPause))
    store.set(custom, for: .menu)
    expect(store.isCustomised(.menu), "setting a mapping marks the button as customised")
    expectEqual(store.mapping(for: .menu), custom, "the whole mapping is stored")

    let reloaded = MappingStore(defaults: gestureSuite)
    expectEqual(reloaded.mapping(for: .menu), custom, "the mapping survives a reload")

    reloaded.set(escapeAction, for: .menu)
    expectEqual(reloaded.mapping(for: .menu).tap.action, escapeAction,
                "setting the plain action changes the action")
    expectEqual(reloaded.mapping(for: .menu).tap.delivery, .once,
                "setting the plain action keeps the delivery")
    expectEqual(reloaded.mapping(for: .menu).longPress.action, .media(.playPause),
                "setting the plain action keeps the long press action")

    reloaded.set(ButtonMapping.default(for: .menu), for: .menu)
    expect(!reloaded.isCustomised(.menu), "the default mapping removes the custom entry")

    reloaded.set(ButtonMapping(action: .none, trigger: .hold), for: .up)
    reloaded.reset()
    expect(reloaded.mappings.isEmpty, "reset drops every custom mapping")
    expect(MappingStore(defaults: gestureSuite).mappings.isEmpty, "the reset is persisted")
    gestureSuite.removePersistentDomain(forName: gestureSuiteName)
} else {
    expect(false, "a private defaults suite can be created")
}

let legacySuiteName = "com.mac-sir.selftest.legacy"
if let legacySuite = UserDefaults(suiteName: legacySuiteName) {
    legacySuite.removePersistentDomain(forName: legacySuiteName)
    if let legacyPayload = try? JSONEncoder().encode(["menu": returnAction]) {
        legacySuite.set(legacyPayload, forKey: "mac-sir.button-mappings")
        let migrated = MappingStore(defaults: legacySuite)
        expectEqual(migrated.mapping(for: .menu).tap.action, returnAction,
                    "an older store keeps its action")
        expectEqual(migrated.mapping(for: .menu).tap.delivery, .hold,
                    "a migrated mapping is held down")
        expect(!migrated.mapping(for: .menu).hasGestures,
               "a migrated mapping has no gestures")
    } else {
        expect(false, "the older payload should be encodable")
    }
    if let fullPayload = try? JSONEncoder().encode(["menu": ButtonMapping(action: .none,
                                                                           trigger: .hold)]) {
        legacySuite.set(fullPayload, forKey: "mac-sir.button-mappings-v2")
        let upgraded = MappingStore(defaults: legacySuite)
        expectEqual(upgraded.mapping(for: .menu), ButtonMapping(action: .none, trigger: .hold),
                    "the full mapping wins over the older key")
    } else {
        expect(false, "the full payload should be encodable")
    }
    legacySuite.removePersistentDomain(forName: legacySuiteName)
} else {
    expect(false, "a private defaults suite can be created for the older key")
}

// --- mouse buttons and scrolling ------------------------------------------
// The event builders are static, so the events can be checked without
// posting them to the system.
if let down = InputInjector.mouseEvent(.left, pressed: true, at: CGPoint(x: 120, y: 240)) {
    expectEqual(down.type, .leftMouseDown, "a left press is a leftMouseDown event")
    expectEqual(down.location, CGPoint(x: 120, y: 240), "the click happens where the pointer is")
} else {
    expect(false, "a left press event can be built")
}
if let up = InputInjector.mouseEvent(.left, pressed: false, at: .zero) {
    expectEqual(up.type, .leftMouseUp, "a left release is a leftMouseUp event")
} else {
    expect(false, "a left release event can be built")
}
if let right = InputInjector.mouseEvent(.right, pressed: true, at: .zero) {
    expectEqual(right.type, .rightMouseDown, "a right press is a rightMouseDown event")
} else {
    expect(false, "a right press event can be built")
}
if let middle = InputInjector.mouseEvent(.middle, pressed: true, at: .zero) {
    expectEqual(middle.type, .otherMouseDown, "a middle press is an otherMouseDown event")
} else {
    expect(false, "a middle press event can be built")
}

if let scroll = InputInjector.scrollEvent(dx: 3, dy: -7) {
    expectEqual(scroll.type, .scrollWheel, "a scroll movement is a scrollWheel event")
    expectEqual(scroll.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), -7,
                "the vertical wheel carries dy in pixels")
    expectEqual(scroll.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), 3,
                "the horizontal wheel carries dx in pixels")
} else {
    expect(false, "a scroll event can be built")
}
expect(InputInjector.scrollEvent(dx: 0.2, dy: -0.3) == nil,
       "a movement that rounds to nothing builds no event")

// A mouse action survives the mapping round trip.
let clickMapping = ButtonMapping(action: .mouse(.right), trigger: .click, longPressAction: .mouse(.left))
if let data = try? JSONEncoder().encode(clickMapping),
   let decoded = try? JSONDecoder().decode(ButtonMapping.self, from: data) {
    expectEqual(decoded, clickMapping, "a mouse action survives the mapping round trip")
} else {
    expect(false, "a mapping with a mouse action should be encodable")
}
expect(ActionCatalog.presets.contains { $0.action == .mouse(.left) }, "the catalogue offers a left click")
expect(ActionCatalog.presets.contains { $0.action == .mouse(.right) }, "the catalogue offers a right click")

// --- edge scroll ----------------------------------------------------------
// Three bands: the two side bands at both ends of the first axis scroll
// vertically, the band at one end of the second axis scrolls horizontally.
// Which physical edge an axis end really is has not been verified on the
// remote, so the setting can put the second band at either end.
let bandSettings = PointerSettings(invertVertical: false,
                                   edgeScrollEnabled: true,
                                   edgeScrollEdge: .top,
                                   edgeScrollWidth: 0.15)
let geometry = EdgeScroll(settings: bandSettings)
expectEqual(geometry.band(horizontal: 0.05, vertical: 0.5), .side, "a finger at the left end is in a side band")
expectEqual(geometry.band(horizontal: 0.95, vertical: 0.5), .side, "a finger at the right end is in a side band")
expectEqual(geometry.band(horizontal: 0.15, vertical: 0.5), .side, "the band edge itself is inside")
expectEqual(geometry.band(horizontal: 0.16, vertical: 0.5), nil, "a finger at 0.16 is in the middle")
expectEqual(geometry.band(horizontal: 0.5, vertical: 0.95), nil,
            "the top of the surface belongs to the swipe strip, not to a band")
expectEqual(geometry.band(horizontal: 0.5, vertical: 0.05), nil, "the low end of the second axis is no band")
expectEqual(geometry.band(horizontal: 0.5, vertical: 0.5), nil, "the middle of the surface is no band")
expectEqual(geometry.band(horizontal: 0.05, vertical: 0.05), .side, "a corner belongs to the side band")

// The band at the other end of the second axis was dropped: the setting no
// longer moves it.
let otherEnd = EdgeScroll(settings: PointerSettings(invertVertical: false,
                                                   edgeScrollEnabled: true,
                                                   edgeScrollEdge: .bottom,
                                                   edgeScrollWidth: 0.15))
expectEqual(otherEnd.band(horizontal: 0.5, vertical: 0.05), nil,
            "the low end of the second axis is no band any more")
expectEqual(otherEnd.band(horizontal: 0.5, vertical: 0.95), nil, "and neither end carries a band")

expect(PointerSettings(edgeScrollWidth: 0.9).clampedEdgeScrollWidth == 0.4, "the band width is clamped")
expect(PointerSettings(edgeScrollSpeed: 10).clampedEdgeScrollSpeed == 200, "the scroll speed is clamped")

// A side band scrolls vertically with the second axis.
var sideScroll = EdgeScroll(settings: bandSettings)
let sideFrame = TouchFrame(contacts: [TouchContact(horizontal: 0.05, vertical: 0.40, contactID: 1)],
                           isPressed: false)
expect(sideScroll.delta(for: sideFrame, at: 10.0) == nil, "the first frame in a band scrolls nothing")
// A touch that only brushes the band does not scroll: the finger has to
// travel first.
let sideBrush = TouchFrame(contacts: [TouchContact(horizontal: 0.05, vertical: 0.42, contactID: 1)],
                           isPressed: false)
expect(sideScroll.delta(for: sideBrush, at: 10.015) == nil,
       "a movement shorter than the threshold does not scroll")
let sideTravelled = TouchFrame(contacts: [TouchContact(horizontal: 0.05, vertical: 0.48, contactID: 1)],
                               isPressed: false)
expect(sideScroll.delta(for: sideTravelled, at: 10.030) == nil,
       "and the travel itself is not turned into a jump")
let sideMoved = TouchFrame(contacts: [TouchContact(horizontal: 0.05, vertical: 0.50, contactID: 1)],
                           isPressed: false)
if let delta = sideScroll.delta(for: sideMoved, at: 10.045) {
    expect(abs(delta.dy - 0.02 * 1600.0) < 0.0001, "a side band scrolls vertically with the second axis")
    expect(abs(delta.dx) < 0.0001, "a side band does not scroll horizontally")
} else {
    expect(false, "a movement inside the side band should scroll")
}
// Movement along the first axis inside a side band does nothing.
var sideCross = EdgeScroll(settings: bandSettings)
_ = sideCross.delta(for: sideFrame, at: 20.0)
let sideSideways = TouchFrame(contacts: [TouchContact(horizontal: 0.07, vertical: 0.40, contactID: 1)],
                              isPressed: false)
expect(sideCross.delta(for: sideSideways, at: 20.015) == nil,
       "a side band ignores movement along the first axis")

// The top of the surface is not a band any more: the swipe strip owns it.
var topScroll = EdgeScroll(settings: bandSettings)
let topFrame = TouchFrame(contacts: [TouchContact(horizontal: 0.40, vertical: 0.95, contactID: 1)],
                          isPressed: false)
_ = topScroll.delta(for: topFrame, at: 30.0)
let topMoved = TouchFrame(contacts: [TouchContact(horizontal: 0.42, vertical: 0.95, contactID: 1)],
                          isPressed: false)
expect(topScroll.delta(for: topMoved, at: 30.015) == nil,
       "the top of the surface scrolls nothing: the swipe strip owns it")
expect(!topScroll.ownsContact, "and no band owns a contact there")

// Outside the bands nothing scrolls, and the bands forget the finger.
var middleScroll = EdgeScroll(settings: bandSettings)
let middleFrame = TouchFrame(contacts: [TouchContact(horizontal: 0.44, vertical: 0.60, contactID: 1)],
                             isPressed: false)
expect(middleScroll.delta(for: middleFrame, at: 50.0) == nil, "a finger in the middle scrolls nothing")
let middleMoved = TouchFrame(contacts: [TouchContact(horizontal: 0.46, vertical: 0.62, contactID: 1)],
                             isPressed: false)
expect(middleScroll.delta(for: middleMoved, at: 50.015) == nil, "a movement in the middle scrolls nothing")
let backInBand = TouchFrame(contacts: [TouchContact(horizontal: 0.05, vertical: 0.50, contactID: 1)],
                            isPressed: false)
expect(middleScroll.delta(for: backInBand, at: 50.030) == nil, "coming back into a band starts a new gesture")
var pauseScroll = EdgeScroll(settings: bandSettings)
_ = pauseScroll.delta(for: sideFrame, at: 60.0)
let afterPause = TouchFrame(contacts: [TouchContact(horizontal: 0.05, vertical: 0.41, contactID: 1)],
                            isPressed: false)
expect(pauseScroll.delta(for: afterPause, at: 60.300) == nil, "a pause in the stream starts a new gesture")

// A pause on a route that reports the lift is not a lift.
var gapScroll = EdgeScroll(settings: bandSettings)
_ = gapScroll.update(for: sideFrame, at: 130.0)
expect(gapScroll.ownsContact, "the band owns the contact")
let gapMiddle = TouchFrame(contacts: [TouchContact(horizontal: 0.40, vertical: 0.50, contactID: 1)],
                           isPressed: false)
_ = gapScroll.update(for: gapMiddle, at: 130.015)
_ = gapScroll.update(for: gapMiddle, at: 130.300)
expect(!gapScroll.ownsContact, "a pause longer than the gesture timeout ends the contact")
var keptScroll = EdgeScroll(settings: bandSettings)
_ = keptScroll.update(for: sideFrame, at: 131.0)
expect(keptScroll.ownsContact, "and that band owns its contact too")
_ = keptScroll.update(for: gapMiddle, at: 131.015)
_ = keptScroll.update(for: gapMiddle, at: 131.300, continues: true)
expect(keptScroll.ownsContact, "a pause the caller calls a continuation keeps the contact")
var jumpScroll = EdgeScroll(settings: bandSettings)
_ = jumpScroll.delta(for: sideFrame, at: 70.0)
let bandJump = TouchFrame(contacts: [TouchContact(horizontal: 0.05, vertical: 0.90, contactID: 1)],
                          isPressed: false)
expect(jumpScroll.delta(for: bandJump, at: 70.015) == nil, "a jump inside a band scrolls nothing")

// The band is asked on every frame while nothing is claimed, so a finger that
// comes from the middle and slides into a band starts a scroll there.
var slideIn = EdgeScroll(settings: bandSettings)
let startMiddle = TouchFrame(contacts: [TouchContact(horizontal: 0.30, vertical: 0.50, contactID: 1)],
                             isPressed: false)
_ = slideIn.update(for: startMiddle, at: 100.0)
let intoSide = TouchFrame(contacts: [TouchContact(horizontal: 0.05, vertical: 0.52, contactID: 1)],
                          isPressed: false)
expect(slideIn.update(for: intoSide, at: 100.015).inBand,
       "a contact that slides from the middle into a band is captured by it")
let deeperInSide = TouchFrame(contacts: [TouchContact(horizontal: 0.05, vertical: 0.60, contactID: 1)],
                              isPressed: false)
expect(slideIn.delta(for: deeperInSide, at: 100.030) == nil,
       "and the travel that passes the threshold is not a jump")
let furtherInSide = TouchFrame(contacts: [TouchContact(horizontal: 0.05, vertical: 0.62, contactID: 1)],
                               isPressed: false)
expect(slideIn.delta(for: furtherInSide, at: 100.045) != nil, "and it scrolls from then on")

// A claimed contact stays with the band until it ends: moving back in stops
// the scroll but does not hand the contact to the pointer.
var leaveBand = EdgeScroll(settings: bandSettings)
_ = leaveBand.update(for: sideFrame, at: 110.0)
let outOfBand = TouchFrame(contacts: [TouchContact(horizontal: 0.40, vertical: 0.50, contactID: 1)],
                           isPressed: false)
expect(!leaveBand.update(for: outOfBand, at: 110.015).inBand,
       "moving back inside stops the scroll")
expect(leaveBand.ownsContact, "but the band keeps the contact until it ends")

// A new contact that starts in a band is owned by it again.
var freshContact = EdgeScroll(settings: bandSettings)
expect(freshContact.update(for: sideFrame, at: 120.0).inBand,
       "a new contact that starts in a band is owned by it")

// The bands are off by default, so the surface keeps moving the pointer.
var offScroll = EdgeScroll(settings: PointerSettings.defaults)
expect(offScroll.delta(for: sideFrame, at: 10.0) == nil, "the bands are off by default")
expect(offScroll.delta(for: sideMoved, at: 10.015) == nil, "disabled bands never scroll")
expect(!PointerSettings.defaults.edgeScrollEnabled, "the edge scroll is off by default")

// The direction switch flips the scroll, and so does the vertical switch of
// the pointer.
var invertedScroll = EdgeScroll(settings: PointerSettings(invertVertical: false,
                                                          edgeScrollEnabled: true,
                                                          edgeScrollEdge: .top,
                                                          edgeScrollWidth: 0.15,
                                                          edgeScrollInvert: true))
_ = invertedScroll.delta(for: sideFrame, at: 80.0)
_ = invertedScroll.delta(for: sideBrush, at: 80.0075)
_ = invertedScroll.delta(for: sideTravelled, at: 80.015)
if let delta = invertedScroll.delta(for: sideMoved, at: 80.0225) {
    expect(abs(delta.dy + 0.02 * 1600.0) < 0.0001, "the direction switch flips the scroll")
} else {
    expect(false, "an inverted band should still scroll")
}
var pointerInverted = EdgeScroll(settings: PointerSettings(invertVertical: true,
                                                          edgeScrollEnabled: true,
                                                          edgeScrollEdge: .top,
                                                          edgeScrollWidth: 0.15))
_ = pointerInverted.delta(for: sideFrame, at: 90.0)
_ = pointerInverted.delta(for: sideBrush, at: 90.0075)
_ = pointerInverted.delta(for: sideTravelled, at: 90.015)
if let delta = pointerInverted.delta(for: sideMoved, at: 90.0225) {
    expect(abs(delta.dy + 0.02 * 1600.0) < 0.0001,
           "the vertical switch of the pointer flips the scroll as well")
} else {
    expect(false, "an inverted vertical axis should still scroll")
}

// The settings survive a round trip on a private suite.
let scrollSuiteName = "com.mac-sir.selftest.scroll"
if let scrollSuite = UserDefaults(suiteName: scrollSuiteName) {
    scrollSuite.removePersistentDomain(forName: scrollSuiteName)
    var savedSettings = PointerSettings.defaults
    savedSettings.edgeScrollEnabled = true
    savedSettings.edgeScrollEdge = .top
    savedSettings.edgeScrollWidth = 0.25
    savedSettings.edgeScrollSpeed = 2400
    savedSettings.edgeScrollInvert = true
    PointerSettingsStorage.save(savedSettings, to: scrollSuite)
    expectEqual(PointerSettingsStorage.load(from: scrollSuite), savedSettings,
                "the edge scroll settings survive a round trip")
    scrollSuite.removePersistentDomain(forName: scrollSuiteName)
} else {
    expect(false, "a private defaults suite can be created for the pointer settings")
}

// A stored "bottom" is migrated to the top band, so an old configuration keeps
// working after the band at the other end was dropped.
let migrateSuiteName = "com.mac-sir.selftest.scroll.migrate"
if let migrateSuite = UserDefaults(suiteName: migrateSuiteName) {
    migrateSuite.removePersistentDomain(forName: migrateSuiteName)
    migrateSuite.set("bottom", forKey: "mac-sir.pointer.edgeScrollEdge")
    expectEqual(PointerSettingsStorage.load(from: migrateSuite).edgeScrollEdge, .top,
                "a stored bottom band is migrated to the top band")
    migrateSuite.removePersistentDomain(forName: migrateSuiteName)
} else {
    expect(false, "a private defaults suite can be created for the migration")
}

// --- shortcuts ------------------------------------------------------------
expectEqual(ModifierKey.eventFlags(for: [.command, .shift]),
            CGEventFlags([.maskCommand, .maskShift]),
            "two modifiers give both flags")
expect(ModifierKey.eventFlags(for: []).isEmpty, "no modifiers give no flags")
expectEqual(ModifierKey.displayOrder.map(\.symbol), ["⌃", "⌥", "⇧", "⌘", "fn"],
            "the modifiers are shown in the macOS order, fn last")

// Two spellings of one combination are the same action.
expectEqual(RemoteAction.shortcutAction(code: 49, modifiers: [.command, .control]),
            .shortcut(code: 49, modifiers: [.control, .command]),
            "a shortcut normalises the order of its modifiers")

let recorded = RemoteAction.shortcutAction(code: 0, modifiers: [.command])
if let data = try? JSONEncoder().encode(recorded),
   let decoded = try? JSONDecoder().decode(RemoteAction.self, from: data) {
    expectEqual(decoded, recorded, "a recorded shortcut survives the round trip")
} else {
    expect(false, "a recorded shortcut should be encodable")
}
// The shape the first version of the store wrote still decodes.
if let data = try? JSONEncoder().encode(RemoteAction.key(code: 36, modifier: nil)),
   let decoded = try? JSONDecoder().decode(RemoteAction.self, from: data) {
    expectEqual(decoded, .key(code: 36, modifier: nil), "the older single modifier shape still decodes")
} else {
    expect(false, "the older key action should be encodable")
}

expectEqual(ShortcutFormatter.title(for: .shortcut(code: 49, modifiers: [.command])),
            "⌘+空格", "a shortcut title joins the symbols and the key")
expectEqual(ShortcutFormatter.title(for: .shortcut(code: 0, modifiers: [.command, .shift])),
            "⇧+⌘+A", "the symbols follow the macOS order")
expectEqual(ShortcutFormatter.title(for: .shortcut(code: 0x7E, modifiers: [])),
            "↑", "an arrow key has a name")
expectEqual(ShortcutFormatter.title(for: .key(code: 53, modifier: nil)),
            "Esc", "the older key shape gets a title as well")
expectEqual(ShortcutFormatter.title(for: .none), "禁用", "the disabled action keeps its title")
expectEqual(ShortcutFormatter.title(for: .media(.playPause)), "播放 / 暂停", "a media key has a title")
expectEqual(ShortcutFormatter.title(for: .mouse(.right)), "鼠标右键", "a mouse button has a title")
expectEqual(ShortcutFormatter.title(for: .text("hi")), "文本「hi」", "a text action shows its text")

// The picker always offers the current action.
let shortcutOptions = ActionCatalog.options(including: recorded)
expect(shortcutOptions.contains { $0.action == recorded }, "a recorded shortcut is offered by the picker")
expectEqual(shortcutOptions.count, ActionCatalog.presets.count + 1, "the recorded shortcut is added once")
expectEqual(ActionCatalog.options(including: .shortcutAction(code: 49, modifiers: [.command, .control])).count,
            ActionCatalog.presets.count, "a preset is not added twice")
// The preset that used to claim two modifiers now really has them.
expect(ActionCatalog.presets.contains { $0.action == .shortcut(code: 49, modifiers: [.control, .command]) },
       "the control + command preset carries both modifiers")

if let event = InputInjector.keyboardEvent(code: 49, modifiers: [.command, .shift], pressed: true) {
    expectEqual(event.type, .keyDown, "a shortcut press is a keyDown event")
    expect(event.flags.contains(.maskCommand) && event.flags.contains(.maskShift),
           "the event carries both modifier flags")
} else {
    expect(false, "a shortcut event can be built")
}
if let plain = InputInjector.keyboardEvent(code: 49, modifiers: [], pressed: true) {
    // A synthesised keyboard event carries by default: the C level
    // numeric pad flag, which Swift's maskNumericPad cannot see.
    // The builder leaves the flags alone when there is no modifier, exactly
    // like the first version did, so only the modifier bits are checked.
    expect(!plain.flags.contains(.maskCommand)
           && !plain.flags.contains(.maskControl)
           && !plain.flags.contains(.maskAlternate)
           && !plain.flags.contains(.maskShift),
           "a key without modifiers carries no modifier flags")
} else {
    expect(false, "a plain key event can be built")
}

// --- configuration document ----------------------------------------------
let exportMappings: [RemoteButton: ButtonMapping] = [
    .menu: ButtonMapping(action: .shortcutAction(code: 49, modifiers: [.command]),
                         trigger: .click,
                         longPressAction: .mouse(.left)),
    .tvPower: ButtonMapping(action: .media(.mute)),
]
var exportPointer = PointerSettings.defaults
exportPointer.speed = 1875
exportPointer.edgeScrollEnabled = true
exportPointer.edgeScrollEdge = .bottom
let document = MappingConfiguration(mappings: exportMappings, pointer: exportPointer)
expectEqual(document.version, MappingConfiguration.currentVersion, "the document carries the format version")
if let data = try? MappingConfigurationCodec.encode(document),
   let decoded = try? MappingConfigurationCodec.decode(data) {
    expectEqual(decoded, document, "a configuration survives the round trip")
    expectEqual(decoded.buttonMappings(), exportMappings, "the buttons come back with their mappings")
    expectEqual(decoded.pointer, exportPointer, "the pointer settings come back as well")
} else {
    expect(false, "a configuration should encode and decode")
}

// A newer format is refused, an unreadable file as well.
var newerDocument = document
newerDocument.version = MappingConfiguration.currentVersion + 1
if let data = try? MappingConfigurationCodec.encode(newerDocument) {
    do {
        _ = try MappingConfigurationCodec.decode(data)
        expect(false, "a newer document should be refused")
    } catch let failure as MappingConfigurationCodec.Failure {
        expectEqual(failure, .newerVersion(MappingConfiguration.currentVersion + 1),
                    "a newer document is refused with its version")
    } catch {
        expect(false, "a newer document should fail with the codec failure")
    }
} else {
    expect(false, "the newer document should encode")
}
do {
    _ = try MappingConfigurationCodec.decode(Data("not a configuration".utf8))
    expect(false, "an unreadable document should be refused")
} catch let failure as MappingConfigurationCodec.Failure {
    expectEqual(failure, .unreadable, "an unreadable document is refused")
} catch {
    expect(false, "an unreadable document should fail with the codec failure")
}

// A button this build does not know is dropped, the known ones survive.
if let data = try? MappingConfigurationCodec.encode(document),
   var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
   var mappingsObject = object["mappings"] as? [String: Any] {
    mappingsObject["not-a-button"] = mappingsObject["menu"]
    object["mappings"] = mappingsObject
    if let patched = try? JSONSerialization.data(withJSONObject: object),
       let decoded = try? MappingConfigurationCodec.decode(patched) {
        expectEqual(decoded.buttonMappings().count, exportMappings.count, "an unknown button key is dropped")
        expect(decoded.buttonMappings()[.menu] != nil, "the known buttons survive")
    } else {
        expect(false, "a document with an unknown key should still decode")
    }
} else {
    expect(false, "the document should be readable as JSON")
}

// An import replaces the mappings and is persisted.
let importSuiteName = "com.mac-sir.selftest.import"
if let importSuite = UserDefaults(suiteName: importSuiteName) {
    importSuite.removePersistentDomain(forName: importSuiteName)
    let store = MappingStore(defaults: importSuite)
    store.set(ButtonMapping(action: .none, trigger: .hold), for: .up)
    store.importConfiguration(document)
    expectEqual(store.mapping(for: .menu), exportMappings[.menu], "an import replaces the mapping of a button")
    expect(!store.isCustomised(.up), "an import drops the buttons the document does not carry")
    expectEqual(MappingStore(defaults: importSuite).mapping(for: .menu), exportMappings[.menu],
                "the import is persisted")
    importSuite.removePersistentDomain(forName: importSuiteName)
} else {
    expect(false, "a private defaults suite can be created for the import")
}

// An imported configuration is clamped before it is applied.
var outOfRange = PointerSettings.defaults
outOfRange.speed = 99999
outOfRange.edgeScrollWidth = 0.9
expectEqual(outOfRange.clamped.speed, PointerSettings.speedRange.upperBound, "the speed is clamped on import")
expectEqual(outOfRange.clamped.edgeScrollWidth, PointerSettings.edgeScrollWidthRange.upperBound,
            "the band width is clamped on import")

// --- drag lock ------------------------------------------------------------
// A drag needs its own event type: a plain mouseMoved while the button is
// down does not drag anything.
if let drag = InputInjector.dragEvent(.left, at: CGPoint(x: 10, y: 20)) {
    expectEqual(drag.type, .leftMouseDragged, "a left drag is a leftMouseDragged event")
    expectEqual(drag.location, CGPoint(x: 10, y: 20), "the drag happens where the pointer is")
} else {
    expect(false, "a left drag event can be built")
}
if let drag = InputInjector.dragEvent(.right, at: .zero) {
    expectEqual(drag.type, .rightMouseDragged, "a right drag is a rightMouseDragged event")
} else {
    expect(false, "a right drag event can be built")
}
if let drag = InputInjector.dragEvent(.middle, at: .zero) {
    expectEqual(drag.type, .otherMouseDragged, "a middle drag is an otherMouseDragged event")
} else {
    expect(false, "a middle drag event can be built")
}

var lock = DragLock()
expect(!lock.isActive, "no drag is running at the start")
expect(lock.end(button: .menu) == nil, "a release without a drag ends nothing")
lock.begin(button: .select, mouseButton: .left)
expect(lock.isActive, "a long press starts a drag")
expectEqual(lock.mouseButton, .left, "the drag holds the mouse button of the action")
expect(lock.end(button: .menu) == nil, "another button does not end the drag")
expect(lock.isActive, "the drag is still running")
expectEqual(lock.end(button: .select), .left, "releasing the button ends the drag")
expect(!lock.isActive, "no drag is running afterwards")
expect(lock.end(button: .select) == nil, "a second release ends nothing")

lock.begin(button: .menu, mouseButton: .right)
expectEqual(lock.reset(), .right, "a disconnect releases the held button")
expect(!lock.isActive, "a reset ends the drag")
expect(lock.reset() == nil, "a second reset releases nothing")

expect(!PointerSettings.defaults.dragLockEnabled, "the drag lock is off by default")

// --- text actions ---------------------------------------------------------
expectEqual(TextAction.action(for: "  hello \n"), .text("hello"), "the text is trimmed")
expect(TextAction.action(for: "   ") == nil, "blank text makes no action")
expect(TextAction.action(for: "") == nil, "empty text makes no action")
if let data = try? JSONEncoder().encode(RemoteAction.text("hello")),
   let decoded = try? JSONDecoder().decode(RemoteAction.self, from: data) {
    expectEqual(decoded, .text("hello"), "a text action survives the round trip")
} else {
    expect(false, "a text action should be encodable")
}
expectEqual(ActionCatalog.options(including: .text("hello")).last?.title, "文本「hello」",
            "a text action is offered by the picker under its own name")

// --- paste actions --------------------------------------------------------
expectEqual(TextAction.action(for: " hi ", mode: .paste), .paste("hi"), "a paste action is trimmed as well")
expectEqual(TextAction.action(for: "hi", mode: .type), .text("hi"), "the type mode builds a text action")
expect(TextAction.action(for: "  ", mode: .paste) == nil, "blank text makes no paste action")
if let data = try? JSONEncoder().encode(RemoteAction.paste("hi")),
   let decoded = try? JSONDecoder().decode(RemoteAction.self, from: data) {
    expectEqual(decoded, .paste("hi"), "a paste action survives the round trip")
} else {
    expect(false, "a paste action should be encodable")
}
expectEqual(ShortcutFormatter.title(for: .paste("hi")), "粘贴「hi」", "a paste action has its own name")
expectEqual(ActionCatalog.options(including: .paste("hi")).last?.title, "粘贴「hi」",
            "a paste action is offered by the picker under its own name")

// --- the acceleration curve of the trackpad --------------------------------
// The table is the one of the trackpad of this Mac, read from the IORegistry.
expectEqual(TrackpadAcceleration.table.count, 10, "the table of the trackpad has ten rows")
expectEqual(TrackpadAcceleration.table.map(\.index), [0, 0.125, 0.5, 0.6875, 0.875, 1, 1.5, 2, 2.5, 3],
            "the rows are the indices of the table")
expectEqual(TrackpadAcceleration.cursorScale, 96.0 / 67.0, "the scale of the original is 96 / 67")
expectEqual(TrackpadAcceleration.defaultIndex, 1, "the standard row is the default")
expectEqual(TrackpadAcceleration.indexRange, 0.0...3.0, "the settings offer the whole table")

// Row 0 has no acceleration at all: the pointer moves exactly as far as the
// finger, at every speed below the second tangent speed of that row.
let linearCurve = TrackpadAcceleration(index: 0)
for speed in [0.05, 0.5, 2.8, 7.0, 14.0, 20.0] {
    expect(abs(linearCurve.relativeGain(for: speed) - 1) < 1e-12,
           "row 0 keeps a movement of \(speed) in/s")
}

// Every other row makes a slow movement smaller and a fast one larger, and
// the reference speed always keeps its size.
let standardCurve = TrackpadAcceleration(index: 1)
expect(abs(standardCurve.relativeGain(for: TrackpadAcceleration.referenceSpeed) - 1) < 1e-12,
       "the reference speed keeps its size")
expect(standardCurve.relativeGain(for: 0.3) < 0.5, "a slow movement shrinks")
expect(standardCurve.relativeGain(for: 0.3) > 0.1, "but it does not disappear")
expect(standardCurve.relativeGain(for: 10) > 2, "a fast movement grows")
expect(standardCurve.gain(for: 10) > standardCurve.gain(for: 1), "the gain grows with the speed")
expect(abs(standardCurve.gain(for: 0) - standardCurve.row.gainLinear * TrackpadAcceleration.cursorScale) < 1e-12,
       "a movement at rest keeps the linear gain of its row")

// The three segments touch: the polynomial and its tangent line at the first
// tangent speed, the line and the square root at the second one.
for index in [0.0, 1.0, 2.0, 3.0] {
    let curve = TrackpadAcceleration(index: index)
    let first = curve.row.tangentLinear
    let second = curve.row.tangentParabolicRoot
    expect(abs(curve.output(for: first - 1e-9) - curve.output(for: first + 1e-9)) < 1e-6,
           "the segments touch at the first tangent speed of row \(index)")
    expect(abs(curve.output(for: second - 1e-9) - curve.output(for: second + 1e-9)) < 1e-6,
           "and at the second one")
}

// Between two rows every coefficient is interpolated, the tangent speeds
// included: the middle between row 0.6875 and row 0.875 is the mean of both.
let midpoint = TrackpadAcceleration.row(for: 0.78125)
let lowerRow = TrackpadAcceleration.table[3]
let upperRow = TrackpadAcceleration.table[4]
expectEqual(midpoint.index, 0.78125, "a row between two rows keeps its index")
expect(abs(midpoint.gainLinear - (lowerRow.gainLinear + upperRow.gainLinear) / 2) < 1e-12,
       "the linear gain is the mean of the two rows")
expect(abs(midpoint.tangentLinear - (lowerRow.tangentLinear + upperRow.tangentLinear) / 2) < 1e-12,
       "the first tangent speed is interpolated as well")
expect(abs(midpoint.tangentParabolicRoot - 17.5) < 1e-9, "and so is the second one")
expectEqual(TrackpadAcceleration.row(for: -1).index, 0, "an index below the table is the first row")
expectEqual(TrackpadAcceleration.row(for: 9).index, 3, "and above it the last one")
expectEqual(TrackpadAcceleration(index: 9).index, 3, "the curve clamps its index")
expectEqual(TrackpadAcceleration(index: -2).index, 0, "at both ends")

// The settings live on their own and default to the standard row.
do {
    let suite = "mac-sir.selftest.acceleration"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    expectEqual(TrackpadAccelerationSettingsStorage.load(from: defaults).index,
                TrackpadAccelerationSettings.fixedIndex,
                "the acceleration is the standard row by default")
    TrackpadAccelerationSettingsStorage.save(TrackpadAccelerationSettings(index: 2.5), to: defaults)
    expectEqual(TrackpadAccelerationSettingsStorage.load(from: defaults).index, 2.5,
                "the row survives a round trip")
    TrackpadAccelerationSettingsStorage.save(TrackpadAccelerationSettings(index: 9), to: defaults)
    expectEqual(TrackpadAccelerationSettingsStorage.load(from: defaults).clampedIndex, 3,
                "a stored row is clamped into the table")
    expectEqual(TrackpadAccelerationSettings(index: -1).acceleration.index, 0,
                "and so is one below it")
    defaults.removePersistentDomain(forName: suite)
}

// The pointer turns the movement into the speed of the finger and hands it to
// the curve: row 0 moves the pointer by exactly the movement, and the same
// distance in half the time moves it further.
func accelerationFrame(_ x: Double) -> TouchFrame {
    TouchFrame(contacts: [TouchContact(horizontal: x, vertical: 0.5, contactID: 1)], isPressed: false)
}
var plainPointer = TouchPointer(settings: PointerSettings(speed: 1000, invertVertical: false), tapWindowShare: 1)
plainPointer.acceleration = TrackpadAcceleration(index: 0)
_ = plainPointer.delta(for: accelerationFrame(0.40), at: 0)
if let delta = plainPointer.delta(for: accelerationFrame(0.42), at: 1.0 / 67.0) {
    expect(abs(delta.dx - 0.02 * 1000) < 1e-9, "row 0 moves the pointer by the movement")
} else {
    expect(false, "a pointer without acceleration moves")
}
var slowPointer = TouchPointer(settings: PointerSettings(speed: 1000, invertVertical: false), tapWindowShare: 1)
slowPointer.acceleration = TrackpadAcceleration(index: 1)
var quickPointer = TouchPointer(settings: PointerSettings(speed: 1000, invertVertical: false), tapWindowShare: 1)
quickPointer.acceleration = TrackpadAcceleration(index: 1)
_ = slowPointer.delta(for: accelerationFrame(0.40), at: 0)
_ = quickPointer.delta(for: accelerationFrame(0.40), at: 0)
let slowStep = slowPointer.delta(for: accelerationFrame(0.42), at: 1.0 / 30.0)
let quickStep = quickPointer.delta(for: accelerationFrame(0.42), at: 1.0 / 67.0)
expect((slowStep?.dx ?? 0) > 0, "a slow movement still moves the pointer")
expect((quickStep?.dx ?? 0) > (slowStep?.dx ?? 0),
       "the same distance in half the time moves it further")
expectEqual(TouchPointer.nominalInterval, 1.0 / 67.0, "the stream of the remote runs at 67 frames a second")
expect(abs(TouchPointer.speed(of: 0.02, interval: 0.01) - 2.8) < 1e-12,
       "a movement of 2% in 10 ms is the reference speed")
expectEqual(TouchPointer.speed(of: 0.02, interval: 5), TouchPointer.speed(of: 0.02, interval: 1.0 / 20.0),
            "a long interval is clamped")
expectEqual(TouchPointer.speed(of: 0.02, interval: nil), TouchPointer.speed(of: 0.02, interval: 1.0 / 67.0),
            "a missing interval is the nominal one")

// --- the coarse axis of the report -----------------------------------------
// The second axis of the touch report has about 104 steps across the surface
// (measured on 1377 real frames), so a slow finger makes it jump a whole step
// every few frames.  The pointer spreads one step over the frames behind it
// instead of jumping with it, and nothing is lost.
do {
    expectEqual(TouchPointer.coarseAxisStep, 1.0 / 104.0, "the coarse axis has 104 steps")
    let coarseStep = TouchPointer.coarseAxisStep
    var coarseSettings = PointerSettings(speed: 1000, invertVertical: false)
    func coarseFrame(_ x: Double, _ y: Double) -> TouchFrame {
        TouchFrame(contacts: [TouchContact(horizontal: x, vertical: y, contactID: 1)], isPressed: false)
    }

    // One step, then the finger rests: the step arrives over the frames
    // behind it, less and less, and the whole of it arrives in the end.
    var stepped = TouchPointer(settings: coarseSettings, tapWindowShare: 1)
    stepped.acceleration = TrackpadAcceleration(index: 0)
    _ = stepped.delta(for: coarseFrame(0.5, 0.5), at: 0)
    var delivered: [Double] = []
    var coarseTime = 0.0
    for _ in 1...25 {
        coarseTime += 1.0 / 67.0
        delivered.append(stepped.delta(for: coarseFrame(0.5, 0.5 + coarseStep), at: coarseTime)?.dy ?? 0)
    }
    let coarseTotal = delivered.reduce(0, +)
    let firstShare = delivered[0] / (coarseStep * 1000)
    expect(firstShare > 0.15 && firstShare < 0.6, "the first frame carries part of the step")
    expect(delivered[1] > 0 && delivered[1] < delivered[0], "the next frames carry the rest, less and less")
    expect(delivered[24] < 0.02 * coarseStep * 1000, "until it has faded out")
    expect(abs(coarseTotal - coarseStep * 1000) < 0.002 * coarseStep * 1000, "and the whole step has arrived")

    // A finger that makes several steps a frame is followed without any
    // smoothing: the steps are too fast to be seen and the pointer must not
    // trail the finger.
    var quick = TouchPointer(settings: coarseSettings, tapWindowShare: 1)
    quick.acceleration = TrackpadAcceleration(index: 0)
    _ = quick.delta(for: coarseFrame(0.5, 0.2), at: 0)
    var quickTime = 0.0
    var lastQuickStep = 0.0
    for index in 1...14 {
        quickTime += 1.0 / 67.0
        lastQuickStep = quick.delta(for: coarseFrame(0.5, 0.2 + Double(index) * 4 * coarseStep),
                                    at: quickTime)?.dy ?? 0
    }
    expect(lastQuickStep > 0.75 * 4 * coarseStep * 1000,
           "a fast finger is followed with hardly any smoothing")

    // The first axis is never smoothed: one of its 1472 steps arrives at once.
    var fine = TouchPointer(settings: coarseSettings, tapWindowShare: 1)
    fine.acceleration = TrackpadAcceleration(index: 0)
    _ = fine.delta(for: coarseFrame(0.5, 0.5), at: 0)
    let fineStep = fine.delta(for: coarseFrame(0.5 + 1.0 / 1472.0, 0.5), at: 1.0 / 67.0)?.dx ?? 0
    expect(abs(fineStep - 1000.0 / 1472.0) < 1e-6, "the fine axis arrives in one frame")

    // A new gesture starts over from the report instead of releasing what
    // was left over.
    var restartedCoarse = TouchPointer(settings: coarseSettings, tapWindowShare: 1)
    restartedCoarse.acceleration = TrackpadAcceleration(index: 0)
    _ = restartedCoarse.delta(for: coarseFrame(0.5, 0.5), at: 0)
    _ = restartedCoarse.delta(for: coarseFrame(0.5, 0.5 + coarseStep), at: 1.0 / 67.0)
    expect(restartedCoarse.delta(for: coarseFrame(0.5, 0.8), at: 5.0) == nil,
           "a new gesture does not release what was left over")
}


// --- the speed of the finger, measured across frames ----------------------
do {
    var tracker = PointerVelocityTracker()
    expect(tracker.note(dx: 0.01, dy: 0, at: 0) == nil, "the first frame has no speed yet")

    let one = tracker.note(dx: 0.02, dy: 0, at: 0.015)
    let two = tracker.note(dx: 0.02, dy: 0, at: 0.030)
    let three = tracker.note(dx: 0.02, dy: 0, at: 0.045)
    let expected = 0.02 / 0.015
    expect(abs((one ?? 0) - expected) < 1e-9, "one frame is its own speed")
    expect(abs((two ?? 0) - expected) < 1e-9, "two frames of one movement average out")
    expect(abs((three ?? 0) - expected) < 1e-9, "and so do three")
    expectEqual(tracker.history.count, 3, "the history keeps the frames of the movement")

    var turning = PointerVelocityTracker()
    _ = turning.note(dx: 0.02, dy: 0, at: 0.0)
    _ = turning.note(dx: 0.02, dy: 0, at: 0.015)
    let back = turning.note(dx: -0.02, dy: 0, at: 0.030)
    expect(abs((back ?? 0) - expected) < 1e-9, "a change of direction measures the new movement alone")
    expectEqual(turning.history.count, 1, "and forgets the old one")

    var paused = PointerVelocityTracker()
    _ = paused.note(dx: 0.02, dy: 0, at: 0.0)
    _ = paused.note(dx: 0.02, dy: 0, at: 0.015)
    let afterPause = paused.note(dx: 0.02, dy: 0, at: 0.5)
    expect(abs((afterPause ?? 0) - 0.02 / 0.485) < 1e-9, "a pause measures the new movement alone")

    var burst = PointerVelocityTracker()
    _ = burst.note(dx: 0.02, dy: 0, at: 0.0)
    _ = burst.note(dx: 0.02, dy: 0, at: 0.015)
    _ = burst.note(dx: 0.02, dy: 0, at: 0.030)
    let fast = burst.note(dx: 0.20, dy: 0, at: 0.045)
    expect(abs((fast ?? 0) - 0.20 / 0.015) < 1e-9, "a sudden change of speed measures the newest frame alone")

    var resting = PointerVelocityTracker()
    _ = resting.note(dx: 0.02, dy: 0, at: 0.0)
    expect(resting.note(dx: 0, dy: 0, at: 0.015) == nil, "a resting finger has no speed")

    var forgotten = PointerVelocityTracker()
    _ = forgotten.note(dx: 0.02, dy: 0, at: 0.0)
    forgotten.reset()
    expect(forgotten.note(dx: 0.02, dy: 0, at: 0.015) == nil, "reset starts over")

    // A diagonal drag sits on the border between two octants: one octant
    // apart still counts as the same movement, two do not.
    expect(PointerVelocityTracker.sameDirection(3, 4), "one octant apart is the same movement")
    expect(PointerVelocityTracker.sameDirection(0, 7), "and so is the wrap around")
    expect(!PointerVelocityTracker.sameDirection(0, 2), "two octants apart is a new movement")
    expectEqual(PointerVelocityTracker.direction(of: 1, dy: 0),
                PointerVelocityTracker.direction(of: 2, dy: 0), "the same direction is the same octant")
    expect(PointerVelocityTracker.direction(of: -1, dy: 0)
           != PointerVelocityTracker.direction(of: 1, dy: 0), "opposite directions are different octants")
    expect(PointerVelocityTracker.direction(of: 0, dy: 1)
           != PointerVelocityTracker.direction(of: 1, dy: 0), "up is not right")
}

// --- the 1€ filter --------------------------------------------------------
do {
    var filter = OneEuroFilter(minCutoff: 3.0, beta: 20.0)
    expectEqual(filter.filter(0.5, at: 0), 0.5, "the first sample is taken as it is")

    var slow = OneEuroFilter(minCutoff: 3.0, beta: 20.0)
    _ = slow.filter(0.5, at: 0)
    let firstShare = slow.filter(0.51, at: 0.015) - 0.5
    expect(firstShare > 0 && firstShare < 0.01, "a slow step arrives over several frames")
    var reached = firstShare
    for index in 2...40 {
        reached = slow.filter(0.51, at: 0.015 * Double(index)) - 0.5
    }
    expect(abs(reached - 0.01) < 0.0005, "and all of it arrives in the end")

    var fast = OneEuroFilter(minCutoff: 3.0, beta: 20.0)
    _ = fast.filter(0.0, at: 0)
    var lastFast = 0.0
    for index in 1...14 {
        lastFast = fast.filter(0.038 * Double(index), at: 0.015 * Double(index))
    }
    expect(lastFast > 0.038 * 14 * 0.75, "a fast movement is followed with hardly any lag")

    var forgotten = OneEuroFilter(minCutoff: 3.0, beta: 20.0)
    _ = forgotten.filter(0.2, at: 0)
    forgotten.reset()
    expectEqual(forgotten.filter(0.9, at: 10), 0.9, "reset takes the next sample as it is")
}


// --- the tuning the settings window exposes --------------------------------
do {
    let suite = "mac-sir.selftest.tuning"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    expectEqual(PointerTuningStorage.load(from: defaults), PointerTuningSettings.defaults,
                "the tuning starts at the defaults")
    let changed = PointerTuningSettings(coarseMinCutoff: 6, coarseBeta: 40,
                                       tapWindowShare: 0.5, gestureTimeout: 0.2)
    PointerTuningStorage.save(changed, to: defaults)
    expectEqual(PointerTuningStorage.load(from: defaults), changed, "the tuning round trips")
    PointerTuningStorage.save(PointerTuningSettings(coarseMinCutoff: 99, coarseBeta: -5,
                                                    tapWindowShare: 7, gestureTimeout: 9), to: defaults)
    let clamped = PointerTuningStorage.load(from: defaults)
    expectEqual(clamped.coarseMinCutoff, PointerTuningSettings.coarseMinCutoffRange.upperBound,
                "a stored cutoff is clamped")
    expectEqual(clamped.coarseBeta, PointerTuningSettings.coarseBetaRange.lowerBound,
                "and so is a stored beta")
    expectEqual(clamped.tapWindowShare, PointerTuningSettings.tapWindowShareRange.upperBound,
                "and the share of the tap window")
    expectEqual(clamped.gestureTimeout, PointerTuningSettings.gestureTimeoutRange.upperBound,
                "and the gesture pause")
    defaults.removePersistentDomain(forName: suite)

    // The pointer takes the filter from the outside.
    var pointer = TouchPointer()
    pointer.setCoarseFilter(minCutoff: 6, beta: 40)
    _ = pointer.delta(for: TouchFrame(contacts: [TouchContact(horizontal: 0.5, vertical: 0.5,
                                                                contactID: 1)], isPressed: false), at: 0)
    let stepped = pointer.delta(for: TouchFrame(contacts: [TouchContact(horizontal: 0.5, vertical: 0.51,
                                                              contactID: 1)], isPressed: false), at: 0.015)
    expect(stepped != nil, "a step still moves the pointer with an open filter")
}

// --- application profiles -------------------------------------------------
let safariProfile = AppProfile(bundleID: "com.apple.Safari",
                               name: "Safari",
                               mappings: [.select: ButtonMapping(action: .mouse(.left),
                                                                 trigger: .click)])
expectEqual(safariProfile.buttonMappings()[.select]?.tap.action, .mouse(.left), "a profile keeps its mapping")
expect(safariProfile.buttonMappings()[.menu] == nil, "a profile only carries what it overrides")
if let data = try? JSONEncoder().encode(safariProfile),
   let decoded = try? JSONDecoder().decode(AppProfile.self, from: data) {
    expectEqual(decoded, safariProfile, "a profile survives the round trip")
} else {
    expect(false, "a profile should be encodable")
}

let profileSuiteName = "com.mac-sir.selftest.profiles"
if let profileSuite = UserDefaults(suiteName: profileSuiteName) {
    profileSuite.removePersistentDomain(forName: profileSuiteName)
    let store = AppProfileStore(defaults: profileSuite)
    expect(store.profiles.isEmpty, "a fresh store has no profiles")
    store.set(safariProfile)
    expectEqual(store.profile(for: "com.apple.Safari")?.name, "Safari", "the profile is stored")
    expectEqual(AppProfileStore(defaults: profileSuite).profile(for: "com.apple.Safari")?.name, "Safari",
                "the profile survives a reload")

    // The profile wins while its application is in front, the global
    // mapping otherwise.
    let global = ButtonMapping(action: .key(code: 36, modifier: nil))
    expectEqual(store.resolve(global, for: .select, bundleID: "com.apple.Safari").tap.action, .mouse(.left),
                "the profile overrides the global mapping")
    expectEqual(store.resolve(global, for: .menu, bundleID: "com.apple.Safari"), global,
                "a button the profile does not carry keeps the global mapping")
    expectEqual(store.resolve(global, for: .select, bundleID: "com.apple.Terminal"), global,
                "an application without a profile keeps the global mapping")
    expectEqual(store.resolve(global, for: .select, bundleID: nil), global,
                "no application in front keeps the global mapping")

    store.setMapping(ButtonMapping(action: .media(.playPause)), for: .menu, bundleID: "com.apple.Safari")
    expectEqual(store.mapping(for: .menu, bundleID: "com.apple.Safari")?.tap.action, .media(.playPause),
                "an override can be added to a profile")
    store.setMapping(nil, for: .menu, bundleID: "com.apple.Safari")
    expect(store.mapping(for: .menu, bundleID: "com.apple.Safari") == nil, "an override can be removed")

    // The profiles are sorted by name and can be replaced as a whole.
    store.set(AppProfile(bundleID: "com.apple.Terminal", name: "Terminal"))
    expectEqual(store.profiles.map(\.name), ["Safari", "Terminal"], "the profiles are sorted by name")
    store.clearMappings(bundleID: "com.apple.Safari")
    expect(store.profile(for: "com.apple.Safari")?.buttonMappings().isEmpty == true,
           "clearing keeps the profile without its overrides")
    store.replaceAll([AppProfile(bundleID: "com.apple.Notes", name: "Notes")])
    expectEqual(store.profiles.map(\.bundleID), ["com.apple.Notes"], "an import replaces every profile")
    expect(AppProfileStore(defaults: profileSuite).profiles.count == 1, "the replacement is persisted")

    // The document carries the profiles.
    let document = MappingConfiguration(mappings: [:],
                                       pointer: .defaults,
                                       profiles: [safariProfile])
    if let data = try? MappingConfigurationCodec.encode(document),
       let decoded = try? MappingConfigurationCodec.decode(data) {
        expectEqual(decoded.profiles, [safariProfile], "the document carries the profiles")
    } else {
        expect(false, "a document with profiles should encode and decode")
    }
    profileSuite.removePersistentDomain(forName: profileSuiteName)
} else {
    expect(false, "a private defaults suite can be created for the profiles")
}

// --- system actions and reserved shortcuts ---------------------------------
expectEqual(SystemAction.lockScreen.shortcut?.code, 12, "locking the screen uses Q")
expectEqual(SystemAction.lockScreen.shortcut?.modifiers, [.control, .command], "locking the screen uses Control-Command")
expectEqual(SystemAction.missionControl.shortcut?.code, 126, "Mission Control uses the up arrow")
expectEqual(SystemAction.appExpose.shortcut?.code, 125, "App Exposé uses the down arrow")
expectEqual(SystemAction.appExpose.shortcut?.modifiers, [.control], "App Exposé uses Control")
expectEqual(SystemAction.launchpad.shortcut?.code, 118, "Launchpad uses F4")
expectEqual(SystemAction.showDesktop.shortcut?.code, 103, "showing the desktop uses F11")
expectEqual(SystemAction.spotlight.shortcut?.code, 49, "Spotlight uses Space")
expect(SystemAction.screenSaver.shortcut == nil, "the screen saver is not a shortcut")
expectEqual(SystemAction.allCases.count, 7, "there are seven system actions")
expectEqual(ShortcutFormatter.title(for: .system(.appExpose)), "应用窗口", "App Exposé has a title")
expect(ActionCatalog.presets.contains { $0.action == .system(.appExpose) },
       "the catalogue offers App Exposé")
// The actions the reference performs by opening an application.
expectEqual(SystemAction.missionControl.applicationPaths.first,
            "/System/Applications/Mission Control.app",
            "Mission Control is opened as an application")
expectEqual(SystemAction.launchpad.applicationPaths.last,
            "/System/Applications/Apps.app",
            "the Apps view is the last Launchpad candidate")
expect(SystemAction.lockScreen.applicationPaths.isEmpty,
       "locking the screen has no application")
// Whichever candidate exists on this machine is the one that is opened.
if let url = SystemAction.missionControl.applicationURL() {
    expect(FileManager.default.fileExists(atPath: url.path),
           "the Mission Control application that is opened exists")
} else {
    expect(false, "this machine has a Mission Control application")
}

if let data = try? JSONEncoder().encode(RemoteAction.system(.missionControl)),
   let decoded = try? JSONDecoder().decode(RemoteAction.self, from: data) {
    expectEqual(decoded, .system(.missionControl), "a system action survives the round trip")
} else {
    expect(false, "a system action should be encodable")
}
expectEqual(ShortcutFormatter.title(for: .system(.lockScreen)), "锁定屏幕", "a system action has a title")
expect(ActionCatalog.presets.contains { $0.action == .system(.screenSaver) },
       "the catalogue offers the screen saver")

// The shortcuts macOS uses itself.
expect(SystemReservedShortcut.contains(code: 48, modifiers: [.command]), "Command-Tab is reserved")
expect(SystemReservedShortcut.contains(code: 126, modifiers: [.control]), "Control-Up is reserved")
expect(!SystemReservedShortcut.contains(code: 0, modifiers: [.command, .shift]), "Command-Shift-A is free")
expect(!SystemReservedShortcut.contains(code: 49, modifiers: [.control]), "Control-Space is free")
expect(SystemReservedShortcut.isReserved(.shortcutAction(code: 49, modifiers: [.command])),
       "Command-Space is reported as reserved")
expect(SystemReservedShortcut.isReserved(.key(code: 48, modifier: .command)),
       "the older key shape is checked as well")
expect(!SystemReservedShortcut.isReserved(.system(.missionControl)),
       "a system action is not reported: it was picked on purpose")
expect(!SystemReservedShortcut.isReserved(.media(.playPause)), "a media key is not a shortcut")
expect(!SystemReservedShortcut.isReserved(.none), "the disabled action is not a shortcut")

// --- pointer calibration --------------------------------------------------
// The default orientation: the first axis grows to the right, the second one
// grows upwards.
let expectedDefault = Optional(PointerCalibration.Result(swapAxes: false,
                                                        invertHorizontal: false,
                                                        invertVertical: true))
expectEqual(PointerCalibration.derive(up: PointerCalibration.Sample(dx: 0.0, dy: 0.3),
                                     right: PointerCalibration.Sample(dx: 0.4, dy: 0.0)),
            expectedDefault,
            "the default orientation needs no swap and an inverted vertical axis")

expectEqual(PointerCalibration.derive(up: PointerCalibration.Sample(dx: 0.0, dy: -0.3),
                                     right: PointerCalibration.Sample(dx: -0.4, dy: 0.0)),
            Optional(PointerCalibration.Result(swapAxes: false,
                                               invertHorizontal: true,
                                               invertVertical: false)),
            "an orientation with both axes flipped is derived as well")
expectEqual(PointerCalibration.derive(up: PointerCalibration.Sample(dx: 0.3, dy: 0.0),
                                     right: PointerCalibration.Sample(dx: 0.0, dy: 0.4)),
            Optional(PointerCalibration.Result(swapAxes: true,
                                               invertHorizontal: false,
                                               invertVertical: true)),
            "a swapped orientation is derived")
expectEqual(PointerCalibration.derive(up: PointerCalibration.Sample(dx: -0.3, dy: 0.0),
                                     right: PointerCalibration.Sample(dx: 0.0, dy: -0.4)),
            Optional(PointerCalibration.Result(swapAxes: true,
                                               invertHorizontal: true,
                                               invertVertical: false)),
            "a swapped and flipped orientation is derived")
expect(PointerCalibration.derive(up: PointerCalibration.Sample(dx: 0.3, dy: 0.0),
                                right: PointerCalibration.Sample(dx: 0.4, dy: 0.0)) == nil,
       "two steps along the same axis are not conclusive")

// The accumulator collects the movement and drops jumps.
var accumulator = PointerCalibration.Accumulator()
accumulator.add(x: 0.40, y: 0.50, allowedStep: 0.15)
expect(accumulator.frames == 0, "the first frame only records the origin")
accumulator.add(x: 0.42, y: 0.50, allowedStep: 0.15)
accumulator.add(x: 0.44, y: 0.51, allowedStep: 0.15)
expectEqual(accumulator.frames, 2, "two movements are counted")
expect(abs(accumulator.dx - 0.04) < 0.0001, "the horizontal movement is summed")
expect(abs(accumulator.dy - 0.01) < 0.0001, "the vertical movement is summed")
accumulator.add(x: 0.95, y: 0.90, allowedStep: 0.15)
expectEqual(accumulator.frames, 2, "a jump is not a movement")
expect(!accumulator.isConclusive, "a short movement is not conclusive")
accumulator.reset()
expect(accumulator.frames == 0 && accumulator.dx == 0 && accumulator.dy == 0,
       "a reset empties the accumulator")

var straightAccumulator = PointerCalibration.Accumulator()
straightAccumulator.add(x: 0.30, y: 0.50, allowedStep: 0.15)
straightAccumulator.add(x: 0.40, y: 0.50, allowedStep: 0.15)
straightAccumulator.add(x: 0.50, y: 0.50, allowedStep: 0.15)
expect(straightAccumulator.isConclusive, "a long straight movement is conclusive")
var diagonalAccumulator = PointerCalibration.Accumulator()
diagonalAccumulator.add(x: 0.30, y: 0.30, allowedStep: 0.15)
diagonalAccumulator.add(x: 0.40, y: 0.40, allowedStep: 0.15)
diagonalAccumulator.add(x: 0.50, y: 0.50, allowedStep: 0.15)
expect(!diagonalAccumulator.isConclusive, "a diagonal movement is not conclusive")

// The wizard has a jump threshold of its own: the step limit of the
// pointer is the whole surface, so a jump of half the surface would
// pass it and could end the wizard with the wrong axis.
expect(PointerSettings.defaults.allowedStep >= 0.5,
       "the step limit of the pointer lets a jump of half the surface through")
var wizardStep = PointerCalibration.Accumulator()
wizardStep.add(x: 0.20, y: 0.50, allowedStep: 0.15)
wizardStep.add(x: 0.30, y: 0.50, allowedStep: 0.15)
expectEqual(wizardStep.frames, 1, "a step of a tenth of the surface is a movement")
var wizardJump = PointerCalibration.Accumulator()
wizardJump.add(x: 0.20, y: 0.50, allowedStep: 0.15)
wizardJump.add(x: 0.70, y: 0.50, allowedStep: 0.15)
expectEqual(wizardJump.frames, 0, "a jump of half the surface is not a movement")
expect(!wizardJump.isConclusive, "a jump alone does not end the wizard")

// The new switch leaves the default behaviour alone.
expect(!PointerSettings.defaults.invertHorizontal, "the horizontal axis is not inverted by default")
var invertedPointer = TouchPointer(settings: PointerSettings(invertHorizontal: true), tapWindowShare: 1)
invertedPointer.acceleration = TrackpadAcceleration(index: 0)
_ = invertedPointer.delta(for: TouchFrame(contacts: [TouchContact(horizontal: 0.40, vertical: 0.50, contactID: 1)],
                                          isPressed: false), at: 400.0)
if let delta = invertedPointer.delta(for: TouchFrame(contacts: [TouchContact(horizontal: 0.42, vertical: 0.50, contactID: 1)],
                                                     isPressed: false), at: 400.015) {
    expect(abs(delta.dx + 0.02 * 1200.0) < 0.0001, "the horizontal switch flips the movement")
} else {
    expect(false, "an inverted horizontal axis should still move")
}

// --- launching applications -----------------------------------------------
let launchAction = RemoteAction.launchApp(bundleID: "com.apple.Safari", name: "Safari")
if let data = try? JSONEncoder().encode(launchAction),
   let decoded = try? JSONDecoder().decode(RemoteAction.self, from: data) {
    expectEqual(decoded, launchAction, "a launch action survives the round trip")
} else {
    expect(false, "a launch action should be encodable")
}
expectEqual(ShortcutFormatter.title(for: launchAction), "启动「Safari」", "a launch action has its own name")
expectEqual(ActionCatalog.options(including: launchAction).last?.title, "启动「Safari」",
            "a launch action is offered by the picker under its own name")
expect(!SystemReservedShortcut.isReserved(launchAction), "launching an app is not a shortcut")
// The lookup the injector uses: a bundle identifier that exists resolves to an
// application, one that does not exist resolves to nothing.
expect(NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder") != nil,
       "the finder resolves through its bundle identifier")
expect(NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.example.does.not.exist") == nil,
       "an unknown bundle identifier resolves to nothing")

// --- now playing ----------------------------------------------------------
expect(NowPlayingFormatter.describe(nil) == nil, "no information means nothing is playing")
expect(NowPlayingFormatter.describe([:]) == nil, "empty information means nothing is playing")
expect(NowPlayingFormatter.describe(["title": "  "]) == nil, "a blank title means nothing is playing")
expectEqual(NowPlayingFormatter.describe(["title": "Song"]), "Song", "a title alone is shown as it is")
expectEqual(NowPlayingFormatter.describe(["title": " Song ", "artist": " Artist "]),
            "Song — Artist", "the fields are trimmed and joined")
expectEqual(NowPlayingFormatter.describe(["title": "Song", "artist": "Artist", "album": "Album"]),
            "Song — Artist — Album", "the album is appended as well")
expectEqual(NowPlayingFormatter.describe(["title": "Song", "artist": "", "album": "Album"]),
            "Song — Album", "an empty field is left out")
expectEqual(NowPlayingFormatter.describe(["artist": "Artist"]), nil, "an artist without a title is not shown")

// --- AppleScript actions --------------------------------------------------
let scriptAction = RemoteAction.script("return 1 + 1")
if let data = try? JSONEncoder().encode(scriptAction),
   let decoded = try? JSONDecoder().decode(RemoteAction.self, from: data) {
    expectEqual(decoded, scriptAction, "a script action survives the round trip")
} else {
    expect(false, "a script action should be encodable")
}
expectEqual(ShortcutFormatter.title(for: .script("return 1 + 1")), "脚本（1 行）", "a script action is named by its length")
expectEqual(ShortcutFormatter.title(for: .script("a\nb\nc")), "脚本（3 行）", "the line count is shown")
expectEqual(ActionCatalog.options(including: scriptAction).last?.title, "脚本（1 行）",
            "a script action is offered by the picker under its own name")
expect(!SystemReservedShortcut.isReserved(scriptAction), "running a script is not a shortcut")

// A script that only computes needs no permission.
let scriptOutcome = InputInjector.runScript("return 1 + 1")
expectEqual(scriptOutcome.result, "2", "a script runs and returns its value")
expect(scriptOutcome.error == nil, "a valid script reports no error")
let brokenOutcome = InputInjector.runScript("this is not applescript")
expect(brokenOutcome.error != nil, "a broken script reports an error")

// --- release notes ---------------------------------------------------------
expect(!ReleaseNotes.entries.isEmpty, "there are release notes")
expect(ReleaseNotes.entries.allSatisfy { !$0.changes.isEmpty }, "every version has at least one change")
expectEqual(ReleaseNotes.entries.first?.version, "0.107.0", "the newest version comes first")
// The versions are in descending order, ignoring the grouped older entry.
let numericVersions = ReleaseNotes.entries
    .map(\.version)
    .filter { $0.allSatisfy(\.isNumber) || $0.contains(".") && !$0.contains(" ") }
    .compactMap { version -> [Int]? in
        let parts = version.split(separator: ".")
        guard parts.count == 3, parts.allSatisfy({ Int($0) != nil }) else { return nil }
        return parts.compactMap { Int($0) }
    }
var descending = true
for index in 1..<max(numericVersions.count, 1) {
    let previous = numericVersions[index - 1]
    let current = numericVersions[index]
    let previousValue = previous[0] * 1_000_000 + previous[1] * 1_000 + previous[2]
    let currentValue = current[0] * 1_000_000 + current[1] * 1_000 + current[2]
    if previousValue <= currentValue { descending = false }
}
expect(descending, "the versions are listed newest first")

// --- no smoothing ---------------------------------------------------------
// The pointer of the trackpad does not filter the movement: the same movement
// twice in a row delivers the same step both times, and a pause leaves
// nothing behind.
func smoothFrame(_ x: Double) -> TouchFrame {
    TouchFrame(contacts: [TouchContact(horizontal: x, vertical: 0.500, contactID: 1)], isPressed: false)
}
var unsmoothed = TouchPointer(settings: PointerSettings(speed: 1200), tapWindowShare: 1)
unsmoothed.acceleration = TrackpadAcceleration(index: 0)
_ = unsmoothed.delta(for: smoothFrame(0.400), at: 700.0)
let firstStep = unsmoothed.delta(for: smoothFrame(0.404), at: 700.015)
let secondStep = unsmoothed.delta(for: smoothFrame(0.408), at: 700.030)
expect(abs((firstStep?.dx ?? 0) - 0.004 * 1200.0) < 0.0001, "the first movement passes as it is")
expect(abs((secondStep?.dx ?? 0) - 0.004 * 1200.0) < 0.0001, "and so does the second one")
expect(unsmoothed.delta(for: smoothFrame(0.400), at: 731.000) == nil,
       "a pause starts a new gesture")

// --- voice pipeline -------------------------------------------------------
// The tone source, the resampler and the pacing of the pusher need no
// hardware.  The virtual microphone itself needs its HAL plug-in, which only
// exists after sudo scripts/install-driver.sh, so it is exercised when it is
// installed and otherwise checked for its absent behaviour.

final class VoiceTestClock {
    var now: Double = 0
    func advance(_ seconds: Double) { now += seconds }
}

final class VoiceTestSink: VoiceAudioSink {
    let sampleRate: Double
    private let clock: VoiceTestClock
    /// Seconds the clock jumps forward on the next push, to simulate a stall.
    var stall: Double = 0
    private(set) var received: [Float] = []

    init(sampleRate: Double, clock: VoiceTestClock) {
        self.sampleRate = sampleRate
        self.clock = clock
    }

    func push(frames: [Float]) throws -> Int {
        received += frames
        if stall > 0 {
            clock.advance(stall)
            stall = 0
        }
        return frames.count
    }
}

do {
    var voiceSplit = ToneVoiceSource(sampleRate: 16_000, frequency: 440, amplitude: 0.5)
    var voiceFirst = [Float](repeating: 0, count: 100)
    var voiceSecond = [Float](repeating: 0, count: 100)
    _ = voiceSplit.render(into: &voiceFirst, count: 100)
    _ = voiceSplit.render(into: &voiceSecond, count: 100)
    var voiceWholeSource = ToneVoiceSource(sampleRate: 16_000, frequency: 440, amplitude: 0.5)
    var voiceWhole = [Float](repeating: 0, count: 200)
    _ = voiceWholeSource.render(into: &voiceWhole, count: 200)
    expectEqual(voiceFirst + voiceSecond, voiceWhole,
                "two renders of 100 frames equal one render of 200")
    expect(voiceWhole.allSatisfy { abs($0) <= 0.5 }, "the tone stays inside its amplitude")

    var voiceSine = ToneVoiceSource(sampleRate: 16_000, frequency: 1_000, amplitude: 0.5)
    var voiceSineBuffer = [Float](repeating: 0, count: 1_600)
    expectEqual(voiceSine.render(into: &voiceSineBuffer, count: 1_600), 1_600,
                "the tone source renders the frames it is asked for")
    var voiceCrossings = 0
    for voiceIndex in 1..<voiceSineBuffer.count
    where (voiceSineBuffer[voiceIndex - 1] < 0) != (voiceSineBuffer[voiceIndex] < 0) {
        voiceCrossings += 1
    }
    expect(abs(voiceCrossings - 200) <= 2, "1 kHz at 16 kHz crosses zero twice per period")
}

do {
    var voiceResampler = LinearResampler(inputRate: 16_000, outputRate: 48_000)
    let voiceConstant = voiceResampler.process([Float](repeating: 0.25, count: 1_600))
    expect(abs(voiceConstant.count - 4_800) <= 4, "16 kHz to 48 kHz triples the frame count")
    expect(voiceConstant.allSatisfy { abs($0 - 0.25) < 0.000001 }, "a constant signal stays constant")

    var voiceIdentity = LinearResampler(inputRate: 48_000, outputRate: 48_000)
    expectEqual(voiceIdentity.process([1, 2, 3]), [1, 2, 3], "equal rates pass the frames through")

    let voiceRamp = (0..<1_600).map { Float($0) / 1_600 }
    var voiceOneShot = LinearResampler(inputRate: 16_000, outputRate: 48_000)
    let voiceWholeOutput = voiceOneShot.process(voiceRamp)
    var voiceChunked = LinearResampler(inputRate: 16_000, outputRate: 48_000)
    var voicePieces: [Float] = []
    for voiceStart in stride(from: 0, to: voiceRamp.count, by: 400) {
        let voiceEnd = min(voiceStart + 400, voiceRamp.count)
        voicePieces += voiceChunked.process(Array(voiceRamp[voiceStart..<voiceEnd]))
    }
    expect(abs(voiceWholeOutput.count - voicePieces.count) <= 4,
           "chunking does not change the frame count much")
    let voiceCommon = min(voiceWholeOutput.count, voicePieces.count)
    var voiceMatches = 0
    for voiceIndex in 0..<voiceCommon
    where abs(voiceWholeOutput[voiceIndex] - voicePieces[voiceIndex]) < 0.000001 {
        voiceMatches += 1
    }
    expectEqual(voiceMatches, voiceCommon, "chunked resampling matches one shot resampling")

    var voiceToneSource = ToneVoiceSource(sampleRate: 16_000, frequency: 1_000, amplitude: 0.5)
    var voiceToneBuffer = [Float](repeating: 0, count: 16_000)
    _ = voiceToneSource.render(into: &voiceToneBuffer, count: 16_000)
    var voiceUpsampler = LinearResampler(inputRate: 16_000, outputRate: 48_000)
    let voiceUpsampled = voiceUpsampler.process(voiceToneBuffer)
    var voiceUpsampledCrossings = 0
    for voiceIndex in 1..<voiceUpsampled.count
    where (voiceUpsampled[voiceIndex - 1] < 0) != (voiceUpsampled[voiceIndex] < 0) {
        voiceUpsampledCrossings += 1
    }
    expect(abs(voiceUpsampledCrossings - 2_000) <= 20, "the resampled tone keeps its frequency")
}

do {
    let voiceClock = VoiceTestClock()
    let voiceSink = VoiceTestSink(sampleRate: 48_000, clock: voiceClock)
    let voicePusher = VoicePusher(source: ToneVoiceSource(sampleRate: 16_000, frequency: 440, amplitude: 0.5),
                                  sink: voiceSink,
                                  chunkDuration: 0.01,
                                  clock: { voiceClock.now },
                                  sleeper: { voiceClock.advance($0) })
    let voiceReport = try voicePusher.run(seconds: 1)
    expectEqual(voiceReport.discardedFrames, 0, "a sink that keeps up drops nothing")
    expect(abs(voiceReport.pushedFrames - 48_000) <= 1_000, "one second pushes about 48000 frames")
    expectEqual(voiceSink.received.count, voiceReport.pushedFrames, "the sink got every pushed frame")
    expectEqual(voiceReport.acceptedFrames, voiceReport.pushedFrames, "the sink accepted everything")
    expect(voiceReport.elapsedSeconds >= 1, "the run lasted the requested time")

    let voiceStallClock = VoiceTestClock()
    let voiceStallSink = VoiceTestSink(sampleRate: 48_000, clock: voiceStallClock)
    voiceStallSink.stall = 0.3
    let voiceStallPusher = VoicePusher(source: ToneVoiceSource(sampleRate: 16_000, frequency: 440, amplitude: 0.5),
                                       sink: voiceStallSink,
                                       chunkDuration: 0.01,
                                       maximumLateness: 0.05,
                                       clock: { voiceStallClock.now },
                                       sleeper: { voiceStallClock.advance($0) })
    let voiceStallReport = try voiceStallPusher.run(seconds: 1)
    expect(voiceStallReport.discardedChunks > 0, "a stalled sink makes the pusher drop chunks")
    expect(voiceStallReport.discardedFrames > 0, "the dropped frames are counted")
    // The frames are counted at the rate of the sink, three times the rate of
    // the 16 kHz source, so the stalled run is compared with the clean one.
    expect(voiceStallReport.pushedFrames < voiceReport.pushedFrames,
           "a stalled run pushes less audio than a clean one")
    expect(voiceStallReport.pushedFrames + voiceStallReport.discardedFrames
           >= voiceStallReport.sourceFrames,
           "everything that was rendered was either pushed or dropped")
} catch {
    expect(false, "the pusher runs: \(error)")
}

do {
    let voiceStatistics = VirtualMicrophoneStatistics(dictionary: [
        "pushedFrames": 10, "droppedFrames": 2, "readFrames": 8, "underrunFrames": 1,
        "underrunCount": 1, "staleSkippedFrames": 0, "pushCount": 3, "clearCount": 1,
        "parseFailures": 0, "bufferedFrames": 2, "readOperations": 4, "channelCount": 2,
        "clientCount": 1, "runningClientCount": 1, "nominalSampleRate": 48_000.0
    ])
    expectEqual(voiceStatistics.pushedFrames, 10, "the statistics read the pushed frames")
    expectEqual(voiceStatistics.droppedFrames, 2, "the statistics read the dropped frames")
    expectEqual(voiceStatistics.channelCount, 2, "the statistics read the channel count")
    expectEqual(voiceStatistics.nominalSampleRate, 48_000, "the statistics read the nominal rate")
    expectEqual(VirtualMicrophoneStatistics(dictionary: [:]).pushedFrames, 0,
                "a missing key reads as zero")
}

if VirtualMicrophone.isInstalled() {
    do {
        let voiceMicrophone = try VirtualMicrophone()
        expect(voiceMicrophone.nominalSampleRate > 0, "the installed device reports a rate")
        try voiceMicrophone.clear()
        let voiceAccepted = try voiceMicrophone.push(frames: [Float](repeating: 0.1, count: 480))
        expectEqual(voiceAccepted, 480, "the plug-in accepts a chunk")
        let voiceCounters = try voiceMicrophone.statistics()
        expect(voiceCounters.pushedFrames >= 480, "the plug-in counted the pushed frames")
        expectEqual(voiceCounters.parseFailures, 0, "the plug-in parsed the payload")
        try voiceMicrophone.clear()
    } catch {
        expect(false, "the installed virtual microphone can be used: \(error)")
    }
} else {
    var voiceNotInstalled = false
    do {
        _ = try VirtualMicrophone()
    } catch VirtualMicrophoneError.notInstalled {
        voiceNotInstalled = true
    } catch {
        voiceNotInstalled = false
    }
    expect(voiceNotInstalled, "without the driver the client reports that it is not installed")
}

// --- Typeless interaction (D7 / D9) ---------------------------------------
// The whole interaction is a pure state machine: short presses select the
// mode, a hold speaks, one more short press commits.
do {
    var controller = TypelessController()
    expectEqual(controller.phase, .idle, "the controller starts idle")
    expect(!controller.isSessionOpen, "no session is open at the start")
    expectEqual(controller.phaseTitle, "", "an idle controller says nothing")

    var effects = controller.handle(.press(at: 0))
    expectEqual(controller.phase, .counting(presses: 1), "a press starts counting")
    effects = controller.handle(.release(at: 0.1))
    expect(effects.isEmpty, "a short release inside the window does nothing")
    effects = controller.handle(.tick(at: 0.6))
    expectEqual(effects, [.modeSelected(.dictate), .sessionStarted(.dictate)],
                "one short press selects dictate")
    expectEqual(controller.phase, .active(.dictate), "the session waits for a hold")
    expect(controller.isSessionOpen, "a session is open")
    expect(controller.phaseTitle.contains("按住"), "the overlay asks for a hold")

    effects = controller.handle(.press(at: 1.0))
    expect(effects.isEmpty, "a press in a waiting session decides nothing yet")
    effects = controller.handle(.tick(at: 1.4))
    expectEqual(effects, [.captureBegan(.dictate)], "holding starts the capture")
    expectEqual(controller.phase, .listening(.dictate), "the controller listens")
    effects = controller.handle(.release(at: 2.0))
    expectEqual(effects, [.captureEnded(.dictate)], "releasing ends the capture")
    expectEqual(controller.phase, .pendingFinish(.dictate), "the session waits for the finishing press")

    effects = controller.handle(.press(at: 3.0))
    expect(effects.isEmpty, "the finishing press decides on its release")
    effects = controller.handle(.release(at: 3.1))
    expectEqual(effects, [.commit(.dictate)], "one more short press commits")
    expectEqual(controller.phase, .idle, "the session is over")
}

do {
    var controller = TypelessController()
    _ = controller.handle(.press(at: 0))
    _ = controller.handle(.release(at: 0.05))
    _ = controller.handle(.press(at: 0.2))
    _ = controller.handle(.release(at: 0.25))
    var effects = controller.handle(.tick(at: 0.8))
    expectEqual(effects, [.modeSelected(.translate), .sessionStarted(.translate)],
                "two short presses select translate")

    controller.reset()
    for index in 0..<3 {
        _ = controller.handle(.press(at: Double(index) * 0.2))
        _ = controller.handle(.release(at: Double(index) * 0.2 + 0.05))
    }
    effects = controller.handle(.tick(at: 1.0))
    expectEqual(effects, [.modeSelected(.ask), .sessionStarted(.ask)],
                "three short presses select ask anything")

    // A fourth press inside the same window cannot select a mode that does
    // not exist: the count stops at three.
    controller.reset()
    for index in 0..<4 {
        _ = controller.handle(.press(at: Double(index) * 0.2))
        _ = controller.handle(.release(at: Double(index) * 0.2 + 0.05))
    }
    effects = controller.handle(.tick(at: 1.2))
    expectEqual(effects, [.modeSelected(.ask), .sessionStarted(.ask)],
                "a fourth press inside the window keeps the last mode")
}

do {
    // Holding from idle selects dictate and starts speaking in one step.
    var controller = TypelessController()
    _ = controller.handle(.press(at: 0))
    var effects = controller.handle(.tick(at: 0.5))
    expectEqual(effects, [.modeSelected(.dictate), .sessionStarted(.dictate), .captureBegan(.dictate)],
                "a hold from idle speaks right away")
    expectEqual(controller.phase, .listening(.dictate), "the hold is listening")

    // Holding again while a session waits for the commit continues it.
    _ = controller.handle(.release(at: 1.0))
    expectEqual(controller.phase, .pendingFinish(.dictate), "the session waits for the commit")
    _ = controller.handle(.press(at: 2.0))
    effects = controller.handle(.tick(at: 2.5))
    expectEqual(effects, [.captureBegan(.dictate)], "holding again continues the same session")
    expectEqual(controller.phase, .listening(.dictate), "the session listens again")
}

do {
    // A repeated press edge while the button is down is not a second press.
    var controller = TypelessController()
    _ = controller.handle(.press(at: 0))
    let repeated = controller.handle(.press(at: 0.1))
    expect(repeated.isEmpty, "a repeated press edge is ignored")
    expectEqual(controller.phase, .counting(presses: 1), "the count did not grow")

    // A short press while a session waits chooses the mode again.
    controller.reset()
    _ = controller.handle(.press(at: 0))
    _ = controller.handle(.release(at: 0.05))
    _ = controller.handle(.tick(at: 0.6))
    expectEqual(controller.phase, .active(.dictate), "a session is waiting")
    _ = controller.handle(.press(at: 1.0))
    _ = controller.handle(.release(at: 1.1))
    expectEqual(controller.phase, .counting(presses: 1), "a short press starts counting again")
}

do {
    // Timeouts end a session without a result.
    var controller = TypelessController()
    _ = controller.handle(.press(at: 0))
    _ = controller.handle(.release(at: 0.05))
    _ = controller.handle(.tick(at: 0.6))
    var effects = controller.handle(.tick(at: 20))
    expectEqual(effects, [.cancelled(.timedOut)], "a session that is never used times out")
    expectEqual(controller.phase, .idle, "the timed out session is over")

    _ = controller.handle(.press(at: 21))
    _ = controller.handle(.release(at: 21.05))
    _ = controller.handle(.tick(at: 21.6))
    _ = controller.handle(.press(at: 22))
    _ = controller.handle(.tick(at: 22.5))
    _ = controller.handle(.release(at: 23))
    expectEqual(controller.phase, .pendingFinish(.dictate), "the session waits for the commit")
    effects = controller.handle(.tick(at: 40))
    expectEqual(effects, [.cancelled(.timedOut)], "a session that is never finished times out")

    // A button that is held forever must not keep the microphone open.
    _ = controller.handle(.press(at: 41))
    _ = controller.handle(.tick(at: 41.5))
    expectEqual(controller.phase, .listening(.dictate), "the session listens")
    effects = controller.handle(.tick(at: 41.5 + 121))
    expectEqual(effects, [.captureEnded(.dictate), .cancelled(.heldTooLong)],
                "a stuck button ends the capture")
    expectEqual(controller.phase, .idle, "the stuck session is over")
}

do {
    var controller = TypelessController()
    _ = controller.handle(.press(at: 0))
    _ = controller.handle(.tick(at: 0.5))
    let effects = controller.cancel()
    expectEqual(effects, [.captureEnded(.dictate), .cancelled(.userCancelled)],
                "cancelling a listening session ends the capture")
    expectEqual(controller.phase, .idle, "cancelling closes the session")

    let idle = controller.cancel()
    expect(idle.isEmpty, "cancelling an idle controller does nothing")

    expectEqual(TypelessController.mode(for: 1), .dictate, "one press is dictate")
    expectEqual(TypelessController.mode(for: 2), .translate, "two presses are translate")
    expectEqual(TypelessController.mode(for: 3), .ask, "three presses are ask anything")
    expectEqual(TypelessMode.dictate.availability, .available, "dictation is implemented")
    if case .unavailable = TypelessMode.translate.availability {} else {
        expect(false, "translation is not implemented")
    }
    if case .unavailable = TypelessMode.ask.availability {} else {
        expect(false, "ask anything is not implemented")
    }
    expectEqual(TypelessMode.allCases.count, 3, "there are three modes")
}

// --- voice spectrum (D8) --------------------------------------------------
do {
    let meter = VoiceSpectrumMeter(bandCount: 64, fftSize: 2048, sampleRate: 48_000)
    expectEqual(meter.bands.count, 64, "the meter has 64 bands")
    expect(meter.bands.allSatisfy { $0 == 0 }, "the meter starts silent")

    meter.process([Float](repeating: 0, count: 4_096))
    expect(meter.bands.allSatisfy { $0 < 0.01 }, "silence shows nothing")

    let lowTone = (0..<8_192).map { Float(0.5) * Float(sin(2 * Double.pi * 1_000 * Double($0) / 48_000)) }
    let highTone = (0..<8_192).map { Float(0.5) * Float(sin(2 * Double.pi * 4_000 * Double($0) / 48_000)) }
    let lowIndex = meter.bandIndex(for: 1_000)
    let highIndex = meter.bandIndex(for: 4_000)
    expect(lowIndex != nil, "1 kHz falls into a band")
    expect(highIndex != nil, "4 kHz falls into a band")

    if let lowIndex, let highIndex {
        meter.reset()
        meter.process(lowTone)
        let lowPeak = meter.bands[lowIndex]
        expect(lowPeak > 0.5, "a 1 kHz tone lights its own band")
        let others = meter.bands.enumerated().filter { abs($0.offset - lowIndex) > 2 }.map(\.element)
        expect(others.allSatisfy { $0 < lowPeak }, "the other bands stay below the peak")

        meter.reset()
        meter.process(highTone)
        expect(meter.bands[highIndex] > 0.5, "a 4 kHz tone lights the 4 kHz band")
        expect(meter.bands[lowIndex] < meter.bands[highIndex], "the 1 kHz band is quiet again")

        // A short callback still updates the display, because a frame is
        // analysed every half FFT size.
        meter.reset()
        meter.process(Array(lowTone.prefix(1_024)))
        meter.process(Array(lowTone[1_024..<2_048]))
        expect(meter.bands[lowIndex] > 0.5, "two short callbacks are enough for one frame")
    }

    expect(meter.bandIndex(for: 40) == nil, "a frequency below the range has no band")
    expect(meter.bandIndex(for: 20_000) == nil, "a frequency above the range has no band")
    if let low = meter.bandIndex(for: 100), let middle = meter.bandIndex(for: 1_000),
       let high = meter.bandIndex(for: 8_000) {
        expect(low < middle && middle < high, "the bands are ordered by frequency")
    } else {
        expect(false, "the band mapping covers the range")
    }

    meter.reset()
    expect(meter.bands.allSatisfy { $0 == 0 }, "reset clears the levels")
}

// --- the spectrum meter as it was before the buffers were reused ---------
// A fresh array for every frame, the real and the imaginary part cleared
// by hand and the length of the FFT calculated again for every frame.  The
// meter has to stay bit for bit the same as this one.
func referenceSpectrum(samples: [Float],
                        bandCount: Int = 64,
                        fftSize: Int = 2048,
                        sampleRate: Double = 48_000,
                        lowestFrequency: Double = 80,
                        highestFrequency: Double = 8_000) -> [Float] {
    let hop = max(1, fftSize / 2)
    let highest = min(highestFrequency, sampleRate / 2)

    var hann = [Float](repeating: 0, count: fftSize)
    vDSP_hann_window(&hann, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))

    let log2n = vDSP_Length(log2(Double(fftSize)).rounded())
    guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return [] }
    defer { vDSP_destroy_fftsetup(setup) }

    let binWidth = sampleRate / Double(fftSize)
    let ratio = highest / lowestFrequency
    var ranges: [ClosedRange<Int>] = []
    for index in 0..<bandCount {
        let lower = lowestFrequency * pow(ratio, Double(index) / Double(bandCount))
        let upper = lowestFrequency * pow(ratio, Double(index + 1) / Double(bandCount))
        let firstBin = max(1, Int((lower / binWidth).rounded(.down)))
        let lastBin = max(firstBin, min(fftSize / 2 - 1, Int((upper / binWidth).rounded(.down))))
        ranges.append(firstBin...lastBin)
    }

    var real = [Float](repeating: 0, count: fftSize / 2)
    var imaginary = [Float](repeating: 0, count: fftSize / 2)
    var magnitudes = [Float](repeating: 0, count: fftSize / 2)
    var bands = [Float](repeating: 0, count: bandCount)
    var pending: [Float] = []

    func analyse(_ frame: [Float]) {
        var windowed = [Float](repeating: 0, count: fftSize)
        vDSP_vmul(frame, 1, hann, 1, &windowed, 1, vDSP_Length(fftSize))

        real.withUnsafeMutableBufferPointer { realBuffer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryBuffer in
                guard let realBase = realBuffer.baseAddress, let imaginaryBase = imaginaryBuffer.baseAddress else { return }
                for index in 0..<realBuffer.count {
                    realBuffer[index] = 0
                    imaginaryBuffer[index] = 0
                }
                var split = DSPSplitComplex(realp: realBase, imagp: imaginaryBase)

                windowed.withUnsafeBufferPointer { input in
                    guard let base = input.baseAddress else { return }
                    base.withMemoryRebound(to: DSPComplex.self, capacity: fftSize / 2) { complex in
                        vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(fftSize / 2))
                    }
                }

                let frameLog2n = vDSP_Length(log2(Double(fftSize)).rounded())
                vDSP_fft_zrip(setup, &split, 1, frameLog2n, FFTDirection(FFT_FORWARD))

                magnitudes.withUnsafeMutableBufferPointer { magnitudeBuffer in
                    guard let magnitudeBase = magnitudeBuffer.baseAddress else { return }
                    vDSP_zvmags(&split, 1, magnitudeBase, 1, vDSP_Length(fftSize / 2))
                    for index in 0..<bandCount {
                        var peak: Float = 0
                        for bin in ranges[index] where bin < magnitudeBuffer.count {
                            peak = max(peak, magnitudeBuffer[bin])
                        }
                        let decibels = 10 * log10(max(peak, 1e-12))
                        let normalized = min(1, max(0, decibels / 60))
                        bands[index] = max(normalized, bands[index] * 0.82)
                    }
                }
            }
        }
    }

    pending.append(contentsOf: samples)
    while pending.count >= fftSize {
        analyse(Array(pending.prefix(fftSize)))
        pending.removeFirst(min(hop, pending.count))
    }
    return bands
}

// --- the reused buffers give the same bits as before (D8) ----------------
// The check lives in a function:  the file is one long expression, and the
// type checker needs every part of it to stay small.
func checkReusedSpectrumBuffers() {
    let tone = (0..<8_192).map { Float(0.5) * Float(sin(2 * Double.pi * 1_000 * Double($0) / 48_000)) }

    let meter = VoiceSpectrumMeter(bandCount: 64, fftSize: 2048, sampleRate: 48_000)
    meter.process(tone)
    let reference = referenceSpectrum(samples: tone)
    expectEqual(reference.count, 64, "the reference analyser has 64 bands")
    let sameBits = (0..<64).allSatisfy { meter.bands[$0].bitPattern == reference[$0].bitPattern }
    let difference = (0..<64).map { abs(meter.bands[$0] - reference[$0]) }.max() ?? 0
    expect(sameBits, "the reused buffers give the same bits as the original analyser (largest difference \(difference))")

    // Both ways to feed the meter have to give the same bands.
    let byArray = VoiceSpectrumMeter(bandCount: 64, fftSize: 2048, sampleRate: 48_000)
    let byPointer = VoiceSpectrumMeter(bandCount: 64, fftSize: 2048, sampleRate: 48_000)
    byArray.process(tone)
    tone.withUnsafeBufferPointer { buffer in
        byPointer.process(buffer)
    }
    expect((0..<64).allSatisfy { byArray.bands[$0].bitPattern == byPointer.bands[$0].bitPattern },
           "the array and the pointer give the same bands")
}
checkReusedSpectrumBuffers()

// --- voice authorization and settings (D6) --------------------------------
// The two frameworks number their states differently: speech recognition is
// notDetermined / denied / restricted / authorized, the microphone is
// notDetermined / restricted / denied / authorized.
expectEqual(VoiceAuthorization(speech: .notDetermined), .notDetermined, "speech: not determined maps")
expectEqual(VoiceAuthorization(speech: .denied), .denied, "speech: denied maps")
expectEqual(VoiceAuthorization(speech: .restricted), .restricted, "speech: restricted maps")
expectEqual(VoiceAuthorization(speech: .authorized), .authorized, "speech: authorized maps")
expectEqual(VoiceAuthorization(capture: .notDetermined), .notDetermined, "microphone: not determined maps")
expectEqual(VoiceAuthorization(capture: .restricted), .restricted, "microphone: restricted maps")
expectEqual(VoiceAuthorization(capture: .denied), .denied, "microphone: denied maps")
expectEqual(VoiceAuthorization(capture: .authorized), .authorized, "microphone: authorized maps")
expectEqual(VoiceAuthorization.authorized.title, "已授权", "the authorized state has a title")

do {
    let suite = "mac-sir.selftest.typeless"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    let loaded = TypelessSettingsStorage.load(from: defaults)
    expect(!loaded.isEnabled, "Typeless is off by default, so an upgrade keeps the Siri button")
    expect(loaded.showsSpectrum, "the spectrum is shown by default")
    expectEqual(loaded.localeIdentifier, "zh-CN", "the default locale is Chinese")

    TypelessSettingsStorage.save(TypelessSettings(isEnabled: true,
                                                showsSpectrum: false,
                                                localeIdentifier: "en-US"),
                                to: defaults)
    let reloaded = TypelessSettingsStorage.load(from: defaults)
    expect(reloaded.isEnabled, "the enabled flag round trips")
    expect(!reloaded.showsSpectrum, "the spectrum flag round trips")
    expectEqual(reloaded.localeIdentifier, "en-US", "the locale round trips")

    TypelessSettingsStorage.save(TypelessSettings(localeIdentifier: ""), to: defaults)
    expectEqual(TypelessSettingsStorage.load(from: defaults).localeIdentifier, "zh-CN",
                "an empty locale falls back to Chinese")
    expectEqual(TypelessSettings().localeIdentifier, "zh-CN", "the default settings speak Chinese")

    // The locale is used as it is: a locale this system does not know is
    // not replaced by another one.
    expectEqual(TypelessSettings(localeIdentifier: "zh-CN").locale.identifier, "zh-CN",
                "the locale of the Typeless settings is the identifier that is stored")
    expectEqual(TypelessSettings(localeIdentifier: "xx-YY").locale.identifier, "xx-YY",
                "and a locale this system does not know is not replaced")
    defaults.removePersistentDomain(forName: suite)
}

// --- system dictation (D10) ------------------------------------------------
do {
    // The modifiers are normalised into the display order, so two spellings
    // of one combination are the same shortcut.
    let shortcut = SystemDictationShortcut(code: 0x02, modifiers: [.command, .control, .shift])
    expectEqual(shortcut.modifiers, [.control, .shift, .command], "the dictation shortcut normalises its modifiers")
    expectEqual(shortcut.title, ShortcutFormatter.shortcutTitle(code: 0x02, modifiers: [.control, .shift, .command]),
                "the shortcut title comes from the formatter")
    expectEqual(shortcut.action, .shortcutAction(code: 0x02, modifiers: [.control, .shift, .command]),
                "the shortcut maps to the shortcut action")

    let suite = "mac-sir.selftest.dictation"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    expect(SystemDictationShortcutStorage.load(from: defaults) == nil, "no dictation shortcut is recorded at the start")
    SystemDictationShortcutStorage.save(shortcut, to: defaults)
    expectEqual(SystemDictationShortcutStorage.load(from: defaults), shortcut, "the dictation shortcut round trips")
    SystemDictationShortcutStorage.save(nil, to: defaults)
    expect(SystemDictationShortcutStorage.load(from: defaults) == nil, "clearing removes the dictation shortcut")

    let microphone = SystemDictationPreferences.Microphone(identifier: "com.mac-sir.audio.device",
                                                          name: "mac-sir")
    SystemDictationRestoreStorage.save(microphone, to: defaults)
    expectEqual(SystemDictationRestoreStorage.load(from: defaults), microphone,
                "the previous dictation microphone round trips")
    SystemDictationRestoreStorage.save(nil, to: defaults)
    expect(SystemDictationRestoreStorage.load(from: defaults) == nil, "clearing removes the remembered microphone")
    defaults.removePersistentDomain(forName: suite)
}

do {
    let shortcut = SystemDictationShortcut(code: 0x02, modifiers: [.control, .command])
    let events = InputInjector.dictationEvents(shortcut: shortcut)
    expect(events.down != nil && events.up != nil, "the dictation shortcut builds two events")
    expectEqual(events.down?.getIntegerValueField(.keyboardEventKeycode), 0x02, "the key code is the recorded one")
    expectEqual(events.up?.getIntegerValueField(.keyboardEventKeycode), 0x02, "the release carries the same key code")
    expect(events.down?.flags.contains(.maskControl) == true, "the press carries the control flag")
    expect(events.down?.flags.contains(.maskCommand) == true, "the press carries the command flag")
}

expectEqual(ShortcutFormatter.title(for: .dictation), "系统听写", "the dictation action has a title")
expect(!ActionCatalog.presets.contains { $0.action == .dictation }, "the catalogue no longer offers the dictation action")
do {
    let encoded = try JSONEncoder().encode(RemoteAction.dictation)
    let decoded = try JSONDecoder().decode(RemoteAction.self, from: encoded)
    expectEqual(decoded, .dictation, "the dictation action survives an encode and decode round trip")
} catch {
    expect(false, "the dictation action encodes: \(error)")
}

// Reading the preference domain is harmless; what it holds depends on the
// machine, so only the shape is checked here.
expectEqual(SystemDictationPreferences.identifierKey, "DictationIMMicrophoneIdentifier",
            "the identifier key is the one the dictation input method reads")
expectEqual(SystemDictationPreferences.nameKey, "DictationIMMicrophoneName",
            "the name key is the one the dictation input method reads")
if let current = SystemDictationPreferences.currentMicrophone() {
    expect(!current.identifier.isEmpty, "the current dictation microphone has an identifier")
    expect(!current.name.isEmpty, "the current dictation microphone has a name")
} else {
    expect(true, "this machine does not expose a dictation microphone preference")
}

// --- scroll momentum (B3) --------------------------------------------------
// The model of the reference: the speed is an exponential moving average of
// the movement per second, clamped to 2400; every frame moves
// interval × speed and keeps 0.9 per 1/60 s; the inertia ends when the speed
// fell below 18 and the step is shorter than 0.5.
do {
    var momentum = ScrollMomentum()
    expect(!momentum.isRunning, "no inertia runs at the start")
    expect(momentum.axis == nil, "no scroll is tracked at the start")
    expect(!momentum.begin(at: 0), "without a scroll the inertia does not start")

    // The first sample only starts the clock; the second gives a speed:
    // 8 points in 16 ms are 500 points per second.
    momentum.record(dx: 0, dy: 8, at: 0)
    expectEqual(momentum.speed, 0, "the first sample of a phase gives no speed yet")
    momentum.record(dx: 0, dy: 8, at: 0.016)
    expect(abs(momentum.speed - 500) < 1, "8 points per 16 ms is 500 points per second")
    expectEqual(momentum.axis, .y, "the vertical movement is the dominant axis")

    // The next sample is blended: 0.32 of the new speed, 0.68 of the old one.
    momentum.record(dx: 0, dy: 16, at: 0.032)
    expect(abs(momentum.speed - (1000 * 0.32 + 500 * 0.68)) < 1,
           "the speed is an exponential moving average with the blend of the original")

    // A change of axis ends the phase.
    momentum.record(dx: 8, dy: 0, at: 0.048)
    expectEqual(momentum.axis, .x, "the horizontal movement takes over")
    expectEqual(momentum.speed, 0, "a new phase starts without a speed")

    // The speed is clamped to 2400 points per second.
    var fast = ScrollMomentum()
    fast.record(dx: 0, dy: 1, at: 0)
    fast.record(dx: 0, dy: 1000, at: 0.001)
    expectEqual(fast.speed, 2400, "the speed is clamped to the maximum of the original")

    // The inertia needs at least 18 points per second.
    var slow = ScrollMomentum()
    slow.record(dx: 0, dy: 1, at: 0)
    slow.record(dx: 0, dy: 1, at: 1.0)
    expect(abs(slow.speed - 1) < 0.001, "one point per second is the speed")
    expect(!slow.begin(at: 1.0), "a finger that is too slow starts no inertia")

    // A moving finger starts it, and only once.
    var run = ScrollMomentum()
    run.record(dx: 0, dy: 8, at: 0)
    run.record(dx: 0, dy: 8, at: 0.016)
    expect(run.begin(at: 0.016), "a moving finger starts the inertia")
    expect(run.isRunning, "the inertia runs")
    expect(!run.begin(at: 0.02), "the inertia does not start twice")

    // One frame at 60 Hz: the step is the speed times the frame time, and the
    // speed keeps 0.9.
    if let first = run.step(interval: 1.0 / 60.0) {
        expect(abs(first.dy - 500 / 60.0) < 0.01, "the step is the speed times the frame time")
        expectEqual(first.dx, 0, "the inertia stays on its axis")
    } else {
        expect(false, "the first frame moves")
        expect(false, "the first frame moves")
    }
    expect(abs(run.speed - 500 * 0.9) < 0.5, "the speed keeps 0.9 per frame at 60 Hz")

    // The whole run: about 1200 posted frames and 80 points, only ever slower.
    var posted = 1
    var distance = 500 / 60.0
    var previous = abs(run.speed)
    var onlySlowsDown = true
    var frames = 1
    while run.isRunning, frames < 10_000 {
        frames += 1
        guard let step = run.step(interval: 1.0 / 60.0) else { continue }
        posted += 1
        distance += step.magnitude
        let speed = step.magnitude * 60.0
        if speed > previous { onlySlowsDown = false }
        previous = speed
    }
    expect(posted >= 18 && posted <= 25,
           "the inertia posts about 20 frames from 500 points per second (got \(posted))")
    expect(distance > 60 && distance < 100, "the inertia travels about 80 points")
    expect(onlySlowsDown, "the inertia only ever slows down")
    expect(!run.isRunning, "the inertia is over")
    expectEqual(run.speed, 0, "a finished inertia forgets its speed")
    expect(run.axis == nil, "a finished inertia forgets its axis")
    expect(run.step(interval: 1.0 / 60.0) == nil, "a finished inertia gives nothing")

    // The decay per second does not depend on the frame rate.
    var sixty = ScrollMomentum()
    sixty.record(dx: 0, dy: 8, at: 0)
    sixty.record(dx: 0, dy: 8, at: 0.016)
    sixty.begin(at: 0.016)
    var oneTwenty = sixty
    for _ in 0..<10 { _ = sixty.step(interval: 1.0 / 60.0) }
    for _ in 0..<20 { _ = oneTwenty.step(interval: 1.0 / 120.0) }
    expect(abs(sixty.speed - oneTwenty.speed) < 0.01, "ten frames at 60 Hz decay like twenty at 120 Hz")
    expectEqual(ScrollMomentum.Configuration().blend, 0.32, "the blend is the one of the original")
    expectEqual(ScrollMomentum.Configuration().decel, 0.9, "the decay is the one of the original")
    expectEqual(ScrollMomentum.Configuration().minimumSpeed, 18, "the minimum speed is the one of the original")
    expectEqual(ScrollMomentum.Configuration().maximumSpeed, 2400, "the maximum speed is the one of the original")

    // The phases of an inertia travel in the momentum field (123): an
    // application reads them as NSEvent.momentumPhase, with a phase of none.
    expectEqual(ScrollPhase.began.rawValue, 1, "the scroll phase of a began scroll is 1")
    expectEqual(ScrollPhase.changed.rawValue, 2, "…changed is 2")
    expectEqual(ScrollPhase.ended.rawValue, 4, "…and ended is 4")
    expectEqual(ScrollPhase.began.momentumValue, 1, "the momentum field begins with 1")
    expectEqual(ScrollPhase.changed.momentumValue, 2, "…continues with 2")
    expectEqual(ScrollPhase.ended.momentumValue, 3, "…and ends with 3, like the original")
    expectEqual(ScrollPhase.cancelled.momentumValue, 3, "a cancelled inertia ends as well")
    if let event = InputInjector.momentumScrollEvent(dx: 0, dy: 8.33, phase: .changed) {
        expectEqual(event.getIntegerValueField(.scrollWheelEventIsContinuous), 1, "a momentum event is continuous")
        expectEqual(event.getIntegerValueField(.scrollWheelEventMomentumPhase), 2, "…and carries the momentum phase of the frame")
        expectEqual(event.getIntegerValueField(.scrollWheelEventScrollPhase), 0, "…and no scroll phase")
        expectEqual(event.getIntegerValueField(.scrollWheelEventScrollCount), 1, "…with a scroll count of one")
        expectEqual(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), 8, "…the whole points of dy on axis 1")
        expectEqual(event.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis1), 8 * 65536,
                    "…and the same whole points in the fixed point field")
        expectEqual(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), 0, "…and nothing on axis 2")
    } else {
        expect(false, "a momentum event can be built")
    }
    if let begin = InputInjector.momentumScrollEvent(dx: 0, dy: 0, phase: .began) {
        expectEqual(begin.getIntegerValueField(.scrollWheelEventMomentumPhase), 1,
                    "the frame that begins an inertia carries no movement and the momentum phase 1")
    } else {
        expect(false, "the first frame of an inertia can be built")
    }
    if let last = InputInjector.momentumScrollEvent(dx: 0, dy: 0, phase: .ended) {
        expectEqual(last.getIntegerValueField(.scrollWheelEventMomentumPhase), 3,
                    "the frame that ends an inertia carries no movement and the momentum phase 3")
    } else {
        expect(false, "the last frame of an inertia can be built")
    }
}

// --- the driver of the inertia (B3) ----------------------------------------
do {
    // The phases are a protocol: the first posted frame begins the inertia,
    // every later one continues it, and exactly one frame ends it.
    var model = ScrollMomentum()
    model.record(dx: 0, dy: 8, at: 0)
    model.record(dx: 0, dy: 8, at: 1.0 / 60.0)
    model.record(dx: 0, dy: 8, at: 2.0 / 60.0)

    var driver = ScrollMomentumDriver(model: model)
    expect(driver.begin(at: 2.0 / 60.0 + 0.01), "a finger that was moving fast enough starts the inertia")
    expect(driver.isRunning, "the driver is running")

    var phases: [ScrollPhase] = []
    var finished = false
    var ticks = 0
    while ticks < 10_000 {
        ticks += 1
        switch driver.advance(interval: 1.0 / 60.0) {
        case .quiet:
            continue
        case let .post(frame):
            phases.append(frame.phase)
        case .finished:
            finished = true
        }
        if finished { break }
    }
    expect(finished, "the inertia ends by itself")
    expect(phases.count > 1, "the inertia posts more than one frame")
    expectEqual(phases.first, .began, "the first posted frame begins the inertia")
    expect(phases.dropFirst().allSatisfy { $0 == .changed }, "every later frame continues it")
    expectEqual(driver.end(), ScrollMomentumDriver.Frame(dx: 0, dy: 0, phase: .ended),
                "one frame ends the inertia")
    expectEqual(driver.end(), nil, "and only once")

    // An inertia that never posted anything has no end frame.
    var quiet = ScrollMomentumDriver()
    expectEqual(quiet.end(), nil, "without a posted frame there is nothing to end")
    expectEqual(quiet.advance(interval: 1.0 / 60.0), .finished, "a driver that is not running is finished")

    // A reset ends the inertia with a frame and stops it.
    var again = ScrollMomentumDriver(model: model)
    expect(again.begin(at: 2.0 / 60.0 + 0.01), "the inertia starts again")
    if case let .post(frame) = again.advance(interval: 1.0 / 60.0) {
        expectEqual(frame.phase, .began, "its first frame begins it")
    } else {
        expect(false, "the first frame is posted")
    }
    expectEqual(again.reset(), ScrollMomentumDriver.Frame(dx: 0, dy: 0, phase: .ended),
                "a reset ends the inertia with a frame")
    expect(!again.isRunning, "and stops it")

    // The frame carries the time that really passed: a longer frame moves
    // further, so a stalled main thread does not stretch the inertia.
    func movement(_ step: ScrollMomentumDriver.Step) -> Double {
        if case let .post(frame) = step { return abs(frame.dx) + abs(frame.dy) }
        return 0
    }
    var long = ScrollMomentumDriver(model: model)
    expect(long.begin(at: 2.0 / 60.0 + 0.01), "the inertia starts")
    var short = long
    let longStep = long.advance(interval: 1.0 / 30.0)
    let shortStep = short.advance(interval: 1.0 / 60.0)
    expect(movement(longStep) > movement(shortStep), "a frame of twice the time moves further")
    expect(movement(shortStep) > 0, "both frames are posted")
}

do {
    // An inertia that was cancelled is over: it no longer blocks the next
    // one, so a finger that lifts right after the cancel starts a new
    // inertia from the scroll the model still knows.
    var cancelled = ScrollMomentumDriver()
    cancelled.record(dx: 0, dy: 8, at: 0)
    cancelled.record(dx: 0, dy: 8, at: 0.016)
    expect(cancelled.begin(at: 0.02), "the inertia starts")
    if case .post = cancelled.advance(interval: 1.0 / 60.0) {} else {
        expect(false, "its first frame is posted")
    }
    expectEqual(cancelled.end(), ScrollMomentumDriver.Frame(dx: 0, dy: 0, phase: .ended),
                "cancelling ends the inertia with a frame")
    expect(!cancelled.isRunning, "a cancelled inertia does not run any more")
    expect(cancelled.beginAfterLift(at: 0.2, lastTouch: 0.05),
           "a finger that lifts right after the cancel starts a new inertia")

    // A tick that was already on its way when the inertia was cancelled
    // posts nothing: the application in front must not see a scroll that
    // begins after the one that ended.
    var late = ScrollMomentumDriver()
    late.record(dx: 0, dy: 8, at: 0)
    late.record(dx: 0, dy: 8, at: 0.016)
    expect(late.begin(at: 0.02), "the inertia starts")
    if case .post = late.advance(interval: 1.0 / 60.0) {} else {
        expect(false, "its first frame is posted")
    }
    expectEqual(late.end(), ScrollMomentumDriver.Frame(dx: 0, dy: 0, phase: .ended),
                "the cancel ends it with a frame")
    expectEqual(late.advance(interval: 1.0 / 60.0), .finished,
                "a tick that arrives after the cancel posts nothing")

    // What the model keeps after a cancel is the scroll, not the inertia.
    var stopped = ScrollMomentum()
    stopped.record(dx: 0, dy: 8, at: 0)
    stopped.record(dx: 0, dy: 8, at: 0.016)
    expect(stopped.begin(at: 0.02), "the inertia starts")
    let speedBefore = stopped.speed
    stopped.stop()
    expect(!stopped.isRunning, "stop ends the inertia")
    expectEqual(stopped.speed, speedBefore, "and keeps the speed the finger had")
    expect(stopped.axis != nil, "and the axis it scrolled along")
    stopped.reset()
    expect(stopped.axis == nil && stopped.speed == 0, "reset forgets the tracked scroll")
}

do {
    // A finger that scrolls again ends the inertia, like a trackpad.
    var momentum = ScrollMomentum()
    momentum.record(dx: 0, dy: 8, at: 0)
    momentum.record(dx: 0, dy: 8, at: 0.016)
    _ = momentum.begin(at: 0.02)
    expect(momentum.isRunning, "the inertia runs")
    momentum.record(dx: 0, dy: 4, at: 0.03)
    expect(!momentum.isRunning, "scrolling again ends the inertia")
    momentum.reset()
    expect(momentum.axis == nil && momentum.speed == 0, "reset forgets the tracked scroll")
}

do {
    // A release below the minimum speed of the reference is not a flick, and
    // one sample is not a speed.
    var slow = ScrollMomentum()
    slow.record(dx: 0, dy: 0.1, at: 0)
    slow.record(dx: 0, dy: 0.1, at: 0.016)
    expect(abs(slow.speed - 6.25) < 0.01, "a tenth of a point per frame is 6.25 points per second")
    expect(!slow.begin(at: 0.02), "a release below 18 points per second starts no inertia")

    var single = ScrollMomentum()
    single.record(dx: 0, dy: 40, at: 0)
    expectEqual(single.speed, 0, "one sample is not a speed")
    expect(!single.begin(at: 0.01), "one sample starts no inertia")
}

do {
    let suite = "mac-sir.selftest.momentum"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    expect(!ScrollMomentumSettingsStorage.load(from: defaults).isEnabled,
           "the scroll momentum is off by default")
    ScrollMomentumSettingsStorage.save(ScrollMomentumSettings(isEnabled: true), to: defaults)
    expect(ScrollMomentumSettingsStorage.load(from: defaults).isEnabled,
           "the scroll momentum setting round trips")
    defaults.removePersistentDomain(forName: suite)
}

// The edge scroll reports whether the finger is inside a band, which is what
// tells the momentum that the finger has left.
do {
    var bandSettings = PointerSettings.defaults
    bandSettings.edgeScrollEnabled = true
    var edgeScroll = EdgeScroll(settings: bandSettings)
    let inBand = TouchFrame(contacts: [TouchContact(horizontal: 0.05, vertical: 0.40, contactID: 1)],
                            isPressed: false)
    let inMiddle = TouchFrame(contacts: [TouchContact(horizontal: 0.44, vertical: 0.60, contactID: 1)],
                              isPressed: false)
    expect(edgeScroll.update(for: inBand, at: 80.0).inBand, "a finger in a band is reported as in a band")
    expect(!edgeScroll.update(for: inMiddle, at: 80.015).inBand, "a finger in the middle is not in a band")

    var off = EdgeScroll(settings: PointerSettings.defaults)
    expect(!off.update(for: inBand, at: 81.0).inBand, "with the bands off nothing is in a band")
}

do {
    // The finger was lifted instead of leaving the band: the stream has to
    // have stopped, and the last scroll must not be long ago.
    var momentum = ScrollMomentum()
    momentum.record(dx: 0, dy: 8, at: 0)
    momentum.record(dx: 0, dy: 8, at: 0.016)
    expect(!momentum.begin(at: 0.2), "a finger that stopped is not moving any more")
    expect(momentum.beginAfterLift(at: 0.2, lastTouch: 0.05),
           "a finger lifted right after scrolling starts the inertia")

    // A finger that is still resting in the band sends no scroll, and must
    // not flick.
    var resting = ScrollMomentum()
    resting.record(dx: 0, dy: 8, at: 0)
    resting.record(dx: 0, dy: 8, at: 0.016)
    expect(!resting.beginAfterLift(at: 0.2, lastTouch: 0.19),
           "a finger that is still down does not start the inertia")

    var unknown = ScrollMomentum()
    unknown.record(dx: 0, dy: 8, at: 0)
    unknown.record(dx: 0, dy: 8, at: 0.016)
    expect(!unknown.beginAfterLift(at: 0.2, lastTouch: nil),
           "without a known last touch nothing starts")

    var late = ScrollMomentum()
    late.record(dx: 0, dy: 8, at: 0)
    late.record(dx: 0, dy: 8, at: 0.016)
    expect(!late.beginAfterLift(at: 1.0, lastTouch: 0.05),
           "a finger lifted long after scrolling starts nothing")

    var empty = ScrollMomentum()
    expect(!empty.beginAfterLift(at: 0.1, lastTouch: 0.0), "without samples a lift starts nothing")
}

// --- pointer curve with control points (C1) --------------------------------
// The type and its storage stay in the core library, but the pointer no
// longer reads them: it runs on the acceleration curve of the trackpad.
do {
    expectEqual(PointerCurve.linear.gain(for: 0), 1, "the linear curve keeps tiny movements")
    expectEqual(PointerCurve.linear.gain(for: 0.05), 1, "the linear curve keeps medium movements")
    expectEqual(PointerCurve.linear.gain(for: 0.5), 1, "the linear curve keeps large movements")
    expectEqual(PointerCurve.linear.scaled(0.04), 0.04, "the linear curve does not change a movement")

    let curve = PointerCurve(points: [
        PointerCurve.Point(input: 0.005, gain: 0.5),
        PointerCurve.Point(input: 0.03, gain: 1),
        PointerCurve.Point(input: 0.12, gain: 2)
    ])
    expectEqual(curve.gain(for: 0.005), 0.5, "a control point keeps its gain")
    expectEqual(curve.gain(for: 0.03), 1, "the middle control point keeps its gain")
    expectEqual(curve.gain(for: 0.12), 2, "the last control point keeps its gain")
    expect(abs(curve.gain(for: 0.0175) - 0.75) < 0.000001, "the gain is interpolated in between")
    expectEqual(curve.gain(for: 0.001), 0.5, "below the first point the gain is clamped")
    expectEqual(curve.gain(for: 0.4), 2, "above the last point the gain is clamped")
    expect(abs(curve.scaled(0.03) - 0.03) < 0.000001, "a movement of the middle size keeps its size")
    expect(abs(curve.scaled(0.12) - 0.24) < 0.000001, "a fast movement is doubled")

    // Points are sorted, equal inputs collapse into the last one, and gains
    // are clamped into the range the settings window offers.
    let messy = PointerCurve(points: [
        PointerCurve.Point(input: 0.12, gain: 9),
        PointerCurve.Point(input: 0.005, gain: -1),
        PointerCurve.Point(input: 0.005, gain: 0.5)
    ])
    expectEqual(messy.points.map(\.input), [0.005, 0.12], "the points come out sorted")
    expectEqual(messy.points.first?.gain, 0.5, "of two equal inputs the last one wins")
    expectEqual(messy.points.last?.gain, 3, "a gain is clamped into the range")
    expectEqual(PointerCurve(points: []).points.count, 2, "a curve without points falls back to linear")

    let encoded = try JSONEncoder().encode(curve)
    expectEqual(try JSONDecoder().decode(PointerCurve.self, from: encoded), curve,
                "the curve survives an encode and decode round trip")
} catch {
    expect(false, "the curve encodes: \(error)")
}

do {
    let suite = "mac-sir.selftest.curve"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    let loaded = PointerCurveSettingsStorage.load(from: defaults)
    expect(!loaded.usesControlPoints, "the control point curve is off by default")
    expect(loaded.curve == nil, "the default settings hand the pointer no curve")

    PointerCurveSettingsStorage.save(PointerCurveSettings(usesControlPoints: true,
                                                         slowGain: 0.4,
                                                         mediumGain: 1,
                                                         fastGain: 2.5),
                                    to: defaults)
    let reloaded = PointerCurveSettingsStorage.load(from: defaults)
    expect(reloaded.usesControlPoints, "the curve switch round trips")
    expectEqual(reloaded.slowGain, 0.4, "the slow gain round trips")
    expectEqual(reloaded.fastGain, 2.5, "the fast gain round trips")
    expect(reloaded.curve != nil, "an enabled curve reaches the pointer")

    PointerCurveSettingsStorage.save(PointerCurveSettings(usesControlPoints: true, slowGain: 99),
                                    to: defaults)
    expectEqual(PointerCurveSettingsStorage.load(from: defaults).slowGain, 3,
                "a stored gain is clamped into the range")
    defaults.removePersistentDomain(forName: suite)
}

// --- Typeless session flow (app wiring, with fakes) ------------------------
final class FakeVoiceCapture: VoiceAudioCapturing {
    var isRunning = false
    var startCount = 0
    var stopCount = 0
    var startError: MicrophoneCaptureError?
    private var onBuffer: ((AVAudioPCMBuffer) -> Void)?

    func start(onBuffer: @escaping (AVAudioPCMBuffer) -> Void,
               onLevel: @escaping (Float) -> Void,
               onError: @escaping (MicrophoneCaptureError) -> Void) throws {
        if let startError { throw startError }
        startCount += 1
        isRunning = true
        self.onBuffer = onBuffer
    }

    func stop() {
        stopCount += 1
        isRunning = false
    }

    /// Hands one buffer to the session, like the audio thread would.
    func emit(_ buffer: AVAudioPCMBuffer) {
        onBuffer?(buffer)
    }
}

final class FakeSpeechRecognizer: SpeechRecognizing {
    var isAvailable = true
    var startCount = 0
    var finishCount = 0
    var cancelCount = 0
    var appendedBuffers = 0
    var startError: SpeechRecognitionError?
    private var onText: ((String, Bool) -> Void)?
    private var onError: ((SpeechRecognitionError) -> Void)?

    func start(onText: @escaping (String, Bool) -> Void,
               onError: @escaping (SpeechRecognitionError) -> Void) throws {
        if let startError { throw startError }
        startCount += 1
        self.onText = onText
        self.onError = onError
    }

    func append(_ buffer: AVAudioPCMBuffer) { appendedBuffers += 1 }
    func finish() { finishCount += 1 }
    func cancel() { cancelCount += 1 }
    func emit(text: String, isFinal: Bool) { onText?(text, isFinal) }
    func fail(_ error: SpeechRecognitionError) { onError?(error) }
}

func makeVoiceBuffer(frames: AVAudioFrameCount = 1_024, value: Float = 0.25) -> AVAudioPCMBuffer {
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames
    if let channel = buffer.floatChannelData?[0] {
        for index in 0..<Int(frames) { channel[index] = value }
    }
    return buffer
}

/// A buffer with a tone in it, like the microphone would deliver.
func makeVoiceToneBuffer(frames: AVAudioFrameCount = 4_096,
                         frequency: Double = 1_000,
                         amplitude: Float = 0.5) -> AVAudioPCMBuffer {
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames
    if let channel = buffer.floatChannelData?[0] {
        for index in 0..<Int(frames) {
            channel[index] = amplitude * Float(sin(2 * Double.pi * frequency * Double(index) / 48_000))
        }
    }
    return buffer
}

func grantedVoiceSession(capture: VoiceAudioCapturing,
                         recognizer: SpeechRecognizing,
                         schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = { _, _ in })
    -> TypelessSession {
    TypelessSession(capture: capture,
                    recognizer: recognizer,
                    authorizations: VoiceAuthorizations(microphone: { .authorized }, speech: { .authorized }),
                    schedule: schedule)
}

do {
    let capture = FakeVoiceCapture()
    let recognizer = FakeSpeechRecognizer()
    var committed: [String] = []
    let session = grantedVoiceSession(capture: capture, recognizer: recognizer)
    session.onCommit = { committed.append($0) }

    expect(!session.isVisible, "the session starts hidden")

    session.handle(pressed: true, at: 0)
    session.handle(pressed: false, at: 0.05)
    session.tick(at: 0.6)
    expect(session.isVisible, "one short press opens the session")
    expectEqual(session.mode, .dictate, "one short press selects dictate")
    expectEqual(recognizer.startCount, 1, "the recognizer starts with the session")
    expectEqual(capture.startCount, 0, "nothing is captured before the user holds the button")

    session.handle(pressed: true, at: 1.0)
    session.tick(at: 1.4)
    expectEqual(capture.startCount, 1, "holding starts the capture")
    capture.emit(makeVoiceBuffer())
    expectEqual(recognizer.appendedBuffers, 1, "a captured buffer reaches the recognizer")
    recognizer.emit(text: "你好", isFinal: false)
    expectEqual(session.transcript, "你好", "the partial text shows in the overlay")

    session.handle(pressed: false, at: 2.0)
    expectEqual(capture.stopCount, 1, "releasing stops the capture")
    session.handle(pressed: true, at: 3.0)
    session.handle(pressed: false, at: 3.1)
    expectEqual(recognizer.finishCount, 1, "the commit asks for the final text")
    expect(committed.isEmpty, "nothing is committed before the final text arrives")

    recognizer.emit(text: "你好世界", isFinal: true)
    session.tick(at: 3.2)
    expectEqual(committed, ["你好世界"], "the final text is committed")
    expect(!session.isVisible, "the session closes after the commit")
    expectEqual(recognizer.cancelCount, 1, "the recognizer is released")
}

do {
    // An unavailable mode explains itself, never captures, and closes itself.
    let capture = FakeVoiceCapture()
    let recognizer = FakeSpeechRecognizer()
    var scheduled: [(TimeInterval, () -> Void)] = []
    let session = grantedVoiceSession(capture: capture,
                                      recognizer: recognizer,
                                      schedule: { delay, work in scheduled.append((delay, work)) })
    session.handle(pressed: true, at: 0)
    session.handle(pressed: false, at: 0.05)
    session.handle(pressed: true, at: 0.2)
    session.handle(pressed: false, at: 0.25)
    session.tick(at: 0.8)
    expectEqual(session.mode, .translate, "two short presses select translate")
    expect(session.message != nil, "an unavailable mode explains itself")
    expectEqual(recognizer.startCount, 0, "an unavailable mode starts no recognizer")
    expectEqual(scheduled.count, 1, "an unavailable mode schedules its own close")
    session.handle(pressed: true, at: 1.0)
    session.tick(at: 1.4)
    expectEqual(capture.startCount, 0, "an unavailable mode never captures")
    scheduled.first?.1()
    expect(!session.isVisible, "the scheduled close hides the session")
}

do {
    // Without the grants nothing runs and the overlay says what is missing.
    let capture = FakeVoiceCapture()
    let recognizer = FakeSpeechRecognizer()
    let session = TypelessSession(capture: capture,
                                  recognizer: recognizer,
                                  authorizations: VoiceAuthorizations(microphone: { .notDetermined },
                                                                      speech: { .denied }),
                                  schedule: { _, _ in })
    session.handle(pressed: true, at: 0)
    session.handle(pressed: false, at: 0.05)
    session.tick(at: 0.6)
    expect(session.message != nil, "a missing speech grant is reported")
    expectEqual(recognizer.startCount, 0, "a missing speech grant starts no recognizer")
    session.handle(pressed: true, at: 1.0)
    session.tick(at: 1.4)
    expectEqual(capture.startCount, 0, "a missing microphone grant captures nothing")
    expect(session.message != nil, "a missing microphone grant is reported")
}

do {
    // A commit without a final text commits the partial text after the
    // deadline, and an empty transcript commits nothing.
    let capture = FakeVoiceCapture()
    let recognizer = FakeSpeechRecognizer()
    var committed: [String] = []
    let session = grantedVoiceSession(capture: capture, recognizer: recognizer)
    session.onCommit = { committed.append($0) }
    session.handle(pressed: true, at: 0)
    session.handle(pressed: false, at: 0.05)
    session.tick(at: 0.6)
    session.handle(pressed: true, at: 1.0)
    session.tick(at: 1.4)
    recognizer.emit(text: "只有部分", isFinal: false)
    session.handle(pressed: false, at: 2.0)
    session.handle(pressed: true, at: 3.0)
    session.handle(pressed: false, at: 3.1)
    session.tick(at: 3.2)
    expect(committed.isEmpty, "the partial text waits for the deadline")
    session.tick(at: 5.0)
    expectEqual(committed, ["只有部分"], "the partial text is committed after the deadline")

    let quietCapture = FakeVoiceCapture()
    let quietRecognizer = FakeSpeechRecognizer()
    var quietCommitted: [String] = []
    let quiet = grantedVoiceSession(capture: quietCapture, recognizer: quietRecognizer)
    quiet.onCommit = { quietCommitted.append($0) }
    quiet.handle(pressed: true, at: 0)
    quiet.handle(pressed: false, at: 0.05)
    quiet.tick(at: 0.6)
    quiet.handle(pressed: true, at: 1.0)
    quiet.tick(at: 1.4)
    quiet.handle(pressed: false, at: 2.0)
    quiet.handle(pressed: true, at: 3.0)
    quiet.handle(pressed: false, at: 3.1)
    quiet.tick(at: 5.0)
    expect(quietCommitted.isEmpty, "an empty transcript commits nothing")
    expect(!quiet.isVisible, "an empty session still closes")
}

do {
    // Cancelling a listening session stops everything without a commit.
    let capture = FakeVoiceCapture()
    let recognizer = FakeSpeechRecognizer()
    var committed: [String] = []
    let session = grantedVoiceSession(capture: capture, recognizer: recognizer)
    session.onCommit = { committed.append($0) }
    session.handle(pressed: true, at: 0)
    session.handle(pressed: false, at: 0.05)
    session.tick(at: 0.6)
    session.handle(pressed: true, at: 1.0)
    session.tick(at: 1.4)
    expectEqual(capture.startCount, 1, "the session captures")
    session.cancel()
    expectEqual(capture.stopCount, 1, "cancelling stops the capture")
    expectEqual(recognizer.cancelCount, 1, "cancelling releases the recognizer")
    expect(!session.isVisible, "cancelling hides the session")
    expect(committed.isEmpty, "cancelling commits nothing")

    // A microphone that refuses to start is reported, not fatal.
    let broken = FakeVoiceCapture()
    broken.startError = .noInput
    let brokenRecognizer = FakeSpeechRecognizer()
    let brokenSession = grantedVoiceSession(capture: broken, recognizer: brokenRecognizer)
    brokenSession.handle(pressed: true, at: 0)
    brokenSession.handle(pressed: false, at: 0.05)
    brokenSession.tick(at: 0.6)
    brokenSession.handle(pressed: true, at: 1.0)
    brokenSession.tick(at: 1.4)
    expect(brokenSession.message != nil, "a microphone that refuses to start is reported")
    expect(brokenSession.isVisible, "the session stays open so the reason can be read")

    // A recognizer error reaches the overlay.
    let failing = FakeSpeechRecognizer()
    let failingSession = grantedVoiceSession(capture: FakeVoiceCapture(), recognizer: failing)
    failingSession.handle(pressed: true, at: 0)
    failingSession.handle(pressed: false, at: 0.05)
    failingSession.tick(at: 0.6)
    failing.fail(.failed("boom"))
    expect(failingSession.message != nil, "a recognizer error reaches the overlay")
}

// --- button routing and wake recovery (F4) ---------------------------------
do {
    // The Siri button belongs to Typeless while that mode is on, with both
    // edges: the session counts presses and measures holds.
    expectEqual(ButtonRouting.owner(for: .siri, pressed: true, typelessEnabled: true, sessionOpen: false),
                .typeless, "the Siri press belongs to Typeless while it is on")
    expectEqual(ButtonRouting.owner(for: .siri, pressed: false, typelessEnabled: true, sessionOpen: true),
                .typeless, "the Siri release belongs to Typeless as well")
    expectEqual(ButtonRouting.owner(for: .siri, pressed: true, typelessEnabled: false, sessionOpen: false),
                .mapping, "with Typeless off the Siri button keeps its mapping")

    // Only the press of Menu closes a session; its release belongs to the
    // mapping, or it would inject an escape.
    expectEqual(ButtonRouting.owner(for: .menu, pressed: true, typelessEnabled: false, sessionOpen: true),
                .closeTypeless, "the Menu press closes an open session")
    expectEqual(ButtonRouting.owner(for: .menu, pressed: false, typelessEnabled: false, sessionOpen: true),
                .mapping, "the Menu release does not close a session")
    expectEqual(ButtonRouting.owner(for: .menu, pressed: true, typelessEnabled: false, sessionOpen: false),
                .mapping, "without a session Menu keeps its mapping")

    // Every other button always belongs to the mapping.
    for button in [RemoteButton.select, .home, .back, .volumeUp, .playPause, .tvPower] {
        expectEqual(ButtonRouting.owner(for: button, pressed: true, typelessEnabled: true, sessionOpen: true),
                    .mapping, "\(button.rawValue) belongs to the mapping")
    }
}

do {
    expectEqual(WakeRecovery.plan.count, WakeRecovery.Step.allCases.count,
                "the wake plan covers every step")
    expectEqual(WakeRecovery.plan.last, .enableInputStream,
                "the enable report is written last")
    expectEqual(WakeRecovery.steps(isConnected: true), WakeRecovery.plan,
                "a connected remote gets the whole plan")
    expect(!WakeRecovery.steps(isConnected: false).contains(.enableInputStream),
           "without a remote there is nothing to enable")
    expectEqual(WakeRecovery.steps(isConnected: false).count, WakeRecovery.plan.count - 1,
                "the stale state is dropped even without a remote")
    expect(WakeRecovery.attempts(isConnected: true).allSatisfy { $0 > 0 },
           "every enable attempt waits for the remote")
    expectEqual(WakeRecovery.steps(isConnected: true).prefix(4),
                [.resetGestures, .releaseDrag, .resetPointer, .resetVoice],
                "the stale state is dropped before anything is enabled")
}

// --- the base of the jitter radius and a slow finger ------------------------
// the pointer dead zone of the reference is a constant 0.001 that no
// preference changes, so the base of the jitter radius is 0.001.  A larger
// base holds every frame that travels less than 0.28 * jitter, which is what
// turns a slow finger into lumps.
do {
    func slowFinger(base: Double) -> (held: Int, moved: Double) {
        var filter = AdaptivePointerFilter()
        var last = CGPoint(x: 0.5, y: 0.5)
        var position = last
        var held = 0
        var moved = 0.0
        // Two seconds of a finger that creeps along at 0.15% of the surface
        // per frame, at the 64 Hz the remote reports.
        for index in 0..<128 {
            let radius = PointerStability.jitterRadius(base: base, normalizedPressure: 0.36)
            let out = filter.update(position: position,
                                    timestamp: Double(index) / 64.0,
                                    jitterRadius: radius,
                                    response: .responsive,
                                    pressure: 0.36,
                                    contactArea: nil,
                                    pressureRiseFreezeThreshold: 0.045)
            if out == last { held += 1 }
            moved += Double(hypot(out.x - last.x, out.y - last.y))
            last = out
            position.x += 0.0015
        }
        return (held, moved)
    }
    let original = slowFinger(base: PointerStability.deadzoneBase)
    let imported = slowFinger(base: 0.00684)
    expect(original.moved > 0.05, "a slow finger moves the pointer with the dead zone of the original")
    expect(imported.moved < original.moved, "the imported dead zone delivers less of it")
    expect(imported.held > original.held, "…and holds more frames")
}

// --- the absolute move of the pointer ---------------------------------------
do {
    let event = InputInjector.moveEvent(to: CGPoint(x: 320, y: 240))
    expect(event != nil, "an absolute move builds an event")
    expectEqual(event?.type, .mouseMoved, "the event is a pointer movement")
    if let location = event?.location {
        expect(abs(location.x - 320) < 0.5 && abs(location.y - 240) < 0.5,
               "the event carries the position it was asked for")
    } else {
        expect(false, "the event has a location")
    }
}

// --- button learn wizard (E12) ---------------------------------------------
do {
    var session = ButtonLearnSession()
    expectEqual(ButtonLearnSession.expected, RemoteButton.a1962Inputs,
                "the wizard asks for the seven inputs of the A1962, in the order of the mapping page")
    expectEqual(session.seenCount, 0, "nothing has been seen at the start")
    expect(!session.isComplete, "the session is not complete at the start")
    expectEqual(session.missing.count, 7, "every button is missing at the start")

    let select = HIDUsageKey(usagePage: 0x0C, usage: 0x80)
    session.note(button: .select, pressed: true, usage: select, at: 1)
    expect(session.hasSeen(.select), "a press marks the button as seen")
    expectEqual(session.usage(for: .select)?.description, select.description, "the usage is remembered")
    expectEqual(session.seenCount, 1, "one button has been seen")
    expectEqual(session.last?.button, .select, "the last event is kept")
    expect(!session.hasSeen(.menu), "another button is still missing")

    // A release carries the same usage and does not count as a second button.
    session.note(button: .select, pressed: false, usage: select, at: 1.1)
    expectEqual(session.seenCount, 1, "a release does not add a button")
    expectEqual(session.last?.pressed, false, "the release is the last event")

    // A usage the app does not map is kept apart.
    let odd = HIDUsageKey(usagePage: 0x0C, usage: 0x61)
    session.note(button: .unknown, pressed: true, usage: odd, at: 2)
    expectEqual(session.unknown.count, 1, "an unmapped usage is kept apart")
    expectEqual(session.seenCount, 1, "an unmapped usage is not a button")

    // Seeing every expected button completes the session.
    for button in ButtonLearnSession.expected {
        session.note(button: button, pressed: true, usage: select, at: 3)
    }
    expect(session.isComplete, "seeing every button completes the session")
    expect(session.missing.isEmpty, "nothing is missing any more")

    session.reset()
    expectEqual(session.seenCount, 0, "reset forgets everything")
    expect(session.last == nil, "reset forgets the last event")
    expect(session.unknown.isEmpty, "reset forgets the unmapped usages")
}

// --- configuration backups (E10) -------------------------------------------
do {
    let directory = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("mac-sir-selftest-backups-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = BackupStore(directory: directory)

    expect((try? store.list())?.isEmpty ?? false, "an empty folder has no backups")

    let first = MappingConfiguration(mappings: [:], pointer: .defaults)
    let second = MappingConfiguration(mappings: [.siri: ButtonMapping(action: .none)],
                                     pointer: .defaults)
    let firstURL = try store.write(first, at: Date(timeIntervalSince1970: 1_700_000_000))
    let secondURL = try store.write(second, at: Date(timeIntervalSince1970: 1_700_000_100))
    expect(firstURL.lastPathComponent != secondURL.lastPathComponent, "two backups get two names")

    let entries = try store.list()
    expectEqual(entries.count, 2, "both backups are listed")
    expectEqual(entries.first?.name, secondURL.lastPathComponent, "the newest backup comes first")
    expect((entries.first?.size ?? 0) > 0, "a backup has a size")
    expect(entries.first?.summary.contains("·") == true, "the summary shows date and size")

    // The summary is built with a formatter that is kept between the rows
    // of the list, so it has to give the same text as a fresh one.
    let freshFormatter = DateFormatter()
    freshFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let kilo = BackupEntry(url: URL(fileURLWithPath: "/tmp/mac-sir-selftest.json"),
                           name: "mac-sir-selftest.json",
                           created: Date(timeIntervalSince1970: 1_700_000_000),
                           size: 2048)
    expectEqual(kilo.summary, "\(freshFormatter.string(from: kilo.created)) · 2.0 KB",
                "a backup of two kilobytes shows the date and the size")
    let small = BackupEntry(url: kilo.url, name: kilo.name,
                            created: kilo.created, size: 512)
    expectEqual(small.summary, "\(freshFormatter.string(from: small.created)) · 512 B",
                "a backup below a kilobyte shows its bytes")
    expectEqual(kilo.summary, kilo.summary, "the summary is the same every time it is asked for")

    // The name of a backup is a date and a time of the Gregorian calendar,
    // not of the calendar of the locale of the system.
    let posix = DateFormatter()
    posix.locale = Locale(identifier: "en_US_POSIX")
    posix.dateFormat = "yyyyMMdd-HHmmss"
    let stamp = Date(timeIntervalSince1970: 1_700_000_000)
    expectEqual(firstURL.lastPathComponent, "mapping-\(posix.string(from: stamp)).json",
                "the name of a backup is the date of the Gregorian calendar")
    let japanese = DateFormatter()
    japanese.locale = Locale(identifier: "ja_JP@calendar=japanese")
    japanese.dateFormat = "yyyyMMdd-HHmmss"
    expect(japanese.string(from: stamp) != posix.string(from: stamp),
           "and not the calendar of the locale of the system")
    // The locale of the name is a constant of its own: on a machine with
    // the Gregorian calendar the locale of the system gives the very same
    // text, so only the constant can be told from it.
    expectEqual(BackupStore.nameLocale, Locale(identifier: "en_US_POSIX"),
                "the locale of the name of a backup is fixed to the POSIX one")
    // The time of the name is the local time: a formatter that was put on
    // UTC gives another name, and this machine is not on UTC.
    let localPOSIX = DateFormatter()
    localPOSIX.locale = Locale(identifier: "en_US_POSIX")
    localPOSIX.timeZone = .current
    localPOSIX.dateFormat = "yyyyMMdd-HHmmss"
    expectEqual(BackupStore.stamp(for: stamp), localPOSIX.string(from: stamp),
                "the time of the name is the local time and not UTC")
    // Eight digits, a dash and six digits: a calendar with another year or
    // digits of another script shows here.
    expect(BackupStore.stamp(for: stamp).range(of: "^[0-9]{8}-[0-9]{6}$", options: .regularExpression) != nil,
           "the name is eight digits, a dash and six digits")
    // And the locale is what decides it: another calendar gives another
    // name through the very same function.
    expect(BackupStore.stamp(for: stamp, locale: Locale(identifier: "ja_JP@calendar=japanese")) != BackupStore.stamp(for: stamp),
           "the locale of the name is what decides it")

    // The summary follows the locale of the system: a formatter that is
    // built for it gives the very same text.
    let currentLocale = DateFormatter()
    currentLocale.locale = Locale.current
    currentLocale.dateFormat = "yyyy-MM-dd HH:mm:ss"
    expectEqual(kilo.summary, "\(currentLocale.string(from: kilo.created)) · 2.0 KB",
                "the summary uses the locale of the system")

    // Two threads that ask at the same time get the same text.
    var summaries = [String](repeating: "", count: 16)
    let summaryLock = NSLock()
    DispatchQueue.concurrentPerform(iterations: 16) { index in
        let text = kilo.summary
        summaryLock.lock()
        summaries[index] = text
        summaryLock.unlock()
    }
    expect(summaries.allSatisfy { $0 == kilo.summary },
           "the summary is the same from every thread")

    // A second backup in the same second does not overwrite the first.
    let sameSecond = try store.write(first, at: Date(timeIntervalSince1970: 1_700_000_100))
    expect(sameSecond.lastPathComponent != secondURL.lastPathComponent,
           "a backup in the same second gets its own name")
    expectEqual(try store.list().count, 3, "the third backup is listed as well")

    let loaded = try store.load(entries[0])
    expectEqual(loaded.mappings.count, 1, "a backup reads back as a configuration")

    try store.delete(entries[0])
    expectEqual(try store.list().count, 2, "deleting removes one backup")

    // Files that are not JSON are ignored.
    try Data("not a backup".utf8).write(to: directory.appendingPathComponent("notes.txt"))
    expectEqual(try store.list().count, 2, "a file that is not JSON is ignored")
} catch {
    expect(false, "the backup store works: \(error)")
}

// --- HCI panel (F16) ------------------------------------------------------
do {
    let acl = HCIPacket(direction: .recv,
                        connectionHandle: 0x004B,
                        deviceName: "Siri Remote",
                        bytes: [0x02, 0x4B, 0x20, 0x14, 0x00],
                        timeOfDay: 3_723.456)
    let line = HCIPacketFormatter.line(for: acl)
    expect(line.contains("01:02:03.456"), "the line shows the time of day")
    expect(line.contains("←"), "a received packet points inwards")
    expect(line.contains("0x004B"), "the line shows the connection handle")
    expect(line.contains("acl"), "the line names the packet type")
    expect(line.contains("len=5"), "the line shows the length")
    expect(line.hasSuffix("02 4B 20 14 00"), "the line ends with the bytes")

    let command = HCIPacket(direction: .send, connectionHandle: 0x0001, bytes: [0x01, 0x02])
    expect(HCIPacketFormatter.line(for: command).contains("→"), "a sent packet points outwards")
    expect(HCIPacketFormatter.line(for: command).contains("cmd"), "a command packet is named")
    expect(HCIPacketFormatter.line(for: HCIPacket(direction: .recv, connectionHandle: 1, bytes: [0x09]))
        .contains("--:--:--.---"), "a packet without a time shows a placeholder")
    expectEqual(HCIPacketFormatter.typeName(0x03), "syn", "synchronous data is named")
    expectEqual(HCIPacketFormatter.typeName(nil), "?", "an unknown type is a question mark")

    // A long packet is cut, so the panel stays readable.
    let long = HCIPacket(direction: .recv, connectionHandle: 1, bytes: [UInt8](repeating: 0xAB, count: 40))
    expect(HCIPacketFormatter.line(for: long).hasSuffix("…"), "a long packet is cut off")
}

do {
    var log = HCIPacketLog(limit: 3)
    expect(log.entries.isEmpty, "the log starts empty")
    expectEqual(log.total, 0, "the log counts nothing at the start")

    let acl = HCIPacket(direction: .recv, connectionHandle: 1, bytes: [0x02, 0x00], timeOfDay: 1)
    let command = HCIPacket(direction: .send, connectionHandle: 1, bytes: [0x01, 0x00], timeOfDay: 2)
    log.append(acl, at: 0)
    log.append(command, at: 0.5)
    log.append(acl, at: 0.8)
    expectEqual(log.total, 3, "every packet is counted")
    expectEqual(log.aclCount, 2, "the ACL packets are counted")
    expectEqual(log.entries.count, 3, "all three fit")
    expectEqual(log.entries.first?.packet.timeOfDay, 1, "the newest packet comes first")

    log.append(command, at: 0.9)
    expectEqual(log.entries.count, 3, "the log keeps its limit")
    expectEqual(log.total, 4, "the total still counts the packet that fell out")
    expect(!log.entries.contains { $0.at == 0 }, "the oldest packet fell out")

    expectEqual(log.packetsPerSecond(now: 0.9, window: 1), 3, "three packets arrived in the last second")
    expectEqual(log.packetsPerSecond(now: 5, window: 1), 0, "nothing arrived in a later second")
    expectEqual(log.packetsPerSecond(now: 0.9, window: 0), 0, "a window of zero counts nothing")

    log.clear()
    expect(log.entries.isEmpty, "clearing empties the log")
    expectEqual(log.total, 0, "clearing resets the total")
    expectEqual(log.aclCount, 0, "clearing resets the ACL count")
}

// --- review fixes: a hold that ends between two ticks ---------------------
do {
    // The hold is only detected on a tick; a press that was held past the
    // threshold and released before the next tick starts a session whose
    // capture opens and closes again in the same step, so no audio of that
    // hold is captured.
    var controller = TypelessController()
    _ = controller.handle(.press(at: 0))
    var effects = controller.handle(.release(at: 0.36))
    expectEqual(effects, [.modeSelected(.dictate), .sessionStarted(.dictate),
                          .captureBegan(.dictate), .captureEnded(.dictate)],
                "a hold released before the next tick starts a session and captures nothing")
    expectEqual(controller.phase, .pendingFinish(.dictate), "the session waits for the commit")

    // A short press is still only counted.
    var short = TypelessController()
    _ = short.handle(.press(at: 0))
    effects = short.handle(.release(at: 0.1))
    expect(effects.isEmpty, "a short press captures nothing")
    expectEqual(short.phase, .counting(presses: 1), "a short press is still counted")

    // The same inside a session that waits for the user to speak.
    var waiting = TypelessController()
    _ = waiting.handle(.press(at: 0))
    _ = waiting.handle(.release(at: 0.05))
    _ = waiting.handle(.tick(at: 0.6))
    expectEqual(waiting.phase, .active(.dictate), "the session waits for a hold")
    _ = waiting.handle(.press(at: 1.0))
    effects = waiting.handle(.release(at: 1.36))
    expectEqual(effects, [.captureBegan(.dictate), .captureEnded(.dictate)],
                "a hold in a waiting session still captures")

    // And a second hold that ends between two ticks.
    _ = waiting.handle(.press(at: 2.0))
    effects = waiting.handle(.release(at: 2.36))
    expectEqual(effects, [.captureBegan(.dictate), .captureEnded(.dictate)],
                "a second hold between two ticks still captures")
    expectEqual(waiting.phase, .pendingFinish(.dictate), "the session still waits for the commit")
}

// --- review fixes: the paste waits for the application to be in front ------
do {
    let capture = FakeVoiceCapture()
    let recognizer = FakeSpeechRecognizer()
    var committed: [String] = []
    var activationRequested = false
    var isInFront = false
    // Any running application stands in for the one that was in front; the
    // command line tool has no frontmost application of its own.
    let target = NSWorkspace.shared.runningApplications.first
    let session = TypelessSession(capture: capture,
                                  recognizer: recognizer,
                                  authorizations: VoiceAuthorizations(microphone: { .authorized },
                                                                      speech: { .authorized }),
                                  schedule: { _, _ in },
                                  activate: { _ in activationRequested = true },
                                  frontmost: { isInFront ? target : nil },
                                  targetProvider: { target })
    session.onCommit = { committed.append($0) }
    session.handle(pressed: true, at: 0)
    session.handle(pressed: false, at: 0.05)
    session.tick(at: 0.6)
    session.handle(pressed: true, at: 1.0)
    session.tick(at: 1.4)
    recognizer.emit(text: "等待", isFinal: true)
    session.handle(pressed: false, at: 2.0)
    session.handle(pressed: true, at: 3.0)
    session.handle(pressed: false, at: 3.1)
    session.tick(at: 3.2)
    expect(activationRequested, "the app that was in front is activated again")
    expect(committed.isEmpty, "the paste waits until that app is really in front")
    // Activation is asynchronous: only now does the app really come to front.
    isInFront = true
    session.tick(at: 3.3)
    expectEqual(committed, ["等待"], "the paste happens once the app is in front")
}

// --- review fixes: a diverted Menu press leaves the recognizer silent ------
do {
    var gestures = ButtonGestureRecognizer()
    // The press that closes a session never reaches the recognizer, so its
    // release has nothing to complete.
    expect(gestures.handle(pressed: false, for: .menu, at: 1).isEmpty,
           "a release without a press does nothing")
    var normal = ButtonGestureRecognizer()
    expect(!normal.handle(pressed: true, for: .menu, at: 0).isEmpty,
           "a press that reaches the recognizer does something")
}

// --- review fixes: the spectrum switch really reaches the overlay ----------
do {
    let session = TypelessSession(capture: FakeVoiceCapture(),
                                  recognizer: FakeSpeechRecognizer(),
                                  authorizations: VoiceAuthorizations(microphone: { .authorized },
                                                                      speech: { .authorized }),
                                  schedule: { _, _ in })
    expect(session.showsSpectrum, "the spectrum is shown by default")
    session.showsSpectrum = false
    expect(!session.showsSpectrum, "the spectrum can be switched off")
}

// --- the session publishes what the controller says, step by step --------
// Fourteen events that walk through the whole interaction:  counting the
// presses, the mode, the hold that starts the capture, the release and a
// second hold.  The published phase and title have to be exactly what the
// controller says, and a tick that changes nothing must not publish at all.
/// The phase as a name, so the expected sequence does not depend on
/// how the type prints itself.
func describe(_ phase: TypelessController.Phase) -> String {
    switch phase {
    case .idle: return "idle"
    case .counting(let presses): return "counting(presses: \(presses))"
    case .active(let mode): return "active(\(mode.rawValue))"
    case .listening(let mode): return "listening(\(mode.rawValue))"
    case .pendingFinish(let mode): return "pendingFinish(\(mode.rawValue))"
    }
}

func checkPublishedPhaseAndTitle() {
    let capture = FakeVoiceCapture()
    let recognizer = FakeSpeechRecognizer()
    let session = grantedVoiceSession(capture: capture, recognizer: recognizer)
    var controller = TypelessController()
    var published = 0
    let subscription = session.objectWillChange.sink { published += 1 }

    let events: [TypelessController.Event] = [
        .press(at: 0), .release(at: 0.05), .tick(at: 0.6),
        .press(at: 1.0), .tick(at: 1.4), .release(at: 2.0),
        .tick(at: 2.1), .press(at: 2.5), .tick(at: 2.9),
        .release(at: 3.0), .tick(at: 3.05), .press(at: 4.0),
        .tick(at: 4.4), .release(at: 4.5)
    ]
    let expected = [
        "counting(presses: 1) | 已按 1 次，继续按选择模式",
        "counting(presses: 1) | 已按 1 次，继续按选择模式",
        "active(dictate) | 口述已启动，请按住 Siri 说话",
        "active(dictate) | 口述已启动，请按住 Siri 说话",
        "listening(dictate) | 口述：正在听…",
        "pendingFinish(dictate) | 口述：等待单击 Siri 结束",
        "pendingFinish(dictate) | 口述：等待单击 Siri 结束",
        "pendingFinish(dictate) | 口述：等待单击 Siri 结束",
        "listening(dictate) | 口述：正在听…",
        "pendingFinish(dictate) | 口述：等待单击 Siri 结束",
        "pendingFinish(dictate) | 口述：等待单击 Siri 结束",
        "pendingFinish(dictate) | 口述：等待单击 Siri 结束",
        "listening(dictate) | 口述：正在听…",
        "pendingFinish(dictate) | 口述：等待单击 Siri 结束"
    ]

    var sequence: [String] = []
    for (index, event) in events.enumerated() {
        switch event {
        case .press(let time): session.handle(pressed: true, at: time)
        case .release(let time): session.handle(pressed: false, at: time)
        case .tick(let time): session.tick(at: time)
        }
        _ = controller.handle(event)
        sequence.append("\(describe(session.phase)) | \(session.title)")
        expect(session.phase == controller.phase, "step \(index + 1) publishes the phase of the controller")
        expect(session.title == controller.phaseTitle, "step \(index + 1) publishes the title of the controller")
    }
    expectEqual(sequence, expected, "the session publishes the same fourteen steps as before")
    expect(published > 0, "the changes of the session are published")

    // A tick that changes nothing must not tell the overlay to redraw.
    let publishedBefore = published
    let phaseBefore = session.phase
    let titleBefore = session.title
    session.tick(at: 5.0)
    expectEqual(published, publishedBefore, "a tick that changes nothing publishes nothing")
    expectEqual(session.phase, phaseBefore, "a tick that changes nothing keeps the phase")
    expectEqual(session.title, titleBefore, "a tick that changes nothing keeps the title")
    _ = subscription
}
checkPublishedPhaseAndTitle()

// --- the published bands do not share their storage with the meter -------
// The meter writes the levels into the buffer of the session while it runs.
// The published array has to be a copy of it:  a shared buffer would
// change the published value without a notification.
func checkPublishedBandsStorage() {
    let capture = FakeVoiceCapture()
    let recognizer = FakeSpeechRecognizer()
    let session = grantedVoiceSession(capture: capture, recognizer: recognizer)
    session.handle(pressed: true, at: 0)
    session.handle(pressed: false, at: 0.05)
    session.tick(at: 0.6)
    session.handle(pressed: true, at: 1.0)
    session.tick(at: 1.4)
    expectEqual(capture.startCount, 1, "the capture runs while the button is held")

    capture.emit(makeVoiceToneBuffer(frequency: 1_000))
    session.tick(at: 1.5)
    let published = session.bands
    expectEqual(published.count, 64, "the session publishes the bands of the meter")
    expect(published.contains { $0 > 0.1 }, "the published bands show the voice")

    capture.emit(makeVoiceToneBuffer(frequency: 4_000))
    expectEqual(session.bands, published, "the published bands do not change while the meter writes")
    session.tick(at: 1.6)
    expect(session.bands != published, "the next tick publishes the new bands")
}
checkPublishedBandsStorage()

// --- A1962 voice stream (D2) ----------------------------------------------
// The fixtures are real packets of the capture of 2026-12-04: the start
// marker of a voice session and the four ACL fragments of the audio frame
// with sequence number 4.  A voice frame is L2CAP fragmented (104 bytes of
// ATT over four HCI packets), which is why the ATT summary of the command
// line tool never showed it.
let voiceStartMarkerPacket: [UInt8] = [0x02, 0x4B, 0x20, 0x09, 0x00, 0x05, 0x00, 0x04, 0x00, 0x1B, 0x23, 0x00, 0x00, 0x10]
let voiceFramePackets: [[UInt8]] = [
    [0x02, 0x4B, 0x20, 0x1B, 0x00, 0x68, 0x00, 0x04, 0x00, 0x1B, 0x23, 0x00, 0x10, 0x00, 0xBD, 0x02, 0x04, 0x00, 0x46, 0xB8, 0x69, 0xA5, 0xD1, 0x25, 0x7A, 0x92, 0xD4, 0x80, 0xB1, 0xA5, 0x10, 0x04],
    [0x02, 0x4B, 0x10, 0x1B, 0x00, 0x0F, 0x0B, 0xDE, 0x23, 0xDF, 0xB7, 0xE2, 0xDA, 0x67, 0xC1, 0xF7, 0xC1, 0x69, 0xBF, 0x25, 0x82, 0xDD, 0xE5, 0x8C, 0x7F, 0x28, 0x26, 0xB9, 0x04, 0x04, 0x8A, 0xA0],
    [0x02, 0x4B, 0x10, 0x1B, 0x00, 0x90, 0x28, 0x79, 0x9A, 0xDA, 0xCE, 0xFA, 0x54, 0x4E, 0xD1, 0xD8, 0x33, 0x71, 0xA9, 0xBA, 0x73, 0xBA, 0x02, 0x65, 0xBE, 0x92, 0x70, 0x97, 0x36, 0x6E, 0xFF, 0x77],
    [0x02, 0x4B, 0x10, 0x1B, 0x00, 0x8B, 0x60, 0x15, 0x34, 0x47, 0xB1, 0xE6, 0x43, 0x8D, 0xC6, 0xEA, 0x51, 0xB8, 0x62, 0xF5, 0x16, 0xC8, 0x3B, 0x06, 0x03, 0xA9, 0x7E, 0x42, 0x79, 0xA1, 0x72, 0xE2],
]
let voiceOpusPacket0: [UInt8] = [0xB8, 0x69, 0xA5, 0xD1, 0x25, 0x7A, 0x92, 0xD4, 0x80, 0xB1, 0xA5, 0x10, 0x04, 0x0F, 0x0B, 0xDE, 0x23, 0xDF, 0xB7, 0xE2, 0xDA, 0x67, 0xC1, 0xF7, 0xC1, 0x69, 0xBF, 0x25, 0x82, 0xDD, 0xE5, 0x8C, 0x7F, 0x28, 0x26, 0xB9, 0x04, 0x04, 0x8A, 0xA0, 0x90, 0x28, 0x79, 0x9A, 0xDA, 0xCE, 0xFA, 0x54, 0x4E, 0xD1, 0xD8, 0x33, 0x71, 0xA9, 0xBA, 0x73, 0xBA, 0x02, 0x65, 0xBE, 0x92, 0x70, 0x97, 0x36, 0x6E, 0xFF, 0x77, 0x8B, 0x60, 0x15]
let voiceOpusPacket2: [UInt8] = [0xB8, 0x00, 0x1D, 0x48, 0xAE, 0x85, 0x4F, 0x4F, 0x45, 0x2C, 0x02, 0x5F, 0xAD, 0x62, 0x6F, 0x3B, 0xB9, 0x15, 0xC3, 0x3C, 0x5F, 0xEC, 0x7C, 0xF4, 0x01, 0xF5, 0x07, 0xF7, 0xE9, 0x1C, 0x50, 0xAE, 0x48, 0x76, 0x9B, 0x1F, 0x24, 0x3E, 0xB4, 0xF3, 0x25, 0x9F, 0x9E, 0x41, 0x0F, 0x4F, 0x7D, 0x9C, 0xF9, 0xF4, 0xEF, 0xC8, 0x97, 0xAE, 0xCA, 0x0E, 0x6D, 0xE3, 0xE9, 0x05, 0x66, 0x8C, 0x3D, 0xBD, 0xD2, 0xD4, 0x11, 0x87]

// The reassembler turns the four fragments into one notification.
let voiceReassembler = BLEHIDReassembler()
var voiceReports: [HIDReport] = []
for packet in [voiceStartMarkerPacket] + voiceFramePackets {
    voiceReports.append(contentsOf: voiceReassembler.consume(packet))
}
expectEqual(voiceReports.count, 2, "the marker and the fragmented frame reassemble into two reports")

// The text capture stores every fragment as one of Apple's nhdr records, and a
// fragment carries no L2CAP header of its own: the parser has to recognise it
// by its own length, or the whole voice stream disappears.
do {
    let rawRecords = ([voiceStartMarkerPacket] + voiceFramePackets).map { Array($0.dropFirst()) }
    var normalized: [[UInt8]] = []
    for record in rawRecords {
        normalized.append(PacketLoggerTextParser.normalize(record, connectionHandle: 0x004B))
    }
    expectEqual(normalized, [voiceStartMarkerPacket] + voiceFramePackets,
                "a fragmented record becomes the plain HCI packet")
    let textReassembler = BLEHIDReassembler()
    var reports: [HIDReport] = []
    for packet in normalized {
        reports.append(contentsOf: textReassembler.consume(packet))
    }
    expectEqual(reports.count, 2, "the fragments of a text capture reassemble as well")
    expectEqual(reports.last?.payload.count, 101, "and the voice frame is complete")
    let event: [UInt8] = [0xFF, 0x28, 0xED, 0x4B, 0x00, 0x00, 0x00, 0x01, 0x42, 0x00, 0x01, 0x00]
    expectEqual(PacketLoggerTextParser.normalize(event, connectionHandle: 0x004B), event,
                "an event record is not mistaken for an ACL record")
    // A record whose length is consistent and whose first byte matches the
    // connection is still not an ACL record when its second byte does not
    // carry packet boundary flags: turning it into one would leave the
    // reassembler of that connection out of sync for good.
    let eventLike: [UInt8] = [0x4B, 0x28, 0x05, 0x00, 0x04, 0x00, 0x11, 0x22, 0x33]
    expectEqual(PacketLoggerTextParser.normalize(eventLike, connectionHandle: 0x004B), eventLike,
                "a record without packet boundary flags is left alone")
    expectEqual(PacketLoggerTextParser.normalize(eventLike, connectionHandle: 0x0000), eventLike,
                "a record that belongs to no connection is left alone")
    let foreign: [UInt8] = [0x4B, 0x20, 0x1B, 0x00, 0x68, 0x00, 0x04, 0x00, 0x1B, 0x23, 0x00]
    expectEqual(PacketLoggerTextParser.normalize(foreign, connectionHandle: 0x005C), foreign,
                "a fragment of another connection is left alone")

    // The records that carry a whole PDU need the same protection: they are
    // the ones every capture is made of, and a single record that is mistaken
    // for one leaves the reassembler of that connection out of sync for good.
    let payload = [UInt8](repeating: 0x11, count: 20)
    let wholeWithoutFlags: [UInt8] = [0x4B, 0x28, 0x14, 0x00, 0x10, 0x00, 0x04, 0x00] + payload
    expectEqual(PacketLoggerTextParser.normalize(wholeWithoutFlags, connectionHandle: 0x004B), wholeWithoutFlags,
                "a whole PDU record without packet boundary flags is left alone")
    let whole: [UInt8] = [0x4B, 0x20, 0x14, 0x00, 0x10, 0x00, 0x04, 0x00] + payload
    expect(PacketLoggerTextParser.normalize(whole, connectionHandle: 0x004B) != whole,
           "a whole PDU record of a real connection is converted")
    expectEqual(PacketLoggerTextParser.normalize(whole, connectionHandle: 0x0000), whole,
                "and it is left alone when the capture names no connection")
}
expectEqual(voiceReports[0].payload, [0x00, 0x10], "the first report is the two byte start marker")
expectEqual(voiceReports[1].attributeHandle, 0x0023, "the voice frame arrives on the touch handle")
expectEqual(voiceReports[1].payload.count, 101, "a voice frame is 101 bytes long")

let voiceFrameValue = voiceReports[1].payload
guard let voiceEvent = A1962VoiceParser.event(for: voiceReports[1]),
      case let .packet(voicePacket) = voiceEvent else {
    expect(false, "the voice frame parses into a packet")
    print("")
    print("\(failures) of \(checks) checks failed")
    exit(1)
}
expectEqual(voicePacket.sequence, 4, "the frame carries its sequence number")
expectEqual(voicePacket.flags, 0x00, "the flags byte is passed through")
expectEqual(voicePacket.field, 701, "the 16 bit field is passed through")
expectEqual(voicePacket.opus.count, 70, "the length byte gives the size of the Opus packet")
expectEqual(voicePacket.opus.first, 0xB8, "every voice packet starts with the CELT wideband TOC")
expectEqual(voicePacket.opus, voiceOpusPacket0, "the packet is the one the capture carried")
expectEqual(voicePacket.trailingBytes, 24, "the bytes behind the packet are counted, not decoded")

expectEqual(A1962VoiceParser.event(for: voiceReports[0]), .start, "00 10 starts a voice session")
expectEqual(A1962VoiceParser.event(for: HIDReport(reportID: 0x10, payload: [0x10, 0x00], attributeHandle: 0x0023)),
            .end, "10 00 ends a voice session")
expectEqual(A1962VoiceParser.event(for: HIDReport(reportID: 0x00, payload: [0x00, 0x20], attributeHandle: 0x0023)),
            .status(0x2000), "another two byte notification is a status value")
expect(A1962VoiceParser.event(for: HIDReport(reportID: 0x00, payload: [0x00, 0x10], attributeHandle: 0x0024)) == nil,
       "a marker on another attribute handle is not a voice event")

// The touch reports share the handle and must never be taken for audio.
expect(A1962VoiceParser.event(for: HIDReport(reportID: 0x01,
                                              payload: [0x01, 0x00] + [UInt8](repeating: 0x11, count: 11),
                                              attributeHandle: 0x0023)) == nil,
       "a touch report is not a voice event")
var voiceBadTOC = voiceFrameValue
voiceBadTOC[7] = 0xB9
expect(A1962VoiceParser.event(for: HIDReport(reportID: 0x10, payload: voiceBadTOC, attributeHandle: 0x0023)) == nil,
       "a frame whose packet does not start with 0xB8 is refused")
var voiceZeroLength = voiceFrameValue
voiceZeroLength[6] = 0x00
expect(A1962VoiceParser.event(for: HIDReport(reportID: 0x10, payload: voiceZeroLength, attributeHandle: 0x0023)) == nil,
       "a frame with a zero length is refused")
var voiceTooLong = voiceFrameValue
voiceTooLong[6] = 0xFF
expect(A1962VoiceParser.event(for: HIDReport(reportID: 0x10, payload: voiceTooLong, attributeHandle: 0x0023)) == nil,
       "a packet that does not fit into the notification is refused")
expect(A1962VoiceParser.event(for: HIDReport(reportID: 0x10,
                                             payload: Array(voiceFrameValue.prefix(7)),
                                             attributeHandle: 0x0023)) == nil,
       "a notification that is too short for a frame header is refused")
var voiceWrongID = voiceFrameValue
voiceWrongID[0] = 0x11
expect(A1962VoiceParser.event(for: HIDReport(reportID: 0x11, payload: voiceWrongID, attributeHandle: 0x0023)) == nil,
       "a frame with another report id is refused")

// The collector splits sessions at a marker and at a sequence number that
// starts over.
var voiceCollector = A1962VoiceCollector()
voiceCollector.consume(.start)
voiceCollector.consume(.packet(voicePacket))
voiceCollector.consume(.packet(A1962VoicePacket(sequence: 5, flags: 0, field: 0, opus: voiceOpusPacket2, trailingBytes: 25)))
expectEqual(voiceCollector.sessions.count, 1, "a marker opens exactly one session")
expectEqual(voiceCollector.packets.count, 2, "both packets belong to it")
voiceCollector.consume(.packet(voicePacket))
expectEqual(voiceCollector.sessions.count, 2, "a sequence number that starts over opens a new session")
voiceCollector.consume(.end)
expect(voiceCollector.sessions.last?.ended == true, "the end marker closes the last session")
voiceCollector.consume(.status(0x2000))
expectEqual(voiceCollector.statusValues, [0x2000], "status values are collected")
voiceCollector.reset()
expect(voiceCollector.sessions.isEmpty && voiceCollector.packets.isEmpty, "reset empties the collector")

// The reports carry the connection they came from, so a caller can drop the
// traffic of one device after the reassembler instead of before it.
do {
    let tagged = BLEHIDReassembler()
    var pairs: [(handle: UInt16, report: HIDReport)] = []
    for packet in [voiceStartMarkerPacket] + voiceFramePackets {
        pairs.append(contentsOf: tagged.consumeTagged(packet))
    }
    expectEqual(pairs.count, 2, "the tagged reassembler reports the same two reports")
    expectEqual(pairs.map(\.handle), [0x004B, 0x004B], "every report names its connection")

    // A packet that is dropped before the reassembler takes the whole
    // notification with it - which is why the device filter runs on reports.
    let broken = BLEHIDReassembler()
    var kept = 0
    for (index, packet) in ([voiceStartMarkerPacket] + voiceFramePackets).enumerated() where index != 2 {
        kept += broken.consume(packet).count
    }
    expectEqual(kept, 1, "a dropped fragment loses the notification it belonged to")
}

// A packet that arrives after the end marker belongs to the next session,
// even when the remote keeps counting up.
do {
    var collector = A1962VoiceCollector()
    collector.consume(.start)
    collector.consume(.packet(voicePacket))
    collector.consume(.end)
    collector.consume(.packet(makeVoicePacket(5, voiceOpusPacket2)))
    expectEqual(collector.sessions.count, 2, "a packet after the end marker opens a new session")
    expectEqual(collector.sessions.last?.packets.count, 1, "and lands in it")
    expect(collector.sessions.last?.ended == false, "the new session is still open")
}

// The Opus decoder: one packet is 320 samples at 16 kHz, the first packet of
// a stream loses the priming frames of the converter.
do {
    let decoder = try A1962OpusDecoder()
    expectEqual(decoder.sampleRate, 16_000, "the decoder renders at 16 kHz")
    expectEqual(decoder.frameSamples, 320, "one packet is 20 ms")
    let first = try decoder.decode(voiceOpusPacket0)
    expect((first.map(abs).max() ?? 0) > 0.01, "the decoded audio is not silent")
    let second = try decoder.decode(voiceOpusPacket2)
    // The counts are compared with each other and not with a literal: how
    // many samples the first packet of a stream loses depends on the system.
    expect(first.count <= second.count, "the first packet of a stream is never longer than a steady one")
    expect(second.count > 0 && second.count <= 1920, "a packet decodes into at most 120 ms")
    var refused = false
    do { _ = try decoder.decode([]) } catch { refused = true }
    expect(refused, "an empty packet is refused")
    var oversized = false
    do { _ = try decoder.decode([UInt8](repeating: 0xB8, count: 5000)) } catch { oversized = true }
    expect(oversized, "a packet beyond the decoder limit is refused")

    // A reset only drops the buffers of the converter; the Opus decoder keeps
    // its state, so a new session needs a decoder of its own.
    let priming = try A1962OpusDecoder().decode(voiceOpusPacket0).count
    decoder.reset()
    let afterReset = try decoder.decode(voiceOpusPacket2).count
    let fresh = try A1962OpusDecoder().decode(voiceOpusPacket0).count
    expectEqual(priming, first.count, "a fresh decoder primes the same way")
    expectEqual(afterReset, second.count, "a reset decoder decodes like a steady one")
    expectEqual(fresh, priming, "a new decoder primes again")
} catch A1962OpusDecoderError.unavailable {
    expect(true, "Opus decoding is unavailable on this system; the remote voice path stays off")
} catch {
    expect(false, "the Opus decoder failed: \(error)")
}

// The WAV writer produces a file every tool can read.
do {
    let wav = VoiceWAV.data(samples: [0, 1, -1], sampleRate: 16_000)
    expectEqual(wav.count, 44 + 6, "a WAV file is a 44 byte header plus the samples")
    expect(wav.prefix(4) == Data("RIFF".utf8), "the file starts with RIFF")
    expect(wav.subdata(in: 8..<12) == Data("WAVE".utf8), "the format is WAVE")
    expectEqual(wav[24], 0x80, "the sample rate is little endian 16000")
    expectEqual(wav[25], 0x3E, "the sample rate is little endian 16000")
    expectEqual(wav[40], 6, "the data chunk holds three 16 bit samples")
    expectEqual(wav[46], 0xFF, "a sample of 1 becomes 32767")
    expectEqual(wav[47], 0x7F, "a sample of 1 becomes 32767")
    expectEqual(wav[48], 0x01, "a sample of -1 becomes -32767")
    expectEqual(wav[49], 0x80, "a sample of -1 becomes -32767")
}

// --- A1962 voice capture (D2 app wiring) ----------------------------------
// A fake decoder keeps the flow deterministic and the timeout runs through the
// injected scheduler, so nothing in here waits.
final class FakeVoiceDecoder: VoicePacketDecoding {
    var sampleRate: Double = 16_000
    var decoded: [[UInt8]] = []
    var resets = 0
    var failNext = false

    func decode(_ packet: [UInt8]) throws -> [Float] {
        if failNext {
            failNext = false
            throw A1962OpusDecoderError.conversionFailed("fake")
        }
        decoded.append(packet)
        return [Float](repeating: 0.25, count: 320)
    }

    func reset() { resets += 1 }
}

func makeVoicePacket(_ sequence: UInt16, _ opus: [UInt8]) -> A1962VoicePacket {
    A1962VoicePacket(sequence: sequence, flags: 0, field: 0, opus: opus, trailingBytes: 0)
}

/// A buffer like a decoder or a microphone would hand one over.
func makeTestBuffer(frames: Int = 320, value: Float = 0.25) -> AVAudioPCMBuffer {
    let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    if let channel = buffer.floatChannelData?[0] {
        for index in 0..<frames { channel[index] = value }
    }
    return buffer
}

// The preference is off: the microphone of the Mac starts at once and no
// packet of the remote is looked at.
do {
    let fallback = FakeVoiceCapture()
    var built = 0
    let capture = A1962VoiceCapture(prefersRemote: { false },
                                    decoderFactory: { built += 1; return FakeVoiceDecoder() },
                                    fallback: fallback,
                                    schedule: { _, _ in })
    var buffers: [AVAudioPCMBuffer] = []
    try capture.start(onBuffer: { buffers.append($0) }, onLevel: { _ in }, onError: { _ in })
    expectEqual(capture.currentState, .fallback, "without the preference the Mac microphone starts")
    expectEqual(built, 0, "no decoder is built when the remote is not wanted")
    expectEqual(fallback.startCount, 1, "the fallback microphone is started once")
    capture.consume(.packet(makeVoicePacket(0, voiceOpusPacket0)))
    expect(buffers.isEmpty, "a packet that arrives on the fallback path is ignored")
    capture.stop()
    expectEqual(fallback.stopCount, 1, "stopping the capture stops the fallback")
    expect(!capture.isRunning, "the capture is not running any more")
}

// The preference is on and frames arrive: the remote is used and the timeout
// of the run must not fire any more.
do {
    let fallback = FakeVoiceCapture()
    let decoder = FakeVoiceDecoder()
    var scheduled: [(TimeInterval, () -> Void)] = []
    let capture = A1962VoiceCapture(prefersRemote: { true },
                                    decoderFactory: { decoder },
                                    fallback: fallback,
                                    firstFrameTimeout: 1.5,
                                    schedule: { delay, work in scheduled.append((delay, work)) })
    var buffers: [AVAudioPCMBuffer] = []
    var levels: [Float] = []
    try capture.start(onBuffer: { buffers.append($0) }, onLevel: { levels.append($0) }, onError: { _ in })
    expectEqual(capture.currentState, .waitingForFirstFrame, "the capture waits for the first voice frame")
    expectEqual(scheduled.count, 1, "the timeout is arranged once")
    expectEqual(scheduled.first?.0 ?? 0, 1.5, "the timeout is the configured one")

    capture.consume(.start)
    expectEqual(decoder.resets, 0, "a start marker builds a decoder instead of resetting one")
    capture.consume(voiceReports[1])
    expectEqual(capture.currentState, .streaming, "a voice frame switches the capture to streaming")
    expectEqual(buffers.count, 1, "the frame is handed to the session")
    expectEqual(buffers.first?.frameLength, 320, "one packet is 320 samples")
    expectEqual(buffers.first?.format.sampleRate, 16_000, "the buffer is 16 kHz")
    expect((levels.first ?? 0) > 0, "the level of a decoded frame is not zero")
    expectEqual(capture.decodedPackets, 1, "the packet is counted")
    expectEqual(decoder.decoded.first, voiceOpusPacket0, "the decoder gets the packet of the capture")

    scheduled.first?.1()
    expectEqual(capture.currentState, .streaming, "the timeout does not fire into a running stream")
    expectEqual(fallback.startCount, 0, "the Mac microphone stays out")

    decoder.failNext = true
    capture.consume(.packet(makeVoicePacket(1, voiceOpusPacket2)))
    expectEqual(buffers.count, 1, "a frame the decoder refuses is skipped")
    capture.consume(.packet(makeVoicePacket(2, voiceOpusPacket2)))
    expectEqual(buffers.count, 2, "the next frame is delivered again")

    capture.stop()
    expect(!capture.isRunning, "the capture stops")
    expectEqual(fallback.stopCount, 0, "a fallback that never started is not stopped")
}

// A frame that never arrived is a hole in the sequence numbers: it is counted
// and reported, so a loss in the transport can be told from a remote that
// simply paused.  The bridge pads a gap in the stream with silence by itself,
// so nothing is added here.
do {
    let fallback = FakeVoiceCapture()
    let decoder = FakeVoiceDecoder()
    let capture = A1962VoiceCapture(prefersRemote: { true },
                                    decoderFactory: { decoder },
                                    fallback: fallback,
                                    firstFrameTimeout: 1.5,
                                    schedule: { _, _ in })
    var buffers: [AVAudioPCMBuffer] = []
    var warnings: [String] = []
    capture.onWarning = { warnings.append($0) }
    try capture.start(onBuffer: { buffers.append($0) }, onLevel: { _ in }, onError: { _ in })
    capture.consume(.start)
    capture.consume(.packet(makeVoicePacket(0, voiceOpusPacket0)))
    capture.consume(.packet(makeVoicePacket(1, voiceOpusPacket0)))
    expectEqual(buffers.count, 2, "two frames in a row deliver two buffers")
    expectEqual(capture.lostVoiceFrames, 0, "a continuous sequence loses nothing")

    capture.consume(.packet(makeVoicePacket(4, voiceOpusPacket0)))
    expectEqual(buffers.count, 3, "a jump delivers the frame that arrived, and nothing else")
    expectEqual(capture.lostVoiceFrames, 2, "two frames never arrived")
    expect(warnings.contains { $0.contains("lost 2") }, "…and it says so")

    // A sequence that starts over is a new session, not a hole.
    capture.consume(.start)
    capture.consume(.packet(makeVoicePacket(0, voiceOpusPacket0)))
    expectEqual(buffers.count, 4, "a new session delivers its first frame")
    expectEqual(capture.lostVoiceFrames, 2, "…and loses nothing")
    capture.stop()
}

// A voice frame that arrives and is refused by the parser is audio this app
// threw away, which is not the same as a frame that never came.
do {
    func voiceReport(_ bytes: [UInt8]) -> HIDReport {
        HIDReport(reportID: A1962VoiceParser.voiceReportID,
                  payload: bytes,
                  attributeHandle: A1962VoiceParser.attributeHandle)
    }
    expectEqual(A1962VoiceParser.rejection(of: voiceReport([0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0xB8, 0x00])),
                nil, "a well formed frame is not refused")
    expectEqual(A1962VoiceParser.rejection(of: voiceReport([0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xB8])),
                "an empty Opus packet", "a frame without a packet is refused, and says why")
    expectEqual(A1962VoiceParser.rejection(of: voiceReport([0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00])),
                "TOC 0x00 instead of 0xB8", "a frame with the wrong TOC is refused, and says why")
    expectEqual(A1962VoiceParser.rejection(of: voiceReport([0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0xB8, 0x00])),
                "the packet is 64 bytes but only 2 arrived", "a truncated frame is refused, and says why")
    expectEqual(A1962VoiceParser.rejection(of: voiceReport([0x10, 0x00])),
                nil, "the two byte markers are events of their own")
    expectEqual(A1962VoiceParser.rejection(of: voiceReport([0x01, 0x00, 0x32, 0x76, 0x3B, 0x09, 0x40, 0x8F, 0xC4, 0x5B, 0x09, 0x04, 0x62])),
                nil, "a touch report is not a voice frame")
}

// The preference closure may read the capture: it is called without the
// internal lock, so it cannot deadlock.
do {
    let fallback = FakeVoiceCapture()
    var capture: A1962VoiceCapture?
    let reading = A1962VoiceCapture(prefersRemote: { capture?.currentState == .idle },
                                    decoderFactory: { FakeVoiceDecoder() },
                                    fallback: fallback,
                                    schedule: { _, _ in })
    capture = reading
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        try? reading.start(onBuffer: { _ in }, onLevel: { _ in }, onError: { _ in })
        done.signal()
    }
    let finished = done.wait(timeout: .now() + 2) == .success
    expect(finished, "a preference that reads the capture does not deadlock")
    if finished { reading.stop() }
}

// Starting again closes the previous run first, and a buffer that reaches a
// session which already ended is not delivered.
do {
    let fallback = FakeVoiceCapture()
    let capture = A1962VoiceCapture(prefersRemote: { false },
                                    decoderFactory: { FakeVoiceDecoder() },
                                    fallback: fallback,
                                    schedule: { _, _ in })
    var buffers: [AVAudioPCMBuffer] = []
    try capture.start(onBuffer: { buffers.append($0) }, onLevel: { _ in }, onError: { _ in })
    try capture.start(onBuffer: { buffers.append($0) }, onLevel: { _ in }, onError: { _ in })
    expectEqual(fallback.stopCount, 1, "starting again closes the previous run first")
    expectEqual(fallback.startCount, 2, "and starts a new one")
    capture.stop()
    fallback.emit(makeTestBuffer())
    expect(buffers.isEmpty, "a buffer that arrives after the stop is not delivered")
}

// A start marker builds a decoder of its own: a session is a stream.
do {
    var built = 0
    let capture = A1962VoiceCapture(prefersRemote: { true },
                                    decoderFactory: { built += 1; return FakeVoiceDecoder() },
                                    fallback: FakeVoiceCapture(),
                                    schedule: { _, _ in })
    try capture.start(onBuffer: { _ in }, onLevel: { _ in }, onError: { _ in })
    expectEqual(built, 1, "a run builds one decoder")
    capture.consume(.start)
    expectEqual(built, 2, "a start marker builds a decoder of its own")
    capture.stop()
}

// The preference is on but no frame arrives: the Mac microphone takes over and
// the run stays on it.
do {
    let fallback = FakeVoiceCapture()
    var scheduled: [(TimeInterval, () -> Void)] = []
    let capture = A1962VoiceCapture(prefersRemote: { true },
                                    decoderFactory: { FakeVoiceDecoder() },
                                    fallback: fallback,
                                    schedule: { delay, work in scheduled.append((delay, work)) })
    var buffers: [AVAudioPCMBuffer] = []
    try capture.start(onBuffer: { buffers.append($0) }, onLevel: { _ in }, onError: { _ in })
    scheduled.first?.1()
    expectEqual(capture.currentState, .fallback, "a missing first frame hands the run to the Mac microphone")
    expectEqual(fallback.startCount, 1, "the fallback microphone starts")
    capture.consume(voiceReports[1])
    expect(buffers.isEmpty, "a frame that arrives after the fallback is ignored")
    capture.stop()
    expectEqual(fallback.stopCount, 1, "the fallback is stopped with the capture")
}

// A timeout of an earlier run must not fire into a later one.
do {
    let fallback = FakeVoiceCapture()
    var scheduled: [(TimeInterval, () -> Void)] = []
    let capture = A1962VoiceCapture(prefersRemote: { true },
                                    decoderFactory: { FakeVoiceDecoder() },
                                    fallback: fallback,
                                    schedule: { delay, work in scheduled.append((delay, work)) })
    try capture.start(onBuffer: { _ in }, onLevel: { _ in }, onError: { _ in })
    capture.stop()
    try capture.start(onBuffer: { _ in }, onLevel: { _ in }, onError: { _ in })
    scheduled.first?.1()
    expectEqual(fallback.startCount, 0, "the timeout of the first run does not fire into the second")
    expectEqual(capture.currentState, .waitingForFirstFrame, "the second run keeps waiting")
    capture.stop()
}

// A decoder that cannot be built for a new session hands the run to the
// microphone instead of leaving it silent: the first frame timeout only
// covers a run that has not started streaming yet.
do {
    let fallback = FakeVoiceCapture()
    var failNext = false
    let capture = A1962VoiceCapture(prefersRemote: { true },
                                    decoderFactory: {
                                        if failNext {
                                            failNext = false
                                            throw A1962OpusDecoderError.unavailable
                                        }
                                        return FakeVoiceDecoder()
                                    },
                                    fallback: fallback,
                                    schedule: { _, _ in })
    try capture.start(onBuffer: { _ in }, onLevel: { _ in }, onError: { _ in })
    capture.consume(.packet(makeVoicePacket(0, voiceOpusPacket0)))
    expectEqual(capture.currentState, .streaming, "the run is streaming")
    failNext = true
    capture.consume(.start)
    expectEqual(capture.currentState, .fallback,
                "a decoder that cannot be built hands the run to the Mac microphone")
    expectEqual(fallback.startCount, 1, "the fallback microphone starts")
    capture.stop()
}

// The system cannot decode Opus: the run goes to the Mac microphone at once.
do {
    let fallback = FakeVoiceCapture()
    let capture = A1962VoiceCapture(prefersRemote: { true },
                                    decoderFactory: { throw A1962OpusDecoderError.unavailable },
                                    fallback: fallback,
                                    schedule: { _, _ in })
    try capture.start(onBuffer: { _ in }, onLevel: { _ in }, onError: { _ in })
    expectEqual(capture.currentState, .fallback, "an unavailable decoder hands the run to the Mac microphone")
    expectEqual(fallback.startCount, 1, "the fallback microphone starts")
    capture.stop()
}

// Neither the remote nor a microphone: starting has to fail loudly.
do {
    let capture = A1962VoiceCapture(prefersRemote: { true },
                                    decoderFactory: { throw A1962OpusDecoderError.unavailable },
                                    fallback: nil,
                                    schedule: { _, _ in })
    var refused = false
    do {
        try capture.start(onBuffer: { _ in }, onLevel: { _ in }, onError: { _ in })
    } catch {
        refused = true
    }
    expect(refused, "without a remote and without a microphone the capture refuses to start")
    expect(!capture.isRunning, "and it is not running")
}

// The setting is off by default and survives a round trip.
do {
    let suite = "com.mac-sir.selftest.typeless.remote"
    if let defaults = UserDefaults(suiteName: suite) {
        defaults.removePersistentDomain(forName: suite)
        expect(!TypelessSettingsStorage.load(from: defaults).prefersRemoteMicrophone,
               "the remote microphone is off by default")
        var settings = TypelessSettings()
        settings.prefersRemoteMicrophone = true
        TypelessSettingsStorage.save(settings, to: defaults)
        expect(TypelessSettingsStorage.load(from: defaults).prefersRemoteMicrophone,
               "the remote microphone setting survives a round trip")
        defaults.removePersistentDomain(forName: suite)
    } else {
        expect(false, "a private defaults suite can be created for the voice settings")
    }
}

// --- remote battery (A9) --------------------------------------------------
// The byte table of the reference and the two questions it asks of the result.
expectEqual(RemoteBatteryChargingState.decode(0xAA).rawValue, 0, "0xAA decodes to 0")
expectEqual(RemoteBatteryChargingState.decode(0xAB).rawValue, 0, "0xAB decodes to 0")
expectEqual(RemoteBatteryChargingState.decode(0x3B).rawValue, 0, "0x3B decodes to 0")
expectEqual(RemoteBatteryChargingState.decode(0x2F).rawValue, 1, "0x2F decodes to 1")
expectEqual(RemoteBatteryChargingState.decode(0xAF).rawValue, 1, "0xAF decodes to 1")
expectEqual(RemoteBatteryChargingState.decode(0x2B).rawValue, 2, "0x2B decodes to 2")
expectEqual(RemoteBatteryChargingState.decode(0xBB).rawValue, 2, "0xBB decodes to 2")
expectEqual(RemoteBatteryChargingState.decode(0x00).rawValue, 3, "an unknown byte decodes to 3")
expectEqual(RemoteBatteryChargingState.decode(nil).rawValue, 3, "a missing byte decodes to 3")

expect(RemoteBatteryChargingState.decode(0xAA).isExternallyPowered, "0 is externally powered")
expect(RemoteBatteryChargingState.decode(0x2B).isExternallyPowered, "2 is externally powered")
expect(!RemoteBatteryChargingState.decode(0x2F).isExternallyPowered, "1 is not externally powered")
expect(!RemoteBatteryChargingState.decode(0x00).isExternallyPowered, "3 is not externally powered")
expect(RemoteBatteryChargingState.decode(0xAA).isKnown, "a known byte is known")
expect(!RemoteBatteryChargingState.decode(0x00).isKnown, "an unknown byte is not known")
expectEqual(RemoteBatteryChargingState.decode(0xAA).title, "已接电源", "0 reads as external power")
expectEqual(RemoteBatteryChargingState.decode(0x2F).title, "电池供电", "1 reads as battery power")
expectEqual(RemoteBatteryChargingState.decode(0x00).title, "未知", "3 reads as unknown")
expectEqual(RemoteBatteryChargingState.decode(0xAA).logLine, "已接电源 (0xAA)", "the log line carries the byte")
expectEqual(RemoteBatteryChargingState.decode(0x00).logLine, "unknown=0x00", "an unknown byte logs like the original")
expectEqual(RemoteBatteryChargingState.decode(nil).logLine, "unknown", "a missing byte logs as unknown")

// The level is the first byte of the value, and only up to 100.
expectEqual(RemoteBatteryParser.level(from: [0x4B]), 75, "the level is the first byte")
expectEqual(RemoteBatteryParser.level(from: [0x00]), 0, "an empty battery is 0")
expectEqual(RemoteBatteryParser.level(from: [100]), 100, "100 is accepted")
expect(RemoteBatteryParser.level(from: [101]) == nil, "101 is refused")
expect(RemoteBatteryParser.level(from: []) == nil, "an empty value has no level")
expectEqual(RemoteBatteryParser.chargingState(from: [0x2B]).rawValue, 2, "a power state value decodes")
expectEqual(RemoteBatteryParser.chargingState(from: []).rawValue, 3, "an empty power state value is unknown")

// A reading says what it knows and nothing more.
let fullReading = RemoteBatteryReading(deviceName: "Siri Remote",
                                       level: 75,
                                       charging: RemoteBatteryChargingState.decode(0xAA),
                                       updatedAt: 0)
expectEqual(fullReading.summary, "75% · 已接电源", "a full reading shows level and state")
let levelOnly = RemoteBatteryReading(deviceName: "Siri Remote",
                                     level: 40,
                                     charging: RemoteBatteryChargingState.decode(nil),
                                     updatedAt: 0)
expectEqual(levelOnly.summary, "40%", "a reading without a state shows the level alone")
let stateOnly = RemoteBatteryReading(deviceName: "Siri Remote",
                                     level: nil,
                                     charging: RemoteBatteryChargingState.decode(0x2F),
                                     updatedAt: 0)
expectEqual(stateOnly.summary, "电量未知 · 电池供电", "a reading without a level says so")

// The battery service is not unique to the remote: only names that look like
// one are adopted.
expect(BatteryProbe.looksLikeRemote("Apple TV Remote"), "a remote name is adopted")
expect(BatteryProbe.looksLikeRemote("Siri Remote"), "a Siri remote name is adopted")
expect(!BatteryProbe.looksLikeRemote("Carlos的AirPods Pro"), "AirPods are not a remote")
expect(!BatteryProbe.looksLikeRemote("Magic Keyboard"), "a keyboard is not a remote")
expect(!BatteryProbe.looksLikeRemote(""), "an unnamed peripheral is not a remote")

// An A1962 answers to its product name or its serial number over Bluetooth:
// the probe has to adopt the remotes the HID stack knows.
let knownRemote = RemoteDeviceIdentity(productID: 0x026D,
                                       productName: "C08X41ACJ90P",
                                       serialNumber: "48:a9:1c:64:fa:06",
                                       uniqueID: "1A2B3C4D-0000-0000-0000-000000000000",
                                       physicalUniqueID: "9F8E7D6C-0000-0000-0000-000000000000",
                                       bluetoothAddress: "48:A9:1C:64:FA:06")
expect(BatteryProbe.matchesKnownRemote("C08X41ACJ90P", devices: [knownRemote]), "the product name of a known remote is adopted")
expect(BatteryProbe.matchesKnownRemote("48:a9:1c:64:fa:06", devices: [knownRemote]), "the serial number of a known remote is adopted")
expect(BatteryProbe.matchesKnownRemote("48:A9:1C:64:FA:06", devices: [knownRemote]), "the address of a known remote is adopted whatever its case")
expect(BatteryProbe.matchesKnownRemote("1a2b3c4d-0000-0000-0000-000000000000", devices: [knownRemote]), "the unique id of a known remote is adopted whatever its case")
expect(!BatteryProbe.matchesKnownRemote("Carlos的AirPods Pro", devices: [knownRemote]), "AirPods are not a known remote")
expect(!BatteryProbe.matchesKnownRemote("Magic Keyboard", devices: [knownRemote]), "a keyboard is not a known remote")
expect(!BatteryProbe.matchesKnownRemote("", devices: [knownRemote]), "an unnamed peripheral is not a known remote")
expect(!BatteryProbe.matchesKnownRemote("C08X41ACJ90P", devices: []), "nothing is adopted without a known remote")

// The refresh of the battery must not double itself: a remote that
// reconnects schedules a refresh again, and a chain that is not watched
// would grow with every reconnect.
do {
    var blocks: [() -> Void] = []
    let probe = BatteryProbe(queue: .main,
                              refreshInterval: 300,
                              schedule: { _, work in blocks.append(work) })
    probe.scheduleRefresh()
    probe.scheduleRefresh()
    expectEqual(blocks.count, 1, "a refresh that is already waiting is not scheduled twice")

    // A block of an earlier generation must neither keep the chain of the
    // current generation from being scheduled nor cancel it.
    var generations: [() -> Void] = []
    let chain = BatteryRefreshChain(interval: 300, schedule: { _, work in generations.append(work) })
    var ran: [Int] = []
    chain.schedule(generation: 1) { ran.append(1) }
    chain.schedule(generation: 2) { ran.append(2) }
    expectEqual(generations.count, 2, "a new generation gets a block of its own")
    generations[0]()
    expect(ran.isEmpty, "the block of an earlier generation does nothing")
    expectEqual(chain.pendingGeneration, 2, "…and the block of the current generation is still waiting")
    generations[1]()
    expectEqual(ran, [2], "…and it comes due")

    // The chain goes on: a refresh that came due schedules the next one.
    var again: [() -> Void] = []
    let loop = BatteryRefreshChain(interval: 300, schedule: { _, work in again.append(work) })
    loop.schedule(generation: 1) { loop.schedule(generation: 1) {} }
    again[0]()
    expectEqual(again.count, 2, "a refresh that came due schedules the next one")
}

// The setting is off by default and survives a round trip.
do {
    let suite = "com.mac-sir.selftest.battery"
    if let defaults = UserDefaults(suiteName: suite) {
        defaults.removePersistentDomain(forName: suite)
        expect(!BatterySettingsStorage.load(from: defaults).isEnabled, "the battery reading is off by default")
        BatterySettingsStorage.save(BatterySettings(isEnabled: true), to: defaults)
        expect(BatterySettingsStorage.load(from: defaults).isEnabled, "the battery setting survives a round trip")
        defaults.removePersistentDomain(forName: suite)
    } else {
        expect(false, "a private defaults suite can be created for the battery settings")
    }
}

// --- response curve of the reference (C1) -----------------------------------
// The defaults are the identity: both Bézier curves are the straight line.
let identityCurve = PointerResponseCurve.identity
expect(abs(identityCurve.response(at: 0)) < 1e-9, "the response at 0 is 0")
expect(abs(identityCurve.response(at: 1) - 1) < 1e-9, "the response at 1 is 1")
expect(abs(identityCurve.response(at: 0.5) - 0.5) < 1e-6, "the default response is the identity")
expect(abs(identityCurve.gain(at: 0.37) - 1) < 1e-6, "the default gain is 1 everywhere")

// A curve that rises early responds more to slow movements.
let eagerCurve = PointerResponseCurve(first: .init(x: 0.1, y: 0.6),
                                       second: .init(x: 0.5, y: 0.9),
                                       slowGain: 0.5,
                                       fastGain: 2)
expect(eagerCurve.response(at: 0.25) > 0.25, "a curve that rises early responds more")
expect(abs(eagerCurve.gain(at: 0) - 0.5) < 1e-9, "the gain at rest is the slow gain")
expect(abs(eagerCurve.gain(at: 1) - 2) < 1e-9, "the gain at full speed is the fast gain")
expect(eagerCurve.gain(at: 0.5) > 0.5 && eagerCurve.gain(at: 0.5) < 2,
       "the gain in between is interpolated")

var responseInside = true
var responseRises = true
var previousResponse = -1.0
for step in 0...20 {
    let progress = Double(step) / 20
    let value = eagerCurve.response(at: progress)
    if value < -1e-9 || value > 1 + 1e-9 { responseInside = false }
    if value < previousResponse - 1e-9 { responseRises = false }
    previousResponse = value
}
expect(responseInside, "the response stays inside 0...1")
expect(responseRises, "the response rises with the progress")

// The values are clamped into the ranges the reference validates.
let clampedCurve = PointerResponseCurve(first: .init(x: -1, y: 2),
                                        second: .init(x: 5, y: -3),
                                        slowGain: 0.01,
                                        fastGain: 0.2)
expectEqual(clampedCurve.first.x, 0, "a control value below zero is clamped")
expectEqual(clampedCurve.first.y, 1, "a control value above one is clamped")
expectEqual(clampedCurve.slowGain, 0.1, "the slow gain is clamped to its range")
expectEqual(clampedCurve.fastGain, 0.5, "the fast gain is clamped to its range")
let orderedCurve = PointerResponseCurve(first: .init(x: 1.0 / 3, y: 1.0 / 3),
                                        second: .init(x: 2.0 / 3, y: 2.0 / 3),
                                        slowGain: 1.2,
                                        fastGain: 0.6)
expectEqual(orderedCurve.fastGain, 1.2, "the fast gain is never below the slow gain")

// The progress comes from the speed of the finger: 0.025 is progress 0 and
// 1.175 is progress 1, and the interval is clamped into 1/240 ... 1/30.
expectEqual(PointerResponseCurve.progress(distance: 0, interval: 0.016), 0, "no movement is progress 0")
expectEqual(PointerResponseCurve.progress(distance: 0.0002, interval: 0.016), 0, "a very slow movement is progress 0")
expectEqual(PointerResponseCurve.progress(distance: 1, interval: 1.0 / 30), 1, "a fast movement is progress 1")
expect(abs(PointerResponseCurve.progress(distance: 0.025 / 60, interval: 1.0 / 60)) < 1e-12,
       "a speed of 0.025 is progress 0")
expect(abs(PointerResponseCurve.progress(distance: 1.175 / 60, interval: 1.0 / 60) - 1) < 1e-12,
       "a speed of 1.175 is progress 1")
expect(abs(PointerResponseCurve.progress(distance: 0.6 / 60, interval: 1.0 / 60) - 0.5) < 1e-12,
       "the progress rises linearly between them")
expectEqual(PointerResponseCurve.progress(distance: 0.05, interval: 0.0001),
            PointerResponseCurve.progress(distance: 0.05, interval: 1.0 / 240),
            "a very short interval is clamped")
expectEqual(PointerResponseCurve.progress(distance: 0.05, interval: 5),
            PointerResponseCurve.progress(distance: 0.05, interval: 1.0 / 30),
            "a very long interval is clamped")
expectEqual(PointerResponseCurve.intervalRange.lowerBound, 1.0 / 240.0, "the shortest interval is 1/240 s")
expectEqual(PointerResponseCurve.intervalRange.upperBound, 1.0 / 30.0, "the longest interval is 1/30 s")

// The tracker says whether a frame started a new gesture: no finger, no
// previous position, a pause longer than the gesture timeout or a jump - but
// not a finger that rests.
do {
    var tracker = TouchTracker()
    let trackerSettings = PointerSettings(maxStep: 0.15)
    let trackerRest = TouchFrame(contacts: [TouchContact(horizontal: 0.5, vertical: 0.5, contactID: 1)], isPressed: false)
    let trackerMove = TouchFrame(contacts: [TouchContact(horizontal: 0.502, vertical: 0.5, contactID: 1)], isPressed: false)
    let trackerJump = TouchFrame(contacts: [TouchContact(horizontal: 0.9, vertical: 0.5, contactID: 1)], isPressed: false)
    let trackerNear = TouchFrame(contacts: [TouchContact(horizontal: 0.902, vertical: 0.5, contactID: 1)], isPressed: false)
    let trackerEmpty = TouchFrame(contacts: [], isPressed: false)
    _ = tracker.movement(for: trackerRest, at: 0, settings: trackerSettings)
    expect(tracker.startsNewGesture, "the first frame starts a gesture")
    _ = tracker.movement(for: trackerMove, at: 0.02, settings: trackerSettings)
    expect(!tracker.startsNewGesture, "a movement does not")
    _ = tracker.movement(for: trackerMove, at: 0.04, settings: trackerSettings)
    expect(!tracker.startsNewGesture, "a resting finger does not")
    _ = tracker.movement(for: trackerJump, at: 0.06, settings: trackerSettings)
    expect(tracker.startsNewGesture, "a jump starts a gesture")
    _ = tracker.movement(for: trackerNear, at: 0.08, settings: trackerSettings)
    expect(!tracker.startsNewGesture, "and the frame after it moves again")
    _ = tracker.movement(for: trackerRest, at: 1.0, settings: trackerSettings)
    expect(tracker.startsNewGesture, "a long pause starts a gesture")
    _ = tracker.movement(for: trackerEmpty, at: 1.02, settings: trackerSettings)
    expect(tracker.startsNewGesture, "and no finger does")
}

do {
    let suite = "com.mac-sir.selftest.response"
    if let defaults = UserDefaults(suiteName: suite) {
        defaults.removePersistentDomain(forName: suite)
        let loaded = PointerResponseSettingsStorage.load(from: defaults)
        expect(!loaded.isEnabled, "the response curve is off by default")
        expect(loaded.curve == nil, "and no curve is built while it is off")
        let settings = PointerResponseSettings(isEnabled: true, firstX: 0.2, firstY: 0.4,
                                              secondX: 0.7, secondY: 0.9, slowGain: 0.6, fastGain: 1.8)
        PointerResponseSettingsStorage.save(settings, to: defaults)
        expectEqual(PointerResponseSettingsStorage.load(from: defaults), settings,
                    "the response settings survive a round trip")
        expect(PointerResponseSettingsStorage.load(from: defaults).curve != nil,
               "an enabled setting builds a curve")
        defaults.removePersistentDomain(forName: suite)
    } else {
        expect(false, "a private defaults suite can be created for the response settings")
    }
}

// --- the drag lock gain of the reference (C1) ------------------------------
// The reference multiplies the pointer movement by 1.08 while its drag lock
// is active; the factor is the last one, after the speed.
expectEqual(TouchPointer.dragLockGain, 1.08, "the original multiplies a drag by 1.08")
do {
    let dragGainSettings = PointerSettings(speed: 1000, invertVertical: false)
    var dragGainPlain = TouchPointer(settings: dragGainSettings, tapWindowShare: 1)
    var dragGainActive = TouchPointer(settings: dragGainSettings, tapWindowShare: 1)
    dragGainActive.isDragLockActive = true
    expect(!dragGainPlain.isDragLockActive, "the drag lock gain is off by default")
    let dragGainStill = TouchFrame(contacts: [TouchContact(horizontal: 0.5, vertical: 0.5, contactID: 1)], isPressed: false)
    let dragGainMoved = TouchFrame(contacts: [TouchContact(horizontal: 0.502, vertical: 0.5, contactID: 1)], isPressed: false)
    _ = dragGainPlain.delta(for: dragGainStill, at: 10.0)
    _ = dragGainActive.delta(for: dragGainStill, at: 10.0)
    let dragGainPlainStep = dragGainPlain.delta(for: dragGainMoved, at: 10.1)
    let dragGainActiveStep = dragGainActive.delta(for: dragGainMoved, at: 10.1)
    expect(dragGainPlainStep != nil && dragGainActiveStep != nil,
           "a movement is delivered with and without a drag lock")
    if let dragGainPlainStep, let dragGainActiveStep {
        expect(abs(dragGainActiveStep.dx / dragGainPlainStep.dx - 1.08) < 1e-9,
               "a drag lock multiplies the movement by 1.08")
        expect(abs(dragGainActiveStep.dy - dragGainPlainStep.dy) < 1e-12,
               "and a movement without a vertical part stays")
    }
    // The gain is the last factor, so it also applies on top of the curve.
    var dragGainCurvedPlain = TouchPointer(settings: dragGainSettings, tapWindowShare: 1)
    dragGainCurvedPlain.acceleration = TrackpadAcceleration(index: 2)
    var dragGainCurved = TouchPointer(settings: dragGainSettings, tapWindowShare: 1)
    dragGainCurved.acceleration = TrackpadAcceleration(index: 2)
    dragGainCurved.isDragLockActive = true
    _ = dragGainCurvedPlain.delta(for: dragGainStill, at: 10.0)
    _ = dragGainCurved.delta(for: dragGainStill, at: 10.0)
    let dragGainCurvedPlainStep = dragGainCurvedPlain.delta(for: dragGainMoved, at: 10.1)
    let dragGainCurvedStep = dragGainCurved.delta(for: dragGainMoved, at: 10.1)
    if let dragGainCurvedPlainStep, let dragGainCurvedStep {
        expect(abs(dragGainCurvedStep.dx / dragGainCurvedPlainStep.dx - 1.08) < 1e-9,
               "the gain also applies on top of the curve")
    } else {
        expect(false, "a movement with a curve is delivered")
    }
}

// --- several remotes (A16) -------------------------------------------------
// The identity prefers the most stable property the HID stack offers.
let remoteA = RemoteDeviceIdentity(productID: 0x026D,
                                   productName: "Siri Remote",
                                   serialNumber: "C08X41ACJ90P",
                                   uniqueID: "u-1")
let remoteB = RemoteDeviceIdentity(productID: 0x0266,
                                   productName: "Siri Remote",
                                   serialNumber: "C08X41ACJ90Q",
                                   uniqueID: "u-2")
expectEqual(remoteA.id, "C08X41ACJ90P", "the serial number identifies a remote")
expectEqual(RemoteDeviceIdentity(productID: 0x026D, uniqueID: "u-3").id, "u-3",
            "the unique id identifies a remote without a serial number")
expectEqual(RemoteDeviceIdentity(productID: 0x026D, productName: "Siri Remote").id, "621:Siri Remote",
            "the product identifies a remote without either")
expectEqual(remoteA.title, "Siri Remote（C08X41ACJ90P）", "the title carries the serial number")
expectEqual(RemoteDeviceIdentity(productID: 0x026D).title, "Siri Remote", "a remote without a name still has a title")

let automaticPreference = RemoteDevicePreference()
expect(automaticPreference.isAutomatic, "the preference is automatic by default")
expect(RemoteDeviceSelection.accepts(remoteA, preference: automaticPreference),
       "an automatic preference accepts the first remote")
expect(RemoteDeviceSelection.accepts(remoteB, preference: automaticPreference),
       "an automatic preference accepts the second remote")
expectEqual(RemoteDeviceSelection.selected(from: [remoteA, remoteB], preference: automaticPreference), remoteA,
            "an automatic preference selects the first remote")

let pickedPreference = RemoteDevicePreference(preferredDeviceID: remoteB.id)
expect(!pickedPreference.isAutomatic, "a stored identifier is not automatic")
expect(!RemoteDeviceSelection.accepts(remoteA, preference: pickedPreference),
       "the remote that was not picked is refused")
expect(RemoteDeviceSelection.accepts(remoteB, preference: pickedPreference), "the picked remote is accepted")
expectEqual(RemoteDeviceSelection.selected(from: [remoteA, remoteB], preference: pickedPreference), remoteB,
            "the picked remote is selected")
expect(RemoteDeviceSelection.selected(from: [remoteA], preference: pickedPreference) == nil,
       "a picked remote that is not connected selects nothing")
expectEqual(RemoteDeviceSelection.summary(devices: [remoteA, remoteB], preference: automaticPreference),
            "自动（2 台已连接）", "the automatic summary counts the remotes")
expectEqual(RemoteDeviceSelection.summary(devices: [remoteA, remoteB], preference: pickedPreference),
            "只使用 Siri Remote（C08X41ACJ90Q）", "the summary names the picked remote")
expectEqual(RemoteDeviceSelection.summary(devices: [remoteA], preference: pickedPreference),
            "首选遥控器（C08X41ACJ90Q）没有连接，其它遥控器也不会生效",
            "the summary says when the picked remote is missing")
expectEqual(RemoteDeviceSelection.summary(devices: [], preference: automaticPreference),
            "没有已连接的遥控器", "the summary says when nothing is connected")

do {
    let suite = "com.mac-sir.selftest.device"
    if let defaults = UserDefaults(suiteName: suite) {
        defaults.removePersistentDomain(forName: suite)
        expect(RemoteDevicePreferenceStorage.load(from: defaults).isAutomatic,
               "no stored preference means automatic")
        RemoteDevicePreferenceStorage.save(pickedPreference, to: defaults)
        expectEqual(RemoteDevicePreferenceStorage.load(from: defaults), pickedPreference,
                    "the preference survives a round trip")
        RemoteDevicePreferenceStorage.save(RemoteDevicePreference(preferredDeviceID: ""), to: defaults)
        expect(RemoteDevicePreferenceStorage.load(from: defaults).isAutomatic,
               "an empty identifier is read as automatic")
        defaults.removePersistentDomain(forName: suite)
    } else {
        expect(false, "a private defaults suite can be created for the device preference")
    }
}
// --- the identity rule of the reference (A16) ------------------------------
do {
    // The identifier the reference builds: a prefixed, trimmed property.
    let remote = RemoteDeviceIdentity(productID: 0x026D,
                                      productName: "Siri Remote",
                                      serialNumber: "  C08X41ACJ90P \n",
                                      uniqueID: "u-1",
                                      physicalUniqueID: "p-1",
                                      bluetoothAddress: "aa-bb-cc-dd-ee-ff")
    expectEqual(remote.originalID, "serial:C08X41ACJ90P",
                "the original identifies a remote by its trimmed serial number")
    expectEqual(remote.id, "  C08X41ACJ90P \n", "the identifier of this app is left as it was")
    expectEqual(remote.normalizedBluetoothAddress, "AA:BB:CC:DD:EE:FF",
                "the address is upper case and colon separated")

    // Without a serial number the unique id of the physical device is used.
    let physical = RemoteDeviceIdentity(productID: 0x026D, uniqueID: "u-1", physicalUniqueID: " p-1 ")
    expectEqual(physical.originalID, "physical:p-1",
                "the physical unique id identifies a remote without a serial number")
    expectEqual(physical.normalizedBluetoothAddress, nil, "a unique id that is not an address is no address")

    // Neither: the product id and the lowercased product name.
    let product = RemoteDeviceIdentity(productID: 0x0266, productName: "Siri Remote")
    expectEqual(product.originalID, "fallback:614:siri remote",
                "the product identifies a remote without either")
    expectEqual(RemoteDeviceIdentity(productID: 0x0266).originalID, "fallback:614:siri remote",
                "a remote without a name is called Siri Remote")

    // A property that is only whitespace counts as missing.
    expectEqual(RemoteDeviceIdentity.normalized("   "), nil, "a property that is only whitespace is missing")
    expectEqual(RemoteDeviceIdentity.normalized(" x "), "x", "a property is trimmed")

    // The address has to be six groups of exactly two characters.
    expectEqual(RemoteDeviceIdentity.normalizedBluetoothAddress("AA:BB:CC:DD:EE:FF"), "AA:BB:CC:DD:EE:FF",
                "a plain address passes")
    expectEqual(RemoteDeviceIdentity.normalizedBluetoothAddress("aa:bb:cc:dd:ee:ff"), "AA:BB:CC:DD:EE:FF",
                "a lower case address passes")
    expectEqual(RemoteDeviceIdentity.normalizedBluetoothAddress("AA:BB:CC:DD:EE"), nil,
                "five groups are no address")
    expectEqual(RemoteDeviceIdentity.normalizedBluetoothAddress("AA:BB:CC:DD:EE:FF:00"), nil,
                "seven groups are no address")
    expectEqual(RemoteDeviceIdentity.normalizedBluetoothAddress("AAA:BB:CC:DD:EE:FF"), nil,
                "a group of three is no address")
    expectEqual(RemoteDeviceIdentity.normalizedBluetoothAddress("AA::CC:DD:EE:FF"), nil,
                "an empty group is no address")

    // A preference written with any of the forms still selects the remote.
    let byOriginal = RemoteDevicePreference(preferredDeviceID: "serial:C08X41ACJ90P")
    expect(RemoteDeviceSelection.accepts(remote, preference: byOriginal),
           "the identifier of the original selects the remote")
    expectEqual(RemoteDeviceSelection.selected(from: [remote], preference: byOriginal), remote,
                "…and it is the selected one")
    let byAddress = RemoteDevicePreference(preferredDeviceID: "AA:BB:CC:DD:EE:FF")
    expect(RemoteDeviceSelection.accepts(remote, preference: byAddress),
           "the normalized address selects the remote too")
    let byLegacy = RemoteDevicePreference(preferredDeviceID: remote.id)
    expect(RemoteDeviceSelection.accepts(remote, preference: byLegacy),
           "the identifier of this app still works")
    let other = RemoteDeviceIdentity(productID: 0x026D, serialNumber: "C08X41ACJ90Q")
    expect(!RemoteDeviceSelection.accepts(other, preference: byOriginal), "another remote is still refused")
    expectEqual(remote.identityForms, [remote.id, "serial:C08X41ACJ90P", "AA:BB:CC:DD:EE:FF"],
                "the device answers to all three forms")
}


// --- tap on the touch surface (A13) ---------------------------------------
func tapFrame(_ horizontal: Double, _ vertical: Double, pressed: Bool = false) -> TouchFrame {
    TouchFrame(contacts: [TouchContact(horizontal: horizontal, vertical: vertical, contactID: 1)],
               isPressed: pressed)
}

// A tap is a contact that follows a lift, stays still and is lifted again.
do {
    var detector = TouchTapDetector()
    detector.feed(tapFrame(0.5, 0.5), at: 10.0)
    detector.feed(tapFrame(0.5, 0.5), at: 10.0125)
    expect(!detector.tick(at: 10.30), "a contact that is still down is not a tap")
    expect(detector.endTouch(at: 10.05), "a short still contact that is lifted is a tap")
    expect(!detector.endTouch(at: 10.10), "a tap fires once")
}

// A physical press claims the gesture.
do {
    var detector = TouchTapDetector()
    detector.feed(tapFrame(0.5, 0.5), at: 10.0)
    detector.feed(tapFrame(0.5, 0.5, pressed: true), at: 10.0125)
    expect(!detector.endTouch(at: 10.05), "a press claims the gesture: no tap")
}

// A contact that travels or lasts is a movement.
do {
    var detector = TouchTapDetector()
    detector.feed(tapFrame(0.5, 0.5), at: 10.0)
    detector.feed(tapFrame(0.5, 0.58), at: 10.0125)
    expect(!detector.endTouch(at: 10.05), "a contact that travels is not a tap")
    var slow = TouchTapDetector()
    slow.feed(tapFrame(0.5, 0.5), at: 10.0)
    for step in 1...22 {
        slow.feed(tapFrame(0.5, 0.5), at: 10.0 + Double(step) * 0.0125)
    }
    expect(!slow.endTouch(at: 10.45), "a contact that lasts is not a tap")
}

// A pause is not a lift: the finger is still on the surface, so nothing fires
// and the contact is not split.  This is what used to turn a finger that
// rests while the pointer is being moved into a click.
do {
    var detector = TouchTapDetector()
    var flushes = 0
    for step in 0...30 {
        if detector.feed(tapFrame(0.5, 0.5), at: 10.0 + Double(step) * 0.01) { flushes += 1 }
    }
    expectEqual(flushes, 0, "a pause inside a contact never fires a tap")
    expect(!detector.tick(at: 10.60), "and a quiet surface is not a lift")
    var broken = TouchTapDetector()
    broken.feed(tapFrame(0.5, 0.5), at: 10.0)
    broken.feed(tapFrame(0.5, 0.5), at: 10.05)
    expect(!broken.tick(at: 10.25), "a stream that breaks under a resting finger does not click")
}

// A double tap: two contacts, each of them preceded and followed by a lift.
do {
    var detector = TouchTapDetector()
    detector.feed(tapFrame(0.5, 0.5), at: 10.0)
    expect(detector.endTouch(at: 10.05), "the first contact of a double tap is a tap")
    detector.feed(tapFrame(0.5, 0.5), at: 10.10)
    expect(detector.endTouch(at: 10.15), "and so is the second one")
}

// The limit is the displacement from the start, not the length of the path.
do {
    var jitter = TouchTapDetector()
    jitter.feed(tapFrame(0.5, 0.5), at: 10.0)
    jitter.feed(tapFrame(0.52, 0.5), at: 10.02)
    jitter.feed(tapFrame(0.48, 0.5), at: 10.04)
    jitter.feed(tapFrame(0.5, 0.5), at: 10.06)
    expect(jitter.endTouch(at: 10.08), "a contact that jitters in place is a tap")
    var jump = TouchTapDetector()
    jump.feed(tapFrame(0.5, 0.5), at: 10.0)
    jump.feed(tapFrame(1.0, 0.5), at: 10.02)
    jump.feed(tapFrame(0.5, 0.5), at: 10.04)
    expect(jump.endTouch(at: 10.08), "a stale position at the edge does not veto a tap")
    var clamped = TouchTapDetector()
    clamped.feed(tapFrame(0.5, 0.5), at: 10.0)
    clamped.feed(tapFrame(0.0, 0.5), at: 10.02)
    clamped.feed(tapFrame(0.5, 0.5), at: 10.04)
    expect(clamped.endTouch(at: 10.08), "a step of half the surface does not veto a tap either")
    var moved = TouchTapDetector()
    moved.feed(tapFrame(0.5, 0.5), at: 10.0)
    moved.feed(tapFrame(0.54, 0.5), at: 10.02)
    moved.feed(tapFrame(0.58, 0.5), at: 10.04)
    expect(!moved.endTouch(at: 10.08), "a contact that moves away from its start is not a tap")
}

// A drag or a scroll owns the finger, and a disabled detector is silent.
do {
    var claimed = TouchTapDetector()
    claimed.feed(tapFrame(0.5, 0.5), at: 10.0)
    claimed.claim()
    expect(!claimed.endTouch(at: 10.08), "a claimed contact is not a tap")
    var off = TouchTapDetector(isEnabled: false)
    off.feed(tapFrame(0.5, 0.5), at: 10.0)
    expect(!off.endTouch(at: 10.08), "a disabled detector never taps")
    off.isEnabled = true
    off.feed(tapFrame(0.5, 0.5), at: 11.0)
    expect(off.endTouch(at: 11.05), "and works again once it is switched on")
}

// A contact that follows another one without the surface having been empty in
// between is the same finger staying down: it can never be a tap.
do {
    var detector = TouchTapDetector()
    detector.feed(tapFrame(0.5, 0.5), at: 10.0)
    detector.reset()
    detector.feed(tapFrame(0.5, 0.5), at: 10.02)
    expect(!detector.endTouch(at: 10.10), "a contact without a lift before it is not a tap")
    expectEqual(detector.lastRejection, "no lift before", "and the reason says so")
}

do {
    let suite = "com.mac-sir.selftest.tap"
    if let defaults = UserDefaults(suiteName: suite) {
        defaults.removePersistentDomain(forName: suite)
        expect(!TouchTapSettingsStorage.load(from: defaults).isEnabled, "the tap is off by default")
        TouchTapSettingsStorage.save(TouchTapSettings(isEnabled: true), to: defaults)
        expect(TouchTapSettingsStorage.load(from: defaults).isEnabled, "the tap setting survives a round trip")
        defaults.removePersistentDomain(forName: suite)
    } else {
        expect(false, "a private defaults suite can be created for the tap settings")
    }
}

// --- the contact state and the filter of the reference (A13) ----------------
// The three identifier bytes of a contact are not an opaque id: the last one
// is the state the reference filters on and the other two are the sizes it
// turns into a pressure.
do {
    // A real 13 byte report with one contact.
    let payload: [UInt8] = [0x01, 0x00, 0x32, 0x76, 0x3B, 0x09, 0x40, 0x8F, 0xC4, 0x5B, 0x09, 0x04, 0x62]
    if let report = A1962ReportDecoder.decodeTouchPayload(payload), let contact = report.contacts.first {
        expectEqual(contact.state, 0x04, "the state byte of the contact is window[5]")
        expectEqual(contact.size1, 0x5B, "the first size byte is window[3]")
        expectEqual(contact.size2, 0x09, "the second size byte is window[4]")
        expectEqual(contact.contactID, UInt32(0x04) | (UInt32(0x5B) << 8) | (UInt32(0x09) << 16),
                    "the identifier packs the same three bytes")
        // The parts are named, so the type checker does not have to
        // search for the right overload of every step.
        let size1 = 0x5B / 255.0
        let size2 = 0x09 / 255.0
        let expected = (max(size1, 1.0 / 255.0) * max(size2, 1.0 / 255.0)).squareRoot()
        expect(abs(contact.pressure - expected) < 1e-12, "the pressure follows the formula of the original")
        expect(!contact.isResting, "a contact with sizes is not resting")
    } else {
        expect(false, "the sample report decodes")
    }

    let resting = TouchContact(horizontal: 0.5, vertical: 0.5, contactID: 0, state: 0, size1: 0, size2: 0)
    expect(resting.isResting, "a contact without sizes is resting")
    expectEqual(resting.pressure, 1.0 / 255.0, "a resting contact still has the minimum pressure")

    let finger = TouchContact(horizontal: 0.5, vertical: 0.5, contactID: 1, state: 6, size1: 90, size2: 120)
    let ghost = TouchContact(horizontal: 0.5, vertical: 0.5, contactID: 2, state: 4, size1: 0, size2: 0)
    let strict = TouchContactFilter()
    expect(strict.keeps(finger), "a contact with a state above 4 is a finger")
    expect(!strict.keeps(ghost), "a contact with a state of 4 is not")
    expectEqual(strict.kept([finger, ghost]).count, 1, "the filter keeps the finger only")
    expect(strict.isTouchEnd([ghost]), "a frame whose contacts are all dropped is the lift")
    expect(!strict.isTouchEnd([finger, ghost]), "a frame that still carries a finger is not")
    // The first kept contact is the one of the filter, without the array.
    expect(strict.firstKept([]) == nil, "an empty frame has no kept contact")
    expect(strict.firstKept([ghost]) == nil, "a frame whose contacts are all dropped has none either")
    expect(strict.firstKept([finger]) == finger, "the only finger is the first kept contact")
    expect(strict.firstKept([ghost, finger, ghost]) == finger,
           "the first finger of several is the first kept contact")
    expect(strict.firstKept([finger, ghost]) == strict.kept([finger, ghost]).first,
           "the first kept contact is the first of the filter")
    expect(strict.firstKept([ghost, finger]) == strict.kept([ghost, finger]).first,
           "and it is the same one in report order")
    let lenient = TouchContactFilter(rule: .lenient)
    expect(lenient.keeps(ghost), "the lenient rule keeps a state of 4")
    expect(!lenient.keeps(TouchContact(horizontal: 0, vertical: 0, contactID: 3, state: 1)),
           "and still drops a state below 2")
    expect(lenient.firstKept([ghost]) == ghost, "the lenient rule keeps the first contact of a frame")
    expect(lenient.firstKept([ghost]) == lenient.kept([ghost]).first,
           "and it is the first of the filter")
}

// The thresholds of the reference, the explicit end of a touch and the veto of
// a second finger.
do {
    expectEqual(TouchTapDetector.Configuration().maximumDuration, 0.22, "the tap lasts less than 0.22 seconds")
    expectEqual(TouchTapDetector.Configuration().maximumTravel, 0.07, "and travels less than 7% of the surface")

    var edge = TouchTapDetector()
    edge.feed(tapFrame(0.5, 0.5), at: 10.0)
    edge.feed(tapFrame(0.569, 0.5), at: 10.0125)
    expect(edge.endTouch(at: 10.05), "a displacement just under 7% is still a tap")
    // 0.07 from the origin is exactly the limit in binary; 0.57 from 0.5 is a
    // hair below it and would still be a tap.
    var exact = TouchTapDetector()
    exact.feed(tapFrame(0.0, 0.5), at: 10.0)
    exact.feed(tapFrame(0.07, 0.5), at: 10.0125)
    expect(!exact.endTouch(at: 10.05), "a displacement of exactly 7% is already a movement")
    var over = TouchTapDetector()
    over.feed(tapFrame(0.5, 0.5), at: 10.0)
    over.feed(tapFrame(0.58, 0.5), at: 10.0125)
    expect(!over.endTouch(at: 10.05), "a displacement of 8% is not")

    // The surface reported that the finger is gone: the tap fires at once.
    var ended = TouchTapDetector()
    ended.feed(tapFrame(0.5, 0.5), at: 10.0)
    ended.feed(tapFrame(0.5, 0.5), at: 10.02)
    expect(ended.endTouch(at: 10.06), "an explicit end of the touch fires the tap at once")
    expect(!ended.endTouch(at: 10.20), "and only once")
    var long = TouchTapDetector()
    for step in 0...24 {
        long.feed(tapFrame(0.5, 0.5), at: 10.0 + Double(step) * 0.0125)
    }
    expect(!long.endTouch(at: 10.31), "a touch that lasted 0.3 seconds is not a tap")

    // A second finger vetoes the tap, like the reference.
    var two = TouchTapDetector()
    two.feed(tapFrame(0.5, 0.5), at: 10.0)
    let second = TouchFrame(contacts: [TouchContact(horizontal: 0.5, vertical: 0.5, contactID: 1),
                                       TouchContact(horizontal: 0.6, vertical: 0.6, contactID: 2)],
                            isPressed: false)
    two.feed(second, at: 10.0125)
    expect(!two.endTouch(at: 10.05), "a second finger is not a tap")
}
// --- the tap sequence and what a tap does (A13) ---------------------------
do {
    // The constants of the reference.
    expectEqual(TapSequenceRecognizer.window, 0.5, "two taps may be half a second apart")
    expectEqual(TapSequenceRecognizer.maximumDistance, 0.08, "…and 8% of the surface away")

    var sequence = TapSequenceRecognizer()
    expectEqual(sequence.registerTap(at: CGPoint(x: 0.5, y: 0.5), timestamp: 100), 1, "the first tap is one")
    expectEqual(sequence.registerTap(at: CGPoint(x: 0.5, y: 0.5), timestamp: 100.25), 2,
                "a second tap inside the window continues the sequence")
    expectEqual(sequence.registerTap(at: CGPoint(x: 0.5, y: 0.5), timestamp: 100.5), 3, "and a third one")
    expectEqual(sequence.registerTap(at: CGPoint(x: 0.5, y: 0.5), timestamp: 101.25), 1,
                "a tap after the window starts a new sequence")
    expectEqual(sequence.registerTap(at: CGPoint(x: 0.7, y: 0.5), timestamp: 101.5), 1,
                "a tap further away starts a new sequence too")
    // Both limits are inclusive, and the values below are exact in binary.
    expectEqual(sequence.registerTap(at: CGPoint(x: 0.7, y: 0.5), timestamp: 102.0), 2,
                "exactly at the window it still continues")
    expectEqual(sequence.registerTap(at: CGPoint(x: 0.79, y: 0.5), timestamp: 102.25), 1,
                "a tap 9% away starts over")

    var exact = TapSequenceRecognizer()
    expectEqual(exact.registerTap(at: CGPoint(x: 0.0, y: 0.5), timestamp: 200), 1, "the first tap of a sequence")
    expectEqual(exact.registerTap(at: CGPoint(x: 0.08, y: 0.5), timestamp: 200.25), 2,
                "a tap exactly 8% away still continues it")
    expectEqual(exact.registerTap(at: CGPoint(x: 0.17, y: 0.5), timestamp: 200.5), 1,
                "a tap 9% away starts over")

    sequence.reset()
    expectEqual(sequence.count, 0, "a reset forgets the sequence")
    expectEqual(sequence.registerTap(at: CGPoint(x: 0.5, y: 0.5), timestamp: 200), 1,
                "and the next tap is one again")

    // The detector says where the tap happened: the sequence is counted from it.
    var placed = TouchTapDetector()
    placed.feed(tapFrame(0.3, 0.7), at: 10.0)
    expect(placed.endTouch(at: 10.05), "a contact that stays still is a tap")
    expectEqual(placed.firedAt, CGPoint(x: 0.3, y: 0.7), "and it reports where it happened")

    // A click carries how often it was clicked.
    if let single = InputInjector.mouseEvent(.left, pressed: true, at: CGPoint(x: 10, y: 10)) {
        expectEqual(single.getIntegerValueField(.mouseEventClickState), 1, "a plain click is one click")
    } else {
        expect(false, "a click event can be built")
    }
    if let double = InputInjector.mouseEvent(.left, pressed: true, at: CGPoint(x: 10, y: 10), clickCount: 2) {
        expectEqual(double.getIntegerValueField(.mouseEventClickState), 2,
                    "the second tap of a double tap is a double click")
    } else {
        expect(false, "a double click event can be built")
    }
}


// --- the wake retries of the reference (F4) ---------------------------------
do {
    expectEqual(WakeRecovery.retryDelays, [0.35, 1.0, 2.0, 4.0], "the retries follow the delays of the original")
    expect(WakeRecovery.shouldStart(now: 10, last: nil), "the first recovery always starts")
    expect(!WakeRecovery.shouldStart(now: 10.5, last: 10), "a second recovery within a second does not")
    expect(WakeRecovery.shouldStart(now: 11, last: 10), "and one a second later does")
    expectEqual(WakeRecovery.attempts(isConnected: true).count, 4, "a connected remote gets four attempts")
    expect(WakeRecovery.attempts(isConnected: false).isEmpty, "without a remote there is nothing to enable")
}

// --- the whole voice path with the real pieces ----------------------------
// Reassembler → parser → capture → real Opus decoder; only the microphone of
// the Mac is a fake.  This is the combination the review found untested.
do {
    let reassembler = BLEHIDReassembler()
    var events: [A1962VoiceEvent] = []
    for packet in [voiceStartMarkerPacket] + voiceFramePackets {
        for report in reassembler.consume(packet) {
            if let event = A1962VoiceParser.event(for: report) { events.append(event) }
        }
    }
    // The part that needs no decoder runs on every machine.
    expectEqual(events.count, 2, "the real reassembler and parser produce two events")
    var packets = 0
    for event in events where event.isPacket { packets += 1 }
    expectEqual(packets, 1, "one of them is a voice packet")

    let fallback = FakeVoiceCapture()
    let capture = A1962VoiceCapture(prefersRemote: { true },
                                    fallback: fallback,
                                    schedule: { _, _ in })
    var frames: [Int] = []
    var levels: [Float] = []
    try capture.start(onBuffer: { frames.append(Int($0.frameLength)) },
                      onLevel: { levels.append($0) },
                      onError: { _ in })
    for event in events { capture.consume(event) }
    expectEqual(capture.currentState, .streaming, "the real path reaches the streaming state")
    expectEqual(frames.count, 1, "one reassembled frame becomes one buffer")
    expect(frames.first.map { $0 > 0 && $0 <= 1920 } ?? false, "the buffer holds the decoded samples")
    expect((levels.first ?? 0) > 0, "the decoded audio has a level")
    expectEqual(capture.decodedPackets, 1, "the packet is counted")
    expectEqual(fallback.startCount, 0, "the Mac microphone stays out")
    capture.stop()
} catch A1962OpusDecoderError.unavailable {
    expect(true, "Opus decoding is unavailable on this system; only the decoder part of this check is skipped")
} catch {
    expect(false, "the voice path failed: \(error)")
}

// --- system event interception (B8 / B9) -----------------------------------
// The remote's volume, play and power keys are HID keys macOS acts on by
// itself; the mapping injects the same action a second time.  The router
// decides which system events belong to the remote, the interceptor is the
// event tap that drops them.

// The table of the reference: NX_KEYTYPE code -> media key.
expect(SystemMediaKeyCode.mediaKey(forSystemDefinedCode: 0) == MediaKey.volumeUp, "NX_KEYTYPE_SOUND_UP is volume up")
expect(SystemMediaKeyCode.mediaKey(forSystemDefinedCode: 1) == MediaKey.volumeDown, "NX_KEYTYPE_SOUND_DOWN is volume down")
expect(SystemMediaKeyCode.mediaKey(forSystemDefinedCode: 7) == MediaKey.mute, "NX_KEYTYPE_MUTE is mute")
expect(SystemMediaKeyCode.mediaKey(forSystemDefinedCode: 16) == MediaKey.playPause, "NX_KEYTYPE_PLAY is play / pause")
expect(SystemMediaKeyCode.mediaKey(forSystemDefinedCode: 17) == MediaKey.next, "NX_KEYTYPE_NEXT is next")
expect(SystemMediaKeyCode.mediaKey(forSystemDefinedCode: 18) == MediaKey.previous, "NX_KEYTYPE_PREVIOUS is previous")
expect(SystemMediaKeyCode.mediaKey(forSystemDefinedCode: 19) == MediaKey.next, "NX_KEYTYPE_FAST is next, as in the original")
expect(SystemMediaKeyCode.mediaKey(forSystemDefinedCode: 20) == MediaKey.previous, "NX_KEYTYPE_REWIND is previous, as in the original")
for code in [2, 3, 4, 5, 6, 8, 15, 21, 100, -1] {
    expect(SystemMediaKeyCode.mediaKey(forSystemDefinedCode: code) == nil, "code \(code) is not a media key")
}

// Every media key belongs to the remote button that produces it.
expectEqual(SystemMediaKeyCode.button(for: .volumeUp), .volumeUp, "volume up comes from the volume up button")
expectEqual(SystemMediaKeyCode.button(for: .volumeDown), .volumeDown, "volume down comes from the volume down button")
expectEqual(SystemMediaKeyCode.button(for: .mute), .mute, "mute comes from the mute button")
expectEqual(SystemMediaKeyCode.button(for: .playPause), .playPause, "play / pause comes from the play button")
expectEqual(SystemMediaKeyCode.button(for: .next), .fastForward, "next comes from the fast forward button")
expectEqual(SystemMediaKeyCode.button(for: .previous), .rewind, "previous comes from the rewind button")

// What the app injects itself carries a tag, and keeps the NX_KEYTYPE layout.
if let injected = InputInjector.mediaKeyEvent(.volumeUp, pressed: true),
   let described = SystemEventInterceptor.describe(type: injected.type, event: injected) {
    expectEqual(described.kind, .systemDefined(subtype: 8, data1: (0 << 16) | (0xA << 8)),
                "an injected volume up is a subtype 8 event with NX_KEYTYPE_SOUND_UP")
    expectEqual(described.userData, InputInjector.ownEventTag, "an injected media key carries the tag of this app")
} else {
    expect(false, "an injected media key could be built and described")
    expect(false, "an injected media key could be built and described")
}
if let injected = InputInjector.mediaKeyEvent(.playPause, pressed: false),
   let described = SystemEventInterceptor.describe(type: injected.type, event: injected) {
    expectEqual(described.kind, .systemDefined(subtype: 8, data1: (16 << 16) | (0xB << 8)),
                "the release of play / pause carries NX_KEYTYPE_PLAY and NX_KEYUP")
    expectEqual(described.userData, InputInjector.ownEventTag, "the release is tagged as well")
} else {
    expect(false, "an injected release could be built and described")
    expect(false, "an injected release could be built and described")
}
if let keyEvent = CGEvent(keyboardEventSource: nil, virtualKey: 0x7F, keyDown: true),
   let described = SystemEventInterceptor.describe(type: keyEvent.type, event: keyEvent) {
    expectEqual(described.kind, .key(code: 0x7F, pressed: true), "a key down is described with its virtual key code")
    expectEqual(described.userData, 0, "an event of the system carries no tag")
} else {
    expect(false, "a keyboard event could be built and described")
    expect(false, "a keyboard event could be built and described")
}
if let other = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true) {
    expect(SystemEventInterceptor.describe(type: .scrollWheel, event: other) == nil,
           "an event type the router has no rule for is not described")
} else {
    expect(false, "a keyboard event could be built")
}

/// A media key event as the tap sees it: subtype 8, the NX_KEYTYPE code in
/// the upper half of data1 and the key down / key up marker in the byte
/// below it.
func mediaEvent(_ code: Int, pressed: Bool = true, userData: Int64 = 0) -> SystemEventDescription {
    SystemEventDescription(kind: .systemDefined(subtype: 8,
                                                data1: (code << 16) | ((pressed ? 0xA : 0xB) << 8)),
                            userData: userData)
}

var router = SystemEventRouter()
router.note(button: .volumeUp, at: 10.0)
expect(router.shouldSuppress(mediaEvent(0), now: 10.2), "a volume up right after the remote reported the button is swallowed")
expect(router.shouldSuppress(mediaEvent(0, pressed: false), now: 10.2), "its release is swallowed as well")
expect(!router.shouldSuppress(mediaEvent(0, userData: InputInjector.ownEventTag), now: 10.2),
       "what the app injected itself is never swallowed")
expect(!router.shouldSuppress(mediaEvent(1), now: 10.2), "volume down is not swallowed while only volume up was pressed")
expect(!router.shouldSuppress(mediaEvent(16), now: 10.2), "play / pause is not swallowed while only volume up was pressed")
expect(!router.shouldSuppress(mediaEvent(7), now: 10.2), "a key the remote never reported is not swallowed")
expect(router.shouldSuppress(mediaEvent(0), now: 10.999), "just inside the window the event still belongs to the remote")
expect(!router.shouldSuppress(mediaEvent(0), now: 11.0), "one second after the press it no longer does")
expect(!router.shouldSuppress(SystemEventDescription(kind: .systemDefined(subtype: 8, data1: (99 << 16) | (0xA << 8))), now: 10.2),
       "an unknown code passes")
expect(!router.shouldSuppress(SystemEventDescription(kind: .systemDefined(subtype: 7, data1: (0 << 16) | (0xA << 8))), now: 10.2),
       "another subtype passes")
expect(!router.shouldSuppress(SystemEventDescription(kind: .systemDefined(subtype: 8, data1: (0 << 16) | (0x5 << 8))), now: 10.2),
       "flags that are neither key down nor key up pass")
expect(!router.shouldSuppress(SystemEventDescription(kind: .systemDefined(subtype: 8, data1: -1)), now: 10.2),
       "a data1 without a key marker passes")
router.note(button: .volumeUp, at: 12.0)
expect(router.shouldSuppress(mediaEvent(0, pressed: false), now: 12.1), "the release edge refreshes the window")
expect(!router.shouldSuppress(mediaEvent(0), now: 13.5), "and the window is still one second long")
expect(!router.shouldSuppress(SystemEventDescription(kind: .key(code: 0x7F, pressed: true)), now: 12.1),
       "a keyboard key is never swallowed: the A1962 sends none")
router.reset()
expect(!router.shouldSuppress(mediaEvent(0), now: 12.1), "a reset forgets the buttons")

expectEqual(SystemEventInterceptor.summary(of: mediaEvent(0)), "媒体键「音量 +」", "a swallowed volume up is described")
expectEqual(SystemEventInterceptor.summary(of: SystemEventDescription(kind: .key(code: 127, pressed: true))),
            "键盘键码 127 按下", "a swallowed key is described")

// The tap itself needs the permissions of the app, so whether it can be
// created here depends on the terminal that runs the check.  Either way the
// lifecycle has to stay clean, and the counts are the same on both paths.
let interceptor = SystemEventInterceptor()
expect(!interceptor.isRunning, "no tap is installed before the first apply")
expectEqual(interceptor.suppressedCount, 0, "nothing was swallowed")
if interceptor.apply() {
    expect(interceptor.isRunning, "the tap runs once macOS lets it")
} else {
    expect(interceptor.lastFailure != nil, "a refused tap says why")
    expect(!interceptor.isRunning, "a refused tap is not running")
}

// --- trackpad gestures: the keyboard paths of the reference (B13) ------------
// The gestures themselves need the private MultitouchSupport event builder,
// but the reference sends these shortcuts itself for magnify and navigate.
expect(ActionCatalog.presets.contains { $0.action == .key(code: 24, modifier: .command) },
       "the catalogue offers zoom in (⌘=), the shortcut the original sends for magnify")
expect(ActionCatalog.presets.contains { $0.action == .key(code: 27, modifier: .command) },
       "the catalogue offers zoom out (⌘−)")
expect(ActionCatalog.presets.contains { $0.action == .key(code: 33, modifier: .command) },
       "the catalogue offers back (⌘[), the shortcut the original sends for navigate")
expect(ActionCatalog.presets.contains { $0.action == .key(code: 30, modifier: .command) },
       "the catalogue offers forward (⌘])")

// --- modifier capture (E11) ------------------------------------------------
// macOS sets the function flag implicitly on 25 key codes; the reference drops
// it for those keys and keeps it for every other one.
expectEqual(KeyboardModifierCapture.keysWithImplicitFunctionFlag.count, 25,
            "25 key codes carry an implicit function flag")
expect(KeyboardModifierCapture.shouldDiscardRecordedFunctionKey(forKeyCode: 122), "F1 is one of them")
expect(KeyboardModifierCapture.shouldDiscardRecordedFunctionKey(forKeyCode: 126), "the up arrow is one of them")
expect(KeyboardModifierCapture.shouldDiscardRecordedFunctionKey(forKeyCode: 117), "forward delete is one of them")
expect(!KeyboardModifierCapture.shouldDiscardRecordedFunctionKey(forKeyCode: 0), "the letter A is not")
expectEqual(KeyboardModifierCapture.modifiers(forKeyCode: 0, flags: [.maskCommand, .maskSecondaryFn]),
            [.command, .function], "a letter keeps the function modifier")
expectEqual(KeyboardModifierCapture.modifiers(forKeyCode: 122, flags: [.maskCommand, .maskSecondaryFn]),
            [.command], "F1 drops it")
expectEqual(KeyboardModifierCapture.modifiers(forKeyCode: 126, flags: [.maskSecondaryFn]),
            [], "an arrow key drops it as well")
expectEqual(KeyboardModifierCapture.modifiers([.command, .function], forKeyCode: 122),
            [.command], "a recorded function modifier is removed for F1")
expectEqual(KeyboardModifierCapture.modifiers([.command, .function], forKeyCode: 0),
            [.command, .function], "and kept for a letter")
// The recording path: the flags of the key event and what was collected are
// merged, and the function modifier goes for the 25 keys.
expectEqual(KeyboardModifierCapture.modifiers(forKeyCode: 0, flags: [.maskShift], recorded: [.command, .function]),
            [.shift, .command, .function], "a key that follows recorded modifiers keeps them")
expectEqual(KeyboardModifierCapture.modifiers(forKeyCode: 122, flags: [], recorded: [.function]),
            [], "and F1 after a recorded fn drops the function modifier")
expectEqual(KeyboardModifierCapture.modifiers(forKeyCode: 0, flags: [], recorded: []),
            [], "a plain key after nothing stays plain")
expectEqual(ModifierKey.function.eventFlags, .maskSecondaryFn, "the function modifier is the secondary Fn flag")
expectEqual(ShortcutFormatter.shortcutTitle(code: 0, modifiers: [.command, .function]), "⌘+fn+A",
            "the title shows fn")
expectEqual(RemoteAction.shortcutAction(code: 0, modifiers: [.function, .command]),
            .shortcut(code: 0, modifiers: [.command, .function]),
            "the order of the modifiers is normalised")
if let event = InputInjector.keyboardEvent(code: 0, modifiers: [.function], pressed: true) {
    expect(event.flags.contains(.maskSecondaryFn), "an injected key carries the function flag")
} else {
    expect(false, "a key event with the function modifier can be built")
}
// The stored form stays readable: an old document simply has no fn.
let fnAction = RemoteAction.shortcut(code: 0, modifiers: [.command, .function])
if let data = try? JSONEncoder().encode(fnAction),
   let decoded = try? JSONDecoder().decode(RemoteAction.self, from: data) {
    expectEqual(decoded, fnAction, "an action with the function modifier survives a round trip")
} else {
    expect(false, "an action with the function modifier can be encoded")
}

// --- modifier-only shortcuts (E11) ----------------------------------------
// The reference records a shortcut that consists of modifiers only when every
// modifier was released without a key having been pressed in between, and
// posts one key event per modifier key code.
expectEqual(KeyboardModifierCapture.modifier(forKeyCode: 0x37), .command, "the left command key is command")
expectEqual(KeyboardModifierCapture.modifier(forKeyCode: 0x36), .command, "the right command key is command too")
expectEqual(KeyboardModifierCapture.modifier(forKeyCode: 0x38), .shift, "the left shift key is shift")
expectEqual(KeyboardModifierCapture.modifier(forKeyCode: 0x3A), .option, "the left option key is option")
expectEqual(KeyboardModifierCapture.modifier(forKeyCode: 0x3B), .control, "the left control key is control")
expectEqual(KeyboardModifierCapture.modifier(forKeyCode: 0x3F), .function, "the fn key is the function modifier")
expectEqual(KeyboardModifierCapture.modifier(forKeyCode: 0x00), nil, "a letter is not a modifier key")
expectEqual(KeyboardModifierCapture.flags(forKeyCodes: [0x37, 0x3F]),
            CGEventFlags([.maskCommand, .maskSecondaryFn]),
            "the flags of a set of modifier key codes")

// The Fn key counts only while the event carries the function flag: the
// original writes the flag of the event into its normalizer, so an event
// without it records nothing and the recording goes on.
var unmarkedFn = ModifierCaptureState()
expect(unmarkedFn.observeModifierEvent(keyCode: 0x3F, flags: []), "an Fn event without its flag is taken")
expectEqual(unmarkedFn.keyCodes, [], "but its key code is not collected")
expectEqual(unmarkedFn.modifiers, [], "and no modifier is in the mask")
expectEqual(unmarkedFn.releaseModifiers(flags: []), nil, "so nothing is recorded and the recording goes on")

var markedFn = ModifierCaptureState()
expect(markedFn.observeModifierEvent(keyCode: 0x3F, flags: [.maskSecondaryFn]), "an Fn event with its flag is taken")
expectEqual(markedFn.keyCodes, [0x3F], "its key code is collected")
expectEqual(markedFn.releaseModifiers(flags: []), [0x3F], "and releasing it records a shortcut of modifiers only")

// The reference refuses more than four keys in all, modifiers and pressed keys.
var threeModifiers = ModifierCaptureState()
_ = threeModifiers.observeModifierEvent(keyCode: 0x37, flags: [.maskCommand])
_ = threeModifiers.observeModifierEvent(keyCode: 0x38, flags: [.maskCommand, .maskShift])
_ = threeModifiers.observeModifierEvent(keyCode: 0x3A, flags: [.maskCommand, .maskShift, .maskAlternate])
expect(threeModifiers.canAcceptKey(), "three modifier keys still leave room for one key")
var fourModifiers = ModifierCaptureState()
_ = fourModifiers.observeModifierEvent(keyCode: 0x37, flags: [.maskCommand])
_ = fourModifiers.observeModifierEvent(keyCode: 0x38, flags: [.maskCommand, .maskShift])
_ = fourModifiers.observeModifierEvent(keyCode: 0x3A, flags: [.maskCommand, .maskShift, .maskAlternate])
_ = fourModifiers.observeModifierEvent(keyCode: 0x3B, flags: [.maskCommand, .maskShift, .maskAlternate, .maskControl])
expect(!fourModifiers.canAcceptKey(), "a fifth key in all is refused")
fourModifiers.noteKeyPressed()
expect(!fourModifiers.canAcceptKey(), "and so is one after a key was pressed")

var capture = ModifierCaptureState()
expect(capture.observeModifierEvent(keyCode: 0x37, flags: [.maskCommand]), "the first modifier is within the limit")
expect(capture.observeModifierEvent(keyCode: 0x37, flags: [.maskCommand]), "the same key again adds nothing")
expectEqual(capture.keyCodes, [0x37], "one key code so far")
expect(capture.observeModifierEvent(keyCode: 0x3F, flags: [.maskCommand, .maskSecondaryFn]),
       "a second modifier key is within the limit")
expectEqual(capture.keyCodes, [0x37, 0x3F], "the key codes keep the order they were pressed in")
expectEqual(capture.modifiers, [.command, .function], "the modifiers are kept in the macOS order")
// A release does not add the key code a second time, and no modifier flag is
// left, so this is a shortcut of modifiers only.
expectEqual(capture.releaseModifiers(flags: []), [0x37, 0x3F], "releasing every modifier records them alone")
expectEqual(capture.keyCodes, [], "and the state is empty again")

var withKey = ModifierCaptureState()
_ = withKey.observeModifierEvent(keyCode: 0x37, flags: [.maskCommand])
withKey.noteKeyPressed()
expectEqual(withKey.releaseModifiers(flags: []), nil, "a key in between makes it an ordinary shortcut")

var stillHeld = ModifierCaptureState()
_ = stillHeld.observeModifierEvent(keyCode: 0x37, flags: [.maskCommand])
expectEqual(stillHeld.releaseModifiers(flags: [.maskCommand]), nil, "a modifier that is still held records nothing")

// A modifier that was already held when the recording started has no key
// code; the reference injects the canonical key for it.
var preHeld = ModifierCaptureState()
_ = preHeld.observeModifierEvent(keyCode: 0x3A, flags: [.maskCommand, .maskAlternate])
expectEqual(preHeld.releaseModifiers(flags: []), [0x3A, 0x37],
            "a modifier without a key code gets the left key")

var tooMany = ModifierCaptureState()
_ = tooMany.observeModifierEvent(keyCode: 0x37, flags: [.maskCommand])
_ = tooMany.observeModifierEvent(keyCode: 0x38, flags: [.maskCommand, .maskShift])
_ = tooMany.observeModifierEvent(keyCode: 0x3A, flags: [.maskCommand, .maskShift, .maskAlternate])
_ = tooMany.observeModifierEvent(keyCode: 0x3B, flags: [.maskCommand, .maskShift, .maskAlternate, .maskControl])
expect(!tooMany.observeModifierEvent(keyCode: 0x3F, flags: [.maskCommand, .maskShift, .maskAlternate, .maskControl, .maskSecondaryFn]),
       "a fifth modifier key is refused, the way the original caps the count")
expectEqual(tooMany.keyCodes.count, ModifierCaptureState.maximumPhysicalModifiers, "four key codes at most")

expectEqual(ShortcutFormatter.title(for: .modifierKeys([0x37, 0x3F])), "⌘+fn",
            "the title of a modifier-only shortcut")
expectEqual(ShortcutFormatter.title(for: .modifierKeys([0x3F])), "fn", "one modifier alone")
let modifierOnly = RemoteAction.modifierKeys([0x37, 0x3F])
if let data = try? JSONEncoder().encode(modifierOnly),
   let decoded = try? JSONDecoder().decode(RemoteAction.self, from: data) {
    expectEqual(decoded, modifierOnly, "a modifier-only shortcut survives a round trip")
} else {
    expect(false, "a modifier-only shortcut can be encoded")
}
if let event = InputInjector.keyboardEvent(code: 0x37, modifiers: [.command, .function], pressed: true) {
    expect(event.flags.contains(.maskCommand) && event.flags.contains(.maskSecondaryFn),
           "the event of a modifier key carries the flags of the whole set")
} else {
    expect(false, "an event for a modifier key can be built")
}

// --- the key event planner of the reference (E11) ---------------------------
// The device dependent side flags come from the static table of the reference
expectEqual(KeyboardModifierCapture.physicalSideFlag(forKeyCode: 0x36).rawValue, 0x10, "the right command carries 0x10")
expectEqual(KeyboardModifierCapture.physicalSideFlag(forKeyCode: 0x37).rawValue, 0x08, "the left command carries 0x08")
expectEqual(KeyboardModifierCapture.physicalSideFlag(forKeyCode: 0x38).rawValue, 0x02, "the left shift carries 0x02")
expectEqual(KeyboardModifierCapture.physicalSideFlag(forKeyCode: 0x39).rawValue, 0, "caps lock carries nothing")
expectEqual(KeyboardModifierCapture.physicalSideFlag(forKeyCode: 0x3A).rawValue, 0x20, "the left option carries 0x20")
expectEqual(KeyboardModifierCapture.physicalSideFlag(forKeyCode: 0x3B).rawValue, 0x01, "the left control carries 0x01")
expectEqual(KeyboardModifierCapture.physicalSideFlag(forKeyCode: 0x3C).rawValue, 0x04, "the right shift carries 0x04")
expectEqual(KeyboardModifierCapture.physicalSideFlag(forKeyCode: 0x3D).rawValue, 0x40, "the right option carries 0x40")
expectEqual(KeyboardModifierCapture.physicalSideFlag(forKeyCode: 0x3E).rawValue, 0x2000, "the right control carries 0x2000")
expectEqual(KeyboardModifierCapture.physicalSideFlag(forKeyCode: 0x3F).rawValue, 0, "the function key carries nothing")
expectEqual(KeyboardModifierCapture.physicalSideFlag(forKeyCode: 0x35).rawValue, 0, "a key outside the table carries nothing")

// The reference sets the event type itself: the nine modifier key codes of
// the mask 0x3f7 - 0x36 … 0x3F without caps lock - are flagsChanged events,
// every other key code key down or key up.
expectEqual(KeyboardModifierCapture.eventType(forKeyCode: 0x37, isKeyDown: true), .flagsChanged,
            "a command key is a flagsChanged event")
expectEqual(KeyboardModifierCapture.eventType(forKeyCode: 0x3E, isKeyDown: false), .flagsChanged,
            "and so is a released right control")
expectEqual(KeyboardModifierCapture.eventType(forKeyCode: 0x3F, isKeyDown: true), .flagsChanged,
            "the function key is one of them as well")
expectEqual(KeyboardModifierCapture.eventType(forKeyCode: 0x39, isKeyDown: false), .keyUp,
            "caps lock is the modifier key code that stays a key up event")
expectEqual(KeyboardModifierCapture.eventType(forKeyCode: 0x00, isKeyDown: true), .keyDown,
            "and an ordinary key a key down event")
if let capsEvent = InputInjector.keyboardEvent(code: 0x39, modifiers: [], pressed: true) {
    expectEqual(capsEvent.type, .keyDown, "the built event of caps lock is a key down event")
} else {
    expect(false, "an event for caps lock can be built")
}

// The modifier keys are resolved in the order of their flags - control,
// option, shift, command, function - and not in the order they were recorded.
let resolvedBoth = KeyboardModifierCapture.resolvedModifierKeys(
    flags: [.maskCommand, .maskAlternate], modifierKeyCodes: [0x3A, 0x37])
expectEqual(resolvedBoth.map(\.keyCode), [0x3A, 0x37], "the flags decide the order: option before command")
expectEqual(resolvedBoth.map(\.flag), [.maskAlternate, .maskCommand], "each key keeps its flag")
let resolvedPair = KeyboardModifierCapture.resolvedModifierKeys(
    flags: [.maskCommand], modifierKeyCodes: [0x37, 0x36, 0x37])
expectEqual(resolvedPair.map(\.keyCode), [0x37, 0x36], "both keys of a modifier are kept once")
let resolvedFallback = KeyboardModifierCapture.resolvedModifierKeys(
    flags: [.maskCommand, .maskShift], modifierKeyCodes: [0x38])
expectEqual(resolvedFallback.map(\.keyCode), [0x38, 0x37], "a modifier without a key code uses the left key")
let resolvedMissing = KeyboardModifierCapture.resolvedModifierKeys(
    flags: [.maskShift], modifierKeyCodes: [0x37])
expectEqual(resolvedMissing.map(\.keyCode), [0x38],
            "a key code whose flag is missing is dropped, the flag gets the canonical key")
expectEqual(KeyboardModifierCapture.canonicalKeyCode(for: .command), 0x37, "the canonical command key is the left one")
expectEqual(KeyboardModifierCapture.canonicalKeyCode(for: .function), 0x3F, "and the canonical function key")

// The press accumulates the flags and adds the side flags of recorded keys.
let pressPlan = KeyboardModifierCapture.chordPress(keyCodes: [], flags: [.maskCommand, .maskAlternate],
                                                   modifierKeyCodes: [0x37, 0x3A])
expectEqual(pressPlan.map(\.keyCode), [0x3A, 0x37], "the press follows the flag order")
expectEqual(pressPlan.map(\.isKeyDown), [true, true], "every planned press is a key down")
expectEqual(pressPlan[0].flags, [.maskAlternate, CGEventFlags(rawValue: 0x20)],
            "the first press carries its own flag and its side flag")
expectEqual(pressPlan[1].flags, [.maskAlternate, .maskCommand, CGEventFlags(rawValue: 0x20), CGEventFlags(rawValue: 0x08)],
            "the second carries both flags and both side flags")
let pressWithKey = KeyboardModifierCapture.chordPress(keyCodes: [0x00], flags: [.maskCommand],
                                                      modifierKeyCodes: [0x37])
expectEqual(pressWithKey.map(\.keyCode), [0x37, 0x00], "the modifiers come before the key")

// The release walks the press back and drops the side flag of every key it
// released; a recorded key keeps its flag.
let releasePlan = KeyboardModifierCapture.chordRelease(keyCodes: [], flags: [.maskCommand, .maskAlternate],
                                                       modifierKeyCodes: [0x37, 0x3A])
expectEqual(releasePlan.map(\.keyCode), [0x37, 0x3A], "the release walks the press back")
expectEqual(releasePlan.map(\.isKeyDown), [false, false], "every planned release is a key up")
expectEqual(releasePlan[0].flags, [.maskAlternate, CGEventFlags(rawValue: 0x20)],
            "the first release drops its own side flag and its own flag, the other side flag stays")
expectEqual(releasePlan[1].flags, [], "the last one carries no flag at all")
let releasePair = KeyboardModifierCapture.chordRelease(keyCodes: [], flags: [.maskCommand],
                                                       modifierKeyCodes: [0x37, 0x36])
expectEqual(releasePair.map(\.keyCode), [0x36, 0x37], "both keys of a modifier are released back")
expectEqual(releasePair[0].flags, [.maskCommand, CGEventFlags(rawValue: 0x08)],
            "the right key drops 0x10 and keeps the flag while the left key is still down")
expectEqual(releasePair[1].flags, [], "the left key drops 0x08 and the flag itself")
let releaseFallback = KeyboardModifierCapture.chordRelease(keyCodes: [], flags: [.maskCommand, .maskShift],
                                                            modifierKeyCodes: [0x38])
expectEqual(releaseFallback.map(\.keyCode), [0x37, 0x38], "the canonical key is released first")
expectEqual(releaseFallback[0].flags, [.maskShift, CGEventFlags(rawValue: 0x02)],
            "and drops the flag no other key carries, the side flag of the shift stays")
expectEqual(releaseFallback[1].flags, [], "and the recorded key drops its own flag as well")
let releaseWithKey = KeyboardModifierCapture.chordRelease(keyCodes: [0x00], flags: [.maskCommand],
                                                          modifierKeyCodes: [0x37])
expectEqual(releaseWithKey.map(\.keyCode), [0x00, 0x37], "the key is released before the modifiers")

// The events the injector posts carry the planned flags.
let plannedPress = InputInjector.modifierKeyEvents(keyCodes: [0x3A, 0x37], pressed: true)
expectEqual(plannedPress.count, 2, "one event per modifier key")
if plannedPress.count == 2 {
    expectEqual(plannedPress[0].getIntegerValueField(.keyboardEventKeycode), 0x3A,
                "the option key comes first, whatever the recording order")
    expect(plannedPress[0].flags.contains(.maskAlternate) && !plannedPress[0].flags.contains(.maskCommand),
           "the first event carries its own flag only")
    expectEqual(plannedPress[1].getIntegerValueField(.keyboardEventKeycode), 0x37, "the command key comes second")
    expect(plannedPress[1].flags.contains(.maskAlternate) && plannedPress[1].flags.contains(.maskCommand),
           "the second carries both")
    expect(plannedPress[0].type == .flagsChanged && plannedPress[1].type == .flagsChanged,
           "modifier keys are flagsChanged events, the way the original sets them")
} else {
    expect(false, "the events of a modifier-only shortcut can be built")
}
let plannedRelease = InputInjector.modifierKeyEvents(keyCodes: [0x3A, 0x37], pressed: false)
if plannedRelease.count == 2 {
    expectEqual(plannedRelease[0].getIntegerValueField(.keyboardEventKeycode), 0x37, "the release starts with the command key")
    expect(plannedRelease[0].type == .flagsChanged, "and is a flagsChanged event as well")
    expectEqual(plannedRelease[1].getIntegerValueField(.keyboardEventKeycode), 0x3A, "the option key comes last")
} else {
    expect(false, "the release events can be built")
}

// Every keyboard event this app injects carries its tag, so the interceptor
// of the system events never swallows what the mapping injected.
if let tagged = InputInjector.keyboardEvent(code: 0x00, modifiers: [], pressed: true) {
    expectEqual(tagged.getIntegerValueField(.eventSourceUserData), InputInjector.ownEventTag,
                "a keyboard event carries the tag of this app")
} else {
    expect(false, "a keyboard event can be built")
}

// The whole chain: an injected keyboard event carries the tag, so the router
// never swallows what the mapping injected itself.
do {
    var chainedRouter = SystemEventRouter()
    chainedRouter.note(button: .volumeUp, at: 5.0)
    if let injected = InputInjector.keyboardEvent(code: 0x00, modifiers: [], pressed: true),
       let described = SystemEventInterceptor.describe(type: injected.type, event: injected) {
        expect(!chainedRouter.shouldSuppress(described, now: 5.1),
               "an injected keyboard event is never swallowed by the app itself")
        expectEqual(described.userData, InputInjector.ownEventTag, "and the description carries the tag")
    } else {
        expect(false, "an injected keyboard event can be built and described")
    }
}

// --- the injection settings and the shortcut planner (E5 / E11) -------------
do {
    let suite = "com.mac-sir.selftest.injection"
    if let defaults = UserDefaults(suiteName: suite) {
        defaults.removePersistentDomain(forName: suite)
        expect(!InjectionSettingsStorage.load(from: defaults).usesOriginalModifierKeyEvents,
               "the original modifier key events are off by default")
        InjectionSettingsStorage.save(InjectionSettings(usesOriginalModifierKeyEvents: true), to: defaults)
        expectEqual(InjectionSettingsStorage.load(from: defaults),
                    InjectionSettings(usesOriginalModifierKeyEvents: true),
                    "the injection setting survives a round trip")
        defaults.removePersistentDomain(forName: suite)
    } else {
        expect(false, "a private defaults suite can be created for the injection settings")
    }
}

// Without the switch a shortcut is one key event that carries the flags.
let plainShortcut = InputInjector.keyEvents(code: 0x00, modifiers: [.command], pressed: true,
                                            originalModifierKeys: false)
expectEqual(plainShortcut.count, 1, "the default injection posts one event")
if plainShortcut.count == 1 {
    expectEqual(plainShortcut[0].getIntegerValueField(.keyboardEventKeycode), 0x00, "for the key itself")
    expect(plainShortcut[0].flags.contains(.maskCommand), "with the flags of the whole set")
    expectEqual(plainShortcut[0].type, .keyDown, "as a key down event")
} else {
    expect(false, "the default shortcut event can be built")
}

// With the switch the modifier keys come first, the flags accumulate, and the
// release walks back.
let plannedShortcutPress = InputInjector.keyEvents(code: 0x00, modifiers: [.command, .shift], pressed: true,
                                                   originalModifierKeys: true)
expectEqual(plannedShortcutPress.count, 3, "the original presses the modifiers and then the key")
if plannedShortcutPress.count == 3 {
    expectEqual(plannedShortcutPress.map { $0.getIntegerValueField(.keyboardEventKeycode) }, [0x38, 0x37, 0x00],
                "shift before command, the key last")
    expectEqual(plannedShortcutPress.map(\.type), [.flagsChanged, .flagsChanged, .keyDown],
                "the modifier keys are flagsChanged events, the key a key down event")
    expect(plannedShortcutPress[0].flags.contains(.maskShift) && !plannedShortcutPress[0].flags.contains(.maskCommand),
           "the first carries its own flag only")
    expect(plannedShortcutPress[1].flags.contains(.maskShift) && plannedShortcutPress[1].flags.contains(.maskCommand),
           "the second carries both")
    expect(plannedShortcutPress[2].flags.contains(.maskShift) && plannedShortcutPress[2].flags.contains(.maskCommand),
           "and so does the key")
} else {
    expect(false, "the planned shortcut events can be built")
}
let plannedShortcutRelease = InputInjector.keyEvents(code: 0x00, modifiers: [.command, .shift], pressed: false,
                                                     originalModifierKeys: true)
if plannedShortcutRelease.count == 3 {
    expectEqual(plannedShortcutRelease.map { $0.getIntegerValueField(.keyboardEventKeycode) }, [0x00, 0x37, 0x38],
                "the release starts with the key and walks the modifiers back")
    expectEqual(plannedShortcutRelease.map(\.type), [.keyUp, .flagsChanged, .flagsChanged],
                "the key is a key up event, the modifiers flagsChanged")
    expect(plannedShortcutRelease[2].flags.isEmpty, "the last release carries no modifier flag any more")
} else {
    expect(false, "the planned release events can be built")
}

// --- original speed tiers (C1) ---------------------------------------------
// The static table of the reference and the four tiers.
expectEqual(PointerSpeedTier.allCases.map(\.speed), [520, 720, 930, 1180],
            "the four tiers carry the table of the original")
expectEqual(PointerSpeedTier.allCases.map(\.name), ["precise", "balanced", "fast", "maximum"],
            "and the names it stores")
expectEqual(PointerSpeedTier.precise.rawValue, 0, "a tier is its index in the table")
expectEqual(PointerSpeedTier(name: "fast"), .fast, "a stored name finds its tier")
expectEqual(PointerSpeedTier(name: "medium"), nil, "a name of another enum finds nothing")
expectEqual(PointerSpeedTier.clamped(7), .maximum, "an index beyond the table is clamped")
expectEqual(PointerSpeedTier.clamped(-1), .precise, "and so is one below it")

let tierSuite = "mac-sir.selftest.speedtier"
let tierDefaults = UserDefaults(suiteName: tierSuite)!
tierDefaults.removePersistentDomain(forName: tierSuite)
let freshTiers = PointerSpeedTierSettingsStorage.load(from: tierDefaults)
expect(!freshTiers.isEnabled, "the original speed tiers are off by default")
expectEqual(freshTiers.speed, nil, "so they leave the speed of the settings alone")
var storedTiers = freshTiers
storedTiers.isEnabled = true
storedTiers.tier = .fast
PointerSpeedTierSettingsStorage.save(storedTiers, to: tierDefaults)
expectEqual(PointerSpeedTierSettingsStorage.load(from: tierDefaults), storedTiers, "the settings survive a round trip")
expectEqual(storedTiers.speed, 930, "an enabled tier hands out its table value")
tierDefaults.removePersistentDomain(forName: tierSuite)



// --- a fast flick in the strip is a swipe ----------------------------------
// The strip scrolls horizontally while the finger moves; a fast, mostly
// horizontal flick over the whole contact is a swipe, which is what a browser
// turns into back or forward.
do {
    expectEqual(TopScrollStrip.Geometry.minimumHorizontal, 0.18, "a swipe travels at least 18% of the surface")
    expectEqual(TopScrollStrip.Geometry.maximumVertical, 0.14, "a swipe drifts at most 14% of the surface")
    expectEqual(TopScrollStrip.Geometry.horizontalDominance, 1.5, "the horizontal travel dominates by 1.5")
    expectEqual(TopScrollStripSettings.defaultSwipeSpeed, 2,
                "the default swipe speed is two surface lengths a second")
    expectEqual(TopScrollStripSettings.defaults.useShortcut, true, "the shortcut is the default")

    func flickFrame(_ x: Double, _ y: Double) -> TouchFrame {
        TouchFrame(contacts: [TouchContact(horizontal: x, vertical: y, contactID: 1)], isPressed: false)
    }
    var settings = PointerSettings(speed: 1000, invertVertical: false)

    // A fast flick to the right: 30% of the surface in two frames.
    var strip = TopScrollStrip(speed: 1000, swipeSpeed: 2)
    _ = strip.scroll(for: flickFrame(0.3, 0.9), at: 0, settings: settings)
    let first = strip.scroll(for: flickFrame(0.45, 0.9), at: 0.015, settings: settings)
    let second = strip.scroll(for: flickFrame(0.6, 0.9), at: 0.03, settings: settings)
    expect(first != nil, "the strip scrolls until the swipe qualifies")
    expectEqual(strip.takeSwipe(), .right, "a fast flick to the right is a swipe to the right")
    expect(second == nil, "and the scroll stops once it fired")
    expectEqual(strip.takeSwipe(), nil, "a swipe fires once per contact")

    // A slow drag never becomes a swipe.
    var slow = TopScrollStrip(speed: 1000, swipeSpeed: 2)
    _ = slow.scroll(for: flickFrame(0.3, 0.9), at: 0, settings: settings)
    for index in 1...20 {
        _ = slow.scroll(for: flickFrame(0.3 + Double(index) * 0.015, 0.9),
                        at: Double(index) * 0.015, settings: settings)
    }
    expectEqual(slow.takeSwipe(), nil, "a slow drag is not a swipe")

    // A travel that drifts too far down is not a swipe either.
    var drift = TopScrollStrip(speed: 1000, swipeSpeed: 2)
    _ = drift.scroll(for: flickFrame(0.3, 0.9), at: 0, settings: settings)
    _ = drift.scroll(for: flickFrame(0.45, 0.8), at: 0.015, settings: settings)
    _ = drift.scroll(for: flickFrame(0.6, 0.7), at: 0.03, settings: settings)
    expectEqual(drift.takeSwipe(), nil, "a swipe that drifts too far is not one")

    // The switch survives a round trip.
    let suite = "mac-sir.selftest.topswipe2"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    TopScrollStripStorage.save(TopScrollStripSettings(isEnabled: true, speed: 1500,
                                                      swipeSpeed: 3, useShortcut: false),
                               to: defaults)
    let loaded = TopScrollStripStorage.load(from: defaults)
    expectEqual(loaded.useShortcut, false, "the shortcut switch round trips")
    expectEqual(loaded.swipeSpeed, 3, "the swipe speed round trips")
    expectEqual(loaded.speed, 1500, "the scroll speed round trips")
    defaults.removePersistentDomain(forName: suite)
}

// --- a band scrolls fast swipes --------------------------------------------
// A band exists for fast swipes, so it does not share the jump limit of the
// pointer: with the smallest limit the pointer offers every frame of a fast
// swipe is dropped as a jump and the band does not move at all.
do {
    expectEqual(PointerSettings.bandStepLimit, 0.4, "a band accepts a step of up to 40% of the surface")
    expectEqual(PointerSettings.bandGestureTimeout, 0.12, "a band tolerates a pause of 0.12 seconds")
    var settings = PointerSettings(speed: 1000, invertVertical: false)
    settings.maxStep = 0.05
    settings.gestureTimeout = 0.05
    settings.edgeScrollEnabled = true
    settings.edgeScrollSpeed = 1000
    expectEqual(settings.bandTracking.maxStep, 0.4, "the band tracking keeps its own step limit")
    expectEqual(settings.bandTracking.gestureTimeout, 0.12, "and its own pause")

    func bandFrame(_ x: Double, _ y: Double) -> TouchFrame {
        TouchFrame(contacts: [TouchContact(horizontal: x, vertical: y, contactID: 1)], isPressed: false)
    }

    // A fast movement in the strip: it scrolls until the travel is a flick,
    // and a flick is a swipe instead.
    var strip = TopScrollStrip(speed: 1000)
    _ = strip.scroll(for: bandFrame(0.2, 0.9), at: 0, settings: settings)
    let fast = strip.scroll(for: bandFrame(0.3, 0.9), at: 0.015, settings: settings)
    expect(abs((fast ?? 0) - 0.1 * 1000) < 0.0001, "a fast frame in the strip scrolls")
    expect(strip.scroll(for: bandFrame(0.5, 0.9), at: 0.03, settings: settings) == nil,
           "and a frame that completes a fast flick is a swipe instead")
    expectEqual(strip.takeSwipe(), .right, "the flick is a swipe to the right")

    // The same frame in a side band.
    var band = EdgeScroll(settings: settings)
    _ = band.update(for: bandFrame(0.05, 0.3), at: 0)
    // The frame that passes the threshold of the band scrolls nothing itself.
    _ = band.update(for: bandFrame(0.05, 0.4), at: 0.0075)
    let bandFast = band.update(for: bandFrame(0.05, 0.6), at: 0.015).delta
    expect(abs((bandFast?.dy ?? 0) - 0.2 * 1000) < 0.0001, "a fast frame in a side band scrolls")

    // The pointer still drops it: that limit belongs to the pointer.
    var pointer = TouchPointer(settings: settings)
    pointer.acceleration = TrackpadAcceleration(index: 0)
    _ = pointer.delta(for: bandFrame(0.2, 0.5), at: 0)
    expect(pointer.delta(for: bandFrame(0.5, 0.5), at: 0.015) == nil,
           "the pointer still drops a step beyond its own limit")
}

// --- which region of the surface owns a contact ---------------------------
// The side band is the ring of the reference: it is geometric, it is asked on
// every frame while nothing is claimed, and a claimed contact stays with it
// until it ends.  The strip at the top keeps its direction rule.
do {
    expectEqual(TouchRegionArbiter.threshold, 0.02, "a contact has to travel 2% of the surface to decide")

    func regionFrame(_ x: Double, _ y: Double) -> TouchFrame {
        TouchFrame(contacts: [TouchContact(horizontal: x, vertical: y, contactID: 1)], isPressed: false)
    }
    /// Feeds a contact from `from` to `to` and returns the region it ends in.
    func region(from: (Double, Double),
                to: (Double, Double),
                steps: Int = 6,
                edge: Double = 0.35,
                stripEnabled: Bool = true) -> TouchRegionArbiter.Region {
        var arbiter = TouchRegionArbiter()
        var last = arbiter.feed(regionFrame(from.0, from.1), at: 0,
                                stripWidth: 0.25, sideEdgeDistance: edge, stripEnabled: stripEnabled)
        for index in 1...steps {
            let share = Double(index) / Double(steps)
            last = arbiter.feed(regionFrame(from.0 + (to.0 - from.0) * share,
                                            from.1 + (to.1 - from.1) * share),
                                at: Double(index) * 0.015,
                                stripWidth: 0.25, sideEdgeDistance: edge, stripEnabled: stripEnabled)
        }
        return last
    }

    // The ring: a contact inside the band belongs to it whatever it does.
    expectEqual(region(from: (0.05, 0.5), to: (0.05, 0.2)), .side,
                "a vertical movement in a side band belongs to the band")
    expectEqual(region(from: (0.05, 0.5), to: (0.4, 0.5)), .side,
                "and so does a horizontal one: the ring does not look at the direction")
    expectEqual(region(from: (0.05, 0.95), to: (0.05, 0.6)), .strip,
                "a contact that starts in a top corner belongs to the strip")
    // The ring is asked on every frame, so a finger that comes from the middle
    // starts a scroll when it reaches the edge ...
    expectEqual(region(from: (0.5, 0.5), to: (0.05, 0.5)), .none,
                "a finger that starts in the middle keeps moving the pointer")
    // ... and a claimed contact stays with the band when it moves back in.
    expectEqual(region(from: (0.05, 0.5), to: (0.5, 0.5)), .side,
                "a claimed contact stays with the band until it ends")
    // The strip: horizontal in the middle of the top.
    expectEqual(region(from: (0.3, 0.9), to: (0.6, 0.9)), .strip,
                "a horizontal movement in the strip belongs to the strip")
    // The middle of the strip: a vertical movement belongs to the pointer.
    expectEqual(region(from: (0.5, 0.95), to: (0.5, 0.6)), .strip,
                "and a contact that starts in the strip scrolls even when it moves down")
    // The middle of the surface is the pointer from the first frame on.
    expectEqual(region(from: (0.5, 0.5), to: (0.6, 0.5)), .none,
                "the middle of the surface is the pointer")
    // The decision of the first frame holds: nothing is undecided any more.
    var decided = TouchRegionArbiter()
    _ = decided.feed(regionFrame(0.5, 0.5), at: 0,
                     stripWidth: 0.25, sideEdgeDistance: 0.35, stripEnabled: true)
    expectEqual(decided.feed(regionFrame(0.05, 0.5), at: 0.015,
                             stripWidth: 0.25, sideEdgeDistance: 0.35, stripEnabled: true), .none,
                "a contact that started in the middle stays with the pointer")
    // A strip that is off leaves the top to the pointer.
    expectEqual(region(from: (0.3, 0.9), to: (0.6, 0.9), stripEnabled: false), .none,
                "a strip that is off leaves the top to the pointer")
    // A contact that starts in a region never taps.
    var inRegion = TouchRegionArbiter()
    _ = inRegion.feed(regionFrame(0.3, 0.9), at: 0,
                      stripWidth: 0.25, sideEdgeDistance: 0.35, stripEnabled: true)
    expect(inRegion.startsInRegion, "a contact that starts in a region is marked as such")
    var inBand = TouchRegionArbiter()
    _ = inBand.feed(regionFrame(0.05, 0.5), at: 0,
                    stripWidth: 0.25, sideEdgeDistance: 0.35, stripEnabled: true)
    expect(inBand.startsInRegion, "and one that starts in the band is as well")
    var outside = TouchRegionArbiter()
    _ = outside.feed(regionFrame(0.5, 0.5), at: 0,
                     stripWidth: 0.25, sideEdgeDistance: 0.35, stripEnabled: true)
    expect(!outside.startsInRegion, "and one in the middle is not")

    // A pause on a route that reports the lift is not a new contact.
    var arbiterGap = TouchRegionArbiter()
    let arbiterFirst = arbiterGap.feed(regionFrame(0.05, 0.5), at: 0,
                                        stripWidth: 0.25, sideEdgeDistance: 0.35, stripEnabled: true)
    expectEqual(arbiterFirst, .side, "a contact that starts in the side band belongs to it")
    expectEqual(arbiterGap.feed(regionFrame(0.5, 0.5), at: 1.0,
                                stripWidth: 0.25, sideEdgeDistance: 0.35, stripEnabled: true), .none,
                "a pause longer than the segment gap starts a new contact")
    var arbiterKept = TouchRegionArbiter()
    let arbiterKeptFirst = arbiterKept.feed(regionFrame(0.05, 0.5), at: 0,
                                             stripWidth: 0.25, sideEdgeDistance: 0.35, stripEnabled: true)
    expectEqual(arbiterKeptFirst, .side, "and that contact owns the band as well")
    expectEqual(arbiterKept.feed(regionFrame(0.5, 0.5), at: 1.0,
                                  stripWidth: 0.25, sideEdgeDistance: 0.35, stripEnabled: true,
                                  continues: true), .side,
                "a pause the caller calls a continuation keeps the region")
}

// --- the ring geometry of the reference ------------------------------------
do {
    expectEqual(EdgeScroll.edgeDistanceRange, 0.2...0.48, "the original clamps the edge distance")
    expectEqual(EdgeScroll.keepSlack, 0.04, "and keeps scrolling 0.04 further out")
    expectEqual(EdgeScroll.clampedEdgeDistance(0.1), 0.2, "a distance below the range is raised")
    expectEqual(EdgeScroll.clampedEdgeDistance(0.9), 0.48, "and one above it is lowered")
    expect(EdgeScroll.isInsideSideBand(horizontal: 0.14, edgeDistance: 0.36),
           "the band of the original begins 0.36 from the centre")
    expect(!EdgeScroll.isInsideSideBand(horizontal: 0.16, edgeDistance: 0.36),
           "and a contact inside it belongs to the pointer")
    expectEqual(PointerSettings(edgeScrollWidth: 0.14).clampedRingEdgeDistance, 0.36,
                "a band 14% wide is the edge distance the original stores")
}

// --- the interpolation setting --------------------------------------------
do {
    expectEqual(PointerInterpolationSettings().steps, 4, "the interpolation starts at four steps")
    expectEqual(PointerInterpolationSettings(steps: 0).clampedSteps, 1, "and is clamped from below")
    expectEqual(PointerInterpolationSettings(steps: 99).clampedSteps, 8, "and from above")
    let suite = UserDefaults(suiteName: "selfcheck.interpolation")!
    suite.removePersistentDomain(forName: "selfcheck.interpolation")
    expectEqual(PointerInterpolationStorage.load(from: suite).steps, 4, "a fresh store reads the default")
    PointerInterpolationStorage.save(PointerInterpolationSettings(steps: 6), to: suite)
    expectEqual(PointerInterpolationStorage.load(from: suite).steps, 6, "and a stored value is read back")
    suite.removePersistentDomain(forName: "selfcheck.interpolation")
}

// --- the write back of the interpolation setting (F6) -----------------------
// The store writes the value back only when it is not the default: a domain
// that holds the default is not marked as changed on every launch.
do {
    let suite = "selfcheck.interpolation-init"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    let store = PointerInterpolationSettingsStore(defaults: defaults)
    expectEqual(store.settings.steps, PointerInterpolationSettings.defaultSteps,
                "a fresh store reads the default")
    expect(defaults.object(forKey: PointerInterpolationStorage.stepsKey) == nil,
           "and the default is not written into the domain")

    defaults.set(6, forKey: PointerInterpolationStorage.stepsKey)
    let changed = PointerInterpolationSettingsStore(defaults: defaults)
    expectEqual(changed.settings.steps, 6, "a stored value is read back")

    defaults.set(99, forKey: PointerInterpolationStorage.stepsKey)
    let clamped = PointerInterpolationSettingsStore(defaults: defaults)
    expectEqual(clamped.settings.steps, 8, "a stored value out of range is clamped")
    expectEqual(defaults.integer(forKey: PointerInterpolationStorage.stepsKey), 8,
                "and the clamped value is written into the domain")
    defaults.removePersistentDomain(forName: suite)
}

// --- the stores of the settings take their domain (F13) ---------------------
// The three stores work on the domain they are given, so a test can work on
// a domain of its own.
do {
    let suite = "selfcheck.stores"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)

    defaults.set(true, forKey: BatterySettingsStorage.enabledKey)
    let battery = BatterySettingsStore(defaults: defaults)
    expect(battery.settings.isEnabled, "the battery store reads the domain it is given")
    battery.settings.isEnabled = false
    expect(!defaults.bool(forKey: BatterySettingsStorage.enabledKey),
           "and writes a change back into it")

    defaults.set("ja-JP", forKey: TypelessSettingsStorage.localeKey)
    let typeless = TypelessSettingsStore(defaults: defaults)
    expectEqual(typeless.settings.localeIdentifier, "ja-JP",
                "the Typeless store reads the domain it is given")
    typeless.settings.localeIdentifier = "zh-CN"
    expectEqual(defaults.string(forKey: TypelessSettingsStorage.localeKey), "zh-CN",
                "and writes a change back into it")

    defaults.set(false, forKey: CaptureSettingsStorage.onDemandKey)
    let capture = CaptureSettingsStore(defaults: defaults)
    expect(!capture.settings.isOnDemand, "the capture store reads the domain it is given")
    capture.settings.isOnDemand = true
    expect(defaults.bool(forKey: CaptureSettingsStorage.onDemandKey),
           "and writes a change back into it")

    defaults.removePersistentDomain(forName: suite)
}

// --- a movement spread over several ticks --------------------------------
// The queue is suspended and has to stay alive for the whole run: a
// suspended queue that is released traps.
let opInterpolationQueue = DispatchQueue(label: "selfcheck.pointer-interpolation")
opInterpolationQueue.suspend()
let opInterpolationDelivery = OriginalPointerDelivery(queue: opInterpolationQueue)
opInterpolationDelivery.interpolationSteps = 4
var opInterpolationMoves: [(dx: Double, dy: Double)] = []
opInterpolationDelivery.onMove = { dx, dy, _, _ in opInterpolationMoves.append((dx, dy)) }
opInterpolationDelivery.setGain(OriginalPointerGain(curve: .identity, speed: 1000))
// A movement of the size a finger really produces: 0.02 of the surface in one
// frame, which is 20 points here.  Every share still reaches the minimum step,
// so the movement is spread over the ticks that follow - a test that compares
// the share in surface units asks for a movement of three times the width of
// the surface and never spreads anything.
opInterpolationDelivery.enqueue(CGPoint(x: 0.02, y: 0))
opInterpolationDelivery.deliverNow(flushAll: false)
expectEqual(opInterpolationMoves.count, 1, "the first tick delivers one share")
expect(opInterpolationMoves[0].dx >= OriginalCursorMovement.minimumStep,
       "and the share still reaches the minimum step")
var opInterpolationTicks = 1
while opInterpolationDelivery.hasPending, opInterpolationTicks < 40 {
    opInterpolationDelivery.deliverNow(flushAll: false)
    opInterpolationTicks += 1
}
expect(opInterpolationTicks > 1, "a movement of a real size is spread over more than one tick")
expect(!opInterpolationDelivery.hasPending, "and nothing is left afterwards")
expect(abs(opInterpolationMoves.reduce(0) { $0 + $1.dx } - 20) < 1e-6,
       "the shares add up to the whole movement")

// A movement too small to spread is delivered in one piece, the way the
// original delivers it, so it cannot stall on shares the system cannot
// resolve: 0.0005 of the surface is half a point, a quarter of a point a share.
let opSmallCount = opInterpolationMoves.count
opInterpolationDelivery.enqueue(CGPoint(x: 0.0005, y: 0))
opInterpolationDelivery.deliverNow(flushAll: false)
expectEqual(opInterpolationMoves.count, opSmallCount + 1, "a small movement is delivered in one piece")
opInterpolationDelivery.deliverNow(flushAll: false)
expectEqual(opInterpolationMoves.count, opSmallCount + 1, "and nothing is left for the next tick")

// A movement that arrives while an earlier one is still being spread is not
// lost: the shares that are still due and the new movement add up to the
// distance the finger covered.
let opBeforeSecond = opInterpolationMoves.reduce(0) { $0 + $1.dx }
opInterpolationDelivery.enqueue(CGPoint(x: 0.02, y: 0))
opInterpolationDelivery.deliverNow(flushAll: false)
opInterpolationDelivery.enqueue(CGPoint(x: 0.02, y: 0))
opInterpolationTicks = 0
while opInterpolationDelivery.hasPending, opInterpolationTicks < 40 {
    opInterpolationDelivery.deliverNow(flushAll: false)
    opInterpolationTicks += 1
}
expect(abs(opInterpolationMoves.reduce(0) { $0 + $1.dx } - opBeforeSecond - 40) < 1e-6,
       "a movement that arrives while another is spread is not lost")

// With one step nothing is spread: the movement reaches the pointer in one
// piece, the way the reference delivers it.
opInterpolationDelivery.interpolationSteps = 1
let opOneStepCount = opInterpolationMoves.count
opInterpolationDelivery.enqueue(CGPoint(x: 0.02, y: 0))
opInterpolationDelivery.deliverNow(flushAll: false)
expectEqual(opInterpolationMoves.count, opOneStepCount + 1, "one step delivers the movement in one piece")
expect(!opInterpolationDelivery.hasPending, "and leaves nothing behind")

// --- a backlog of the transport is delivered frame by frame ---------------
do {
    expectEqual(OriginalPointerDelivery.stallThreshold, 2.0 / 60.0, "a stall is two ticks")
    expect(OriginalPointerDelivery.isBacklog(captureDelta: 0.015, arrivalDelta: 0.0002),
           "frames handed over faster than they were captured are a backlog")
    expect(!OriginalPointerDelivery.isBacklog(captureDelta: 0.015, arrivalDelta: 0.015),
           "frames that arrive as fast as they were captured are not")
    expect(OriginalPointerDelivery.isBacklog(captureDelta: 0.2, arrivalDelta: 0.2),
           "and a stall of the transport is a backlog as well")
    expect(!OriginalPointerDelivery.isBacklog(captureDelta: 0.004, arrivalDelta: 0.004),
           "while a frame that follows closely is not")
}

// --- the movement rules of CursorController.moveCursor --------------------
do {
    expectEqual(OriginalCursorMovement.cacheLifetime, 0.25, "a posted position is usable for 0.25 s")
    expectEqual(OriginalCursorMovement.minimumStep, 0.75, "a movement is at least 0.75 points")
    expectEqual(OriginalCursorMovement.edgeSlack, 1, "and applies one point beyond the edge")

    // The minimum step, inside a display.
    let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let small = OriginalCursorMovement.applyingMinimumStep(CGPoint(x: 0.2, y: -0.1),
                                                          from: CGPoint(x: 500, y: 400),
                                                          in: bounds)
    expectEqual(small.x, 0.75, "a small movement to the right is raised to 0.75")
    expectEqual(small.y, -0.75, "and a small one upwards as well")
    let large = OriginalCursorMovement.applyingMinimumStep(CGPoint(x: 5, y: -3),
                                                          from: CGPoint(x: 500, y: 400),
                                                          in: bounds)
    expectEqual(large.x, 5, "a movement above the minimum is kept")
    expectEqual(large.y, -3, "on both axes")
    let zero = OriginalCursorMovement.applyingMinimumStep(.zero, from: CGPoint(x: 500, y: 400), in: bounds)
    expectEqual(zero.x, 0, "a movement of zero stays zero")
    expectEqual(zero.y, 0, "on both axes")
    let farOutside = OriginalCursorMovement.applyingMinimumStep(CGPoint(x: 0.2, y: 0),
                                                               from: CGPoint(x: 2000, y: 400),
                                                               in: bounds)
    expectEqual(farOutside.x, 0.2, "a pointer far outside the display keeps its movement")
    let noDisplay = OriginalCursorMovement.applyingMinimumStep(CGPoint(x: 0.2, y: 0),
                                                              from: CGPoint(x: 500, y: 400),
                                                              in: nil)
    expectEqual(noDisplay.x, 0.2, "and so does a pointer no display contains")

    // The position cache.
    var movement = OriginalCursorMovement()
    expect(!movement.isCacheUsable, "the cache starts unusable, the way the initialiser writes it")
    expect(!movement.resolve(at: 1) { CGPoint(x: 10, y: 20) }.fromCache,
           "and the diagnostic reports that the base came from the system")
    expectEqual(movement.base(at: 1) { CGPoint(x: 10, y: 20) }, CGPoint(x: 10, y: 20),
                "an unusable cache reads the system")
    movement.note(posted: CGPoint(x: 100, y: 200), at: 1)
    expectEqual(movement.base(at: 1.1) { CGPoint(x: 10, y: 20) }, CGPoint(x: 100, y: 200),
                "a fresh cache is used instead of the system")
    expectEqual(movement.base(at: 1.24) { CGPoint(x: 10, y: 20) }, CGPoint(x: 100, y: 200),
                "up to a quarter of a second")
    expectEqual(movement.base(at: 1.25) { CGPoint(x: 10, y: 20) }, CGPoint(x: 10, y: 20),
                "and the system again after it")
    movement.invalidate()
    expect(!movement.isCacheUsable, "invalidating drops the cache")
    movement.note(posted: CGPoint(x: 100, y: 200), at: 1)
    expect(movement.resolve(at: 1.1) { CGPoint(x: 10, y: 20) }.fromCache,
           "the diagnostic reports a fresh cache")

    // The reachable target.
    let displays = [CGRect(x: 0, y: 0, width: 1000, height: 800),
                    CGRect(x: 1000, y: 0, width: 1000, height: 800)]
    expectEqual(OriginalCursorMovement.reachableTarget(CGPoint(x: 500, y: 400), displays: displays),
                CGPoint(x: 500, y: 400), "a target inside a display is kept")
    expectEqual(OriginalCursorMovement.reachableTarget(CGPoint(x: 2000, y: 400), displays: displays),
                CGPoint(x: 2000, y: 400), "and so is one inside the second display")
    expectEqual(OriginalCursorMovement.reachableTarget(CGPoint(x: 1010, y: 900), displays: displays),
                CGPoint(x: 1010, y: 800), "a target below every display is clamped to the nearest one")
    expectEqual(OriginalCursorMovement.reachableTarget(CGPoint(x: -50, y: 400), displays: displays),
                CGPoint(x: -1, y: 400), "with one point of slack on the low side")
}

// --- the displays of one delivery are read once -----------------------------
// The delivery reads the list of the active displays once and uses the same
// list for the display that holds the pointer and for the reachable target.
// The checks below compare both results with the way they were written
// before, point by point.
do {
    // The old way of looking for the display a point belongs to.
    func oldDisplayBounds(_ point: CGPoint, _ displays: [CGRect]) -> CGRect? {
        displays.first {
            $0.insetBy(dx: -CGFloat(OriginalCursorMovement.edgeSlack),
                       dy: -CGFloat(OriginalCursorMovement.edgeSlack)).contains(point)
        }
    }
    // The old way of finding the reachable target.
    func oldReachableTarget(_ point: CGPoint, _ displays: [CGRect]) -> CGPoint {
        if displays.contains(where: { $0.contains(point) }) { return point }
        var best = point
        var bestDistance = Double.greatestFiniteMagnitude
        for rect in displays {
            let candidate = CGPoint(x: min(max(point.x, rect.minX - OriginalCursorMovement.edgeSlack), rect.maxX),
                                    y: min(max(point.y, rect.minY - OriginalCursorMovement.edgeSlack), rect.maxY))
            let distance = hypot(candidate.x - point.x, candidate.y - point.y)
            if distance < bestDistance {
                bestDistance = distance
                best = candidate
            }
        }
        return best
    }

    let oneScreen = [CGRect(x: 0, y: 0, width: 1000, height: 800)]
    let inTheFirst = CGPoint(x: 500, y: 400)
    expectEqual(OriginalCursorDriver.displayBounds(containing: inTheFirst, displays: oneScreen),
                oldDisplayBounds(inTheFirst, oneScreen),
                "one screen: the display of the pointer is the one of the list")
    expectEqual(OriginalCursorDriver.displayBounds(containing: inTheFirst, displays: oneScreen),
                oneScreen[0], "one screen: the pointer is inside the only display")

    let twoScreens = [CGRect(x: 0, y: 0, width: 1000, height: 800),
                      CGRect(x: 1000, y: 0, width: 1000, height: 800)]
    let inTheSecond = CGPoint(x: 1500, y: 400)
    expectEqual(OriginalCursorDriver.displayBounds(containing: inTheSecond, displays: twoScreens),
                oldDisplayBounds(inTheSecond, twoScreens),
                "two screens: the display of the pointer is the one of the list")
    expectEqual(OriginalCursorDriver.displayBounds(containing: inTheSecond, displays: twoScreens),
                twoScreens[1], "two screens: the pointer is inside the second display")

    let outside = CGPoint(x: -200, y: 400)
    expectEqual(OriginalCursorDriver.displayBounds(containing: outside, displays: twoScreens),
                oldDisplayBounds(outside, twoScreens),
                "a point outside every display belongs to no display")
    expect(OriginalCursorDriver.displayBounds(containing: outside, displays: twoScreens) == nil,
           "…and the list reports none")

    // The reachable target of the same list is the one of the old way.
    for (point, list) in [(inTheFirst, oneScreen), (inTheSecond, twoScreens), (outside, twoScreens)] {
        expectEqual(OriginalCursorMovement.reachableTarget(point, displays: list),
                    oldReachableTarget(point, list),
                    "the reachable target of (\(point.x),\(point.y)) is the one of the old way")
    }

    // The known answer of a point outside every display: the target is
    // clamped into the nearest display with one point of slack on the low
    // side.  The first display is the nearer one - 199 points away against the
    // 1199 points of the second one - so (-200, 400) becomes (-1, 400).
    expectEqual(OriginalCursorMovement.reachableTarget(outside, displays: twoScreens),
                CGPoint(x: -1, y: 400),
                "a point outside every display is one point of slack away from the nearest one")
}

// --- the pointer event of the reference ------------------------------------
do {
    let event = InputInjector.originalPointerEvent(to: CGPoint(x: 100, y: 200),
                                                   delta: CGPoint(x: 3.4, y: -2.6),
                                                   button: nil)
    expect(event != nil, "the pointer event is built")
    expect(event?.type == .mouseMoved, "a movement without a button is a mouse moved event")
    expectEqual(event?.getIntegerValueField(CGEventField(rawValue: 4)!), 3,
                "the delta of the first axis is rounded into field 4")
    expectEqual(event?.getIntegerValueField(CGEventField(rawValue: 5)!), -3,
                "and the delta of the second axis into field 5")
    expect(event?.location == CGPoint(x: 100, y: 200), "the event carries the target position")
    let drag = InputInjector.originalPointerEvent(to: CGPoint(x: 100, y: 200),
                                                  delta: CGPoint(x: 1, y: 1),
                                                  button: .left)
    expect(drag?.type == .leftMouseDragged, "a movement with the left button down drags")
}

// --- the strip at the top scrolls horizontally -----------------------------
do {
    expectEqual(TopScrollStripSettings.defaultSpeed, 1200,
                "the strip scrolls 1200 points for one surface length")
    expectEqual(TopScrollStripSettings.speedRange, 200.0...4000.0,
                "the settings offer the same range as the bands")

    func stripFrame(_ x: Double, _ y: Double) -> TouchFrame {
        TouchFrame(contacts: [TouchContact(horizontal: x, vertical: y, contactID: 1)], isPressed: false)
    }
    var settings = PointerSettings(speed: 1000, invertVertical: false)
    var strip = TopScrollStrip(speed: 1000)
    _ = strip.scroll(for: stripFrame(0.4, 0.9), at: 0, settings: settings)
    let moved = strip.scroll(for: stripFrame(0.42, 0.9), at: 0.015, settings: settings)
    expect(abs((moved ?? 0) - 0.02 * 1000) < 0.0001, "a horizontal movement scrolls horizontally")

    // A movement along the second axis scrolls nothing.
    var resting = TopScrollStrip(speed: 1000)
    _ = resting.scroll(for: stripFrame(0.4, 0.9), at: 0, settings: settings)
    expect(resting.scroll(for: stripFrame(0.4, 0.88), at: 0.015, settings: settings) == nil,
           "a vertical movement scrolls nothing")

    // The switch flips the direction.
    settings.edgeScrollInvert = true
    var inverted = TopScrollStrip(speed: 1000)
    _ = inverted.scroll(for: stripFrame(0.4, 0.9), at: 0, settings: settings)
    expect(abs((inverted.scroll(for: stripFrame(0.42, 0.9), at: 0.015, settings: settings) ?? 0) + 0.02 * 1000) < 0.0001,
           "the invert switch flips the direction")
    settings.edgeScrollInvert = false

    // The settings live on their own.
    let suite = "mac-sir.selftest.topscroll"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    expectEqual(TopScrollStripStorage.load(from: defaults), TopScrollStripSettings.defaults,
                "the strip falls back to the default")
    TopScrollStripStorage.save(TopScrollStripSettings(isEnabled: false, speed: 2500), to: defaults)
    let loaded = TopScrollStripStorage.load(from: defaults)
    expectEqual(loaded.isEnabled, false, "the switch round trips")
    expectEqual(loaded.speed, 2500, "the speed round trips")
    TopScrollStripStorage.save(TopScrollStripSettings(speed: 99), to: defaults)
    expectEqual(TopScrollStripStorage.load(from: defaults).clampedSpeed, 200, "a stored speed is clamped")
    let document = try? JSONEncoder().encode(MappingConfiguration(mappings: [:], pointer: PointerSettings.defaults))
    let documentText = document.map { String(decoding: $0, as: UTF8.self) } ?? ""
    expect(!documentText.contains("topScroll"), "the exported document does not carry the strip")
    defaults.removePersistentDomain(forName: suite)
}

do {
// --- adaptive pointer filter of the reference (C6) -------------------------
//
// The filter of the reference (AdaptivePointerFilter) is transcribed twice:
// once in RemoteCore as readable Swift and once below, as a second
// implementation that follows the reference branch by branch.  The two have
// to agree on every frame.

func expectNear(_ lhs: Double, _ rhs: Double, _ message: String, _ tolerance: Double = 1e-12) {
    expect(abs(lhs - rhs) <= tolerance, "\(message) (got \(lhs), expected \(rhs))")
}

// The three levels and the three static tables of the reference.
expectEqual(AdaptiveFilterResponse.smooth.rawValue, "smooth", "the first level is smooth")
expectEqual(AdaptiveFilterResponse.balanced.rawValue, "balanced", "the second level is balanced")
expectEqual(AdaptiveFilterResponse.responsive.rawValue, "responsive", "the third level is responsive")
expectEqual(AdaptiveFilterResponse.allCases.count, 3, "the original has three levels")
expectEqual(AdaptiveFilterResponse.smooth.divisor, 1.35, "smooth divides the speed by 1.35")
expectEqual(AdaptiveFilterResponse.balanced.divisor, 1.10, "balanced by 1.10")
expectEqual(AdaptiveFilterResponse.responsive.divisor, 0.78, "responsive by 0.78")
expectEqual(AdaptiveFilterResponse.smooth.blendStart, 0.10, "smooth starts at 0.10")
expectEqual(AdaptiveFilterResponse.balanced.blendStart, 0.16, "balanced at 0.16")
expectEqual(AdaptiveFilterResponse.responsive.blendStart, 0.28, "responsive at 0.28")
expectEqual(AdaptiveFilterResponse.smooth.blendEnd, 0.68, "smooth ends at 0.68")
expectEqual(AdaptiveFilterResponse.balanced.blendEnd, 0.88, "balanced at 0.88")
expectEqual(AdaptiveFilterResponse.responsive.blendEnd, 0.96, "responsive at 0.96")

// The defaults of the struct are the values of balanced, the level the
// original's touch handler starts on.
let filterDefaults = AdaptivePointerFilter()
expectEqual(filterDefaults.defaultJitterRadius, 0.001, "the default radius is the pointer deadzone")
expectEqual(filterDefaults.defaultBlendStart, 0.16, "a nil response starts at balanced's 0.16")
expectEqual(filterDefaults.defaultBlendEnd, 0.88, "a nil response ends at balanced's 0.88")
expectEqual(filterDefaults.defaultDivisor, 1.10, "a nil response divides by balanced's 1.10")
expectEqual(PointerStability.deadzoneBase, 0.001, "the base of the radius is the deadzone 0.001")
expectEqual(PointerStability.minimumRadius, 0.00005, "the radius never drops below 0.00005")
expectEqual(PointerStabilitySettings.defaults.response, .balanced, "the default level is balanced")
expect(!PointerStabilitySettings.defaults.isEnabled, "the filter is off by default")

// jitterRadius(base:normalizedPressure:)
expectNear(PointerStability.jitterRadius(base: 0.001, normalizedPressure: nil), 0.0014 * 2.2,
           "no pressure counts as 0: 1.35 + 0.85")
expectNear(PointerStability.jitterRadius(base: 0.001, normalizedPressure: 0), 0.0014 * 2.2,
           "zero pressure: the light term is 1")
expectNear(PointerStability.jitterRadius(base: 0.001, normalizedPressure: 0.18), 0.0014 * 1.35,
           "pressure 0.18: the light term is 0")
expectNear(PointerStability.jitterRadius(base: 0.001, normalizedPressure: 0.28), 0.0014 * 1.35,
           "pressure 0.28: both terms are 0")
expectNear(PointerStability.jitterRadius(base: 0.001, normalizedPressure: 0.49), 0.0014 * (1.35 + 2.05 * 0.5),
           "pressure 0.49: half of the heavy term")
expectNear(PointerStability.jitterRadius(base: 0.001, normalizedPressure: 0.70), 0.0014 * 3.4,
           "pressure 0.70: the full heavy term")
expectNear(PointerStability.jitterRadius(base: 0.001, normalizedPressure: 1), 0.0014 * 3.4,
           "pressure 1 is the full heavy term")
expectNear(PointerStability.jitterRadius(base: 0.001, normalizedPressure: 5), 0.0014 * 3.4,
           "a pressure above 1 is clamped")
expectNear(PointerStability.jitterRadius(base: 0.001, normalizedPressure: -3), 0.0014 * 2.2,
           "a pressure below 0 is clamped")
expectNear(PointerStability.jitterRadius(base: 0.0001, normalizedPressure: 0.28), 0.0014 * 1.35,
           "a base below 0.0014 is raised to it")
expectNear(PointerStability.jitterRadius(base: 0.01, normalizedPressure: 0.28), 0.01 * 1.35,
           "a base above 0.0014 is kept")
// The floor of 0.00005 can never bind: the base is at least 0.0014 and the
// factor at least 1.35.
expect(PointerStability.jitterRadius(base: 0, normalizedPressure: nil) > PointerStability.minimumRadius,
       "the 0.00005 floor is unreachable")

// A fresh filter reports the position and anchors itself.
var filter = AdaptivePointerFilter()
let anchored = filter.update(position: CGPoint(x: 0.5, y: 0.5), timestamp: 100,
                             jitterRadius: 0.003, response: .balanced, pressure: 0.3,
                             contactArea: nil, pressureRiseFreezeThreshold: 0.045)
expectEqual(anchored.x, 0.5, "the first frame is the position itself")
expectEqual(anchored.y, 0.5, "the first frame is the position itself (y)")

// A finger that does not move holds the pointer.
let resting = filter.update(position: CGPoint(x: 0.5, y: 0.5), timestamp: 100.01,
                            jitterRadius: 0.003, response: .balanced, pressure: 0.3,
                            contactArea: nil, pressureRiseFreezeThreshold: 0.045)
expectEqual(resting.x, 0.5, "a resting finger holds the pointer")
expectEqual(resting.y, 0.5, "a resting finger holds the pointer (y)")

// A movement of 0.02 in 10 ms: the speed is 2.0, the divisor of 1.10 puts the
// progress at 1 and the coefficient at 0.88; the share is 1 - 0.12^(120 * 0.01)
// and the ceiling of 0.96 wins because the speed is above the divisor.
let moved = filter.update(position: CGPoint(x: 0.52, y: 0.5), timestamp: 100.02,
                          jitterRadius: 0.003, response: .balanced, pressure: 0.3,
                          contactArea: nil, pressureRiseFreezeThreshold: 0.045)
expectNear(moved.x, 0.5 + 0.02 * 0.96, "a fast movement reaches the pointer almost unchanged")
expectEqual(moved.y, 0.5, "the other axis does not move")

// A contact that lands hard freezes the pointer for 45 ms.  The reference
// compares the pressure of two frames, so a frame has to carry a pressure
// before the next one can be measured against it.
var landing = AdaptivePointerFilter()
_ = landing.update(position: CGPoint(x: 0.5, y: 0.5), timestamp: 200, jitterRadius: 0.003,
                   response: .balanced, pressure: 0.1, contactArea: nil,
                   pressureRiseFreezeThreshold: 0.045)
_ = landing.update(position: CGPoint(x: 0.5, y: 0.5), timestamp: 200.005, jitterRadius: 0.003,
                   response: .balanced, pressure: 0.1, contactArea: nil,
                   pressureRiseFreezeThreshold: 0.045)
let held = landing.update(position: CGPoint(x: 0.52, y: 0.5), timestamp: 200.01, jitterRadius: 0.003,
                          response: .balanced, pressure: 0.2, contactArea: nil,
                          pressureRiseFreezeThreshold: 0.045)
expectEqual(held.x, 0.5, "a pressure jump of 0.1 freezes the pointer")
let released = landing.update(position: CGPoint(x: 0.54, y: 0.5), timestamp: 200.06, jitterRadius: 0.003,
                              response: .balanced, pressure: 0.2, contactArea: nil,
                              pressureRiseFreezeThreshold: 0.045)
expect(released.x > 0.5, "the freeze ends after 45 ms")

// A slow reversal right after a fast movement holds the pointer.
var reversal = AdaptivePointerFilter()
_ = reversal.update(position: CGPoint(x: 0.5, y: 0.5), timestamp: 300, jitterRadius: 0.003,
                    response: .balanced, pressure: 0.3, contactArea: nil,
                    pressureRiseFreezeThreshold: 0.045)
let forward = reversal.update(position: CGPoint(x: 0.55, y: 0.5), timestamp: 300.01, jitterRadius: 0.003,
                              response: .balanced, pressure: 0.3, contactArea: nil,
                              pressureRiseFreezeThreshold: 0.045)
let back = reversal.update(position: CGPoint(x: 0.549, y: 0.5), timestamp: 300.02, jitterRadius: 0.003,
                           response: .balanced, pressure: 0.3, contactArea: nil,
                           pressureRiseFreezeThreshold: 0.045)
expect(forward.x > 0.5, "the fast movement reaches the pointer")
expectEqual(back.x, forward.x, "a slow reversal holds the pointer where it was")

// The three levels order the share of a movement, and a nil response is
// balanced.
func stepShare(_ response: AdaptiveFilterResponse?) -> Double {
    var step = AdaptivePointerFilter()
    _ = step.update(position: CGPoint(x: 0.5, y: 0.5), timestamp: 400, jitterRadius: 0.003,
                    response: response, pressure: 0.3, contactArea: nil,
                    pressureRiseFreezeThreshold: 0.045)
    let out = step.update(position: CGPoint(x: 0.51, y: 0.5), timestamp: 400.01, jitterRadius: 0.003,
                          response: response, pressure: 0.3, contactArea: nil,
                          pressureRiseFreezeThreshold: 0.045)
    return out.x - 0.5
}
let smoothShare = stepShare(.smooth)
let balancedShare = stepShare(.balanced)
let responsiveShare = stepShare(.responsive)
expect(smoothShare < balancedShare, "smooth passes less than balanced")
expect(balancedShare < responsiveShare, "balanced passes less than responsive")
expectEqual(stepShare(nil), balancedShare, "a nil response is balanced")

// The interval is clamped into 1/240 ... 1/30 s.
func firstStep(interval: Double) -> Double {
    var step = AdaptivePointerFilter()
    _ = step.update(position: CGPoint(x: 0.5, y: 0.5), timestamp: 0, jitterRadius: 0.003,
                    response: .balanced, pressure: 0.3, contactArea: nil,
                    pressureRiseFreezeThreshold: 0.045)
    let out = step.update(position: CGPoint(x: 0.51, y: 0.5), timestamp: interval, jitterRadius: 0.003,
                          response: .balanced, pressure: 0.3, contactArea: nil,
                          pressureRiseFreezeThreshold: 0.045)
    return out.x - 0.5
}
expectEqual(firstStep(interval: 0.001), firstStep(interval: 1.0 / 240.0),
            "an interval below 1/240 s counts as 1/240 s")
expectEqual(firstStep(interval: 0.1), firstStep(interval: 1.0 / 30.0),
            "an interval above 1/30 s counts as 1/30 s")

// The filter of the reference, transcribed from AdaptivePointerFilter.update
// branch by branch.
//
// It is not meant to be readable: it exists so that the implementation in
// RemoteCore can be checked against a second reading of the same code.  The
// names are the offsets of the reference's struct and the flags keep its
// polarity, where true means "there is no previous value".
struct ReferenceFilter {

    var f00 = 0.0, f08 = 0.0
    var f10 = true
    var f18 = 0.0, f20 = 0.0
    var f28 = true
    var f30 = 0.0
    var f38 = true
    var f40 = 0.0005
    var f48 = 0.0, f50 = true
    var f58 = 0.0, f60 = true
    var f68 = 0.0, f70 = true
    var f78 = 0.0, f80 = true
    var f88 = 0.0, f90 = 0.0, f98 = true
    var fa0 = 0.0
    var fa8 = 0.0
    var fb0 = 0.001, fb8 = 0.16, fc0 = 0.88, fc8 = 1.10

    mutating func reset(_ position: CGPoint, _ timestamp: Double) {
        f00 = Double(position.x)
        f08 = Double(position.y)
        f10 = false
        f18 = f00
        f20 = f08
        f28 = false
        f30 = timestamp
        f38 = false
        f40 = 0.5 * fb0
        f48 = 0; f50 = true
        f58 = 0; f60 = true
        f68 = 0; f70 = true
        f78 = 0; f80 = true
        f88 = 0; f90 = 0; f98 = true
        fa8 = 0
    }

    mutating func update(_ position: CGPoint, _ timestamp: Double, _ jitterRadius: Double?,
                         _ response: Int?, _ pressure: Double?, _ contactArea: Double?,
                         _ riseThreshold: Double?) -> CGPoint {
        let d2 = Double(position.x)
        let d1 = Double(position.y)
        let x19 = f00
        let x28 = f08

        if f10 {
            f00 = d2; f08 = d1
            f10 = false
            f18 = d2; f20 = d1
            f28 = false
            f30 = timestamp
            f38 = false
            f40 = 0.5 * fb0
            f48 = 0; f50 = true
            f58 = 0; f60 = true
            f68 = 0; f70 = true
            f78 = 0; f80 = true
            f88 = x19; f90 = x28; f98 = true
            fa8 = 0
            return CGPoint(x: d2, y: d1)
        }

        // the interval
        let d10 = timestamp
        var d0 = f30
        if f38 { d0 = d10 }
        d0 = d10 - d0
        var d3 = 1.0 / 30.0
        if !(d0 > d3) { d3 = d0 }
        let d4 = 1.0 / 240.0
        var d14 = d3
        if d0 <= d4 { d14 = d4 }
        f30 = d10
        f38 = false

        // the movement
        var d9 = d2 - f18
        var d8 = d1 - f20
        if f28 { d9 = 0; d8 = 0 }
        let d11 = d2
        let d12 = d1
        let distance = hypot(d9, d8)
        f18 = d11
        f20 = d12
        f28 = false

        // the speed estimate
        let d1s = f40
        var d2s = d1s * 0.86
        let d3s = distance * 0.14
        d2s = d3s + d2s
        let d1t = d1s * 0.92
        f40 = distance < 0.006 ? d2s : d1t
        let d3u = f40

        // the radius and the pressure change
        var d6 = fb0
        if let jitterRadius { d6 = jitterRadius }
        let x8 = f48
        let w10 = (pressure == nil) || f50
        var d4p = 0.0
        if !w10 {
            var d1p = abs((pressure ?? 0) - x8)
            d1p = d1p * 3.5
            d4p = d1p
        }

        // the contact area change
        var d5c = 0.0
        if contactArea != nil, !f60 {
            let d2c = abs((contactArea ?? 0) - f58)
            var d1c = abs(f58)
            if d1c <= 0.01 { d1c = 0.01 }
            d1c = d2c / d1c
            d5c = d1c * 0.35
        }

        // the stores
        let d2v = x19
        let d1v = x28
        f48 = pressure ?? 0
        f50 = pressure == nil
        f58 = contactArea ?? 0
        f60 = contactArea == nil

        // the rise freeze
        var w9 = riseThreshold == nil
        if !w9 { w9 = w10 } else { w9 = true }
        if !w9 {
            let d7 = riseThreshold ?? 0
            let d16 = (pressure ?? 0) - x8
            if !(d16 < d7) {
                f68 = d10 + 0.045
                f70 = false
            }
        }

        // hold while the rise freeze runs
        if !f70, d10 < f68 { return CGPoint(x: d2v, y: d1v) }

        // the radius of this frame
        let d13 = max(d6, 0.00005)
        f68 = 0
        f70 = true
        let d6w = 1.0
        var d7w = 1.0
        if pressure != nil {
            var d7x = pressure ?? 0
            d7x = d7x + (-0.02)
            d7x = d7x / 0.2
            var d17 = d6w
            if !(d7x > d6w) { d17 = d7x }
            d17 = d6w - d17
            d17 = d17 * 0.65
            let d16y = d17 + d6w
            if d7x <= 0.0 { d7x = 1.65 } else { d7x = d16y }
            d7w = d7x
        }
        let d4z = d4p + d5c
        var d12i = d4z
        if d4z > d6w { d12i = d6w }
        var d4y = d12i * 1.8
        d4y = d4y + d7w
        d4y = d13 * d4y
        let d5y = d12i + 2.2
        var d3y = d3u * d5y
        if !(d4y <= d3y) { d3y = d4y }
        let d4x = d13 * 4.0
        var d6x = d3y
        if d3y > 0.0048 { d6x = 0.0048 }
        var d3x = d3y
        if d4x < d3y { d3x = d4x }
        var d19 = d3x
        if !(d4x >= 0.0048) { d19 = d6x }
        let d7s = distance / d14

        let d17s = fa0
        let d16s = fc8
        let d18 = d16s * 0.8
        var d15 = 0.0
        if f98 {
            // no previous delta
            var d3a = d13 * 0.16
            let d4a = 0.00008
            if d3a >= d4a {
                if !(d3a > distance) {
                    if !(d12i >= 0.8) { d15 = d14 + fa8 }
                }
            } else {
                d3a = d4a
                if distance >= d3a {
                    if !(d12i >= 0.8) { d15 = d14 + fa8 }
                }
            }
        } else {
            // the previous delta
            let d4b = f88
            let d3b = f90
            let d14b = d8 * d3b + d9 * d4b
            if !(d18 > d17s), !(d14b >= 0.0), !(d7s >= d16s * 0.35) {
                f88 = d9; f90 = d8; f98 = false
                fa0 = d7s
                return CGPoint(x: d2v, y: d1v)
            }
            let d1m = hypot(d4b, d3b)
            if distance > 0, d1m > 0 {
                let d2m = distance * d1m
                var d1n = d13 * 0.16
                let d4n = 0.00008
                let d3n = d14b / d2m
                if d1n >= d4n {
                    if !(d1n > distance) {
                        if !(d12i >= 0.8), d3n >= 0.65 { d15 = d14 + fa8 }
                    }
                } else {
                    d1n = d4n
                    if distance >= d1n {
                        if !(d12i >= 0.8), d3n >= 0.65 { d15 = d14 + fa8 }
                    }
                }
            }
        }

        f88 = d9; f90 = d8; f98 = false
        fa0 = d7s
        fa8 = d15

        // the hold timer
        var holdThreshold = 0.0
        if d15 >= 0.0125 {
            f78 = d10 + 0.14
            f80 = false
        } else {
            let d3g = d19 * 1.5
            if d3g < distance {
                f78 = d10 + 0.14
                f80 = false
            } else if f80 {
                return CGPoint(x: d2v, y: d1v)
            }
        }
        if d15 >= 0.0125 {
            var d5t = d19 * 0.08
            if d5t >= 0.00005 {
                if d5t >= distance { return CGPoint(x: d2v, y: d1v) }
            } else {
                d5t = 0.00005
                if distance <= d5t { return CGPoint(x: d2v, y: d1v) }
            }
            holdThreshold = d5t
            if d10 < f78 {
                f78 = d10 + 0.12
                f80 = false
            }
        } else {
            if d10 >= f78 { return CGPoint(x: d2v, y: d1v) }
            var d5g = d19 * 0.28
            if d5g >= 0.00012 {
                if d5g >= distance { return CGPoint(x: d2v, y: d1v) }
            } else {
                d5g = 0.00012
                if distance <= d5g { return CGPoint(x: d2v, y: d1v) }
            }
            holdThreshold = d5g
            f78 = d10 + 0.12
            f80 = false
        }

        // the share of the movement
        let d3b2 = d14
        var d16b2 = fc8
        if let response, response != 3 {
            d16b2 = [1.35, 1.10, 0.78][response]
        }
        let d0c = d7s / d16b2
        var d1c2 = 1.0
        if !(d0c > d1c2) { d1c2 = d0c }
        var d0d = d1c2
        if d0c <= 0.0 { d0d = 0.0 }
        var d1d = fb8
        var d14d = fc0
        if let response, response != 3 {
            d1d = [0.10, 0.16, 0.28][response]
            d14d = [0.68, 0.88, 0.96][response]
        }
        let d2e = d14d - d1d
        var d0e = d0d * d2e
        d0e = d1d + d0e
        let d1e = d1d * 0.65
        var d2f = d12i * (-0.48)
        d2f = d2f + 1.0
        d0e = d2f * d0e
        if !(d1e <= d0e) { d0e = d1e }
        d0e = 1.0 - d0e
        let d1f = d3b2 * 120.0
        let d13b = d7s
        let d11b = d16b2
        let d0pow = pow(d0e, d1f)
        let d1g = 1.0 - d0pow
        let d2h = d14d * 0.85
        var d1h = d1g
        if d1g <= d2h, d15 >= 0.0125 { d1h = d2h }
        let d10b = d2v
        let d0i = d1v
        let d3i = d9 + d10b
        let d4i = d8 + d0i
        let d2i = d11b * 0.35
        var d5i = 0.84
        if !(d1h <= d5i) { d5i = d1h }
        var d2j = d5i
        if d13b >= d2i { d2j = d1h }
        if d18 > d17s { d2j = d1h }
        var d5k = d12i * (-0.42)
        d5k = d5k + 1.0
        d5k = d5k * 0.96
        var d1k = d1h
        if d1h <= d5k { d1k = d5k }
        var d2k = d2j
        if !(d11b > d13b) { d2k = d1k }
        var d1l = d3i - d10b
        d1l = d1l * d2k
        d1l = d1l + d10b
        var d3l = d4i - d0i
        d3l = d3l * d2k
        d3l = d3l + d0i

        // the output may never run against the input
        if holdThreshold < distance {
            let d2r = d3l - d0i
            let d4r = d1l - d10b
            let d2q = d9 * d4r + d8 * d2r
            if d2q < 0.0 {
                d1l = d10b
                d3l = d0i
            }
        }

        f00 = d1l
        f08 = d3l
        f10 = false
        return CGPoint(x: d1l, y: d3l)
    }
}

// The two implementations have to agree on a long pseudo random gesture,
// with every response level, a nil response, a contact area and a reset.
var readable = AdaptivePointerFilter()
var transcribed = ReferenceFilter()
var walk = CGPoint(x: 0.5, y: 0.5)
var walkTime = 0.0
var agreement = true
var firstDifference = ""
var generator: UInt64 = 0x1962_0266
func randomUnit() -> Double {
    generator = generator &* 6364136223846793005 &+ 1442695040888963407
    return Double((generator >> 33) % 1_000_000) / 1_000_000.0
}
for index in 0..<1500 {
    let stepX = (randomUnit() - 0.5) * 0.04
    let stepY = (randomUnit() - 0.5) * 0.04
    walk = CGPoint(x: min(max(walk.x + stepX, 0.02), 0.98),
                   y: min(max(walk.y + stepY, 0.02), 0.98))
    walkTime += 0.002 + randomUnit() * 0.02
    let pressure = 0.05 + randomUnit() * 0.9
    let area: Double? = index % 7 == 0 ? 0.2 + randomUnit() * 0.3 : nil
    let level = index % 4
    let response: AdaptiveFilterResponse? = level == 3 ? nil : AdaptiveFilterResponse.allCases[level]
    let radius = PointerStability.jitterRadius(normalizedPressure: pressure)
    if index % 250 == 249 {
        readable.reset(at: walk, timestamp: walkTime)
        transcribed.reset(walk, walkTime)
        continue
    }
    let fromReadable = readable.update(position: walk, timestamp: walkTime, jitterRadius: radius,
                                       response: response, pressure: pressure, contactArea: area,
                                       pressureRiseFreezeThreshold: 0.045)
    let fromTranscribed = transcribed.update(walk, walkTime, radius,
                                             response.flatMap { AdaptiveFilterResponse.allCases.firstIndex(of: $0) },
                                             pressure, area, 0.045)
    if abs(fromReadable.x - fromTranscribed.x) > 1e-12
        || abs(fromReadable.y - fromTranscribed.y) > 1e-12 {
        agreement = false
        if firstDifference.isEmpty {
            firstDifference = "frame \(index): \(fromReadable) against \(fromTranscribed)"
        }
    }
}
expect(agreement, "the readable filter and the transcription agree on 1500 frames \(firstDifference)")

// The same comparison on a slow gesture with a steady finger.  The walk above
// moves far more than the thresholds of the filter in every frame and changes
// the pressure on every frame, so the instability is almost always 1 and the
// jitter radius comes from the radius term: a constant that is a little off
// (0.85 where the reference has 0.86 in the speed estimate) changes no branch
// there and the comparison stays green.  Here the steps sit inside the hold
// thresholds and the pressure stays put inside a segment, so the speed
// estimate is the term that decides whether a frame is held.
var fineReadable = AdaptivePointerFilter()
var fineTranscribed = ReferenceFilter()
var fineWalk = CGPoint(x: 0.5, y: 0.5)
var fineTime = 0.0
var fineAgreement = true
var fineDifference = ""
var segmentPressure = 0.3
for index in 0..<6000 {
    if index % 150 == 0 { segmentPressure = 0.25 + randomUnit() * 0.5 }
    // A landing finger every now and then: the rise freeze has to fire.
    let pressure = index % 311 == 0 ? segmentPressure + 0.12 : segmentPressure
    let scale = index % 40 == 0 ? 0 : 0.0001 + randomUnit() * 0.0009
    let stepX = (randomUnit() - 0.5) * scale
    let stepY = (randomUnit() - 0.5) * scale
    fineWalk = CGPoint(x: min(max(fineWalk.x + stepX, 0.02), 0.98),
                       y: min(max(fineWalk.y + stepY, 0.02), 0.98))
    fineTime += 0.004 + randomUnit() * 0.012
    let level = index % 4
    let response: AdaptiveFilterResponse? = level == 3 ? nil : AdaptiveFilterResponse.allCases[level]
    let radius = PointerStability.jitterRadius(normalizedPressure: pressure)
    if index % 500 == 499 {
        fineReadable.reset(at: fineWalk, timestamp: fineTime)
        fineTranscribed.reset(fineWalk, fineTime)
        continue
    }
    let fromReadable = fineReadable.update(position: fineWalk, timestamp: fineTime, jitterRadius: radius,
                                           response: response, pressure: pressure, contactArea: nil,
                                           pressureRiseFreezeThreshold: 0.045)
    let fromTranscribed = fineTranscribed.update(fineWalk, fineTime, radius,
                                                 response.flatMap { AdaptiveFilterResponse.allCases.firstIndex(of: $0) },
                                                 pressure, nil, 0.045)
    if abs(fromReadable.x - fromTranscribed.x) > 1e-12
        || abs(fromReadable.y - fromTranscribed.y) > 1e-12 {
        fineAgreement = false
        if fineDifference.isEmpty {
            fineDifference = "frame \(index): \(fromReadable) against \(fromTranscribed)"
        }
    }
}
expect(fineAgreement, "the two agree on 6000 slow frames of a steady finger as well \(fineDifference)")

// The output never runs against the movement that produced it, and it never
// travels further than the movement itself.
var invariants = AdaptivePointerFilter()
var lastOutput = CGPoint(x: 0.5, y: 0.5)
var lastRaw = CGPoint(x: 0.5, y: 0.5)
var invariantTime = 0.0
var neverReversed = true
var neverOvershoots = true
var holdsAreExact = true
for index in 0..<600 {
    let stepX = (randomUnit() - 0.5) * 0.03
    let stepY = (randomUnit() - 0.5) * 0.03
    let position = CGPoint(x: min(max(lastRaw.x + stepX, 0.02), 0.98),
                           y: min(max(lastRaw.y + stepY, 0.02), 0.98))
    invariantTime += 0.002 + randomUnit() * 0.02
    let pressure = 0.05 + randomUnit() * 0.9
    let output = invariants.update(position: position, timestamp: invariantTime,
                                   jitterRadius: PointerStability.jitterRadius(normalizedPressure: pressure),
                                   response: AdaptiveFilterResponse.allCases[index % 3],
                                   pressure: pressure, contactArea: nil,
                                   pressureRiseFreezeThreshold: 0.045)
    let inputX = position.x - lastRaw.x
    let inputY = position.y - lastRaw.y
    let movedX = output.x - lastOutput.x
    let movedY = output.y - lastOutput.y
    if movedX * inputX + movedY * inputY < -1e-12 { neverReversed = false }
    if abs(movedX) > abs(inputX) + 1e-12 || abs(movedY) > abs(inputY) + 1e-12 { neverOvershoots = false }
    if movedX == 0 && movedY == 0 && output != lastOutput { holdsAreExact = false }
    lastOutput = output
    lastRaw = position
}
expect(neverReversed, "the output never runs against the movement of the frame")
expect(neverOvershoots, "the output never travels further than the movement")
expect(holdsAreExact, "a hold leaves the position exactly where it was")

// The settings are stored on their own and never reach the pointer settings
// or the exported document.
let stabilitySuite = "mac-sir.selftest.stability"
let stabilityDefaults = UserDefaults(suiteName: stabilitySuite)!
stabilityDefaults.removePersistentDomain(forName: stabilitySuite)
expectEqual(PointerStabilitySettingsStorage.load(from: stabilityDefaults), PointerStabilitySettings.defaults,
            "a fresh domain holds the defaults")
PointerStabilitySettingsStorage.save(PointerStabilitySettings(isEnabled: true, response: .responsive),
                                    to: stabilityDefaults)
let loadedStability = PointerStabilitySettingsStorage.load(from: stabilityDefaults)
expect(loadedStability.isEnabled, "the store writes what it publishes")
expectEqual(loadedStability.response, .responsive, "the level survives a round trip")
stabilityDefaults.set("nonsense", forKey: PointerStabilitySettingsStorage.responseKey)
expectEqual(PointerStabilitySettingsStorage.load(from: stabilityDefaults).response, .balanced,
            "an unknown level falls back to balanced")
expectEqual(PointerSettingsStorage.load(from: stabilityDefaults), PointerSettings.defaults,
            "saving the filter settings leaves the pointer settings alone")
let stabilityDocument = try? JSONEncoder().encode(MappingConfiguration(mappings: [:], pointer: PointerSettings.defaults))
let stabilityText = stabilityDocument.map { String(decoding: $0, as: UTF8.self) } ?? ""
expect(!stabilityText.contains("adaptiveFilter"), "the exported document does not carry the filter settings")
stabilityDefaults.removePersistentDomain(forName: stabilitySuite)

}

do {
// --- mapped mouse buttons: the click count (B6) --------------------------
//
// The reference counts the presses of a remote button that is mapped to a
// mouse button, so a second
// press inside half a second and ten points is posted with a click state of
// 2 and the system sees a double click.

expectEqual(MappedClickSequence.window, 0.5, "a sequence survives half a second")
expectEqual(MappedClickSequence.maximumDistance, 10, "a sequence survives ten points")

// The first press starts the sequence and anchors it.
var sequence = MappedClickSequence()
let first = sequence.nextClick(at: CGPoint(x: 100, y: 200), timestamp: 10)
expectEqual(first.clickCount, 1, "the first press is a single click")
expectEqual(first.anchor, CGPoint(x: 100, y: 200), "the first press anchors the sequence")

// A second press right after it continues the sequence and clicks the anchor.
let second = sequence.nextClick(at: CGPoint(x: 103, y: 201), timestamp: 10.1)
expectEqual(second.clickCount, 2, "a second press inside the window is a double click")
expectEqual(second.anchor, CGPoint(x: 100, y: 200), "the second click lands on the anchor")

// And a third one.
let third = sequence.nextClick(at: CGPoint(x: 100, y: 200), timestamp: 10.2)
expectEqual(third.clickCount, 3, "a third press inside the window is a triple click")

// Both boundaries are inclusive: exactly half a second and exactly ten points
// still continue the sequence.
var boundary = MappedClickSequence()
_ = boundary.nextClick(at: CGPoint(x: 0, y: 0), timestamp: 0)
let atWindow = boundary.nextClick(at: CGPoint(x: 0, y: 0), timestamp: 0.5)
expectEqual(atWindow.clickCount, 2, "a pause of exactly half a second continues")
var distance = MappedClickSequence()
_ = distance.nextClick(at: CGPoint(x: 0, y: 0), timestamp: 0)
let atDistance = distance.nextClick(at: CGPoint(x: 6, y: 8), timestamp: 0.1)
expectEqual(atDistance.clickCount, 2, "ten points apart continues (6 and 8 make 10)")

// A pause longer than the window starts over, and the anchor moves with it.
var late = MappedClickSequence()
_ = late.nextClick(at: CGPoint(x: 10, y: 10), timestamp: 0)
let afterPause = late.nextClick(at: CGPoint(x: 12, y: 12), timestamp: 0.51)
expectEqual(afterPause.clickCount, 1, "a pause longer than half a second starts over")
expectEqual(afterPause.anchor, CGPoint(x: 12, y: 12), "the new sequence anchors on its first press")

// A pointer that moved further than ten points starts over as well.
var far = MappedClickSequence()
_ = far.nextClick(at: CGPoint(x: 0, y: 0), timestamp: 0)
let afterMove = far.nextClick(at: CGPoint(x: 11, y: 0), timestamp: 0.1)
expectEqual(afterMove.clickCount, 1, "more than ten points apart starts over")
expectEqual(afterMove.anchor, CGPoint(x: 11, y: 0), "and anchors on the new press")

// A reset forgets the sequence.
var reset = MappedClickSequence()
_ = reset.nextClick(at: CGPoint(x: 0, y: 0), timestamp: 0)
_ = reset.nextClick(at: CGPoint(x: 1, y: 1), timestamp: 0.1)
reset.reset()
let afterReset = reset.nextClick(at: CGPoint(x: 2, y: 2), timestamp: 0.2)
expectEqual(afterReset.clickCount, 1, "a reset starts over")

// The click state of an event is what the system reads for a double click.
if let double = InputInjector.mouseEvent(.left, pressed: true,
                                         at: CGPoint(x: 10, y: 10), clickCount: 2) {
    expectEqual(double.getIntegerValueField(.mouseEventClickState), 2,
                "the second press carries a click state of 2")
} else {
    expect(false, "a double click event can be created")
}
if let single = InputInjector.mouseEvent(.left, pressed: true,
                                         at: CGPoint(x: 10, y: 10)) {
    expectEqual(single.getIntegerValueField(.mouseEventClickState), 1,
                "a press without a count carries a click state of 1")
} else {
    expect(false, "a single click event can be created")
}
}

do {
// --- the connection island (F11) ----------------------------------------
//
// The reference shows an island when a remote connects and folds it away
// after 5.2 seconds; the glass look and the notch aware geometry are not
// reproduced, so only the behaviour and this app's own layout are checked.

expectEqual(ConnectionIslandLayout.dismissal, 5.2, "the island folds away after 5.2 seconds")
expectEqual(ConnectionIslandLayout.size, CGSize(width: 320, height: 56), "the island has its own size")

// A 1600 x 1000 screen with a 24 point menu bar: centred, below the bar.
let islandFrame = ConnectionIslandLayout.frame(for: CGRect(x: 0, y: 0, width: 1600, height: 1000),
                                              statusBarThickness: 24)
expectEqual(islandFrame.width, 320, "the island keeps its width on a wide screen")
expectEqual(islandFrame.height, 56, "the island keeps its height")
expectEqual(islandFrame.minX, 640, "the island is centred horizontally")
expectEqual(islandFrame.maxY, 1000 - 24 - 8, "the island hangs below the menu bar")

// A screen that starts at another origin keeps the island on it.
let secondScreen = ConnectionIslandLayout.frame(for: CGRect(x: 1600, y: 0, width: 1280, height: 800),
                                                statusBarThickness: 24)
expectEqual(secondScreen.minX, 1600 + 480, "the island is centred on the second screen")
expectEqual(secondScreen.maxY, 800 - 24 - 8, "and hangs below its menu bar")

// A screen narrower than the island clamps it.
let narrow = ConnectionIslandLayout.frame(for: CGRect(x: 0, y: 0, width: 200, height: 100),
                                          statusBarThickness: 0)
expectEqual(narrow.width, 200, "a narrow screen clamps the width")
expect(narrow.minX >= 0 && narrow.maxX <= 200, "the island stays on a narrow screen")

// A screen shorter than the island keeps it inside.
let short = ConnectionIslandLayout.frame(for: CGRect(x: 0, y: 0, width: 1000, height: 40),
                                         statusBarThickness: 24)
expect(short.minY >= 0, "a short screen keeps the island inside")

// The settings are stored on their own and never reach the pointer settings
// or the exported document.
let islandSuite = "mac-sir.selftest.island"
let islandDefaults = UserDefaults(suiteName: islandSuite)!
islandDefaults.removePersistentDomain(forName: islandSuite)
expect(!ConnectionIslandSettingsStorage.load(from: islandDefaults).isEnabled, "the island is off by default")
ConnectionIslandSettingsStorage.save(ConnectionIslandSettings(isEnabled: true), to: islandDefaults)
expect(ConnectionIslandSettingsStorage.load(from: islandDefaults).isEnabled, "the store writes what it publishes")
expectEqual(PointerSettingsStorage.load(from: islandDefaults), PointerSettings.defaults,
            "saving the island settings leaves the pointer settings alone")
let islandDocument = try? JSONEncoder().encode(MappingConfiguration(mappings: [:], pointer: PointerSettings.defaults))
let islandText = islandDocument.map { String(decoding: $0, as: UTF8.self) } ?? ""
expect(!islandText.contains("connectionIsland"), "the exported document does not carry the island settings")
islandDefaults.removePersistentDomain(forName: islandSuite)
}

// --- remote keep awake (the reference's remote-a1962-keep-awake-enabled) ----
expectEqual(RemoteSensorKeepAwakePolicy.serviceClass, "AppleEmbeddedBluetoothSensors",
            "the sensor service is the class the original matches")
expectEqual(RemoteSensorKeepAwakePolicy.propertyName, "InertialSensorState",
            "the property is the one the original writes")
expectEqual(RemoteSensorKeepAwakePolicy.value(on: true), "on", "the sensor is switched on with the string on")
expectEqual(RemoteSensorKeepAwakePolicy.value(on: false), "off", "and switched off with the string off")
expectEqual(RemoteSensorKeepAwakePolicy.appleVendorID, 76, "the vendor id is Apple's")
expectEqual(RemoteSensorKeepAwakePolicy.supportedProductID, 0x026D, "only the second generation A1962 is kept awake")
expectEqual(RemoteSensorKeepAwakePolicy.recoveryDelays, [0.5, 1.0, 2.0, 4.0, 8.0],
            "the retries wait 0.5 / 1 / 2 / 4 / 8 seconds")
expectEqual(RemoteSensorKeepAwakePolicy.noDevice, IOReturn(bitPattern: 0xe00002c0),
            "no service at all is kIOReturnNoDevice")
expectEqual(RemoteSensorKeepAwakePolicy.ambiguous, IOReturn(bitPattern: 0xe00002c5),
            "more than one service is the code the original returns")

// The gate of updateA1962KeepAwake.
expect(RemoteSensorKeepAwakePolicy.isRequested(settingEnabled: true, hasStopped: false,
                                               connectedProductIDs: [0x026D], screenIsAwake: true),
       "a connected second generation remote with the switch on keeps the sensor awake")
expect(!RemoteSensorKeepAwakePolicy.isRequested(settingEnabled: false, hasStopped: false,
                                                connectedProductIDs: [0x026D], screenIsAwake: true),
       "the switch decides")
expect(!RemoteSensorKeepAwakePolicy.isRequested(settingEnabled: true, hasStopped: true,
                                                connectedProductIDs: [0x026D], screenIsAwake: true),
       "a stopped app does not touch the registry")
expect(!RemoteSensorKeepAwakePolicy.isRequested(settingEnabled: true, hasStopped: false,
                                                connectedProductIDs: [0x0266], screenIsAwake: true),
       "the first generation is not kept awake")
expect(!RemoteSensorKeepAwakePolicy.isRequested(settingEnabled: true, hasStopped: false,
                                                connectedProductIDs: [], screenIsAwake: true),
       "without a remote there is nothing to keep awake")
expect(!RemoteSensorKeepAwakePolicy.isRequested(settingEnabled: true, hasStopped: false,
                                                connectedProductIDs: [0x026D], screenIsAwake: false),
       "a sleeping screen suspends the sensor")

// Exactly one service is written to.
expectEqual(RemoteSensorKeepAwakePolicy.selectService([(76, 0x026D)]), .one(0), "the only A1962 service is the one")
expectEqual(RemoteSensorKeepAwakePolicy.selectService([(76, 0x0266)]), .none, "another product is not one")
expectEqual(RemoteSensorKeepAwakePolicy.selectService([(1234, 0x026D)]), .none, "another vendor is not one")
expectEqual(RemoteSensorKeepAwakePolicy.selectService([]), .none, "no service at all")
expectEqual(RemoteSensorKeepAwakePolicy.selectService([(76, 0x026D), (76, 0x026D)]), .several(2),
            "two A1962 services are ambiguous")
expectEqual(RemoteSensorKeepAwakePolicy.selectService([(76, 0x0266), (76, 0x026D)]), .one(1),
            "the services of other products do not count")
expectEqual(RemoteSensorKeepAwakePolicy.result(for: .none), RemoteSensorKeepAwakePolicy.noDevice,
            "no service returns kIOReturnNoDevice")
expectEqual(RemoteSensorKeepAwakePolicy.result(for: .several(2)), RemoteSensorKeepAwakePolicy.ambiguous,
            "several services return the original's code")
expect(RemoteSensorKeepAwakePolicy.result(for: .one(0)) == nil, "one service is a write")

// The controller writes once, reports the write and retries only a failed write.
var keepAwakeWrites: [Bool] = []
var keepAwakeResults: [IOReturn] = []
var keepAwakeScheduled: [(delay: Double, work: () -> Void)] = []
var keepAwakeWritten: [Bool] = []
let keepAwakeController = RemoteSensorKeepAwakeController(
    writer: { on in
        keepAwakeWrites.append(on)
        return keepAwakeResults.isEmpty ? kIOReturnSuccess : keepAwakeResults.removeFirst()
    },
    scheduler: { delay, work in keepAwakeScheduled.append((delay, work)) }
)
keepAwakeController.onStateWritten = { keepAwakeWritten.append($0) }

keepAwakeController.apply(true)
expectEqual(keepAwakeWrites, [true], "turning it on writes once")
expect(keepAwakeController.isActive, "a successful write is active")
expectEqual(keepAwakeWritten, [true], "and is reported, so the touch source can register again")
expectEqual(keepAwakeScheduled.count, 0,
            "a successful write is not retried: it already made the driver reconfigure")

keepAwakeController.apply(false)
expectEqual(keepAwakeWrites, [true, false], "turning it off writes off, because it owns the sensor")
expectEqual(keepAwakeWritten, [true, false], "and is reported too")
expect(!keepAwakeController.isActive, "and the sensor is not active any more")

// A failed write is retried with the reference's delays.
keepAwakeWrites.removeAll()
keepAwakeWritten.removeAll()
keepAwakeResults = [RemoteSensorKeepAwakePolicy.noDevice]
keepAwakeController.apply(true)
expectEqual(keepAwakeWrites, [true], "a failed write still wrote once")
expect(!keepAwakeController.isActive, "and is not active")
expectEqual(keepAwakeWritten, [], "a failed write is not reported")
expectEqual(keepAwakeScheduled.count, 1, "the first retry is scheduled")
expectEqual(keepAwakeScheduled.first?.delay, 0.5, "and waits half a second")
var keepAwakeDelays: [Double] = []
while !keepAwakeScheduled.isEmpty {
    let next = keepAwakeScheduled.removeFirst()
    keepAwakeDelays.append(next.delay)
    next.work()
}
expectEqual(keepAwakeDelays, [0.5, 1.0, 2.0, 4.0, 8.0], "five retries with the original's delays")
expectEqual(keepAwakeWrites.count, 6, "one write and five retries")
expectEqual(keepAwakeScheduled.count, 0, "and no sixth retry")
expect(keepAwakeController.isActive, "the retries succeeded")

// A newer round makes the pending retry of an older one stale.
keepAwakeWrites.removeAll()
keepAwakeResults = [RemoteSensorKeepAwakePolicy.noDevice]
keepAwakeController.apply(true)
expectEqual(keepAwakeScheduled.count, 1, "a new round schedules again")
keepAwakeController.apply(false)
expectEqual(keepAwakeWrites, [true], "turning it off writes nothing: it never owned the sensor")
let staleKeepAwakeRetry = keepAwakeScheduled.removeFirst()
staleKeepAwakeRetry.work()
expectEqual(keepAwakeWrites, [true], "the stale retry does not write")

// A sensor this app never turned on is left alone.
keepAwakeWrites.removeAll()
let foreignKeepAwakeController = RemoteSensorKeepAwakeController(
    writer: { on in keepAwakeWrites.append(on); return kIOReturnSuccess },
    scheduler: { _, _ in }
)
foreignKeepAwakeController.apply(false)
expectEqual(keepAwakeWrites, [], "nothing is written when the sensor was never turned on")

// The settings live on their own and never reach the exported document.
let keepAwakeSuite = "mac-sir.selftest.remotekeepawake"
let keepAwakeDefaults = UserDefaults(suiteName: keepAwakeSuite)!
expectEqual(RemoteKeepAwakeSettingsStorage.load(from: keepAwakeDefaults), RemoteKeepAwakeSettings.defaults,
            "the remote keep awake is off by default")
RemoteKeepAwakeSettingsStorage.save(RemoteKeepAwakeSettings(isEnabled: true), to: keepAwakeDefaults)
expect(RemoteKeepAwakeSettingsStorage.load(from: keepAwakeDefaults).isEnabled, "the setting round trips")
expectEqual(PointerSettingsStorage.load(from: keepAwakeDefaults), PointerSettings.defaults,
            "saving it leaves the pointer settings alone")
let keepAwakeDocument = try? JSONEncoder().encode(MappingConfiguration(mappings: [:], pointer: PointerSettings.defaults))
let keepAwakeText = keepAwakeDocument.map { String(decoding: $0, as: UTF8.self) } ?? ""
expect(!keepAwakeText.contains("remoteKeepAwake"), "the exported document does not carry the remote keep awake")
keepAwakeDefaults.removePersistentDomain(forName: keepAwakeSuite)
// --- remote keep alive: the ping that holds the Bluetooth link --------------
expectEqual(RemoteKeepAlivePolicy.interval, 30, "the remote is written to every half minute")
expect(RemoteKeepAlivePolicy.isRequested(settingEnabled: true, hasStopped: false,
                                         connectedProductIDs: [0x026D], screenIsAwake: true),
       "a connected second generation remote with the switch on is kept awake")
expect(!RemoteKeepAlivePolicy.isRequested(settingEnabled: false, hasStopped: false,
                                          connectedProductIDs: [0x026D], screenIsAwake: true),
       "the switch decides")
expect(!RemoteKeepAlivePolicy.isRequested(settingEnabled: true, hasStopped: true,
                                          connectedProductIDs: [0x026D], screenIsAwake: true),
       "a stopped app does not ping")
expect(!RemoteKeepAlivePolicy.isRequested(settingEnabled: true, hasStopped: false,
                                          connectedProductIDs: [0x0266], screenIsAwake: true),
       "the first generation is not kept awake")
expect(!RemoteKeepAlivePolicy.isRequested(settingEnabled: true, hasStopped: false,
                                          connectedProductIDs: [], screenIsAwake: true),
       "without a remote there is nothing to keep awake")
expect(!RemoteKeepAlivePolicy.isRequested(settingEnabled: true, hasStopped: false,
                                          connectedProductIDs: [0x026D], screenIsAwake: false),
       "a sleeping screen lets the remote sleep")

var pingWrites = 0
var pingScheduled: [(delay: Double, work: () -> Void)] = []
let pingController = RemoteKeepAliveController(
    writer: { pingWrites += 1 },
    scheduler: { delay, work in pingScheduled.append((delay, work)) }
)
expect(!pingController.isRunning, "nothing runs before the start")
pingController.start()
expect(pingController.isRunning, "the start arms the keep alive")
expectEqual(pingScheduled.count, 1, "and schedules the first ping")
expectEqual(pingScheduled.first?.delay, 30, "half a minute later")
expectEqual(pingWrites, 0, "nothing is written before the first ping")
pingScheduled.removeFirst().work()
expectEqual(pingWrites, 1, "the ping writes once")
expectEqual(pingScheduled.count, 1, "and schedules the next one")
expectEqual(pingController.pingCount, 1, "the ping is counted")

// A stop makes a pending ping a no-op.
pingController.stop()
expect(!pingController.isRunning, "the stop disarms it")
let stalePing = pingScheduled.removeFirst()
stalePing.work()
expectEqual(pingWrites, 1, "the pending ping of a stopped round does not write")
expectEqual(pingScheduled.count, 0, "and does not reschedule")

// A restart replaces the round and counts from zero.
pingController.start()
expectEqual(pingScheduled.count, 1, "a new round schedules again")
expectEqual(pingController.pingCount, 0, "and counts from zero")



// --- touch hold: a resting finger is a right click ---------------------------
expectEqual(TouchHoldSettings.defaults.holdDuration, 1.5, "a finger has to rest for a second and a half")
expectEqual(TouchHoldDetector.Configuration().maximumTravel, 0.03,
            "and may not drift more than 3% of the surface")

func holdFrame(_ horizontal: Double, _ vertical: Double, pressed: Bool = false, contacts: Int = 1) -> TouchFrame {
    TouchFrame(contacts: (1...contacts).map { TouchContact(horizontal: horizontal, vertical: vertical, contactID: UInt32($0)) },
               isPressed: pressed)
}

var holdDetector = TouchHoldDetector()
var holdFired = false
var holdTime = 0.0
while holdTime <= 1.2 {
    if holdDetector.feed(holdFrame(0.5, 0.5), at: holdTime) { holdFired = true }
    holdTime += 0.0125
}
expect(holdFired, "a finger that rests for a second without pressing fires")
expect(abs(holdDetector.firedAt.x - 0.5) < 0.0001 && abs(holdDetector.firedAt.y - 0.5) < 0.0001,
       "and reports where it rested")

var holdSecondFire = false
holdTime = 1.2
while holdTime <= 2.0 {
    if holdDetector.feed(holdFrame(0.5, 0.5), at: holdTime) { holdSecondFire = true }
    holdTime += 0.0125
}
expect(!holdSecondFire, "one contact fires once")

var pressedHold = TouchHoldDetector()
var pressedHoldFired = false
holdTime = 0.0
while holdTime <= 1.5 {
    if pressedHold.feed(holdFrame(0.5, 0.5, pressed: true), at: holdTime) { pressedHoldFired = true }
    holdTime += 0.0125
}
expect(!pressedHoldFired, "a pressed finger never holds")

var movingHold = TouchHoldDetector()
var movingHoldFired = false
holdTime = 0.0
while holdTime <= 1.5 {
    if movingHold.feed(holdFrame(0.5 + holdTime * 0.1, 0.5), at: holdTime) { movingHoldFired = true }
    holdTime += 0.0125
}
expect(!movingHoldFired, "a finger that moves away never holds")

var twoFingerHold = TouchHoldDetector()
var twoFingerHoldFired = false
holdTime = 0.0
while holdTime <= 1.5 {
    if twoFingerHold.feed(holdFrame(0.5, 0.5, contacts: 2), at: holdTime) { twoFingerHoldFired = true }
    holdTime += 0.0125
}
expect(!twoFingerHoldFired, "a second finger voids the hold")

var gapHold = TouchHoldDetector()
var gapHoldFired = false
var gapTime = 0.0
while gapTime <= 0.9 {
    if gapHold.feed(holdFrame(0.5, 0.5), at: gapTime) { gapHoldFired = true }
    gapTime += 0.0125
}
gapTime += 0.2
let gapRestart = gapTime
while gapTime <= gapRestart + 0.5 {
    if gapHold.feed(holdFrame(0.5, 0.5), at: gapTime) { gapHoldFired = true }
    gapTime += 0.0125
}
expect(!gapHoldFired, "a pause ends the contact: the rest starts over")

// A pause on a route that reports the lift is not a lift.
var holdGap = TouchHoldDetector()
_ = holdGap.feed(holdFrame(0.5, 0.5), at: 0.0)
_ = holdGap.feed(holdFrame(0.5, 0.5), at: 0.5)
var holdGapFired = false
for holdStep in 1...30 {
    if holdGap.feed(holdFrame(0.5, 0.5), at: 0.5 + Double(holdStep) * 0.025) { holdGapFired = true }
}
expect(!holdGapFired, "a pause ends the hold: the rest starts over")
var holdKept = TouchHoldDetector()
_ = holdKept.feed(holdFrame(0.5, 0.5), at: 0.0)
_ = holdKept.feed(holdFrame(0.5, 0.5), at: 0.5, continues: true)
var holdKeptFired = false
for holdStep in 1...30 {
    if holdKept.feed(holdFrame(0.5, 0.5), at: 0.5 + Double(holdStep) * 0.025) { holdKeptFired = true }
}
expect(holdKeptFired, "a pause the caller calls a continuation keeps the hold")

var claimedHold = TouchHoldDetector()
var claimedHoldFired = false
holdTime = 0.0
while holdTime <= 1.5 {
    if holdTime > 0.5 { claimedHold.claim() }
    if claimedHold.feed(holdFrame(0.5, 0.5), at: holdTime) { claimedHoldFired = true }
    holdTime += 0.0125
}
expect(!claimedHoldFired, "a contact another gesture claimed never holds")

var offHold = TouchHoldDetector(isEnabled: false)
var offHoldFired = false
holdTime = 0.0
while holdTime <= 1.5 {
    if offHold.feed(holdFrame(0.5, 0.5), at: holdTime) { offHoldFired = true }
    holdTime += 0.0125
}
expect(!offHoldFired, "a disabled detector never fires")

// The settings live on their own and never reach the exported document.
let holdSuite = "mac-sir.selftest.touchhold"
let holdDefaults = UserDefaults(suiteName: holdSuite)!
expectEqual(TouchHoldSettingsStorage.load(from: holdDefaults), TouchHoldSettings.defaults,
            "the hold starts at the default duration")
TouchHoldSettingsStorage.save(TouchHoldSettings(holdDuration: 1.5), to: holdDefaults)
let loadedHold = TouchHoldSettingsStorage.load(from: holdDefaults)
expectEqual(loadedHold.holdDuration, 1.5, "the duration round trips")
expectEqual(PointerSettingsStorage.load(from: holdDefaults), PointerSettings.defaults,
            "saving it leaves the pointer settings alone")
let holdDocument = try? JSONEncoder().encode(MappingConfiguration(mappings: [:], pointer: PointerSettings.defaults))
let holdText = holdDocument.map { String(decoding: $0, as: UTF8.self) } ?? ""
expect(!holdText.contains("holdToRightClick"), "the exported document does not carry the hold settings")
holdDefaults.removePersistentDomain(forName: holdSuite)

// --- touch route: the HID route wins while it delivers -----------------------
expectEqual(TouchRouteArbiter.hidPreferenceWindow, 0.25, "the capture is followed only after a quarter of a second of HID silence")

var routeArbiter = TouchRouteArbiter()
expect(routeArbiter.accepts(.capture, at: 1.0), "the capture is followed while the HID route never delivered")
expect(routeArbiter.accepts(.hid, at: 1.1), "a HID frame is always followed")
expect(!routeArbiter.accepts(.capture, at: 1.2), "a capture frame right after a HID frame is dropped")
expect(!routeArbiter.accepts(.capture, at: 1.34), "and still dropped just inside the window")
expect(routeArbiter.accepts(.capture, at: 1.36), "the capture fills in again once the HID route is silent")
expect(routeArbiter.accepts(.hid, at: 2.0), "the HID route takes over again")
expect(!routeArbiter.accepts(.capture, at: 2.05), "and drops the capture again")
routeArbiter.reset()
expect(routeArbiter.accepts(.capture, at: 2.1), "a reset forgets the HID route")

// --- the strip at the top has its own width --------------------------------
expectEqual(EdgeScrollTopWidthSettings.defaults.topWidth, 0.35,
            "the strip covers 35% of the surface by default")
expectEqual(EdgeScrollTopWidthSettings(topWidth: 0.9).clampedTopWidth,
            EdgeScrollTopWidthSettings.range.upperBound, "the strip width is clamped")

let topWidthSuite = "mac-sir.selftest.edgetopwidth"
let topWidthDefaults = UserDefaults(suiteName: topWidthSuite)!
expectEqual(EdgeScrollTopWidthStorage.load(from: topWidthDefaults), EdgeScrollTopWidthSettings.defaults,
            "the top band width falls back to the default")
EdgeScrollTopWidthStorage.save(EdgeScrollTopWidthSettings(topWidth: 0.3), to: topWidthDefaults)
expectEqual(EdgeScrollTopWidthStorage.load(from: topWidthDefaults).topWidth, 0.3,
            "the top band width round trips")
expectEqual(PointerSettingsStorage.load(from: topWidthDefaults), PointerSettings.defaults,
            "saving it leaves the pointer settings alone")
let topWidthDocument = try? JSONEncoder().encode(MappingConfiguration(mappings: [:], pointer: PointerSettings.defaults))
let topWidthText = topWidthDocument.map { String(decoding: $0, as: UTF8.self) } ?? ""
expect(!topWidthText.contains("edgeScrollTopWidth"), "the exported document does not carry the top band width")
topWidthDefaults.removePersistentDomain(forName: topWidthSuite)

// --- the button source leaves the vendor collections alone -----------------
do {
    expectEqual(A1962HIDSource.vendorUsagePage, 0xFF00, "the vendor page of the remote is 0xFF00")
    expect(A1962HIDSource.isVendorCollection(usagePage: 0xFF00),
           "a vendor collection belongs to the touch source and is not opened here")
    expect(!A1962HIDSource.isVendorCollection(usagePage: 0x0C),
           "the button page stays with this source")
    expect(!A1962HIDSource.isVendorCollection(usagePage: 0x01),
           "the generic desktop page stays with this source")
    expect(!A1962HIDSource.isVendorCollection(usagePage: nil),
           "a device without a usage page is not treated as a vendor collection")
}

// --- the live scroll carries the phase of its gesture ---------------------
if let frame = InputInjector.continuousScrollEvent(dx: 3, dy: -7, phase: .changed) {
    expectEqual(frame.getIntegerValueField(.scrollWheelEventIsContinuous), 1,
                "a live scroll event is continuous")
    expectEqual(frame.getIntegerValueField(.scrollWheelEventScrollPhase), 2,
                "…and carries the scroll phase of the frame")
    expectEqual(frame.getIntegerValueField(.scrollWheelEventMomentumPhase), 0,
                "…and no momentum phase")
    expectEqual(frame.getIntegerValueField(.scrollWheelEventScrollCount), 1, "the scroll count is one")
    expectEqual(frame.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), -7,
                "the vertical point delta follows dy")
    expectEqual(frame.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), 3,
                "the horizontal point delta follows dx")
    expectEqual(frame.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis1), -7 * 65536,
                "the vertical fixed point delta carries the same whole pixels")
    expectEqual(frame.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis2), 3 * 65536,
                "the horizontal fixed point delta carries the same whole pixels")
} else {
    expect(false, "a live scroll event is built")
}
if let began = InputInjector.continuousScrollEvent(dx: 0, dy: 0, phase: .began) {
    expectEqual(began.getIntegerValueField(.scrollWheelEventScrollPhase), 1,
                "the frame that begins a gesture carries the phase 1")
    expectEqual(began.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), 0,
                "…and no movement")
} else {
    expect(false, "the first frame of a gesture is built")
}
if let ended = InputInjector.continuousScrollEvent(dx: 0, dy: 0, phase: .ended) {
    expectEqual(ended.getIntegerValueField(.scrollWheelEventScrollPhase), 4,
                "the frame that ends a gesture carries the phase 4")
} else {
    expect(false, "the last frame of a gesture is built")
}
expect(InputInjector.continuousScrollEvent(dx: 0, dy: 0) == nil,
       "a frame without a whole pixel and without a phase is not sent")
if let plain = InputInjector.scrollEvent(dx: 3, dy: -7) {
    expectEqual(plain.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), -7,
                "the plain wheel event carries dy in pixels")
    expectEqual(plain.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), 3,
                "the plain wheel event carries dx in pixels")
    expectEqual(plain.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis1), -7 * 65536,
                "…and the same whole pixels in the fixed point field")
    expectEqual(plain.getIntegerValueField(.scrollWheelEventScrollPhase), 0,
                "…and no phase at all: a wheel movement, not a gesture")
} else {
    expect(false, "a plain scroll event is built")
}

// --- the gesture of a live scroll ------------------------------------------
do {
    var gesture = ScrollGesture()
    expect(!gesture.isOpen, "no gesture is open before the first movement")

    let first = gesture.move(dx: 4, dy: 0, at: 10)
    expectEqual(first.count, 2, "the first movement begins the gesture and continues it")
    expect(first.first?.phase == .began, "…its first frame begins the gesture")
    expect(first.first?.dx == 0, "…and carries no movement")
    expect(first.last?.phase == .changed, "…its second frame continues the gesture")
    expect(first.last?.dx == 4, "…and carries the movement")
    expect(gesture.isOpen, "the gesture is open after the first movement")

    let second = gesture.move(dx: 2, dy: 0, at: 10.05)
    expectEqual(second.count, 1, "a later movement is a single frame")
    expect(second.first?.phase == .changed, "…that continues the gesture")

    let rest = gesture.move(dx: 0, dy: 0, at: 10.1)
    expectEqual(rest.count, 0, "a movement below a pixel posts nothing")
    expect(gesture.isOpen, "…and keeps the gesture open")

    expect(gesture.rest(at: 10.2) == nil, "a finger that moved a moment ago does not end the gesture")
    let ended = gesture.rest(at: 10.1 + ScrollGesture.restTimeout)
    expect(ended?.phase == .ended, "a finger that rests ends the gesture")
    expect(ended?.dx == 0, "…with no movement")
    expect(!gesture.isOpen, "…and closes it")
    expect(gesture.end() == nil, "a gesture that is closed has no frame to end")
    expect(gesture.cancel() == nil, "…and none to cancel")

    var interrupted = ScrollGesture()
    _ = interrupted.move(dx: 1, dy: 0, at: 20)
    let cancelled = interrupted.cancel()
    expect(cancelled?.phase == .cancelled, "an interrupted gesture is cancelled")
    expect(!interrupted.isOpen, "…and closed")

    // A build that never wrote the key gets the phases; a choice the user
    // made is kept, whichever it is.
    let suite = "mac-sir.selftest.scrollphases"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    expect(ScrollPhaseSettingsStorage.load(from: defaults).isEnabled,
           "a build that never wrote the key gets the phases")
    ScrollPhaseSettingsStorage.save(ScrollPhaseSettings(isEnabled: false), to: defaults)
    expect(!ScrollPhaseSettingsStorage.load(from: defaults).isEnabled,
           "a switch the user turned off stays off")
    ScrollPhaseSettingsStorage.save(ScrollPhaseSettings(isEnabled: true), to: defaults)
    expect(ScrollPhaseSettingsStorage.load(from: defaults).isEnabled,
           "…and one that was turned on stays on")
    defaults.removePersistentDomain(forName: suite)
}

// --- the pressure a tap needs ---------------------------------------------
do {
    func frame(_ size: UInt8) -> TouchFrame {
        TouchFrame(contacts: [TouchContact(horizontal: 0.5, vertical: 0.5, contactID: 1, size1: size, size2: size)],
                   isPressed: false)
    }
    // 20 / 255 is a pressure of 0.078, 200 / 255 one of 0.784.
    var strict = TouchTapDetector(configuration: TouchTapDetector.Configuration(minimumPressure: 0.3))
    strict.feed(frame(20), at: 0)
    strict.feed(frame(20), at: 0.02)
    expect(!strict.endTouch(at: 0.05), "a touch that only brushes the surface is not a tap")

    strict = TouchTapDetector(configuration: TouchTapDetector.Configuration(minimumPressure: 0.3))
    strict.feed(frame(200), at: 0)
    strict.feed(frame(200), at: 0.02)
    expect(strict.endTouch(at: 0.05), "a firm touch is a tap")
    expect(strict.firedPressure > 0.7, "…and the pressure of the tap is reported")

    var loose = TouchTapDetector(configuration: TouchTapDetector.Configuration(minimumPressure: 0))
    loose.feed(frame(20), at: 0)
    loose.feed(frame(20), at: 0.02)
    expect(loose.endTouch(at: 0.05), "without a threshold every touch is a tap")

    // The pressure of a contact that ended without a tap is reported once,
    // so the threshold can be tuned from real touches.
    var brushed = TouchTapDetector(configuration: TouchTapDetector.Configuration(minimumPressure: 0.3))
    brushed.feed(frame(20), at: 0)
    brushed.feed(frame(20), at: 0.02)
    expect(!brushed.endTouch(at: 0.05), "a brushed contact does not tap")
    let reported = brushed.takeEndedPressure() ?? -1
    expect(abs(reported - 20.0 / 255.0) < 0.0001,
           "the pressure of the contact that ended without a tap is reported")
    expect(brushed.takeEndedPressure() == nil, "…and only once")

    let suite = "mac-sir.selftest.tappressure"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    expectEqual(TouchTapSettingsStorage.load(from: defaults).minimumPressure, 0.15,
                "a build that never wrote the pressure starts at 0.15")
    TouchTapSettingsStorage.save(TouchTapSettings(isEnabled: true, minimumPressure: 0.55), to: defaults)
    expectEqual(TouchTapSettingsStorage.load(from: defaults).minimumPressure, 0.55,
                "the pressure the user chose is kept")
    TouchTapSettingsStorage.save(TouchTapSettings(minimumPressure: 3), to: defaults)
    expectEqual(TouchTapSettingsStorage.load(from: defaults).minimumPressure, 1,
                "a pressure beyond the range is clamped")
    defaults.removePersistentDomain(forName: suite)
}

// --- a surface that goes quiet is a lift ----------------------------------
// The vendor reports and the privileged capture carry no frame for the finger
// leaving: the stream simply stops.  A contact that stops reporting has to be
// decided by the quiet period, or a tap would never fire on those routes.
do {
    func frame(_ size: UInt8, _ x: Double = 0.5) -> TouchFrame {
        TouchFrame(contacts: [TouchContact(horizontal: x, vertical: 0.5, contactID: 1, size1: size, size2: size)],
                   isPressed: false)
    }
    let configuration = TouchTapDetector.Configuration(minimumPressure: 0.3)

    // A route without lift frames: the stream simply stops when the finger
    // leaves, so the quiet period is the only sign there is.
    var detector = TouchTapDetector(configuration: configuration, hasLiftFrames: false)
    detector.feed(frame(200), at: 0)
    detector.feed(frame(200), at: 0.02)
    expect(!detector.tick(at: 0.05), "a contact that still reports does not end")
    expect(detector.tick(at: 0.02 + 0.16), "a contact that went quiet for the lift timeout is a tap")
    expect(detector.takeEndedPressure() != nil, "…and the contact that ended is reported once")

    // The surface was empty in between, so the next contact may tap again.
    detector.feed(frame(200), at: 1)
    detector.feed(frame(200), at: 1.02)
    expect(detector.tick(at: 1.02 + 0.16), "a second tap after a quiet surface fires as well")

    // A finger that keeps reporting never ends, however long it rests.
    var resting = TouchTapDetector(configuration: configuration, hasLiftFrames: false)
    for step in 0..<60 { resting.feed(frame(200), at: Double(step) * 0.016) }
    expect(!resting.tick(at: 60 * 0.016), "a finger that keeps reporting never ends")

    // A contact that moved away is not a tap when it finally goes quiet.
    var moved = TouchTapDetector(configuration: configuration, hasLiftFrames: false)
    moved.feed(frame(200, 0.5), at: 0)
    moved.feed(frame(200, 0.55), at: 0.02)
    moved.feed(frame(200, 0.60), at: 0.04)
    expect(!moved.tick(at: 0.04 + 0.16), "a contact that moved away is not a tap when it goes quiet")
    expectEqual(moved.lastRejection, "moved", "…and the reason is reported")

    // A pressed contact is not a tap either.
    var pressed = TouchTapDetector(configuration: configuration, hasLiftFrames: false)
    pressed.feed(TouchFrame(contacts: [TouchContact(horizontal: 0.5, vertical: 0.5, contactID: 1, size1: 200, size2: 200)],
                            isPressed: true), at: 0)
    expect(!pressed.tick(at: 0.16), "a pressed contact that goes quiet does not tap")
    expectEqual(pressed.lastRejection, "pressed", "…and says why")

    // On a route that reports the lift the quiet period decides nothing: a
    // stream that breaks under a resting finger must not click.
    var lifting = TouchTapDetector(configuration: configuration, hasLiftFrames: true)
    lifting.feed(frame(200), at: 0)
    lifting.feed(frame(200), at: 0.02)
    expect(!lifting.tick(at: 0.02 + 0.16), "a route with lift frames leaves the decision to endTouch")
    expect(lifting.endTouch(at: 0.02), "…where the same contact is a tap")
}

// --- the level of the virtual microphone -----------------------------------
do {
    let model = VoiceLevelModel()
    expectEqual(model.level, 0, "the waveform is flat before anything is pushed")
    expect(!model.isRecording, "…and nothing is recorded")

    model.note(peak: 0.5, recording: true)
    expectEqual(model.level, 0.5, "a chunk raises the level to its peak")
    expect(model.isRecording, "…and says that the remote is streaming")

    model.note(peak: 0.1, recording: true)
    expect(model.level > 0.1, "a quieter chunk lets the level fall instead of jumping")

    for _ in 0..<20 { model.decay(recording: false) }
    expectEqual(model.level, 0, "the level goes flat when nothing is pushed")
    expect(!model.isRecording, "…and nothing is recorded any more")
    expectEqual(model.history.count, VoiceLevelModel.historyCount, "the history keeps its length")
}

// --- the audio of the remote reaches the virtual microphone ---------------
do {
    final class FakeSink: VoiceAudioSink {
        var sampleRate: Double = 48_000
        var pushed: [Float] = []
        func push(frames: [Float]) throws -> Int {
            pushed.append(contentsOf: frames)
            return frames.count
        }
    }
    let sink = FakeSink()
    let bridge = RemoteMicrophoneBridge(sink: sink, inputRate: 16_000)
    expect(!bridge.isRunning, "the bridge does not push before it is started")

    // 10 ms at 16 kHz are 160 frames, which are 480 at 48 kHz; the linear
    // interpolation needs one frame of lookahead, so the first chunk is a
    // few frames short and the next one makes up for it.
    let first = bridge.pushChunk()
    expectEqual(first, 0, "an empty bridge pushes nothing: the plug-in fills what it did not get")
    bridge.append([Float](repeating: 0.5, count: 160))
    expectEqual(bridge.backlog, 160, "the samples of a packet wait to be pushed")
    let pushed = bridge.pushChunk()
    expect(pushed > 0, "a chunk of samples is pushed")
    expectEqual(bridge.backlog, 0, "…and the queue is empty afterwards")
    expect(abs(sink.pushed.count - 480) <= 8, "…at the rate of the device")

    bridge.append([Float](repeating: 0.5, count: 16_000 * 3))
    expectEqual(bridge.backlog, 16_000, "a backlog longer than a second drops the oldest audio")

    bridge.start()
    expect(bridge.isRunning, "the bridge pushes once it is started")
    bridge.stop()
    expect(!bridge.isRunning, "…and stops again")
}

// --- a run that is already going is left alone ---------------------------
do {
    final class RecordingSink: VoiceAudioSink {
        var sampleRate: Double = 48_000
        private let lock = NSLock()
        private var threads: [ObjectIdentifier] = []
        private var count = 0

        func push(frames: [Float]) throws -> Int {
            lock.lock()
            threads.append(ObjectIdentifier(Thread.current))
            count += 1
            lock.unlock()
            return frames.count
        }

        /// The threads that pushed since the last `forget`.
        var pushingThreads: Set<ObjectIdentifier> {
            lock.lock()
            defer { lock.unlock() }
            return Set(threads)
        }

        var pushes: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }

        /// Forgets the threads and the count.
        func forget() {
            lock.lock()
            threads.removeAll()
            count = 0
            lock.unlock()
        }
    }

    func waitForPushes(_ sink: RecordingSink) {
        let deadline = CFAbsoluteTimeGetCurrent() + 2
        while sink.pushes == 0, CFAbsoluteTimeGetCurrent() < deadline {
            Thread.sleep(forTimeInterval: 0.005)
        }
    }

    let sink = RecordingSink()
    let bridge = RemoteMicrophoneBridge(sink: sink, inputRate: 16_000)
    bridge.start()
    bridge.append([Float](repeating: 0.5, count: 4_000))
    waitForPushes(sink)
    expect(sink.pushes > 0, "the bridge pushes on a thread of its own")

    // A second start must not wait for the thread of the running bridge:
    // the caller is the main thread and would stop the app for nothing.
    sink.forget()
    bridge.append([Float](repeating: 0.5, count: 4_000))
    let began = CFAbsoluteTimeGetCurrent()
    bridge.start()
    let elapsed = CFAbsoluteTimeGetCurrent() - began
    expect(elapsed < 0.1, "a start while the bridge runs comes back at once")
    expect(bridge.isRunning, "…and the run goes on")
    waitForPushes(sink)
    expectEqual(sink.pushingThreads.count, 1, "…and only one thread pushes")

    // The stop waits for the thread, so the next run does not push next to
    // the one that was stopped.
    bridge.stop()
    sink.forget()
    bridge.start()
    bridge.append([Float](repeating: 0.5, count: 4_000))
    waitForPushes(sink)
    expectEqual(sink.pushingThreads.count, 1, "a run that follows a stopped one pushes alone")
    bridge.stop()

    // The hole in the audio of the remote is told with the rule it always
    // had: the first packet of a run has no gap.
    var gaps: [TimeInterval] = []
    let quiet = RemoteMicrophoneBridge(sink: sink, inputRate: 16_000)
    quiet.onLate = { gap in gaps.append(gap) }
    quiet.append([Float](repeating: 0.1, count: 160))
    expect(gaps.isEmpty, "the first packet of the remote has no gap")
    Thread.sleep(forTimeInterval: 0.08)
    quiet.append([Float](repeating: 0.1, count: 160))
    expectEqual(gaps.count, 1, "a hole in the audio of the remote is reported")
    expect((gaps.first ?? 0) >= RemoteMicrophoneBridge.lateThreshold,
           "…and the length of the hole is told")
}

// --- a restart leaves the resampler as fresh as a new bridge ---------------
do {
    final class CollectingSink: VoiceAudioSink {
        var sampleRate: Double = 48_000
        var pushed: [Float] = []
        func push(frames: [Float]) throws -> Int {
            pushed.append(contentsOf: frames)
            return frames.count
        }
        func forget() { pushed.removeAll() }
    }

    let samples: [Float] = (0..<160).map { Float($0) / 160 }

    // A bridge that never ran: this is what a fresh resampler makes of the
    // samples.
    let referenceSink = CollectingSink()
    let reference = RemoteMicrophoneBridge(sink: referenceSink, inputRate: 16_000)
    reference.append(samples)
    reference.pushChunk()

    // The same bridge, but started and stopped: the resampler of a run that
    // pushed before carries the samples it did not consume, and a run that
    // is started again must resample as if nothing had been pushed before.
    let sink = CollectingSink()
    let bridge = RemoteMicrophoneBridge(sink: sink, inputRate: 16_000)
    bridge.start()
    bridge.stop()
    bridge.append(samples)
    bridge.pushChunk()
    bridge.append(samples)
    bridge.pushChunk()
    let carried = sink.pushed
    bridge.start()
    bridge.stop()
    sink.forget()
    bridge.append(samples)
    bridge.pushChunk()

    expect(carried != referenceSink.pushed,
           "the resampler of a run that pushed before carries samples of its own")
    expect(sink.pushed == referenceSink.pushed,
           "a bridge that was started again resamples like a fresh one")
}

// --- the order of the callbacks -------------------------------------------
do {
    final class SilentSink: VoiceAudioSink {
        var sampleRate: Double = 48_000
        func push(frames: [Float]) throws -> Int { return frames.count }
    }

    // The gap of the remote is told before the samples that were dropped.
    var events: [String] = []
    let bridge = RemoteMicrophoneBridge(sink: SilentSink(), inputRate: 16_000)
    bridge.onLate = { _ in events.append("late") }
    bridge.onDrop = { _ in events.append("drop") }
    bridge.append([Float](repeating: 0.1, count: 160))
    Thread.sleep(forTimeInterval: 0.08)
    bridge.append([Float](repeating: 0.1, count: 16_000 * 3))
    expectEqual(events, ["late", "drop"],
                "the gap of the remote is told before the samples that were dropped")

    // A sink that fails: the first failures are told, then every hundredth.
    final class FailingSink: VoiceAudioSink {
        struct Failure: Error {}
        var sampleRate: Double = 48_000
        func push(frames: [Float]) throws -> Int { throw Failure() }
    }
    var failures = 0
    let failing = RemoteMicrophoneBridge(sink: FailingSink(), inputRate: 16_000)
    failing.onError = { _ in failures += 1 }
    for _ in 0..<250 {
        failing.append([Float](repeating: 0.1, count: 160))
        failing.pushChunk()
    }
    expectEqual(failures, 5, "the first failures are told, then every hundredth")
}

// --- every run pushes on one thread ---------------------------------------
do {
    final class ThreadSink: VoiceAudioSink {
        var sampleRate: Double = 48_000
        private let lock = NSLock()
        private var threads: Set<ObjectIdentifier> = []
        func push(frames: [Float]) throws -> Int {
            lock.lock()
            threads.insert(ObjectIdentifier(Thread.current))
            lock.unlock()
            return frames.count
        }
        var pushingThreads: Set<ObjectIdentifier> {
            lock.lock()
            defer { lock.unlock() }
            return threads
        }
        func forget() {
            lock.lock()
            threads.removeAll()
            lock.unlock()
        }
    }

    let sink = ThreadSink()
    let bridge = RemoteMicrophoneBridge(sink: sink, inputRate: 16_000)
    for run in 1...5 {
        sink.forget()
        bridge.start()
        bridge.append([Float](repeating: 0.5, count: 4_000))
        let deadline = CFAbsoluteTimeGetCurrent() + 2
        while sink.pushingThreads.isEmpty, CFAbsoluteTimeGetCurrent() < deadline {
            Thread.sleep(forTimeInterval: 0.005)
        }
        bridge.stop()
        expectEqual(sink.pushingThreads.count, 1, "the run \(run) pushes on one thread")
    }
    expect(!bridge.isRunning, "the bridge is stopped after the runs")
    expectEqual(bridge.backlog, 0, "…and nothing is left waiting")
}

// --- a held key repeats ----------------------------------------------------
do {
    let left = RemoteAction.key(code: 123, modifier: nil)
    var driver = KeyRepeatDriver(configuration: KeyRepeatDriver.Configuration(initialDelay: 0.5, interval: 0.1))
    expect(!driver.isRepeating, "nothing repeats before a key goes down")
    driver.begin(left, at: 0)
    expect(driver.isRepeating, "a key that went down is waiting to repeat")
    expect(driver.tick(at: 0.4) == nil, "a key held shorter than the initial delay does not repeat")
    expect(driver.tick(at: 0.5) != nil, "the first repeat comes after the initial delay")
    expect(driver.tick(at: 0.55) == nil, "…and the next one waits for the interval")
    expect(driver.tick(at: 0.6) != nil, "…which then repeats")
    expect(driver.end(left), "the key that was held ends the repeat")
    expect(driver.tick(at: 5) == nil, "a released key does not repeat any more")

    var mouse = KeyRepeatDriver()
    mouse.begin(.mouse(.left), at: 0)
    expect(!mouse.isRepeating, "a held mouse button does not repeat")
    mouse.begin(.media(.mute), at: 0)
    expect(!mouse.isRepeating, "a held media key does not repeat")

    // The rates of the system are read from the global domain.
    let system = KeyRepeatDriver.Configuration.system()
    expect(system.initialDelay > 0 && system.interval > 0,
           "the repeat rates of the system are read")
}

// --- the pointer stays on its screen ---------------------------------------
do {
    let bounds = CGDisplayBounds(CGMainDisplayID())
    let inside = CGPoint(x: bounds.midX, y: bounds.midY)
    let outside = CGPoint(x: bounds.minX - 500, y: bounds.minY - 500)
    let clamped = PointerConfinement.confine(outside, from: inside)
    expect(clamped.x >= bounds.minX && clamped.x <= bounds.maxX
           && clamped.y >= bounds.minY && clamped.y <= bounds.maxY,
           "a movement that would leave the screen is kept on it")
    expectEqual(PointerConfinement.confine(inside, from: inside).x, inside.x,
                "a movement inside the screen is left alone")

    let suite = "mac-sir.selftest.confinement"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    expect(PointerConfinementStorage.load(from: defaults).isEnabled,
           "a build that never wrote the key keeps the pointer on its screen")
    PointerConfinementStorage.save(PointerConfinementSettings(isEnabled: false), to: defaults)
    expect(!PointerConfinementStorage.load(from: defaults).isEnabled,
           "a switch the user turned off stays off")
    defaults.removePersistentDomain(forName: suite)
}

// --- the app in the Dock ---------------------------------------------------
do {
    let suite = "mac-sir.selftest.presence"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    expect(AppPresenceStorage.load(from: defaults).showsInDock,
           "a build that never wrote the key shows in the Dock")
    AppPresenceStorage.save(AppPresenceSettings(showsInDock: false), to: defaults)
    expect(!AppPresenceStorage.load(from: defaults).showsInDock,
           "a switch the user turned off stays off")
    defaults.removePersistentDomain(forName: suite)
}

// --- 直接映射 survives a reload, for every input ---------------------------
do {
    let suite = "mac-sir.selftest.directmapping"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    let store = MappingStore(defaults: defaults)
    for button in RemoteButton.a1962Inputs {
        var mapping = store.mapping(for: button)
        mapping.tap.action = returnAction
        mapping.tap.delivery = .direct
        store.set(mapping, for: button)
        let reloaded = MappingStore(defaults: defaults)
        expect(reloaded.mapping(for: button).tap.delivery == .direct,
               "\(button.rawValue) keeps 直接映射 across a reload")
        expectEqual(ButtonActionResolver.injections(for: .press, mapping: reloaded.mapping(for: button)),
                    [.down(returnAction)],
                    "…and injects it down on the press")
        expectEqual(ButtonActionResolver.injections(for: .release, mapping: reloaded.mapping(for: button)),
                    [.up(returnAction)],
                    "…and up on the release")
    }
    defaults.removePersistentDomain(forName: suite)
}

// --- the remainder of a scroll that is smaller than a pixel -----------------
do {
    var accumulator = ScrollAccumulator()
    var sent = accumulator.take(dx: 0.5, dy: 0)
    expectEqual(sent.dx, 0, "a frame of half a pixel sends nothing")
    sent = accumulator.take(dx: 0.5, dy: 0)
    expectEqual(sent.dx, 1, "the second frame carries the pixel the two add up to")
    sent = accumulator.take(dx: -0.5, dy: 0)
    expectEqual(sent.dx, 0, "a movement back below a pixel sends nothing")
    sent = accumulator.take(dx: -0.5, dy: 0)
    expectEqual(sent.dx, -1, "…and the remainder is carried, not dropped")
    accumulator.reset()
    sent = accumulator.take(dx: 0.9, dy: 0)
    expectEqual(sent.dx, 0, "a reset forgets the remainder")
    var axes = ScrollAccumulator()
    let both = axes.take(dx: 2.6, dy: -1.4)
    expectEqual(both.dx, 2, "the horizontal remainder is kept apart")
    expectEqual(both.dy, -1, "…from the vertical one")
    let rest = axes.take(dx: 0, dy: 0)
    expectEqual(rest.dx, 0, "nothing is sent without movement")
    expectEqual(rest.dy, 0, "…on either axis")
}

// --- the real two finger swipe ---------------------------------------------
do {
    expectEqual(MultitouchSupport.eventClassName, "HIDEvent",
                "a gesture is built with the private HIDEvent class of IOKit")
    expectEqual(MultitouchSupport.hidEventType, 0x10, "the HID event of a gesture has type 0x10")
    expectEqual(MultitouchSupport.wrapperEventType, 0x1d,
                "the CGEvent that carries it has type 0x1d")
    expectEqual(MultitouchSupport.attachSymbol, "SLEventSetIOHIDEvent",
                "the HID event is attached to the CGEvent with SLEventSetIOHIDEvent")
    expectEqual(MultitouchSwipe.backHIDType, 4, "a swipe that goes back carries HID type 4")
    expectEqual(MultitouchSwipe.forwardHIDType, 8, "a swipe that goes forward carries HID type 8")
    expectEqual(MultitouchSwipe.beganOptions, 0x1000000, "the first event of a swipe carries 0x1000000")
    expectEqual(MultitouchSwipe.endedOptions, 0x4000000, "the second event carries 0x4000000")
    expectEqual(MultitouchSwipe.beganValue, 1, "the first event writes 1 into the phase fields")
    expectEqual(MultitouchSwipe.endedValue, 4, "the second event writes 4")
    expectEqual(MultitouchSwipe.phaseField, 0x84, "the phase goes into field 0x84")
    expectEqual(MultitouchSwipe.secondPhaseField, 0x86, "and into field 0x86")
    expectEqual(MultitouchSwipe.legacyField, 110, "both events write 16 into field 110")
    expectEqual(MultitouchSwipe.legacyValue, 16, "…the value the original writes")
    expectEqual(MultitouchSwipe.hidTypeField, 115, "the first event writes the HID type into field 115")
    expectEqual(MultitouchSwipe.gestureField, 0x100000, "the HID type travels in field 0x100000")
    // The private pieces are looked up at run time: the self test reports what
    // it finds instead of requiring it.
    print("   (multitouch pieces available on this machine: \(MultitouchSupport.isAvailable))")
}

// --- the pointer keeps the part of a movement that is smaller than a pixel --
do {
    var accumulator = PointerAccumulator()
    // The system snaps to whole points and keeps reporting 100: the three
    // movements of 0.4 must not be lost.
    let first = accumulator.take(dx: 0.4, dy: 0, actual: CGPoint(x: 100, y: 100))
    expect(abs(first.x - 100.4) < 0.001, "a movement below a pixel is kept, not lost")
    let second = accumulator.take(dx: 0.4, dy: 0, actual: CGPoint(x: 100, y: 100))
    expect(abs(second.x - 100.8) < 0.001,
           "…and the next one builds on it, although the system still reports 100")
    let third = accumulator.take(dx: 0.4, dy: 0, actual: CGPoint(x: 100, y: 100))
    expect(abs(third.x - 101.2) < 0.001, "…until the pointer has moved a whole point")

    // Something else moved the pointer: start over from where it really is.
    let resynced = accumulator.take(dx: 1, dy: 0, actual: CGPoint(x: 500, y: 100))
    expect(abs(resynced.x - 501) < 0.001, "a pointer that moved elsewhere starts over from there")

    // A position that something else decided is the base of the next movement.
    accumulator.sync(to: CGPoint(x: 42, y: 42))
    let synced = accumulator.take(dx: 1, dy: 1, actual: CGPoint(x: 42, y: 42))
    expect(abs(synced.x - 43) < 0.001, "a synced position is the base of the next movement")
    expect(abs(synced.y - 43) < 0.001, "…on both axes")

    accumulator.reset()
    let afterReset = accumulator.take(dx: 2, dy: 0, actual: CGPoint(x: 7, y: 7))
    expect(abs(afterReset.x - 9) < 0.001, "a reset starts over from the real position")
}

// --- the dead zone only applies while the contact can still be a tap --------
do {
    let settings = PointerSettings()
    func frame(_ x: Double, _ y: Double) -> TouchFrame {
        TouchFrame(contacts: [TouchContact(horizontal: x, vertical: y, contactID: 1)],
                   isPressed: false)
    }

    var tracker = TouchTracker()
    _ = tracker.movement(for: frame(0.50, 0.50), at: 0, settings: settings)
    expect(tracker.inTapWindow, "a contact starts inside the tap window")
    _ = tracker.movement(for: frame(0.51, 0.50), at: 0.015, settings: settings)
    expect(tracker.inTapWindow, "a small movement inside the window keeps it")
    _ = tracker.movement(for: frame(0.51, 0.50), at: 0.10, settings: settings)
    _ = tracker.movement(for: frame(0.51, 0.50), at: 0.20, settings: settings)
    expect(tracker.inTapWindow, "0.20 seconds after the touch down it is still inside")
    _ = tracker.movement(for: frame(0.51, 0.50), at: 0.25, settings: settings)
    expect(!tracker.inTapWindow, "0.25 seconds after the touch down the window is over")

    var far = TouchTracker()
    _ = far.movement(for: frame(0.50, 0.50), at: 0, settings: settings)
    _ = far.movement(for: frame(0.58, 0.50), at: 0.015, settings: settings)
    expect(!far.inTapWindow, "8% of travel ends the window as well")

    var resting = TouchTracker()
    _ = resting.movement(for: frame(0.50, 0.50), at: 0, settings: settings)
    _ = resting.movement(for: frame(0.50, 0.50), at: 0.10, settings: settings)
    expect(resting.inTapWindow, "a finger that rests stays inside the window")
    resting.reset()
    expect(!resting.inTapWindow, "a reset leaves the window")

    // The pointer: while the contact can still become a tap only a tenth of
    // the movement is delivered, so a tap barely moves the pointer; a drag
    // leaves the window and releases what it held back, so nothing is lost.
    var pointer = TouchPointer()
    pointer.settings = settings
    _ = pointer.delta(for: frame(0.50, 0.50), at: 0)
    let held = pointer.delta(for: frame(0.505, 0.50), at: 0.05)
    expect(held != nil, "inside the tap window a movement still moves the pointer a little")

    // A contact that ends inside the window is a tap: what it held back is
    // never released into the next gesture.
    var tap = TouchPointer()
    tap.settings = settings
    _ = tap.delta(for: frame(0.50, 0.50), at: 0)
    _ = tap.delta(for: frame(0.505, 0.50), at: 0.05)
    tap.reset()
    _ = tap.delta(for: frame(0.50, 0.50), at: 1.0)
    expect(tap.delta(for: frame(0.505, 0.50), at: 1.05) != nil,
           "a new gesture starts without what the tap held back")

    // A drag: 0.5% inside the window, then 8% that ends it, then the finger
    // rests.  Everything the pointer delivers adds up to the whole movement.
    var drag = TouchPointer()
    drag.settings = settings
    drag.acceleration = TrackpadAcceleration(index: 0)
    _ = drag.delta(for: frame(0.50, 0.50), at: 0)
    var total = drag.delta(for: frame(0.505, 0.50), at: 0.05)?.dx ?? 0
    total += drag.delta(for: frame(0.585, 0.50), at: 0.10)?.dx ?? 0
    var dragTime = 0.10
    for _ in 1...8 {
        dragTime += 0.015
        total += drag.delta(for: frame(0.585, 0.50), at: dragTime)?.dx ?? 0
    }
    expect(abs(total - 0.085 * settings.clampedSpeed) < 1.0,
           "a drag delivers the whole movement, the tap window only delays it")
}

// --- a contact that started in a band never moves the pointer ---------------
do {
    let owned = PointerSettings(edgeScrollEnabled: true, edgeScrollWidth: 0.15)
    func frame(_ x: Double, _ y: Double) -> TouchFrame {
        TouchFrame(contacts: [TouchContact(horizontal: x, vertical: y, contactID: 1)],
                   isPressed: false)
    }

    var inBand = EdgeScroll(settings: owned)
    _ = inBand.update(for: frame(0.05, 0.40), at: 10.0)
    expect(inBand.ownsContact, "a contact that starts in a band owns the surface")
    _ = inBand.update(for: frame(0.05, 0.42), at: 10.015)
    expect(inBand.ownsContact, "…while it scrolls")
    _ = inBand.update(for: frame(0.40, 0.42), at: 10.030)
    expect(inBand.ownsContact, "…and after the finger left the band")
    inBand.reset()
    expect(!inBand.ownsContact, "a reset forgets the contact")

    var middle = EdgeScroll(settings: owned)
    _ = middle.update(for: frame(0.44, 0.60), at: 20.0)
    expect(!middle.ownsContact, "a contact that starts in the middle does not own the surface")

    var again = EdgeScroll(settings: owned)
    _ = again.update(for: frame(0.05, 0.40), at: 30.0)
    expect(again.ownsContact, "a new contact in a band owns the surface again")
    _ = again.update(for: frame(0.44, 0.60), at: 30.300)
    expect(!again.ownsContact, "…and a new contact in the middle does not")
}

// --- the width of the bands ------------------------------------------------
expectEqual(EdgeScrollTopWidthSettings.defaults.topWidth, 0.35,
            "the top band covers 35% of the surface")
expectEqual(PointerSettings.defaults.edgeScrollWidth, 0.14,
            "the side bands cover 14% of the surface")

// --- the status the interface reads ----------------------------------------
// The touch frames arrive at about eighty a second; the interface must not
// repaint for each of them.
let status = RemoteStatus()
let pressed = TouchFrame(contacts: [TouchContact(horizontal: 0.25, vertical: 0.75, contactID: 7)],
                         isPressed: true)
for _ in 0..<50 { status.note(touch: pressed, route: .hci) }
expectEqual(status.touchCount, 0, "touch frames are collected, not published one by one")
status.publishTouch()
expectEqual(status.touchCount, 50, "one publish carries every frame that arrived")
expectEqual(status.lastTouch, pressed, "the publish carries the last frame")
expectEqual(status.touchRoute, .hci, "…and the route it arrived over")
expect(status.vendorStreamActive, "…and marks the stream as active")
expectEqual(status.recentEvents.count, 1, "a batch of frames writes one line to the log")
expect(status.recentEvents.first?.hasPrefix("触摸") == true, "…and that line is about the touch")
status.publishTouch()
expectEqual(status.touchCount, 50, "publishing again with nothing pending changes nothing")
expectEqual(status.recentEvents.count, 1, "…and writes no second line")
// The frames of the next batch are collected again, and the next publish
// carries them: the batch that came before does not block the one after.
status.note(touch: pressed, route: .hci)
expectEqual(status.touchCount, 50, "the frames of the next batch are collected as well")
status.publishTouch()
expectEqual(status.touchCount, 51, "…and the next publish carries them")
expectEqual(status.lastTouch, pressed, "…and the last frame of the batch is published")
status.note(button: .menu)
expectEqual(status.lastButton, .menu, "a button event is published at once")
expectEqual(status.buttonCount, 1, "…and counted")

// --- the cached answers of the system --------------------------------------
let permissions = Permissions.snapshot()
expectEqual(permissions.inputMonitoring, Permissions.inputMonitoringGranted(),
            "the cached permission snapshot matches the system")
expectEqual(permissions.accessibility, Permissions.accessibilityTrusted(),
            "…for both permissions")
expectEqual(VirtualMicrophone.isInstalledCached(), VirtualMicrophone.isInstalled(),
            "the cached driver check matches the system")

// --- the permission states the views read ---------------------------------
// A view that shows the states reads them from here; the system is asked
// only when something on screen refreshes them, and a refresh that finds the
// same answers publishes nothing.
do {
    let system = Permissions.snapshot()
    let states = PermissionStates()
    expectEqual(states.inputMonitoring, system.inputMonitoring, "the states start from the system")
    expectEqual(states.accessibility, system.accessibility, "…for both permissions")

    var publishes = 0
    let flipped = PermissionStates(states: (inputMonitoring: !system.inputMonitoring,
                                            accessibility: !system.accessibility))
    let token = flipped.objectWillChange.sink { publishes += 1 }
    flipped.refresh()
    expectEqual(publishes, 2, "a refresh that finds both states changed publishes both")
    expectEqual(flipped.inputMonitoring, system.inputMonitoring, "…and the states are the system's again")
    expectEqual(flipped.accessibility, system.accessibility, "…for both permissions")
    flipped.refresh()
    expectEqual(publishes, 2, "a refresh that finds the same answers publishes nothing")
    token.cancel()
}

// --- the ids of the picker options ------------------------------------------
// SwiftUI asks every option of every picker for its id on every layout pass,
// so an id is a position: reading it must not reflect over the action.
expectEqual(ActionCatalog.presets.map(\.id), Array(0..<ActionCatalog.presets.count),
            "the catalogue options are numbered by position")
expectEqual(ActionCatalog.options(including: .text("hello")).last?.id, ActionCatalog.presets.count,
            "the option added for a custom action does not collide with the presets")

// --- the top corners of the touch surface ----------------------------------
// A contact that starts in a corner belongs to that corner for as long as it
// lasts, so the geometry of the corner decides what the surface does not do.
let cornerGeometry = TouchCornerSettings(isEnabled: true, width: 0.25)
expectEqual(cornerGeometry.corner(for: TouchContact(horizontal: 0.1, vertical: 0.9, contactID: 1)), .topLeft,
            "a contact in the top left corner is the left corner")
expectEqual(cornerGeometry.corner(for: TouchContact(horizontal: 0.9, vertical: 0.9, contactID: 1)), .topRight,
            "a contact in the top right corner is the right corner")
expectEqual(cornerGeometry.corner(for: TouchContact(horizontal: 0.5, vertical: 0.9, contactID: 1)), nil,
            "a contact at the top between the corners is not a corner")
expectEqual(cornerGeometry.corner(for: TouchContact(horizontal: 0.1, vertical: 0.6, contactID: 1)), nil,
            "a contact below the corner is not a corner")
expectEqual(cornerGeometry.corner(for: TouchContact(horizontal: 0.25, vertical: 0.75, contactID: 1)), .topLeft,
            "the corner reaches exactly to its width and its height")

// A corner without an action takes nothing over: the press stays the
// confirm button's own and the contact an ordinary one.
let emptyRightCorner = TouchCornerSettings(isEnabled: true, width: 0.25,
                                           left: GestureMapping(action: returnAction, delivery: .hold),
                                           right: GestureMapping(action: .none, delivery: .hold))
let contactInLeft = TouchContact(horizontal: 0.1, vertical: 0.9, contactID: 1)
let contactInRight = TouchContact(horizontal: 0.9, vertical: 0.9, contactID: 1)
expect(emptyRightCorner.takesOver(.topLeft), "a corner with an action takes the confirm button over")
expect(!emptyRightCorner.takesOver(.topRight), "a corner without an action does not")
expectEqual(emptyRightCorner.owningCorner(for: contactInLeft), .topLeft,
            "a contact in the corner with an action belongs to that corner")
expectEqual(emptyRightCorner.owningCorner(for: contactInRight), nil,
            "a contact in the corner without an action is an ordinary one")
expectEqual(emptyRightCorner.owningCorner(for: TouchContact(horizontal: 0.5, vertical: 0.9, contactID: 1)), nil,
            "a contact between the corners belongs to no corner")
let cornersOff = TouchCornerSettings(isEnabled: false, width: 0.25,
                                     left: GestureMapping(action: returnAction, delivery: .hold),
                                     right: GestureMapping(action: returnAction, delivery: .hold))
expect(!cornersOff.takesOver(.topLeft), "with the corner mapping off no corner takes anything over")
expectEqual(cornersOff.owningCorner(for: contactInLeft), nil,
            "…and a contact in a corner is an ordinary one")

// --- the inputs and the icons of the mapping page --------------------------
expectEqual(RemoteButton.a1962Inputs,
            [.select, .menu, .home, .siri, .playPause, .volumeUp, .volumeDown],
            "the mapping page lists the seven inputs of the A1962, in order")
expectEqual(RemoteButtonIcon.buttons, RemoteButton.a1962Inputs,
            "every listed input has an icon")
for button in RemoteButton.a1962Inputs {
    guard let data = RemoteButtonIcon.pngData(for: button),
          let rep = NSBitmapImageRep(data: data) else {
        expect(false, "\(button.title) has an icon that decodes")
        continue
    }
    expect(rep.pixelsWide == RemoteButtonIcon.pixelSize
           && rep.pixelsHigh == RemoteButtonIcon.pixelSize,
           "\(button.title) icon is \(RemoteButtonIcon.pixelSize) px square (got \(rep.pixelsWide)x\(rep.pixelsHigh))")
}
expect(RemoteButtonIcon.pngData(for: .up) == nil, "a direction key has no icon")
expect(RemoteButtonIcon.pngData(for: .unknown) == nil, "an unknown button has no icon")


// --- the pointer opPipeline of the reference ----------------------------------
// Every constant and every branch below was read from the binary of the
// original; the addresses are in the comments of the sources.  The delivery
// queues of these checks are suspended, so nothing but the explicit
// deliverNow calls delivers and the assertions cannot race a timer.

expectEqual(OriginalPointerPipeline.diagnosticStep, 0.1,
            "a raw step is reported from 0.1 of the surface")

var opAccumulator = PointerFrameAccumulator()
expect(opAccumulator.append(CGPoint(x: 1, y: 2)), "the first movement starts a delivery frame")
expect(!opAccumulator.append(CGPoint(x: 3, y: 4)), "a second movement joins the same frame")
expectEqual(opAccumulator.count, 1, "two movements in one tick are one delivery frame")
expectEqual(opAccumulator.drainDelta(), CGPoint(x: 4, y: 6), "the frame carries the sum of both movements")
expectEqual(opAccumulator.count, 0, "the frame is gone after the tick")
expect(!opAccumulator.hasPending, "an empty accumulator has nothing pending")

var opSpread = PointerFrameAccumulator()
opSpread.append(CGPoint(x: 3, y: 6), spreadOver: 3)
expectEqual(opSpread.count, 3, "a movement spread over three frames makes three frames")
expectEqual(opSpread.drain(), CGPoint(x: 3, y: 6), "the three frames add up to the movement")
var opClampSpread = PointerFrameAccumulator()
opClampSpread.append(CGPoint(x: 4, y: 0), spreadOver: 9)
expectEqual(opClampSpread.count, 3, "the original never spreads a movement over more than three frames")

var opArbiter = PointerGestureArbiter()
expectEqual(PointerGestureArbiter.limit(previousDistance: 0.025), 0.004,
            "the limit of the original is 0.025 * 0.16 = 0.004")
expectEqual(PointerGestureArbiter.limit(previousDistance: 0.001), 0.0015,
            "a small previous distance clamps to 0.0015")
expectEqual(PointerGestureArbiter.limit(previousDistance: 1), 0.006,
            "a large previous distance clamps to 0.006")
expect(!opArbiter.update(travelDistance: 0.003), "a travel below the limit is not a movement")
expect(!opArbiter.isDecided, "and the gesture stays undecided")
expect(opArbiter.update(travelDistance: 0.0041), "a travel above the limit is a movement")
expect(opArbiter.isDecided, "the decision is latched")
expect(opArbiter.update(travelDistance: 0), "a decided gesture stays decided")
expect(!opArbiter.hasGrown, "a travel below the dead distance of 0.025 does not veto a tap")
expect(opArbiter.update(travelDistance: 0.03), "a travel above 0.025 does")
expect(opArbiter.hasGrown, "and the flag handleTouchEnd reads is latched")
opArbiter.reset()
expect(!opArbiter.isDecided && !opArbiter.hasGrown, "a new gesture clears both flags")
expectEqual(opArbiter.previousDistance, 0.025, "the distance of the original is never written")

var opSuppression = OriginalPointerSuppression()
opSuppression.postClickFreezeDuration = 0.12
opSuppression.setTouchSurfacePressed(true, suppressesPointerMovement: true, at: 10)
expect(opSuppression.shouldSuppress(at: 11, isDragLockActive: false),
       "a press that suppresses freezes the pointer")
opSuppression.setTouchSurfacePressed(false, suppressesPointerMovement: true, at: 20)
expect(opSuppression.shouldSuppress(at: 20.05, isDragLockActive: false),
       "the pointer stays still after the release")
expect(!opSuppression.shouldSuppress(at: 20.13, isDragLockActive: false),
       "and moves again after the freeze of 0.12 s")
opSuppression.setTouchSurfacePressed(false, suppressesPointerMovement: false, at: 30)
expect(!opSuppression.shouldSuppress(at: 30.01, isDragLockActive: false),
       "a release that does not suppress freezes nothing")
opSuppression.noteClick(at: 40)
expect(opSuppression.shouldSuppressAfterClick(at: 40.05),
       "the pointer stays still for 0.09 s after a click")
expect(!opSuppression.shouldSuppressAfterClick(at: 40.1), "and moves again after that")
expect(!opSuppression.shouldSuppressAfterClick(at: 40.05, source: 1),
       "the guard of moveCursor does not apply to source 1")

let opDefaults = OriginalPointerSettings.defaults
expectEqual(opDefaults.deadzone, 0.001,
            "the dead zone of the original is the base of the jitter radius")
expectEqual(opDefaults.sensitivity, 1, "the sensitivity of the original is 1")
expectEqual(opDefaults.response, .balanced, "the original starts on the balanced response")
expectEqual(opDefaults.postClickFreeze, 0.12, "the click freeze of the original is 0.12 s")
let opCurve = opDefaults.curve
expect(abs(opCurve.response(at: 0.5) - 0.75) < 1e-12,
       "the response of the original at half speed is 0.75")
expect(abs(opCurve.gain(at: 0) - 0.54) < 1e-12, "a movement at rest is worth 0.54")
expect(abs(opCurve.gain(at: 1) - 1.24) < 1e-12, "the fastest movement is worth 1.24")
expect(abs(opCurve.gain(at: 0.5) - 1.065) < 1e-12, "half speed is worth 1.065")
var opTooLong = OriginalPointerSettings.defaults
opTooLong.postClickFreeze = 5
expectEqual(opTooLong.clamped.postClickFreeze, 0.25, "the freeze is clamped to 0.25 s")

// The gain chain: distance 0.01 over the default interval of 1/60 s is a
// speed of 0.6 surfaces a second, so progress 0.5, response 0.75, gain 1.065,
// times the speed tier 930.
let opCheckQueue = DispatchQueue(label: "selfcheck.pointer-delivery")
opCheckQueue.suspend()
let opCheckDelivery = OriginalPointerDelivery(queue: opCheckQueue)
var opDelivered: [(dx: Double, dy: Double)] = []
opCheckDelivery.onMove = { dx, dy, _, _ in opDelivered.append((dx, dy)) }
opCheckDelivery.setGain(OriginalPointerGain(curve: opCurve, speed: 930))
opCheckDelivery.enqueue(CGPoint(x: 0.01, y: 0))
opCheckDelivery.deliverNow(flushAll: true)
expectEqual(opDelivered.count, 1, "one delivery frame is delivered once")
if let opFirst = opDelivered.first {
    expect(abs(opFirst.dx - 0.01 * 1.065 * 930) < 1e-6,
           "the gain chain of the original (got \(opFirst.dx))")
    expectEqual(opFirst.dy, 0, "a movement along x carries no y")
}

// The switches: both axes negated, the sensitivity raised to 0.1 and the drag
// lock multiplied by 1.08.
let opInvertedQueue = DispatchQueue(label: "selfcheck.pointer-delivery.invert")
opInvertedQueue.suspend()
let opInvertedDelivery = OriginalPointerDelivery(queue: opInvertedQueue)
var opInvertedMoves: [(dx: Double, dy: Double)] = []
opInvertedDelivery.onMove = { dx, dy, _, _ in opInvertedMoves.append((dx, dy)) }
opInvertedDelivery.setGain(OriginalPointerGain(curve: opCurve,
                                             speed: 930,
                                             sensitivity: 0.01,
                                             isDragLockActive: true,
                                             invertX: true,
                                             invertY: true))
opInvertedDelivery.enqueue(CGPoint(x: 0.01, y: 0.02))
opInvertedDelivery.deliverNow(flushAll: true)
if let opMove = opInvertedMoves.first {
    expect(opMove.dx < 0 && opMove.dy < 0, "both axes are negated by the invert switches")
    // The distance of the frame is hypot(0.01, 0.02) = 0.0224, which over
    // 1/60 s is faster than 1.175 surfaces a second: the progress is 1, the
    // response 1 and the gain 1.24.
    let expected = 0.01 * 1.24 * 930 * 0.1 * 1.08
    expect(abs(-opMove.dx - expected) < 1e-6,
           "the sensitivity floor and the drag lock apply (got \(-opMove.dx))")
}

// A suppressed pointer delivers nothing.
let opBlockedQueue = DispatchQueue(label: "selfcheck.pointer-delivery.blocked")
opBlockedQueue.suspend()
let opBlockedDelivery = OriginalPointerDelivery(queue: opBlockedQueue)
var opBlockedMoves = 0
opBlockedDelivery.onMove = { _, _, _, _ in opBlockedMoves += 1 }
var opBlockingSuppression = OriginalPointerSuppression()
opBlockingSuppression.setTouchSurfacePressed(true, suppressesPointerMovement: true, at: 0)
opBlockedDelivery.setSuppression(opBlockingSuppression)
opBlockedDelivery.setGain(OriginalPointerGain(curve: opCurve, speed: 930))
opBlockedDelivery.enqueue(CGPoint(x: 0.01, y: 0))
opBlockedDelivery.deliverNow(flushAll: true)
expectEqual(opBlockedMoves, 0, "a suppressed pointer delivers nothing")

// The per frame model: a contact that does not travel never moves the
// pointer, a contact that travels does, and a cancelled gesture drops what
// the delivery still holds.
let opPipelineQueue = DispatchQueue(label: "selfcheck.pointer-pipeline")
opPipelineQueue.suspend()
let opPipelineDelivery = OriginalPointerDelivery(queue: opPipelineQueue)
var opPipelineMoves: [(dx: Double, dy: Double)] = []
opPipelineDelivery.onMove = { dx, dy, _, _ in opPipelineMoves.append((dx, dy)) }
opPipelineDelivery.setGain(OriginalPointerGain(curve: opCurve, speed: 930))
let opPipeline = OriginalPointerPipeline(delivery: opPipelineDelivery)
for index in 0..<12 {
    opPipeline.process(OriginalPointerPipeline.Frame(position: CGPoint(x: 0.5, y: 0.5),
                                                   pressure: 0.3,
                                                   state: 1),
                     at: 100 + Double(index) * 0.015)
}
opPipelineDelivery.deliverNow(flushAll: true)
expectEqual(opPipelineMoves.count, 0, "a contact that does not travel never moves the pointer")
expect(opPipeline.isTracking, "the contact is being followed")
expect(!opPipeline.isDecided, "and it is not decided as a movement")

for index in 1...12 {
    opPipeline.process(OriginalPointerPipeline.Frame(position: CGPoint(x: 0.5 + Double(index) * 0.01,
                                                                    y: 0.5),
                                                   pressure: 0.3,
                                                   state: 1),
                     at: 102 + Double(index) * 0.015)
}
opPipelineDelivery.deliverNow(flushAll: true)
expect(opPipelineMoves.count > 0, "a contact that travels moves the pointer")
expect(opPipeline.isDecided, "and it is decided as a movement")
let opTravelX = opPipelineMoves.reduce(0) { $0 + $1.dx }
expect(opTravelX > 0, "the pointer follows the finger to the right")

let opBeforeCancel = opPipelineMoves.count
for index in 1...3 {
    opPipeline.process(OriginalPointerPipeline.Frame(position: CGPoint(x: 0.62 + Double(index) * 0.01,
                                                                    y: 0.5),
                                                   pressure: 0.3,
                                                   state: 1),
                     at: 104 + Double(index) * 0.015)
}
opPipeline.cancel()
opPipelineDelivery.deliverNow(flushAll: true)
expectEqual(opPipelineMoves.count, opBeforeCancel, "a cancelled gesture delivers nothing")
expect(!opPipeline.isTracking, "and the contact is forgotten")
expect(!opPipeline.isDecided, "and the arbiter is cleared")

// A contact that is still inside the first 0.145 s but has already travelled
// further than the hold threshold is not held: the pointer moves at once.
let opGateQueue = DispatchQueue(label: "selfcheck.pointer-gate")
opGateQueue.suspend()
let opGateDelivery = OriginalPointerDelivery(queue: opGateQueue)
var opGateMoves: [(dx: Double, dy: Double)] = []
opGateDelivery.onMove = { dx, dy, _, _ in opGateMoves.append((dx, dy)) }
opGateDelivery.setGain(OriginalPointerGain(curve: opCurve, speed: 930))
let opGate = OriginalPointerPipeline(delivery: opGateDelivery)
opGate.process(OriginalPointerPipeline.Frame(position: CGPoint(x: 0.5, y: 0.5),
                                          pressure: 0.3,
                                          state: 1),
             at: 200)
opGate.process(OriginalPointerPipeline.Frame(position: CGPoint(x: 0.51, y: 0.5),
                                          pressure: 0.3,
                                          state: 1),
             at: 200.015)
opGate.process(OriginalPointerPipeline.Frame(position: CGPoint(x: 0.52, y: 0.5),
                                          pressure: 0.3,
                                          state: 1),
             at: 200.030)
opGateDelivery.deliverNow(flushAll: true)
expect(opGateMoves.count > 0,
       "a young contact that travels further than the hold threshold moves the pointer")

// MARK: - What a click has to do about the application under the pointer

expectEqual(ClickActivation.decide(layer: 0, isActive: false, hasApplication: true), .activate,
            "a window of an application that is not in front has to be activated")
expectEqual(ClickActivation.decide(layer: 0, isActive: true, hasApplication: true), .alreadyActive,
            "a window of the application in front needs no activation")
expectEqual(ClickActivation.decide(layer: 25, isActive: false, hasApplication: true), .notActivatable,
            "a window above the normal layer handles its own clicks")
expectEqual(ClickActivation.decide(layer: nil, isActive: false, hasApplication: true), .noWindow,
            "an entry without a layer is no window to activate")
expectEqual(ClickActivation.decide(layer: 0, isActive: false, hasApplication: false), .noWindow,
            "a window that names no running application cannot be activated")

// MARK: - A press whose release never came

var pressLedger = InjectedPressLedger()
expect(!pressLedger.isStale(button: .left, systemIsDown: true, counter: 7),
       "a button this app never pressed is not a stale press of this app")
pressLedger.note(button: .left, pressed: true, counter: 7)
expect(pressLedger.isStale(button: .left, systemIsDown: true, counter: 7),
       "a press of this app that is still down and that nobody else touched is stale")
expect(!pressLedger.isStale(button: .left, systemIsDown: false, counter: 7),
       "a press the system reports as up is not stale")
expect(!pressLedger.isStale(button: .left, systemIsDown: true, counter: 8),
       "a press that another press came after is not this app own")
expect(!pressLedger.isStale(button: .right, systemIsDown: true, counter: 7),
       "another button that is down is not this press")
pressLedger.note(button: .left, pressed: false, counter: 7)
expect(!pressLedger.isStale(button: .left, systemIsDown: true, counter: 7),
       "a press this app released is not stale")
expect(pressLedger.pressed.isEmpty, "the ledger forgets a released button")

// MARK: - A modifier this app left down

var modifierLedger = InjectedModifierLedger()
expect(modifierLedger.staleFlags(system: [.maskCommand]).isEmpty,
       "a modifier this app never pressed is not stale")
modifierLedger.note(pressed: [.maskCommand])
expect(modifierLedger.staleFlags(system: [.maskCommand]) == [.maskCommand],
       "a modifier this app pressed and never released is stale while the system still has it")
expect(modifierLedger.staleFlags(system: []).isEmpty,
       "a modifier the system no longer has is not stale")
modifierLedger.note(pressed: [.maskShift])
expect(modifierLedger.staleFlags(system: [.maskCommand, .maskShift]) == [.maskCommand, .maskShift],
       "every modifier this app left down is stale")
modifierLedger.note(released: [.maskCommand])
expect(modifierLedger.staleFlags(system: [.maskCommand, .maskShift]) == [.maskShift],
       "a modifier this app released is not stale any more")
modifierLedger.note(released: [.maskShift])
expect(modifierLedger.staleFlags(system: [.maskCommand, .maskShift]).isEmpty,
       "nothing is stale once every modifier was released")

// The release of a shortcut has to walk the modifier keys back: a key up
// that only carries their flags leaves them down, and every click that
// follows is a modified one.  This is what the paste action and the system
// actions rely on.
// A press and a release get a source of their own, so that the button state
// a cached source carries cannot drift from the one of the system.
if let source = InputInjector.freshPointerSource(),
   let event = InputInjector.mouseEvent(.left, pressed: true, at: CGPoint(x: 10, y: 10), source: source) {
    expectEqual(event.getIntegerValueField(.eventSourceUserData), InputInjector.ownEventTag,
                "a mouse event from a source of its own is tagged like every other one")
    expectEqual(event.getIntegerValueField(.mouseEventClickState), 1,
                "…and carries its click state")
} else {
    expect(false, "a pointer source can be created")
}

let pasteRelease = InputInjector.keyEvents(code: 0x09,
                                            modifiers: [.command],
                                            pressed: false,
                                            originalModifierKeys: false)
expectEqual(pasteRelease.count, 2,
            "the release of Command-V is the key up and the release of the modifier key")
expect(pasteRelease.contains { event in
           event.type == .flagsChanged
               && event.getIntegerValueField(.keyboardEventKeycode) == 0x37
       },
       "…and the Command key itself is released")
expect(pasteRelease.last?.flags.isEmpty == true,
       "…and the last event leaves no modifier in the flags")

// MARK: - The resampler of the voice path

// A rate that needs no resampling is passed through.
var sincIdentity = WindowedSincResampler(inputRate: 48_000, outputRate: 48_000)
expectEqual(sincIdentity.process([0.1, -0.2, 0.3]), [0.1, -0.2, 0.3],
            "a resampler that does not have to resample returns its input")

// The count of the output follows the ratio.
var sincCount = WindowedSincResampler(inputRate: 16_000, outputRate: 48_000)
let sincChunk = [Float](repeating: 0.25, count: 160)
let sincOut = sincCount.process(sincChunk)
expect(abs(sincOut.count - 480) <= 8,
       "three times the rate gives about three times the samples (\(sincOut.count))")

// A constant goes through unchanged: every phase of the filter sums to one.
// The first samples are the silence before the signal starts and the step
// that follows, so they are skipped.
var sincDC = WindowedSincResampler(inputRate: 16_000, outputRate: 48_000)
let dcOut = sincDC.process([Float](repeating: 0.5, count: 800))
let dcSettled = dcOut.dropFirst(400)
expect(dcSettled.allSatisfy { abs($0 - 0.5) < 0.002 },
       "a constant comes out of the filter as the same constant")

// The top of the speech band survives.  Linear interpolation is a sinc
// squared, which costs about 8 dB at 8 kHz; a windowed sinc keeps the band.
func sine(_ frequency: Double, rate: Double, count: Int, amplitude: Float) -> [Float] {
    (0..<count).map { amplitude * Float(sin(2 * Double.pi * frequency * Double($0) / rate)) }
}
// The level is read from the tone itself over a whole number of periods: the
// peak of an interpolated signal still lands on the input samples and says
// nothing about the filter.
func toneAmplitude(_ samples: [Float], frequency: Double, rate: Double) -> Float {
    var re = 0.0
    var im = 0.0
    for (index, sample) in samples.enumerated() {
        let phase = 2 * Double.pi * frequency * Double(index) / rate
        re += Double(sample) * cos(phase)
        im += Double(sample) * sin(phase)
    }
    return Float(2 * (re * re + im * im).squareRoot() / Double(samples.count))
}
// A third of the input rate: three samples per period at 16 kHz and nine at
// 48 kHz, so a whole number of periods can be taken from both.
let bandFrequency = 16_000.0 / 3
let bandEdge = sine(bandFrequency, rate: 16_000, count: 900, amplitude: 0.9)
var sincBand = WindowedSincResampler(inputRate: 16_000, outputRate: 48_000)
let sincBandOut = Array(sincBand.process(bandEdge).dropFirst(400).prefix(1_620))
var linearBand = LinearResampler(inputRate: 16_000, outputRate: 48_000)
let linearBandOut = Array(linearBand.process(bandEdge).dropFirst(400).prefix(1_620))
let sincLevel = toneAmplitude(sincBandOut, frequency: bandFrequency, rate: 48_000)
let linearLevel = toneAmplitude(linearBandOut, frequency: bandFrequency, rate: 48_000)
expect(abs(sincLevel - 0.9) < 0.03,
       "a tone a third of the way up the band keeps its level through the windowed sinc (\(sincLevel))")

// The same at a frequency where a timing error costs next to nothing: if the
// level is off here, the filter itself is wrong and not its timing.
let lowFrequency = 1_000.0
let lowTone = sine(lowFrequency, rate: 16_000, count: 2_400, amplitude: 0.9)
var sincLow = WindowedSincResampler(inputRate: 16_000, outputRate: 48_000)
let sincLowOut = Array(sincLow.process(lowTone).dropFirst(400).prefix(4_800))
let lowLevel = toneAmplitude(sincLowOut, frequency: lowFrequency, rate: 48_000)
expect(abs(lowLevel - 0.9) < 0.02,
       "a 1 kHz tone keeps its level through the windowed sinc (\(lowLevel))")
expect(linearLevel < 0.7,
       "…while linear interpolation loses it (\(linearLevel))")

// Chunking does not change the result: the filter keeps what it needs.
let stream = sine(1_000, rate: 16_000, count: 1_200, amplitude: 0.5)
var sincWhole = WindowedSincResampler(inputRate: 16_000, outputRate: 48_000)
let wholeOut = sincWhole.process(stream)
var sincPieces = WindowedSincResampler(inputRate: 16_000, outputRate: 48_000)
var piecesOut: [Float] = []
for start in stride(from: 0, to: stream.count, by: 100) {
    piecesOut += sincPieces.process(Array(stream[start..<min(start + 100, stream.count)]))
}
expect(abs(piecesOut.count - wholeOut.count) <= 1,
       "a stream cut into chunks produces the same samples, give or take the last one (\(piecesOut.count) vs \(wholeOut.count))")
let sharedCount = min(piecesOut.count, wholeOut.count)
var worstDifference: Float = 0
for index in 0..<sharedCount {
    worstDifference = max(worstDifference, abs(piecesOut[index] - wholeOut[index]))
}
expect(worstDifference < 1e-3,
       "…and every sample the two share is the same (largest difference \(worstDifference))")

// MARK: - Driving the Typeless application

// The shortcuts of the three modes, as the macOS version of Typeless ships
// them.
expectEqual(TypelessShortcut.keys(for: .dictate), [0x3F], "dictation is Fn")
expectEqual(TypelessShortcut.keys(for: .translate), [0x3F, 0x38],
            "translation is Fn and the left Shift")
expectEqual(TypelessShortcut.keys(for: .ask), [0x3F, 0x31],
            "asking anything is Fn and Space")

let dictatePress = TypelessShortcut.pressEvents(for: .dictate)
expectEqual(dictatePress.count, 1, "the shortcut of dictation is one modifier key")
expect(dictatePress.allSatisfy { $0.type == .flagsChanged }, "…and it is a modifier event")

let askPress = TypelessShortcut.pressEvents(for: .ask)
expectEqual(askPress.count, 2, "the shortcut of asking anything is the modifier and the key")
expect(askPress.contains { $0.type == .keyDown }, "…and the key goes down")
let askRelease = TypelessShortcut.releaseEvents(for: .ask)
expect(askRelease.contains { $0.type == .keyUp }, "…and comes up again")
expect(askRelease.contains { $0.type == .flagsChanged }, "…together with the modifier")

expectEqual(TypelessShortcut.finishEvents().count, 2,
            "finishing a session is a press and a release of Fn")

// One short press names dictation; its shortcut goes out once no further
// press came.
var typeless = TypelessShortcutController()
expect(typeless.handle(.press(at: 0)).isEmpty, "a press starts nothing by itself")
expect(typeless.handle(.release(at: 0.1)).isEmpty, "a short release only counts")
expectEqual(typeless.presses, 1, "…and the count says so")
expectEqual(typeless.handle(.tick(at: 0.7)), [.invoke(.dictate)],
            "one short press invokes dictation")
expectEqual(typeless.presses, 0, "…and the count starts over")

// A hold is the user speaking; its release finishes the session.
expect(typeless.handle(.press(at: 1.0)).isEmpty, "a press waits for its duration")
expectEqual(typeless.handle(.tick(at: 1.4)), [.captureBegan],
            "a press held past the threshold is the user speaking")
expectEqual(typeless.handle(.release(at: 3.0)), [.captureEnded, .commit],
            "releasing that hold finishes the session")

// Two and three short presses name the other two modes.
var translate = TypelessShortcutController()
_ = translate.handle(.press(at: 0))
_ = translate.handle(.release(at: 0.1))
_ = translate.handle(.press(at: 0.2))
_ = translate.handle(.release(at: 0.3))
expectEqual(translate.handle(.tick(at: 0.9)), [.invoke(.translate)],
            "two short presses invoke translation")

var ask = TypelessShortcutController()
for index in 0..<3 {
    _ = ask.handle(.press(at: Double(index) * 0.2))
    _ = ask.handle(.release(at: Double(index) * 0.2 + 0.1))
}
expectEqual(ask.handle(.tick(at: 1.2)), [.invoke(.ask)],
            "three short presses invoke asking anything")

// A hold names no mode; it is the user speaking and nothing else.
var holdFirst = TypelessShortcutController()
_ = holdFirst.handle(.press(at: 0))
expectEqual(holdFirst.handle(.tick(at: 0.5)), [.captureBegan],
            "a hold is the user speaking")
expectEqual(holdFirst.handle(.release(at: 2)), [.captureEnded, .commit],
            "…and its release finishes the session")
expectEqual(holdFirst.presses, 0, "…without naming a mode")

// Nothing here asks whether a session is open: a press after a session that
// ended inside Typeless works as the very first one did.
var again = TypelessShortcutController()
_ = again.handle(.press(at: 0))
_ = again.handle(.release(at: 0.1))
_ = again.handle(.tick(at: 0.7))
_ = again.handle(.press(at: 1.0))
_ = again.handle(.release(at: 1.1))
expectEqual(again.presses, 1, "a short press after a mode was invoked counts again")
expectEqual(again.handle(.tick(at: 1.7)), [.invoke(.dictate)],
            "…and invokes it again")

// A hold that is never released keeps the audio flowing and is announced once.
var stuck = TypelessShortcutController()
_ = stuck.handle(.press(at: 0))
expectEqual(stuck.handle(.tick(at: 0.5)), [.captureBegan], "a hold starts the audio")
expect(stuck.handle(.tick(at: 200)).isEmpty, "…and is announced only once")

// MARK: - The contact MultitouchSupport reports

// The layout is the one the reference reads in the touch handling
//. The stride between two contacts of a frame is 0x60: a
// struct that stops earlier makes every contact after the first of a frame
// read sixteen bytes too early, and the pointer follows garbage.
expectEqual(MemoryLayout<MTTouch>.stride, 96, "two contacts of a frame are 96 bytes apart")
expectEqual(MemoryLayout<MTTouch>.size, 96, "and one contact fills all of them")
expectEqual(MemoryLayout<MTTouch>.offset(of: \MTTouch.state) ?? -1, 20, "the state is at 0x14")
expectEqual(MemoryLayout<MTTouch>.offset(of: \MTTouch.normalizedPositionX) ?? -1, 32, "the position is at 0x20")
expectEqual(MemoryLayout<MTTouch>.offset(of: \MTTouch.majorRadius) ?? -1, 60, "the first radius is at 0x3c")
expectEqual(MemoryLayout<MTTouch>.offset(of: \MTTouch.minorRadius) ?? -1, 64, "the second radius is at 0x40")
expectEqual(MemoryLayout<MTTouch>.offset(of: \MTTouch.pressure) ?? -1, 92, "the pressure is at 0x5c")

// A contact that reports no pressure is a finger that hovers above the
// surface; the reference clamps what it reads to 1 and treats 0 as none.
var hovering = MTTouch()
expect(hovering.normalizedPressure == nil, "a contact without a pressure is not a finger")
hovering.pressure = -1
expect(hovering.normalizedPressure == nil, "and neither is one with a negative pressure")
hovering.pressure = 0.4
expectEqual(hovering.normalizedPressure, Double(Float(0.4)), "a contact that touches reports its pressure")
hovering.pressure = 12.96
expectEqual(hovering.normalizedPressure, 1, "and it is clamped to 1")

// The contact area is the product of the two radii, the way the reference
// derives it.
hovering.majorRadius = 9.12
hovering.minorRadius = 6.82
expectEqual(hovering.contactArea ?? 0, Double(Float(9.12)) * Double(Float(6.82)), "the area is the product of the two radii")
hovering.minorRadius = 0
expect(hovering.contactArea == nil, "a contact without a radius has no area")
hovering.majorRadius = -9.12
hovering.minorRadius = 6.82
expectEqual(hovering.contactArea ?? 0, Double(Float(9.12)) * Double(Float(6.82)), "and a negative radius gives the same area")

// The pressure the pointer is fed is a constant: what MultitouchSupport
// reports swings from frame to frame and drives the jitter radius.
expectEqual(MultitouchTouchSource.contactPressure, 0.25, "the pointer is fed a constant pressure")

// The pressure below which a contact is a finger that is near the surface but
// not on it: a hover reads 0.07 to 0.38, a hover very close 0.45 to 0.85, and
// a finger that touches 0.85 to 2.5.
expectEqual(MultitouchTouchSource.minimumContactPressure, 0.85,
            "a contact below 0.85 is not a finger on the surface")

// MARK: - The settings of the old name

// The app used to carry another name: its preferences domain and the prefix
// of every key carried that name, so a plain rename would have left the user
// without a single setting.
do {
    let oldName = "test.mac-sir.old"
    let newName = "test.mac-sir.new"
    let old = UserDefaults(suiteName: oldName)!
    old.set(0.001, forKey: "a1962remote.original.deadzone")
    old.set(1, forKey: "a1962remote.touch.holdToRightClick")
    old.set("kept", forKey: "unprefixed.key")
    let new = UserDefaults(suiteName: newName)!
    let moved = LegacySettingsMigration.run(defaults: new, oldDomain: oldName, newDomain: newName)
    expectEqual(moved, 3, "every setting of the old name is copied")
    expectEqual(new.double(forKey: "mac-sir.original.deadzone"), 0.001, "the prefix of a key follows the new name")
    expectEqual(new.integer(forKey: "mac-sir.touch.holdToRightClick"), 1, "and so does the next one")
    expectEqual(new.string(forKey: "unprefixed.key"), "kept", "a key without the prefix is copied as it is")
    expectEqual(LegacySettingsMigration.run(defaults: new, oldDomain: oldName, newDomain: newName), 0,
                "it runs once")
    expect(new.bool(forKey: LegacySettingsMigration.doneKey),
           "the marker of the copy is set when the old domain could be read")
    new.removePersistentDomain(forName: newName)
    old.removePersistentDomain(forName: oldName)
}

// MARK: - The markers of the one time migrations

// A marker that is set before the read it guards closes the door for ever: a
// read that fails once would never be tried again.  The marker is set only
// when the read went through, so the next start tries again.
do {
    // A home of its own, so the preferences of the reference implementation are the ones
    // of the test and not the ones of the machine.  Every part gets a home
    // of its own, so the preferences of one part do not answer for another.
    func homeOfTheTest() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mac-sir-selftest-home-\(UUID().uuidString)", isDirectory: true)
    }
    func writeOriginalPreferences(_ values: [String: Any], in home: URL) throws {
        let preferences = home.appendingPathComponent("Library/Preferences/\(OriginalPointerImport.domain).plist")
        try FileManager.default.createDirectory(at: preferences.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: values,
                                                       format: .xml,
                                                       options: 0)
        try data.write(to: preferences)
    }
    func withTheHome(_ home: URL, _ body: () -> Void) {
        setenv("CFFIXED_USER_HOME", home.path, 1)
        body()
        unsetenv("CFFIXED_USER_HOME")
    }

    // The copy of the settings of the old name: an old domain that cannot be
    // read leaves the copy open.
    let absentName = "test.mac-sir.absent"
    let newName = "test.mac-sir.absent-new"
    let new = UserDefaults(suiteName: newName)!
    new.removePersistentDomain(forName: newName)
    expectEqual(LegacySettingsMigration.run(defaults: new, oldDomain: absentName, newDomain: newName), 0,
                "an old domain that cannot be read copies nothing")
    expect(!new.bool(forKey: LegacySettingsMigration.doneKey),
           "and the marker of the copy is not set")
    expectEqual(LegacySettingsMigration.run(defaults: new, oldDomain: absentName, newDomain: newName), 0,
                "the next start tries again")
    expect(!new.bool(forKey: LegacySettingsMigration.doneKey),
           "and the marker of the copy is still not set")
    new.removePersistentDomain(forName: newName)

    // The geometry of the ring of the reference is adopted once.
    let ringHome = homeOfTheTest()
    defer { try? FileManager.default.removeItem(at: ringHome) }
    let ringMarker = "mac-sir.pointer.ringGeometryFromLegacy"
    let standard = UserDefaults.standard
    let savedRing = standard.object(forKey: ringMarker)
    standard.removeObject(forKey: ringMarker)
    withTheHome(ringHome) {
        _ = PointerSettingsStorage.load(from: standard)
    }
    expect(standard.object(forKey: ringMarker) == nil,
           "a read that fails does not set the marker of the ring geometry")
    try writeOriginalPreferences(["legacy-a1962-ring-edge-distance": 0.3], in: ringHome)
    standard.removeObject(forKey: ringMarker)
    var adopted = PointerSettings.defaults
    withTheHome(ringHome) {
        adopted = PointerSettingsStorage.load(from: standard)
    }
    expect(standard.bool(forKey: ringMarker),
           "a read that goes through sets the marker of the ring geometry")
    expectEqual(adopted.edgeScrollWidth, 0.2,
                "and the width of the band is the ring of the original")
    if let savedRing = savedRing {
        standard.set(savedRing, forKey: ringMarker)
    } else {
        standard.removeObject(forKey: ringMarker)
    }

    // The values of the reference are imported once.
    let importHome = homeOfTheTest()
    defer { try? FileManager.default.removeItem(at: importHome) }
    let importSuite = "selfcheck.original-import"
    let importDefaults = UserDefaults(suiteName: importSuite)!
    importDefaults.removePersistentDomain(forName: importSuite)
    var firstStore: OriginalPointerSettingsStore!
    withTheHome(importHome) {
        firstStore = OriginalPointerSettingsStore(defaults: importDefaults)
    }
    expect(!importDefaults.bool(forKey: OriginalPointerSettingsStorage.importedKey),
           "a read that fails does not set the marker of the import")
    expectEqual(firstStore.settings.sensitivity, OriginalPointerSettings.defaults.sensitivity,
                "and the settings stay the defaults")
    expect(importDefaults.object(forKey: OriginalPointerSettingsStorage.enabledKey) == nil,
           "and the defaults are not written into the domain")
    try writeOriginalPreferences(["legacy-pointer-sensitivity": 1.5], in: importHome)
    var secondStore: OriginalPointerSettingsStore!
    withTheHome(importHome) {
        secondStore = OriginalPointerSettingsStore(defaults: importDefaults)
    }
    expect(importDefaults.bool(forKey: OriginalPointerSettingsStorage.importedKey),
           "the next start sets the marker of the import when the read goes through")
    expectEqual(secondStore.settings.sensitivity, 1.5,
                "and the value of the original is taken over")
    expectEqual(importDefaults.double(forKey: OriginalPointerSettingsStorage.sensitivityKey), 1.5,
                "and is written into the domain")
    importDefaults.removePersistentDomain(forName: importSuite)

    // The dead zone the reset put back has to reach the domain: the next
    // launch finds the marker set and would fall back to the defaults.
    let resetHome = homeOfTheTest()
    defer { try? FileManager.default.removeItem(at: resetHome) }
    let resetSuite = "selfcheck.original-deadzone"
    let resetDefaults = UserDefaults(suiteName: resetSuite)!
    resetDefaults.removePersistentDomain(forName: resetSuite)
    resetDefaults.set(0.0068, forKey: OriginalPointerSettingsStorage.deadzoneKey)
    var resetStore: OriginalPointerSettingsStore!
    withTheHome(resetHome) {
        resetStore = OriginalPointerSettingsStore(defaults: resetDefaults)
    }
    expectEqual(resetStore.settings.deadzone, OriginalPointerSettings.defaults.deadzone,
                "the dead zone is put back to the value of the original")
    expectEqual(resetDefaults.double(forKey: OriginalPointerSettingsStorage.deadzoneKey),
                OriginalPointerSettings.defaults.deadzone,
                "and the value is written into the domain")
    resetDefaults.removePersistentDomain(forName: resetSuite)
} catch {
    expect(false, "the markers of the one time migrations: \(error)")
}

// MARK: - The panel that offers the app for dragging into a permission list

// The panel stays while the permission it was opened for is still missing,
// goes down the moment it turns up, and is not taken down by anything else.
expect(!AuthorizationDrag.shouldDismiss(wasGranted: false, isGranted: false),
       "the panel stays while the permission is still missing")
expect(AuthorizationDrag.shouldDismiss(wasGranted: false, isGranted: true),
       "and goes down the moment it is granted")
expect(!AuthorizationDrag.shouldDismiss(wasGranted: true, isGranted: true),
       "a panel that opened on a granted permission never had anything to wait for")
expect(!AuthorizationDrag.shouldDismiss(wasGranted: true, isGranted: false),
       "and a permission that goes away again does not take it down")

// MARK: - A press of the touch surface that is kept down

// The press of the surface arrives as the confirm button of the remote, and
// the hold follows those edges: the press bit of the touch report is only a
// short burst at the start of a press.
expectEqual(TouchPressHoldSettings.defaults.holdDuration, 1.5,
            "the surface has to stay pressed for a second and a half")
expect(TouchPressHoldSettings.defaults.isEnabled, "and the press hold is on by default")

// A press that is kept down locks the left button once the duration has passed.
var pressHold = SurfacePressHoldTracker()
expectEqual(pressHold.press(at: 0), .pass, "a press of the surface reaches the mapping")
expectEqual(pressHold.deadline, 1.5, "and the hold is timed from the press")
expect(!pressHold.fireIfDue(at: 1.4), "nothing happens before the duration")
expect(!pressHold.isLocked, "…and nothing is locked yet")
expect(pressHold.fireIfDue(at: 1.5), "a surface that stays pressed for a second and a half locks")
expect(pressHold.isLocked, "…and the left button is down from here on")
expect(!pressHold.fireIfDue(at: 3.0), "one press locks once")
expectEqual(pressHold.release(at: 3.1), .consume, "letting go does not lift the button")
expect(pressHold.isLocked, "…the lock outlives the press")
expectEqual(pressHold.deadline, nil, "…and nothing is timed any more")

// A new press is what ends it, and that press does nothing else.
expectEqual(pressHold.press(at: 4.0), .unlock, "a new press ends the lock")
expect(!pressHold.isLocked, "…and the button is up again")
expectEqual(pressHold.release(at: 4.1), .consume, "the press that ended the lock does not click")
expectEqual(pressHold.deadline, nil, "…and does not start another hold")

// A short press is an ordinary click: nothing is locked and nothing is consumed.
var shortPress = SurfacePressHoldTracker()
expectEqual(shortPress.press(at: 0), .pass, "a short press reaches the mapping")
expect(!shortPress.fireIfDue(at: 0.2), "a press that is released early locks nothing")
expectEqual(shortPress.release(at: 0.2), .pass, "…and its release reaches the mapping too")
expect(!shortPress.isLocked, "…nothing is locked")
expectEqual(shortPress.deadline, nil, "…and nothing is timed")

// A press that is released before the duration and pressed again starts over.
var restarted = SurfacePressHoldTracker()
_ = restarted.press(at: 0)
_ = restarted.release(at: 1.0)
expectEqual(restarted.press(at: 1.1), .pass, "a second press reaches the mapping")
expect(!restarted.fireIfDue(at: 2.5), "the count starts over with the second press")
expect(restarted.fireIfDue(at: 2.6), "…and reaches the duration 1.5 s after it")

// A release that arrives while the lock is on does nothing.
var stray = SurfacePressHoldTracker()
_ = stray.press(at: 0)
_ = stray.fireIfDue(at: 1.5)
expectEqual(stray.release(at: 1.6), .consume, "the release of the locking press is consumed")
expectEqual(stray.release(at: 1.7), .consume, "and so is a release that arrives while the lock is on")

// Turning the switch off while the lock is on lifts the button.
var switchedOff = SurfacePressHoldTracker()
_ = switchedOff.press(at: 0)
_ = switchedOff.fireIfDue(at: 1.5)
switchedOff.isEnabled = false
expectEqual(switchedOff.press(at: 2.0), .unlock, "the switch going off lifts the button")
expect(!switchedOff.isLocked, "…and nothing stays locked")
expectEqual(switchedOff.release(at: 2.1), .pass, "…and the edges reach the mapping again")

// A press that is never released still ends the lock on the next press.
var lostRelease = SurfacePressHoldTracker()
_ = lostRelease.press(at: 0)
_ = lostRelease.fireIfDue(at: 1.5)
expectEqual(lostRelease.press(at: 2.0), .unlock, "a press ends the lock even when the release was lost")

// reset() lifts everything.
var forgotten = SurfacePressHoldTracker()
_ = forgotten.press(at: 0)
_ = forgotten.fireIfDue(at: 1.5)
forgotten.reset()
expect(!forgotten.isLocked && !forgotten.hasFired, "reset lifts the lock")
expectEqual(forgotten.deadline, nil, "…and times nothing")

// The switch that is off never locks anything.
var offTracker = SurfacePressHoldTracker(isEnabled: false)
expectEqual(offTracker.press(at: 0), .pass, "with the switch off a press reaches the mapping")
expect(!offTracker.fireIfDue(at: 5.0), "…and nothing ever locks")
expectEqual(offTracker.release(at: 5.1), .pass, "…and the release reaches the mapping too")


// --- the work of the input sources and of the capture ----------------------
// The changes of this round are pinned here against the way the code did it
// before: the old way and the new way have to give the very same result.

// The line of the packet panel.  It is built out of a table of the bytes
// now, and it was built out of a format string before.
func legacyPacketLine(for packet: HCIPacket) -> String {
    let stamp = packet.timeOfDay.map { time -> String in
        let seconds = Int(time)
        let milliseconds = Int((time - Double(seconds)) * 1000)
        return String(format: "%02d:%02d:%02d.%03d",
                      seconds / 3600 % 24, seconds / 60 % 60, seconds % 60, milliseconds)
    } ?? "--:--:--.---"
    let arrow = packet.direction == .recv ? "←" : "→"
    let handle = String(format: "0x%04X", packet.connectionHandle)
    let hex = packet.bytes.prefix(24).map { String(format: "%02X", $0) }.joined(separator: " ")
    let more = packet.bytes.count > 24 ? " …" : ""
    return "\(stamp) \(arrow) \(handle) \(HCIPacketFormatter.typeName(packet.packetType)) len=\(packet.bytes.count) \(hex)\(more)"
}

let formatterPackets: [HCIPacket] = [
    HCIPacket(direction: .recv, connectionHandle: 0x004B, deviceName: "Siri Remote",
               bytes: [0x02, 0x4B, 0x20, 0x14, 0x00], timeOfDay: 3_723.456),
    HCIPacket(direction: .send, connectionHandle: 0x0001, bytes: [0x01, 0x02]),
    HCIPacket(direction: .recv, connectionHandle: 0xFFFF, bytes: []),
    HCIPacket(direction: .recv, connectionHandle: 1, bytes: [UInt8](repeating: 0xAB, count: 24)),
    HCIPacket(direction: .recv, connectionHandle: 1, bytes: [UInt8](repeating: 0xAB, count: 40)),
    HCIPacket(direction: .recv, connectionHandle: 1, bytes: (0...255).map { UInt8($0) }, timeOfDay: 0),
    HCIPacket(direction: .recv, connectionHandle: 1, bytes: [0x01], timeOfDay: 86_399.999),
    HCIPacket(direction: .recv, connectionHandle: 1, bytes: [0x01], timeOfDay: -0.5),
    HCIPacket(direction: .recv, connectionHandle: 1, bytes: [0x01], timeOfDay: -3_700.5),
    HCIPacket(direction: .send, connectionHandle: 0, bytes: [0x03], timeOfDay: 3_600.0)
]
var formatterCompared = 0
var formatterMismatches = 0
for packet in formatterPackets {
    formatterCompared += 1
    if legacyPacketLine(for: packet) != HCIPacketFormatter.line(for: packet) {
        formatterMismatches += 1
    }
}
expectEqual(formatterMismatches, 0,
            "the line of the panel is the same as the one of the format string")
expect(formatterCompared == formatterPackets.count && formatterCompared >= 10,
       "the line of the panel was compared with the old way")

// A record that starts in front of the buffer is not read at all.
let offsetFrame = HCIFrameCodec.encode(HCIPacket(direction: .recv, connectionHandle: 0x004B,
                                          deviceName: "Test", bytes: [0x02, 0x00]))
expect(HCIFrameCodec.decode(offsetFrame, at: -1) == nil,
       "a record that starts in front of the buffer is not decoded")
expect(HCIFrameCodec.decode(offsetFrame, at: -4_096) == nil,
       "a record that starts far in front of the buffer is not decoded")
expect(HCIFrameCodec.decode(offsetFrame, at: 0) != nil,
       "the record at the start of the buffer is still decoded")

// A record that really is in front of the buffer: without the check the
// decoder would read it and would hand out a packet.
var rawBehind = [UInt8](repeating: 0, count: 128)
let recordInFront = HCIFrameCodec.encode(HCIPacket(direction: .recv, connectionHandle: 0x004B,
                                          deviceName: "Test", bytes: [0x02, 0x00]))
for index in 0..<recordInFront.count {
    rawBehind[index] = recordInFront[index]
    rawBehind[index + recordInFront.count] = recordInFront[index]
}
rawBehind.withUnsafeBytes { raw in
    let view = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: raw.baseAddress!.advanced(by: recordInFront.count)),
                    count: recordInFront.count,
                    deallocator: .none)
    expect(HCIFrameCodec.decode(view, at: -recordInFront.count) == nil,
           "the record in front of the buffer is not decoded")
    expect(HCIFrameCodec.decode(view, at: 0)?.packet.bytes == [0x02, 0x00],
           "the record inside the buffer is decoded")
}

// The decoder of the touch reports reads the report where it is now, and it
// copied it before.  Both have to decode the very same contacts.
func legacyDecodeTouchPayload(_ payload: [UInt8]) -> (isPressed: Bool, contacts: [TouchContact])? {
    guard A1962ReportDecoder.touchPayloadLengths.contains(payload.count) else { return nil }
    guard payload[2] == A1962ReportDecoder.touchMarker else { return nil }
    let maximum = A1962ReportDecoder.maximumContactCount(forPayloadLength: payload.count)
    let contactCount = min(maximum, Int(payload[0]))
    guard contactCount > 0 else { return nil }
    var contacts: [TouchContact] = []
    for index in 0..<contactCount {
        let offset = A1962ReportDecoder.touchContactOffset
            + index * A1962ReportDecoder.touchContactStride
        guard offset + A1962ReportDecoder.touchContactStride <= payload.count else { break }
        let a = payload[offset]
        let b = payload[offset + 1]
        let c = payload[offset + 2]
        let low = b & 0x07
        let combined = Int(a) - Int(low) + (Int(low) << 8)
        let first = Double(combined - 230) / 1472.0
        let rawByte = Int(c)
        let signedByte = Int(Int8(bitPattern: c))
        let adjusted = signedByte < 0 ? rawByte : (rawByte + 255)
        let second = Double(adjusted - 188) / 104.0
        let contactID = UInt32(payload[offset + 5])
            | (UInt32(payload[offset + 3]) << 8)
            | (UInt32(payload[offset + 4]) << 16)
        contacts.append(TouchContact(horizontal: min(max(first, 0), 1),
                                     vertical: min(max(second, 0), 1),
                                     contactID: contactID,
                                     state: payload[offset + 5],
                                     size1: payload[offset + 3],
                                     size2: payload[offset + 4]))
    }
    guard !contacts.isEmpty else { return nil }
    return (isPressed: (payload[1] & 0x80) != 0, contacts: contacts)
}

func legacyDecodeTouchValue(_ payload: [UInt8]) -> (isPressed: Bool, contacts: [TouchContact])? {
    guard let reportID = payload.first else { return nil }
    guard A1962ReportDecoder.touchReportIDs.contains(reportID) else { return nil }
    for offset in A1962ReportDecoder.candidateOffsets(reportID: reportID, data: payload) {
        guard offset < payload.count else { continue }
        if let report = legacyDecodeTouchPayload(Array(payload[offset...])) { return report }
    }
    return nil
}

func legacyDecodeTouch(reportID: UInt8, payload: [UInt8]) -> (isPressed: Bool, contacts: [TouchContact])? {
    guard A1962ReportDecoder.touchReportIDs.contains(reportID) else { return nil }
    if payload.first == reportID {
        return legacyDecodeTouchValue(payload)
    }
    if let report = legacyDecodeTouchPayload(payload) { return report }
    return legacyDecodeTouchPayload([reportID] + payload)
}

func sameTouchReport(_ legacy: (isPressed: Bool, contacts: [TouchContact])?,
                     _ current: A1962ReportDecoder.TouchReport?) -> Bool {
    switch (legacy, current) {
    case (nil, nil):
        return true
    case let (legacy?, current?):
        return legacy.isPressed == current.isPressed && legacy.contacts == current.contacts
    default:
        return false
    }
}

// The two frames of the real capture, with and without their report id.
let capturedTouchFrames: [[UInt8]] = [
    [0x01, 0x00, 0x32, 0x76, 0x3B, 0x09, 0x40, 0x8F, 0xC4, 0x5B, 0x09, 0x04, 0x62],
    [0x02, 0x00, 0x32, 0x7A, 0x18, 0x10, 0x54, 0x5B, 0xC0, 0x95, 0x43, 0x03, 0x09,
     0x49, 0x1D, 0x09, 0xC0, 0xB2, 0x2E, 0x84]
]
var decoderCompared = 0
var decoderMismatches = 0
func compareDecoder(_ payload: [UInt8]) {
    decoderCompared += 1
    if !sameTouchReport(legacyDecodeTouchPayload(payload),
                        A1962ReportDecoder.decodeTouchPayload(payload)) {
        decoderMismatches += 1
    }
    for reportID in A1962ReportDecoder.touchReportIDs {
        decoderCompared += 1
        if !sameTouchReport(legacyDecodeTouch(reportID: reportID, payload: payload),
                            A1962ReportDecoder.decodeTouch(reportID: reportID, payload: payload)) {
            decoderMismatches += 1
        }
    }
}
for frame in capturedTouchFrames {
    compareDecoder(frame)
    compareDecoder(Array(frame.dropFirst()))
}
// Random reports of every length: the decoder has to agree with the old
// way on all of them.
var decoderSeed: UInt64 = 0x9E37_79B9_7F4A_7C15
func nextDecoderByte() -> UInt8 {
    decoderSeed = decoderSeed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return UInt8((decoderSeed >> 33) & 0xFF)
}
for length in 0...24 {
    for _ in 0..<12 {
        var payload: [UInt8] = []
        for _ in 0..<length { payload.append(nextDecoderByte()) }
        compareDecoder(payload)
    }
}
expectEqual(decoderMismatches, 0,
            "the decoder of the touch reports reads the same contacts as before")
expect(decoderCompared >= 600,
       "the decoder of the touch reports was compared with the old way")

// The counters of the touch frames.  They counted in dictionaries before,
// and they count in arrays now: the log has to stay the same.
let touchSamples: [(state: Int32, u68: Float, pressure: Float)] = [
    (3, -16.4, 0.85), (4, 0.0, 1.25), (2, 16.6, 0.07), (5, -0.5, 2.5),
    (6, 100.5, 0.0), (3, -100.5, 25.0), (4, 0.4, 30.0), (3, -0.05, -0.05),
    (1000, 63.4, 6.35), (-5, -64.4, 12.34), (3, 64.0, 6.4), (7, -65.0, 63.9)
]
var sampleTouches: [MTTouch] = []
for _ in 0..<3 {
    for sample in touchSamples {
        var touch = MTTouch()
        touch.state = sample.state
        touch.unknown68 = sample.u68
        touch.pressure = sample.pressure
        sampleTouches.append(touch)
    }
}
var legacyStates: [Int: Int] = [:]
var legacyDensities: [Int: Int] = [:]
var legacyPressures: [Int: Int] = [:]
for touch in sampleTouches {
    legacyStates[Int(touch.state), default: 0] += 1
    legacyDensities[Int(touch.unknown68.rounded()), default: 0] += 1
    legacyPressures[Int((touch.pressure * 10).rounded()), default: 0] += 1
}
let legacyStateSection = legacyStates.keys.sorted()
    .map { "state \($0)=\(legacyStates[$0] ?? 0)" }.joined(separator: " ")
let legacyDensitySection = legacyDensities.keys.sorted()
    .map { "u68\($0)=\(legacyDensities[$0] ?? 0)" }.joined(separator: " ")
let legacyPressureSection = legacyPressures.keys.sorted().map {
    String(format: "p%.1f=%d", Double($0) / 10, legacyPressures[$0] ?? 0)
}.joined(separator: " ")
var touchCounters = MultitouchTouchCounters()
for touch in sampleTouches { touchCounters.note(touch) }
expectEqual(touchCounters.stateSection, legacyStateSection,
            "the states of the log are the same as the ones of the dictionaries")
expectEqual(touchCounters.densitySection, legacyDensitySection,
            "the densities of the log are the same as the ones of the dictionaries")
expectEqual(touchCounters.pressureSection, legacyPressureSection,
            "the pressures of the log are the same as the ones of the dictionaries")
expect(!legacyStateSection.isEmpty && !legacyDensitySection.isEmpty && !legacyPressureSection.isEmpty,
       "the counters of the touch frames counted something")

// A device that is open already must not get a second report buffer.  The
// path of a duplicate open cannot be walked without a real remote, so the
// order of the two is pinned here, in the source of the input report source.
let inputReportSourceURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("RemoteCore/A1962InputReportSource.swift")
if let inputReportSourceText = (try? Data(contentsOf: inputReportSourceURL))
    .flatMap({ String(data: $0, encoding: .utf8) }) {
    let freshness = inputReportSourceText.range(of: "let fresh = !self.devices.contains")
    let guardFresh = inputReportSourceText.range(of: "guard fresh else { return }")
    let allocation = inputReportSourceText.range(of: "UnsafeMutablePointer<UInt8>.allocate(capacity: size)")
    expect(freshness != nil && guardFresh != nil && allocation != nil,
           "the input report source still decides the freshness of a device")
    if let freshness, let guardFresh, let allocation {
        expect(freshness.lowerBound < guardFresh.lowerBound && guardFresh.lowerBound < allocation.lowerBound,
               "a device that is open already is left alone before its report buffer is allocated")
    }
} else {
    expect(false, "the source of the input report source can be read")
}

// The capture socket.  The daemon of this check is a socket of the test
// itself: the packets have to arrive, and the source must not read on a
// descriptor that has been closed - the system hands a closed descriptor out
// again.
do {
    signal(SIGPIPE, SIG_IGN)
    let path = "/tmp/msir-selftest-\(getpid()).sock"
    unlink(path)
    let server = socket(AF_UNIX, SOCK_STREAM, 0)
    expect(server >= 0, "the socket of the test is created")
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let sunLength = Int(address.sun_len)
    withUnsafeMutablePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: CChar.self, capacity: sunLength) { chars in
            // The path follows sun_len and sun_family.
            let pathStart = chars + 2
            path.withCString { source in
                _ = strncpy(pathStart, source, sunLength - 3)
            }
        }
    }
    let bound = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
            bind(server, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    expect(bound == 0, "the socket of the test is bound (errno \(errno))")
    expect(listen(server, 1) == 0, "the socket of the test listens")

    let source = HCISocketSource(socketPath: path)
    let packetLock = NSLock()
    var received: [HCIPacket] = []
    let arrived = DispatchSemaphore(value: 0)
    source.onPacket = { packet in
        packetLock.lock()
        received.append(packet)
        packetLock.unlock()
        arrived.signal()
    }
    do {
        try source.start()
        expect(true, "the source connects to the socket of the daemon")
    } catch {
        expect(false, "the source connects to the socket of the daemon: \(error)")
    }

    let client = accept(server, nil, nil)
    expect(client >= 0, "the connection of the source is accepted")
    // The read of the daemon waits at most a second: a source that does not
    // close its connection must not stop the check.
    var receiveTimeout = timeval(tv_sec: 1, tv_usec: 0)
    _ = setsockopt(client, SOL_SOCKET, SO_RCVTIMEO,
                   &receiveTimeout, socklen_t(MemoryLayout<timeval>.size))
    let sent = HCIPacket(direction: .recv, connectionHandle: 0x004B, deviceName: "Test",
                         bytes: [0x02, 0x4B, 0x20, 0x14, 0x00])
    let frame = HCIFrameCodec.encode(sent)
    _ = frame.withUnsafeBytes { raw in write(client, raw.baseAddress, raw.count) }
    expect(arrived.wait(timeout: .now() + 5) == .success,
           "the packet of the daemon arrives at the source")
    packetLock.lock()
    let firstPacket = received.first
    let receivedCount = received.count
    packetLock.unlock()
    expectEqual(firstPacket?.bytes, sent.bytes, "the packet that arrived is the one that was sent")
    expectEqual(firstPacket?.deviceName, "Test", "the name of the device arrives with the packet")

    // The source is stopped while the daemon is quiet: the read that waits
    // on the socket has to be woken up, or the stop never returns.
    let stopped = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        source.stop()
        stopped.signal()
    }
    expect(stopped.wait(timeout: .now() + 5) == .success,
           "the source stops while the daemon is quiet")

    // The connection is closed by the stop: the daemon sees the end of it.
    // The command that the source sent is still in the buffer of the daemon,
    // so the buffer is read out first.
    var endOfConnection: UInt8 = 0
    var readCount = 0
    var sawEndOfConnection = false
    while readCount < 256 {
        let readBack = read(client, &endOfConnection, 1)
        // Zero is the end of the connection, a negative value is the
        // timeout of the read: the connection is still open then.
        if readBack == 0 { sawEndOfConnection = true; break }
        if readBack < 0 { break }
        readCount += 1
    }
    expect(sawEndOfConnection, "the connection of the source is closed by the stop")

    // After the stop nothing arrives any more: the read loop has left.
    let lateFrame = HCIFrameCodec.encode(HCIPacket(direction: .recv, connectionHandle: 2,
                                          bytes: [0x01, 0x02]))
    _ = lateFrame.withUnsafeBytes { raw in write(client, raw.baseAddress, raw.count) }
    _ = arrived.wait(timeout: .now() + 0.5)
    packetLock.lock()
    let countAfterStop = received.count
    packetLock.unlock()
    expectEqual(countAfterStop, receivedCount, "no packet arrives after the stop")

    close(client)
    close(server)
    unlink(path)
}

// --- the wizard asks for the buttons the remote has (D-F1) ------------------
do {
    var session = ButtonLearnSession()
    expectEqual(ButtonLearnSession.expected, RemoteButton.a1962Inputs,
                "the wizard asks for the seven inputs of the A1962")
    expectEqual(ButtonLearnSession.expected.count, 7, "seven buttons are asked for")
    expectEqual(session.seenExpectedCount, 0, "none of them has been seen at the start")
    expect(!session.isComplete, "the wizard is not finished at the start")

    let usage = HIDUsageKey(usagePage: 0x0C, usage: 0x80)
    for button in RemoteButton.a1962Inputs {
        session.note(button: button, pressed: true, usage: usage, at: 1)
    }
    expect(session.isComplete, "seeing every expected button finishes the wizard")
    expect(session.missing.isEmpty, "nothing is missing any more")
    expectEqual(session.seenExpectedCount, 7, "all seven buttons have been seen")

    // A button that is not expected does not belong to the check: the mute
    // key is in the table of the usages, but the wizard does not wait for it.
    session.note(button: .mute, pressed: true,
                 usage: HIDUsageKey(usagePage: 0x0C, usage: 0xE2), at: 2)
    expect(session.isComplete, "a button that is not expected does not unfinish the wizard")
    expectEqual(session.seenExpectedCount, 7, "and it does not count towards the seven")
    expectEqual(session.seenCount, 8, "but it is still recorded")
    expect(session.hasSeen(.mute), "the mute key is remembered")

    // One button missing keeps the wizard open.
    var partial = ButtonLearnSession()
    for button in RemoteButton.a1962Inputs.dropLast() {
        partial.note(button: button, pressed: true, usage: usage, at: 1)
    }
    expect(!partial.isComplete, "one button missing keeps the wizard open")
    expectEqual(partial.missing, [.volumeDown], "the missing button is named")
    expectEqual(partial.seenExpectedCount, 6, "six of the seven have been seen")
}

// --- the line count of a script (D-F8) --------------------------------------
do {
    for source in ["", "a", "a\nb", "a\n\nb", "\n", "a\r\nb"] {
        let split = source.split(separator: "\n", omittingEmptySubsequences: false).count
        expectEqual(ShortcutFormatter.lineCount(of: source), split,
                    "the line count of \"\(source)\" is the one of the split")
    }
    expectEqual(ShortcutFormatter.title(for: .script("")), "脚本（1 行）",
                "an empty script has one line")
    expectEqual(ShortcutFormatter.title(for: .script("a\nb")), "脚本（2 行）",
                "a script of two lines says so")
    expectEqual(ShortcutFormatter.title(for: .script("a\r\nb")), "脚本（1 行）",
                "a carriage return and a line feed are one character and one line")
}

// --- the gain of the acceleration curve (B11) -------------------------------
do {
    for index in [0.0, TrackpadAcceleration.defaultIndex, 1.13, 3.0, -1.0, 9.0] {
        let curve = TrackpadAcceleration(index: index)
        let reference = curve.gain(for: TrackpadAcceleration.referenceSpeed)
        for speed in [0.0, 1e-9, 0.5, TrackpadAcceleration.referenceSpeed, 7.0, 1_000.0, 1e9] {
            expectEqual(curve.relativeGain(for: speed), curve.gain(for: speed) / reference,
                        "the relative gain of \(speed) at index \(index) is bit for bit the same")
        }
    }
}


// --- the options of the catalogue (D-F7) ------------------------------------
do {
    // A shortcut that is not in the catalogue: the picker has to offer it.
    let recorded = RemoteAction.shortcut(code: 0, modifiers: [.command])
    let first = ActionCatalog.options(including: recorded)
    let second = ActionCatalog.options(including: recorded)
    expectEqual(first.count, second.count, "the list of the options is the same every time")
    expectEqual(first.map(\.title), second.map(\.title), "and so is every title in it")
    expectEqual(first.map(\.action), second.map(\.action), "and so is every action in it")
    expectEqual(first.map(\.id), second.map(\.id), "and so is every position in it")
    expectEqual(first.last?.title, ShortcutFormatter.title(for: recorded),
                "the action that is not a preset is offered with its own title")
    expectEqual(first.last?.action, recorded, "and it is the action that was asked for")
    expectEqual(first.last?.id, ActionCatalog.presets.count, "and it comes after the presets")
    expectEqual(Array(first.dropLast().map(\.title)), ActionCatalog.presets.map(\.title),
                "the presets come first")
    expectEqual(ActionCatalog.options(including: .none).count, ActionCatalog.presets.count,
                "a preset is not added a second time")
}

// --- the event tap goes away with the interceptor (D-F3) --------------------
do {
    var interceptor: SystemEventInterceptor? = SystemEventInterceptor()
    expect(!(interceptor!.isRunning), "a fresh interceptor has no tap")
    // Stopping one that never started does nothing, and neither does
    // stopping it twice: `deinit` calls `stop()` and has to find nothing
    // left to do.  A tap that was really installed cannot be made here -
    // that needs the event monitoring permission.
    interceptor!.stop()
    interceptor!.stop()
    expect(!(interceptor!.isRunning), "and stopping it twice leaves it without a tap")
    weak let reference = interceptor
    interceptor = nil
    expect(reference == nil, "the interceptor is released and its deinit does not crash")
}

// --- the value of an option (T6) ------------------------------------------
// An option that takes a value must not swallow the token behind it: a
// protection switch behind a value argument used to disappear, and the tool
// kept writing the input-enable report to the remote.
do {
    expect(RemoteCLIArgument.value(after: 0, in: ["--seconds"]) == nil,
           "an option without a value behind it has no value")
    expect(RemoteCLIArgument.value(after: 0, in: ["--seconds", "--no-enable"]) == nil,
           "the option behind the option is no value")
    expect(RemoteCLIArgument.value(after: 0, in: ["--seconds", "60"]) == "60",
           "the token behind the option is its value")
    expect(RemoteCLIArgument.value(after: 0, in: ["--seconds", "-100"]) == "-100",
           "a negative number is a value")
    expect(RemoteCLIArgument.value(after: 0, in: ["--voice-frequency", "-1.5"]) == "-1.5",
           "a negative number with a fraction is a value")
    expect(RemoteCLIArgument.value(after: 0, in: ["--capture-file", "/tmp/a.log"]) == "/tmp/a.log",
           "a path is a value")
    expect(RemoteCLIArgument.value(after: 0, in: ["--capture-file", "-file"]) == "-file",
           "a value that starts with one dash is a value")
    expect(RemoteCLIArgument.value(after: 1, in: ["--seconds", "60"]) == nil,
           "the last token of the list has no value behind it")
    expect(RemoteCLIArgument.value(after: 5, in: ["--seconds", "60"]) == nil,
           "a position behind the list has no value")
    expect(RemoteCLIArgument.value(after: -1, in: ["--seconds"]) == nil,
           "a position before the list has no value")

    // The arguments have to stay as they are.
    let cliArguments = ["--seconds", "60", "--no-enable"]
    let untouched = cliArguments
    _ = RemoteCLIArgument.value(after: 0, in: cliArguments)
    _ = RemoteCLIArgument.value(after: 1, in: cliArguments)
    _ = RemoteCLIArgument.value(after: 2, in: cliArguments)
    expectEqual(cliArguments, untouched, "the arguments are not changed")
}

// --- the usage of the command line tool (T6) -------------------------------
// --help prints the usage of the header of the tool, so the two have to be
// the same text.
do {
    let cliSourceURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("RemoteCLI/main.swift")
    if let source = try? String(contentsOf: cliSourceURL, encoding: .utf8) {
        // The header: the comment lines that begin with the name of the tool.
        var header: [String] = []
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//   remote-cli") {
                header.append(String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces))
            } else if !header.isEmpty {
                if trimmed.hasPrefix("//") {
                    header.append(String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces))
                } else {
                    break
                }
            }
        }
        // The usage: the lines of the constant behind the header.
        var usage: [String] = []
        if let start = source.range(of: "let usageText = \"\"\"") {
            let rest = source[start.upperBound...]
            if let end = rest.range(of: "\"\"\"") {
                for line in rest[..<end.lowerBound].split(separator: "\n", omittingEmptySubsequences: false) {
                    let text = line.trimmingCharacters(in: .whitespaces)
                    if !text.isEmpty { usage.append(text) }
                }
            }
        }
        expect(!header.isEmpty, "the header of the tool has a usage")
        expect(!usage.isEmpty, "the usage of the tool is written down")
        expect(usage == header, "the usage and the header of the tool are the same text")
        // The exit codes are part of what the tool promises: the usage ends
        // it with 0 and an unknown argument with 2, before anything is
        // written to the remote.  The tool is another executable, so only
        // its source can be read here.
        if let loopStart = source.range(of: "while index < args.count {") {
            let loop = source[loopStart.upperBound...]
            let helpPart = loop.range(of: "case \"--help\", \"-h\":").map { loop[$0.upperBound...] }
            let unknownPart = loop.range(of: "unknown argument:").map { loop[$0.upperBound...] }
            expect(helpPart?.prefix(120).contains("exit(0)") == true,
                   "the usage of the tool ends the tool with 0")
            expect(unknownPart?.prefix(200).contains("exit(2)") == true,
                   "and an unknown argument ends it with 2")
        } else {
            expect(false, "the loop of the arguments of the tool can be found")
        }
    } else {
        expect(false, "the source of the command line tool can be read")
    }
}

// --- the daemon on disk against the one this build ships ---------------
// The install button is offered only when the daemon is missing or is not
// the build the app ships.
do {
    let directory = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("mac-sir-daemon-install-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let installed = directory.appendingPathComponent("mac-sir-hci-daemon")
    let plist = directory.appendingPathComponent("com.mac-sir.hci.plist")
    let bundled = directory.appendingPathComponent("bundled")
    let shipped = Data("the daemon of this build".utf8)
    try? shipped.write(to: bundled)

    expectEqual(HCIDaemonInstall.state(installed: installed, plist: plist, bundled: bundled), .notInstalled,
                "nothing on disk is not an installation")
    expect(HCIDaemonInstall.State.notInstalled.needsInstall, "and it has to be installed")

    try? shipped.write(to: installed)
    expectEqual(HCIDaemonInstall.state(installed: installed, plist: plist, bundled: bundled), .notInstalled,
                "a daemon without its launch daemon is not an installation either")

    try? Data("plist".utf8).write(to: plist)
    expectEqual(HCIDaemonInstall.state(installed: installed, plist: plist, bundled: bundled), .current,
                "the same bytes are the daemon of this build")
    expect(!HCIDaemonInstall.State.current.needsInstall, "and nothing has to be installed")

    try? Data("the daemon of another build".utf8).write(to: installed)
    expectEqual(HCIDaemonInstall.state(installed: installed, plist: plist, bundled: bundled), .different,
                "other bytes are another build")
    expect(HCIDaemonInstall.State.different.needsInstall, "and it has to be installed")

    expectEqual(HCIDaemonInstall.state(installed: installed, plist: plist, bundled: nil), .unknown,
                "without the bundled daemon nothing can be compared")
    expect(HCIDaemonInstall.State.unknown.needsInstall, "and the button stays, because nothing is known")

    expectEqual(HCIDaemonInstall.state(installed: directory, plist: plist, bundled: bundled), .unknown,
                "a path that cannot be read is not a daemon that can be compared")
}

// --- localization ----------------------------------------------------------
// The tables have to cover the same keys, the Chinese one is the identity map,
// and no English entry may still contain Chinese.
let chineseTable = Localization.entries(for: .simplifiedChinese)
let englishTable = Localization.entries(for: .english)
expect(chineseTable.count > 400, "the Chinese table is loaded (\(chineseTable.count) entries)")
expectEqual(englishTable.count, chineseTable.count, "both tables have the same number of entries")
expect(chineseTable.allSatisfy { $0.key == $0.value }, "the Chinese table maps every key to itself")
let containsHan = { (text: String) in
    text.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
}
let leaking = englishTable.filter { containsHan($0.value) }
expect(leaking.isEmpty, "no English entry still contains Chinese (\(leaking.count) left)")

expectEqual(InterfaceLanguage.matchingSystem(preferred: ["zh-Hans", "en-US"]), .simplifiedChinese,
            "a Chinese system gets Chinese")
expectEqual(InterfaceLanguage.matchingSystem(preferred: ["zh-Hant-TW"]), .simplifiedChinese,
            "every Chinese variant gets Chinese")
expectEqual(InterfaceLanguage.matchingSystem(preferred: ["en-GB"]), .english,
            "an English system gets English")
expectEqual(InterfaceLanguage.matchingSystem(preferred: ["de-DE"]), .english,
            "any other language gets English")
expectEqual(InterfaceLanguage.matchingSystem(preferred: []), .english,
            "no preference falls back to English")

Localization.select(.english)
expectEqual(L("已连接"), "Connected", "a known key comes back in English")
expectEqual(L("触摸 %lld 帧 · 按键 %lld 次", 3, 7), "3 touch frames · 7 button presses",
            "format arguments are applied")
expectEqual(L("侧带\n%@", "12%"), "Side band\n12%", "a key with a newline resolves")
var localizationKeysChecked = 0
for (key, value) in englishTable where Localization.string(key) == value {
    localizationKeysChecked += 1
}
expectEqual(localizationKeysChecked, englishTable.count, "every English entry resolves to its own text")
Localization.select(.simplifiedChinese)
expectEqual(L("已连接"), "已连接", "Chinese comes back unchanged")

print("")
if failures == 0 {
    print("all \(checks) checks passed")
    exit(0)
} else {
    print("\(failures) of \(checks) checks failed")
    exit(1)
}
