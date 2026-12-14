import Foundation
import RemoteCore

// mac-sir - command line driver.
//
//   remote-cli                 listen and print events
//   remote-cli --inject        also drive the Mac with the default action map
//   remote-cli --learn         print the raw usage of every press (map authoring)
//   remote-cli --seconds 60    stop after N seconds (0 = run until Ctrl-C)
//   remote-cli --no-enable     do not write the input-enable feature report
//   remote-cli --hci            read the capture of the daemon; it asks the
//                               daemon for the capture, which only runs the
//                               capture tool while somebody wants it
//   remote-cli --probe-hid     print the raw vendor HID reports of the remote
//   remote-cli --voice-status   print the virtual microphone and its counters
//   remote-cli --battery 8     read the battery of the remote over BLE for 8 s
//   remote-cli --capture-text <log> --voice-frames   list the voice packets of a capture
//   remote-cli --capture-text <log> --voice-frames --voice-pcm out.wav   decode them
//   remote-cli --voice-tone 3   push a test tone into the virtual microphone
//   remote-cli --voice-frequency 880   the tone to push (default 440 Hz)
//   remote-cli --help          print this usage and exit

// The usage of the tool: the lines of the header above, so that --help
// prints what the source says.  The self check compares the two.
let usageText = """
       remote-cli                 listen and print events
       remote-cli --inject        also drive the Mac with the default action map
       remote-cli --learn         print the raw usage of every press (map authoring)
       remote-cli --seconds 60    stop after N seconds (0 = run until Ctrl-C)
       remote-cli --no-enable     do not write the input-enable feature report
       remote-cli --hci            read the capture of the daemon; it asks the
                                   daemon for the capture, which only runs the
                                   capture tool while somebody wants it
       remote-cli --probe-hid     print the raw vendor HID reports of the remote
       remote-cli --voice-status   print the virtual microphone and its counters
       remote-cli --battery 8     read the battery of the remote over BLE for 8 s
       remote-cli --capture-text <log> --voice-frames   list the voice packets of a capture
       remote-cli --capture-text <log> --voice-frames --voice-pcm out.wav   decode them
       remote-cli --voice-tone 3   push a test tone into the virtual microphone
       remote-cli --voice-frequency 880   the tone to push (default 440 Hz)
       remote-cli --help          print this usage and exit
    """.trimmingCharacters(in: .newlines)

var inject = false
var learn = false
var enable = true
var padded = false
var gatt = false
var hci = false
var probeHID = false
var hciSocket = HCISocketSource.defaultSocketPath
var captureFile: String?
var captureTextFile: String?
// Live capture from the daemon's socket into a file the offline replay reads.
var captureLiveSeconds: Double?
var captureLivePath: String?
// The capture source has to outlive the block below, otherwise its read
// thread loses the object it belongs to.
var hciSource: HCISocketSource?
// The probe source has to outlive the block above, otherwise its run loop
// registration is gone when the main loop starts.
var probeSource: A1962InputReportSource?
var seconds: Double = 0
// Offline replay: pretend the edge scroll band is switched on, so the
// scroll frames of a real capture can be counted without hardware.
var edgeScrollReplay = false
// Offline replay: pretend the momentum is switched on and measure what it
// would scroll after the finger leaves a band.
var momentumReplay = false
// Offline replay: list the reports the parser does not understand, which is
// where the voice reports of the remote would show up (feature D2).
var unknownReports = false
// Offline replay: summarise the ATT layer of every ACL packet, which also
// catches traffic the HID reassembler does not track (the voice path).
var attSummary = false
var attCounts: [String: Int] = [:]
// Offline replay: write every value of one ATT handle to a file, one line per
// packet: the handle, the opcode, the length and the bytes.
var attDumpHandle: UInt16?
var attDumpPath: String?
var attDumpLines: [String] = []
var unknownReportCount = 0
var unknownReportKinds: [String: Int] = [:]
var replayMomentum = ScrollMomentum()
var replayMomentumSteps = 0
var replayMomentumDistance = 0.0
// The virtual microphone needs the HAL plug-in of scripts/install-driver.sh.
var voiceStatus = false
var voiceToneSeconds: Double?
var voiceFrequency: Double = 440
// The battery of the remote over BLE (feature A9).
var batterySeconds: Double?
// Offline replay: the voice stream of the remote (feature D2).  The voice
// notifications are L2CAP fragmented, so only the reassembled reports can be
// read - the ATT summary looks at single ACL packets and never sees them.
// These have to be declared before the argument loop: top level code runs in
// order, and a declaration behind it would reset what the loop just parsed.
var voiceFrames = false
var voicePCMPath: String?
var voiceCollector = A1962VoiceCollector()
let args = Array(CommandLine.arguments.dropFirst())
var index = 0

/// The value behind the option at the index, and the index behind the value.
///
/// A missing value and an option behind the option are no value at all: the
/// option behind it must not be swallowed, or a protection switch like
/// --no-enable would disappear and the tool would write to the remote
/// anyway.
func valueAfterCurrentOption() -> String? {
    guard let value = RemoteCLIArgument.value(after: index, in: args) else { return nil }
    index += 1
    return value
}

while index < args.count {
    switch args[index] {
    case "--inject": inject = true
    case "--edge-scroll": edgeScrollReplay = true
    case "--momentum": momentumReplay = true
    case "--unknown-reports": unknownReports = true
    case "--att-summary": attSummary = true
    case "--att-dump":
        // A second --att-dump without a value leaves the first one alone,
        // the way it always did: the handle that was asked for stays.
        if let raw = valueAfterCurrentOption() {
            let text = raw.replacingOccurrences(of: "0x", with: "")
            attDumpHandle = UInt16(text, radix: 16)
        }
    case "--att-dump-out":
        attDumpPath = valueAfterCurrentOption()
    case "--battery":
        batterySeconds = valueAfterCurrentOption().flatMap(Double.init) ?? 8
    case "--voice-frames": voiceFrames = true
    case "--voice-pcm":
        voicePCMPath = valueAfterCurrentOption()
    case "--learn": learn = true
    case "--no-enable": enable = false
    case "--padded-enable": padded = true
    case "--gatt": gatt = true
    case "--probe-hid": probeHID = true
    case "--hci": hci = true
    case "--hci-socket":
        hciSocket = valueAfterCurrentOption() ?? HCISocketSource.defaultSocketPath
    case "--capture-file":
        captureFile = valueAfterCurrentOption()
    case "--capture-text":
        captureTextFile = valueAfterCurrentOption()
    case "--capture-live":
        captureLiveSeconds = valueAfterCurrentOption().flatMap(Double.init) ?? 10
    case "--capture-live-out":
        captureLivePath = valueAfterCurrentOption()
    case "--seconds":
        seconds = valueAfterCurrentOption().flatMap(Double.init) ?? 0
    case "--voice-status":
        voiceStatus = true
    case "--voice-tone":
        voiceToneSeconds = valueAfterCurrentOption().flatMap(Double.init) ?? 3
    case "--voice-frequency":
        voiceFrequency = valueAfterCurrentOption().flatMap(Double.init) ?? 440
    case "--help", "-h":
        print(usageText)
        fflush(stdout)
        exit(0)
    default:
        // A misspelled option used to be a warning and the tool went on in
        // another mode - so the user believed it did something else.  It
        // ends now, before anything is written to the remote.
        FileHandle.standardError.write(Data("unknown argument: \(args[index])\n".utf8))
        FileHandle.standardError.write(Data("try 'remote-cli --help' for the usage\n".utf8))
        exit(2)
    }
    index += 1
}

// stdout is block buffered when redirected to a file - flush explicitly so the
// capture can be followed live.
func log(_ message: String) {
    print(message)
    fflush(stdout)
}

let start = CFAbsoluteTimeGetCurrent()
func stamp() -> String {
    String(format: "%8.2f", CFAbsoluteTimeGetCurrent() - start)
}

/// Prints what the voice stream of a replayed capture carried and, when a path
/// was given, decodes every packet into a WAV file.
func reportVoice() {
    guard voiceFrames else { return }
    let packets = voiceCollector.packets
    log("voice: \(voiceCollector.sessions.count) sessions, \(packets.count) packets, \(voiceCollector.statusValues.count) status values")
    for (index, session) in voiceCollector.sessions.enumerated() {
        log("  session \(index): \(session.packets.count) packets, started=\(session.started) ended=\(session.ended)")
    }
    guard let path = voicePCMPath, !packets.isEmpty else { return }
    do {
        var samples: [Float] = []
        var sampleRate = 16_000.0
        for session in voiceCollector.sessions {
            // Opus keeps state between packets and a session is a stream of its
            // own, so every session gets a decoder of its own: the second
            // session must not inherit the first one.  (Resetting a converter
            // does not bring the priming frames back, a new one does.)
            let decoder = try A1962OpusDecoder()
            sampleRate = decoder.sampleRate
            for packet in session.packets {
                samples.append(contentsOf: try decoder.decode(packet.opus))
            }
        }
        try VoiceWAV.write(samples: samples, sampleRate: sampleRate, to: path)
        let seconds = Double(samples.count) / sampleRate
        log("voice: decoded \(samples.count) samples (\(String(format: "%.3f", seconds)) s) into \(path)")
    } catch {
        log("voice: decoding failed: \(error)")
    }
}

// The virtual microphone: both commands need the HAL plug-in to be installed.
if voiceStatus {
    guard VirtualMicrophone.isInstalled() else {
        log("the virtual microphone driver is not installed")
        log("build it with scripts/build-driver.sh, then install it with sudo scripts/install-driver.sh")
        exit(1)
    }
    do {
        let microphone = try VirtualMicrophone()
        log("device: \(VirtualMicrophone.deviceUID)")
        log("nominal rate: \(microphone.nominalSampleRate) Hz")
        log("push marshalling: \(microphone.pushMarshalling.rawValue)")
        let counters = try microphone.statistics()
        log("pushed \(counters.pushedFrames) frames in \(counters.pushCount) pushes")
        log("read \(counters.readFrames) frames in \(counters.readOperations) read operations")
        log("dropped \(counters.droppedFrames), underruns \(counters.underrunCount), stale skipped \(counters.staleSkippedFrames)")
        log("parse failures \(counters.parseFailures), buffered \(counters.bufferedFrames)")
        log("clients \(counters.clientCount), running \(counters.runningClientCount), channels \(counters.channelCount)")
    } catch {
        log("virtual microphone: \(error)")
        exit(1)
    }
    exit(0)
}

if let toneSeconds = voiceToneSeconds {
    do {
        let microphone = try VirtualMicrophone()
        log("pushing \(voiceFrequency) Hz from 16 kHz into \(microphone.nominalSampleRate) Hz for \(toneSeconds) s")
        log("select mac-sir as the input device to hear it")
        let pusher = VoicePusher(source: ToneVoiceSource(sampleRate: 16_000,
                                                        frequency: voiceFrequency,
                                                        amplitude: 0.5),
                                 sink: microphone)
        let report = try pusher.run(seconds: toneSeconds)
        log("rendered \(report.sourceFrames) frames, pushed \(report.pushedFrames), discarded \(report.discardedFrames)")
        log("chunks \(report.chunks), dropped chunks \(report.discardedChunks), elapsed \(String(format: "%.2f", report.elapsedSeconds)) s")
        let counters = try microphone.statistics()
        log("plug-in: pushed \(counters.pushedFrames), dropped \(counters.droppedFrames), read \(counters.readFrames), underruns \(counters.underrunCount), parse failures \(counters.parseFailures)")
        if counters.parseFailures > 0 {
            log("WARNING: the plug-in could not parse the payload, see its counters")
        }
    } catch {
        log("virtual microphone: \(error)")
        exit(1)
    }
    exit(0)
}

// Live capture: the daemon broadcasts every packet to all of its clients, so
// this reads the same stream the app reads without taking anything from it.
// The bytes are the HCIFrameCodec stream, which --capture-file replays.
if let liveSeconds = captureLiveSeconds {
    let path = captureLivePath ?? "hci-live-\(Int(Date().timeIntervalSince1970)).bin"
    log("capturing from \(hciSocket) for \(liveSeconds) s into \(path)")
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else {
        log("socket failed: \(errno)")
        exit(1)
    }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(hciSocket.utf8)
    guard pathBytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
        log("socket path too long")
        exit(1)
    }
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
        raw.copyBytes(from: pathBytes)
        raw[pathBytes.count] = 0
    }
    let connected = withUnsafePointer(to: &address) { pointer -> Int32 in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
            connect(descriptor, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connected == 0 else {
        log("connect failed: \(errno) - is the capture daemon running? (sudo scripts/install-hci-daemon.sh)")
        exit(1)
    }
    // A receive timeout keeps the loop responsive to the deadline.
    var timeout = timeval(tv_sec: 1, tv_usec: 0)
    setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

    FileManager.default.createFile(atPath: path, contents: nil)
    guard let handle = FileHandle(forWritingAtPath: path) else {
        log("cannot write \(path)")
        exit(1)
    }
    let deadline = Date().addingTimeInterval(liveSeconds)
    var buffer = [UInt8](repeating: 0, count: 65_536)
    var total = 0
    while Date() < deadline {
        let count = read(descriptor, &buffer, buffer.count)
        if count > 0 {
            handle.write(Data(buffer[0..<count]))
            total += count
        } else if count == 0 {
            log("the daemon closed the connection")
            break
        } else if errno != EAGAIN && errno != EINTR {
            log("read failed: \(errno)")
            break
        }
    }
    try? handle.close()
    close(descriptor)
    log("captured \(total) bytes into \(path)")
    exit(0)
}

// Offline analysis of a recorded capture: no radio, no privileges.
if let captureFile {
    guard let data = FileManager.default.contents(atPath: captureFile) else {
        FileHandle.standardError.write(Data("cannot read \(captureFile)\n".utf8))
        exit(1)
    }
    let packets = HCICaptureFile.packets(in: data)
    log("capture file: \(packets.count) HCI packets")
    let reassembler = BLEHIDReassembler()
    var reportCount = 0
    var replaySettings = PointerSettings.defaults
    if edgeScrollReplay { replaySettings.edgeScrollEnabled = true }
    var pointer = TouchPointer(settings: replaySettings)
    var edgeScroll = EdgeScroll(settings: replaySettings)
    var pointerTime: TimeInterval = 0
    var movedFrames = 0
    var movedWithoutPress = 0
    var scrollFrames = 0
    for packet in packets {
        if (attSummary || attDumpHandle != nil), packet.isACL, packet.bytes.count >= 12 {
            // [0] type, [1..2] handle and flags, [3..4] HCI length,
            // [5..6] L2CAP length, [7..8] L2CAP CID, [9] ATT opcode,
            // [10..11] ATT handle, [12...] the value.
            // A fragment of a larger L2CAP PDU cannot be read as a PDU of its
            // own: a continuation carries no L2CAP header at all, and the
            // first fragment states a length its own bytes do not cover.  The
            // voice frames of the A1962 are exactly such fragments;
            // --voice-frames reports them after reassembling.
            let boundaryFlags = ((UInt16(packet.bytes[1]) | (UInt16(packet.bytes[2]) << 8)) >> 12) & 0x03
            let dataLength = Int(packet.bytes[3]) | (Int(packet.bytes[4]) << 8)
            let l2capLength = Int(packet.bytes[5]) | (Int(packet.bytes[6]) << 8)
            let cid = UInt16(packet.bytes[7]) | (UInt16(packet.bytes[8]) << 8)
            if cid == 0x0004, boundaryFlags != 1, l2capLength + 4 == dataLength {
                let opcode = packet.bytes[9]
                let handle = UInt16(packet.bytes[10]) | (UInt16(packet.bytes[11]) << 8)
                let valueLength = packet.bytes.count - 12
                let key = String(format: "att=0x%04X opcode=0x%02X len=%d", handle, opcode, valueLength)
                attCounts[key, default: 0] += 1
                if attDumpHandle == handle {
                    let hex = packet.bytes[12...].map { String(format: "%02X", $0) }.joined(separator: " ")
                    attDumpLines.append(String(format: "0x%04X 0x%02X %d %@", handle, opcode, valueLength, hex))
                }
            }
        }
        for report in reassembler.consume(packet) {
            reportCount += 1
            let hex = report.payload.map { String(format: "%02X", $0) }.joined(separator: " ")
            log("REPORT id=0x\(String(format: "%02X", report.reportID)) attr=0x\(String(format: "%04X", report.attributeHandle)) len=\(report.payload.count) bytes=\(hex)")
            if voiceFrames, let event = A1962VoiceParser.event(for: report) {
                voiceCollector.consume(event)
                switch event {
                case .start:
                    log("  -> VOICE start marker")
                case .end:
                    log("  -> VOICE end marker")
                case let .status(code):
                    log(String(format: "  -> VOICE status 0x%04X", code))
                case let .packet(packet):
                    log("  -> VOICE packet seq=\(packet.sequence) flags=0x\(String(format: "%02X", packet.flags)) field=\(packet.field) opus=\(packet.opus.count) trailing=\(packet.trailingBytes)")
                }
            }
            if unknownReports {
                switch A1962ReportMapper.event(for: report) {
                case .touch, .button, .unrecognizedButton:
                    break
                default:
                    unknownReportCount += 1
                    let kind = String(format: "handle=0x%04X len=%d", report.attributeHandle, report.payload.count)
                    unknownReportKinds[kind, default: 0] += 1
                    let head = report.payload.prefix(24).map { String(format: "%02X", $0) }.joined(separator: " ")
                    log("UNKNOWN \(kind) id=0x\(String(format: "%02X", report.reportID)) bytes=\(head)")
                }
            }
            switch A1962ReportMapper.event(for: report) {
            case let .touch(frame):
                let points = frame.contacts.map { contact in
                    "(\(String(format: "%.3f", contact.horizontal)),\(String(format: "%.3f", contact.vertical)))"
                }.joined(separator: " ")
                log("  -> TOUCH pressed=\(frame.isPressed) contacts=\(frame.contacts.count) \(points)")
                // The binary capture carries no timestamp, so the frames
                // are counted at the 60 Hz the remote streams at.
                pointerTime += 1.0 / 60.0
                let scroll = edgeScroll.update(for: frame, at: pointerTime)
                if let movement = scroll.delta {
                    pointer.reset()
                    scrollFrames += 1
                    if momentumReplay {
                        replayMomentum.record(dx: movement.dx, dy: movement.dy, at: pointerTime)
                    }
                } else {
                    if momentumReplay, !scroll.inBand, replayMomentum.begin(at: pointerTime) {
                        // A step too short to post keeps the inertia running,
                        // so the loop follows the model and not the step.
                        var frames = 0
                        while replayMomentum.isRunning, frames < 10_000 {
                            frames += 1
                            guard let step = replayMomentum.step(interval: 1.0 / 60.0) else { continue }
                            replayMomentumSteps += 1
                            replayMomentumDistance += step.magnitude
                        }
                    }
                    if pointer.delta(for: frame, at: pointerTime) != nil {
                        movedFrames += 1
                        if !frame.isPressed { movedWithoutPress += 1 }
                    }
                }
            default:
                break
            }
        }
    }
    log("HID reports: \(reportCount)")
    log("pointer: \(movedFrames) frames moved the pointer, \(movedWithoutPress) of them without pressing the surface")
    if edgeScrollReplay {
        log("edge scroll: \(scrollFrames) frames scrolled instead of moving the pointer")
    }
    if momentumReplay {
        log("momentum: \(replayMomentumSteps) steps, \(String(format: "%.0f", replayMomentumDistance)) px after the finger left a band")
    }
    if let dumpPath = attDumpPath, attDumpHandle != nil {
        let text = attDumpLines.joined(separator: "\n") + "\n"
        try? text.write(toFile: dumpPath, atomically: true, encoding: .utf8)
        log("dumped \(attDumpLines.count) values into \(dumpPath)")
    }
    if attSummary {
        log("ATT summary (\(attCounts.count) kinds):")
        for (key, count) in attCounts.sorted(by: { $0.key < $1.key }) {
            log("  \(key): \(count)")
        }
    }
    reportVoice()
    exit(0)
}

// Offline analysis of the raw text of Apple's packetlogger (the --raw log
// of the capture daemon).  This is the format the daemon sees first.
if let captureTextFile {
    guard let text = try? String(contentsOfFile: captureTextFile, encoding: .utf8) else {
        FileHandle.standardError.write(Data("cannot read \(captureTextFile)\n".utf8))
        exit(1)
    }
    let packets = PacketLoggerTextParser.parse(text: text)
    log("raw text: \(packets.count) packets")
    let reassembler = BLEHIDReassembler()
    var reportCount = 0
    var touchCount = 0
    var replaySettings = PointerSettings.defaults
    if edgeScrollReplay { replaySettings.edgeScrollEnabled = true }
    var pointer = TouchPointer(settings: replaySettings)
    var edgeScroll = EdgeScroll(settings: replaySettings)
    var pointerTime: TimeInterval = 0
    var movedFrames = 0
    var movedWithoutPress = 0
    var scrollFrames = 0
    for packet in packets {
        if (attSummary || attDumpHandle != nil), packet.isACL, packet.bytes.count >= 12 {
            // [0] type, [1..2] handle and flags, [3..4] HCI length,
            // [5..6] L2CAP length, [7..8] L2CAP CID, [9] ATT opcode,
            // [10..11] ATT handle, [12...] the value.
            // A fragment of a larger L2CAP PDU cannot be read as a PDU of its
            // own: a continuation carries no L2CAP header at all, and the
            // first fragment states a length its own bytes do not cover.  The
            // voice frames of the A1962 are exactly such fragments;
            // --voice-frames reports them after reassembling.
            let boundaryFlags = ((UInt16(packet.bytes[1]) | (UInt16(packet.bytes[2]) << 8)) >> 12) & 0x03
            let dataLength = Int(packet.bytes[3]) | (Int(packet.bytes[4]) << 8)
            let l2capLength = Int(packet.bytes[5]) | (Int(packet.bytes[6]) << 8)
            let cid = UInt16(packet.bytes[7]) | (UInt16(packet.bytes[8]) << 8)
            if cid == 0x0004, boundaryFlags != 1, l2capLength + 4 == dataLength {
                let opcode = packet.bytes[9]
                let handle = UInt16(packet.bytes[10]) | (UInt16(packet.bytes[11]) << 8)
                let valueLength = packet.bytes.count - 12
                let key = String(format: "att=0x%04X opcode=0x%02X len=%d", handle, opcode, valueLength)
                attCounts[key, default: 0] += 1
                if attDumpHandle == handle {
                    let hex = packet.bytes[12...].map { String(format: "%02X", $0) }.joined(separator: " ")
                    attDumpLines.append(String(format: "0x%04X 0x%02X %d %@", handle, opcode, valueLength, hex))
                }
            }
        }
        for report in reassembler.consume(packet) {
            reportCount += 1
            let hex = report.payload.map { String(format: "%02X", $0) }.joined(separator: " ")
            log("REPORT id=0x\(String(format: "%02X", report.reportID)) attr=0x\(String(format: "%04X", report.attributeHandle)) len=\(report.payload.count) bytes=\(hex)")
            if voiceFrames, let event = A1962VoiceParser.event(for: report) {
                voiceCollector.consume(event)
                switch event {
                case .start:
                    log("  -> VOICE start marker")
                case .end:
                    log("  -> VOICE end marker")
                case let .status(code):
                    log(String(format: "  -> VOICE status 0x%04X", code))
                case let .packet(packet):
                    log("  -> VOICE packet seq=\(packet.sequence) flags=0x\(String(format: "%02X", packet.flags)) field=\(packet.field) opus=\(packet.opus.count) trailing=\(packet.trailingBytes)")
                }
            }
            if unknownReports {
                switch A1962ReportMapper.event(for: report) {
                case .touch, .button, .unrecognizedButton:
                    break
                default:
                    unknownReportCount += 1
                    let kind = String(format: "handle=0x%04X len=%d", report.attributeHandle, report.payload.count)
                    unknownReportKinds[kind, default: 0] += 1
                    let head = report.payload.prefix(24).map { String(format: "%02X", $0) }.joined(separator: " ")
                    log("UNKNOWN \(kind) id=0x\(String(format: "%02X", report.reportID)) bytes=\(head)")
                }
            }
            switch A1962ReportMapper.event(for: report) {
            case let .touch(frame):
                touchCount += 1
                let points = frame.contacts.map { contact in
                    "(\(String(format: "%.3f", contact.horizontal)),\(String(format: "%.3f", contact.vertical)))"
                }.joined(separator: " ")
                log("  -> TOUCH pressed=\(frame.isPressed) contacts=\(frame.contacts.count) \(points)")
                // The text capture carries the time of every packet, so the
                // pointer can tell a movement from a new gesture.
                if let stamp = packet.timeOfDay, stamp >= pointerTime {
                    pointerTime = stamp
                } else {
                    pointerTime += 1.0 / 60.0
                }
                let scroll = edgeScroll.update(for: frame, at: pointerTime)
                if let movement = scroll.delta {
                    pointer.reset()
                    scrollFrames += 1
                    if momentumReplay {
                        replayMomentum.record(dx: movement.dx, dy: movement.dy, at: pointerTime)
                    }
                } else {
                    if momentumReplay, !scroll.inBand, replayMomentum.begin(at: pointerTime) {
                        // A step too short to post keeps the inertia running,
                        // so the loop follows the model and not the step.
                        var frames = 0
                        while replayMomentum.isRunning, frames < 10_000 {
                            frames += 1
                            guard let step = replayMomentum.step(interval: 1.0 / 60.0) else { continue }
                            replayMomentumSteps += 1
                            replayMomentumDistance += step.magnitude
                        }
                    }
                    if pointer.delta(for: frame, at: pointerTime) != nil {
                        movedFrames += 1
                        if !frame.isPressed { movedWithoutPress += 1 }
                    }
                }
            default:
                break
            }
        }
    }
    log("HID reports: \(reportCount) (touch \(touchCount))")
    if unknownReports {
        log("unknown reports: \(unknownReportCount)")
        for (kind, count) in unknownReportKinds.sorted(by: { $0.key < $1.key }) {
            log("  \(kind): \(count)")
        }
    }
    log("pointer: \(movedFrames) frames moved the pointer, \(movedWithoutPress) of them without pressing the surface")
    if edgeScrollReplay {
        log("edge scroll: \(scrollFrames) frames scrolled instead of moving the pointer")
    }
    if momentumReplay {
        log("momentum: \(replayMomentumSteps) steps, \(String(format: "%.0f", replayMomentumDistance)) px after the finger left a band")
    }
    if let dumpPath = attDumpPath, attDumpHandle != nil {
        let text = attDumpLines.joined(separator: "\n") + "\n"
        try? text.write(toFile: dumpPath, atomically: true, encoding: .utf8)
        log("dumped \(attDumpLines.count) values into \(dumpPath)")
    }
    if attSummary {
        log("ATT summary (\(attCounts.count) kinds):")
        for (key, count) in attCounts.sorted(by: { $0.key < $1.key }) {
            log("  \(key): \(count)")
        }
    }
    reportVoice()
    exit(0)
}

// The battery of the remote over BLE.  The command line tool has no bundle of
// its own, so the Bluetooth permission is asked for the terminal that runs it.
if let seconds = batterySeconds {
    let probe = BatteryProbe()
    probe.onReading = { reading in log("battery: \(reading.deviceName) \(reading.summary)") }
    probe.onLog = { message in log("battery: \(message)") }
    probe.start()
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    probe.stop()
    exit(0)
}

var injector = InputInjector()
// The command line tool has no bundle of its own, so the settings of the
// installed app are read from the preferences domain of the app.
let appDefaults = UserDefaults(suiteName: "local.mac-sir") ?? .standard
// The command line tool may be the first thing that runs after the rename.
LegacySettingsMigration.run(defaults: appDefaults, newDomain: "local.mac-sir")
injector.usesOriginalModifierKeyEvents = InjectionSettingsStorage.load(from: appDefaults).usesOriginalModifierKeyEvents
let liveSettings = PointerSettingsStorage.load(from: appDefaults)
var pointer = TouchPointer(settings: liveSettings)
pointer.acceleration = TrackpadAccelerationSettingsStorage.load(from: appDefaults).acceleration
var edgeScroll = EdgeScroll(settings: liveSettings)
var gestures = ButtonGestureRecognizer()

/// Performs the actions a button gesture stands for.
///
/// A straight through button keeps its key down for as long as the button
/// is held; every other gesture is a tap.
func perform(_ gesture: ButtonGesture, mapping: ButtonMapping, button: RemoteButton) {
    for injection in ButtonActionResolver.injections(for: gesture, mapping: mapping) {
        switch injection {
        case .down(let action):
            injector.perform(action, pressed: true)
        case .up(let action):
            injector.perform(action, pressed: false)
        case .tap(let action):
            injector.perform(action, pressed: true)
            injector.perform(action, pressed: false)
        }
    }
}

let source = A1962HIDSource { event in
    switch event {
    case let .button(button, pressed, usage):
        if learn {
            // Always print the raw usage first: the mapped name is only a
            // hypothesis until it is confirmed on the real device.
            log("\(stamp()) USAGE \(usage) -> \(button.rawValue) pressed=\(pressed)")
        } else {
            log("\(stamp()) \(button.title) \(pressed ? "down" : "up") [\(usage)]")
        }
        let mapping = ButtonMapping.default(for: button)
        let detected = gestures.handle(pressed: pressed, for: button, at: CFAbsoluteTimeGetCurrent())
        for gesture in detected {
            if learn {
                log("\(stamp()) GESTURE \(gesture.rawValue)")
            }
            if inject {
                perform(gesture, mapping: mapping, button: button)
            }
        }
    case let .unrecognizedButton(usage, pressed):
        log("\(stamp()) UNKNOWN usage \(usage) pressed=\(pressed)")
    case let .touch(frame):
        let points = frame.contacts.map { contact in
            "(\(String(format: "%.3f", contact.horizontal)),\(String(format: "%.3f", contact.vertical)))"
        }.joined(separator: " ")
        log("\(stamp()) TOUCH pressed=\(frame.isPressed) contacts=\(frame.contacts.count) \(points)")
        if inject {
            if let scroll = edgeScroll.delta(for: frame) {
                // The band owns the finger: the pointer must not keep a
                // stale position, or it would jump when the finger leaves.
                pointer.reset()
                injector.scroll(dx: scroll.dx, dy: scroll.dy)
            } else if let delta = pointer.delta(for: frame) {
                injector.movePointer(dx: delta.dx, dy: delta.dy)
            }
        }
    }
}

source.onDeviceChange = { connected in
    log("\(stamp()) device \(connected ? "connected" : "disconnected")")
}
source.onEnableAttempt = { attempt in
    log("\(stamp()) enable \(attempt.isOutput ? "output " : "feature") report=0x\(String(format: "%02X", attempt.reportID)) result=0x\(String(format: "%X", attempt.result))")
}
source.autoEnable = enable
source.enablePayload = padded ? A1962HIDSource.EnablePayload.paddedToFeatureSize : .short

do {
    try source.start()
} catch {
    FileHandle.standardError.write(Data("failed to start HID source: \(error)\n".utf8))
    exit(1)
}

log("input monitoring : \(Permissions.inputMonitoringGranted() ? "granted" : "denied")")
log("accessibility    : \(Permissions.accessibilityTrusted() ? "granted" : "denied")")
if inject && !Permissions.accessibilityTrusted() {
    log("WARNING: --inject needs Accessibility. CGEvent injection is silently dropped without it.")
    log("         grant it in System Settings > Privacy & Security > Accessibility, then restart.")
}
if gatt {
    // The GATT route is the phone companion debug channel in the reference
    // app, not the A1962 touch / gyroscope path - that one needs the
    // privileged HCI capture (--hci). See a1962-implementation.md.
    let gattSource = BluetoothGATTSource()
    gattSource.onLog = { log("GATT: \($0)") }
    gattSource.onStateChange = { state in log("GATT state: \(state)") }
    gattSource.onEvent = { event in
        switch event {
        case let .button(button, pressed, usage):
            log("\(stamp()) GATT BUTTON \(button.rawValue) pressed=\(pressed) [\(usage)]")
        case let .touch(frame):
            log("\(stamp()) GATT TOUCH contacts=\(frame.contacts.count) pressed=\(frame.isPressed)")
        case .unrecognizedButton:
            break
        }
    }
    gattSource.start()
}

if hci {
    // The gyroscope of the remote is read from the raw Bluetooth traffic,
    // which the privileged capture daemon feeds into this process - see
    // a1962-implementation.md.  The touch surface does not need it: it
    // arrives on the HID stack (see --probe-hid).
    let source = HCISocketSource(socketPath: hciSocket)
    // The command line tool is here to look at the capture, so it asks the
    // daemon for it: a daemon in the managed mode does not run the capture
    // tool on its own.
    source.setCaptureWanted(true)
    source.onLog = { log("HCI: \($0)") }
    source.onEvent = { event in
        switch event {
        case let .touch(frame):
            let points = frame.contacts.map { contact in
                "(\(String(format: "%.3f", contact.horizontal)),\(String(format: "%.3f", contact.vertical)))"
            }.joined(separator: " ")
            log("\(stamp()) HCI TOUCH pressed=\(frame.isPressed) contacts=\(frame.contacts.count) \(points)")
        case .button, .unrecognizedButton:
            break
        }
    }
    do {
        try source.start()
    } catch {
        FileHandle.standardError.write(Data("failed to connect to the capture daemon: \(error)\n".utf8))
        exit(1)
    }
    hciSource = source
}

if probeHID {
    // The touch reports of the remote arrive on the vendor HID collection
    //. This is the route the reference
    // application uses - no privileges needed.
    let probe = A1962InputReportSource()
    probe.onLog = { log("HID: \($0)") }
    probe.onRawReport = { report in
        log("\(stamp()) HIDREPORT id=\(report.reportID) type=\(report.type) len=\(report.bytes.count) bytes=\(report.hex)")
    }
    probe.onEvent = { event in
        switch event {
        case let .touch(frame):
            let points = frame.contacts.map { contact in
                "(\(String(format: "%.3f", contact.horizontal)),\(String(format: "%.3f", contact.vertical)))"
            }.joined(separator: " ")
            log("\(stamp()) HIDTOUCH pressed=\(frame.isPressed) contacts=\(frame.contacts.count) \(points)")
        case .button, .unrecognizedButton:
            break
        }
    }
    probe.onDeviceChange = { connected in
        log("\(stamp()) HID vendor device \(connected ? "connected" : "disconnected")")
    }
    do {
        try probe.start()
    } catch {
        FileHandle.standardError.write(Data("failed to start the HID report source: \(error)\n".utf8))
        exit(1)
    }
    probeSource = probe
}

// Long presses fire while the button is still held, so the threshold is
// checked from a timer and not only on the release edge.
let gestureTimer = Timer(timeInterval: 0.05, repeats: true) { _ in
    let due = gestures.fireDue(at: CFAbsoluteTimeGetCurrent())
    for entry in due {
        if learn {
            log("\(stamp()) GESTURE \(entry.gesture.rawValue) for \(entry.button.rawValue)")
        }
        if inject {
            perform(entry.gesture, mapping: ButtonMapping.default(for: entry.button), button: entry.button)
        }
    }
}
RunLoop.main.add(gestureTimer, forMode: .default)

log("listening (press Ctrl-C to stop)")

if seconds > 0 {
    let deadline = CFAbsoluteTimeGetCurrent() + seconds
    while CFAbsoluteTimeGetCurrent() < deadline {
        CFRunLoopRunInMode(.defaultMode, 0.05, false)
    }
    source.stop()
    log("done")
} else {
    CFRunLoopRun()
}
