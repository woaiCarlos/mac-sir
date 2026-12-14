import Foundation
import RemoteCore
#if canImport(Darwin)
import Darwin
#endif

// mac-sir - privileged Bluetooth capture daemon.
//
// macOS only hands out a live Bluetooth trace to a privileged process, so the
// capture has to run as root. This daemon therefore runs as a launchd
// daemon (see scripts/install-hci-daemon.sh) and pushes every captured HCI
// packet to the app over a unix domain socket.
//
//   mac-sir-hci-daemon --serve /var/run/mac-sir/hci.sock
//   mac-sir-hci-daemon --capture /tmp/a1962.hci --seconds 30
//
// The capture itself is done by Apple's packetlogger tool, the same tool the
// original application uses inside its own privileged helper:
//
//   packetlogger convert -s -f nhdr
//
// Columns: name, connection handle, direction and the raw bytes.
//
// The tool is a Mach-O binary whose rpath is "@executable_path/../Frameworks",
// so it only starts when PacketDecoder.framework sits next to it. The install
// script copies the whole runtime for that reason - see install-hci-daemon.sh.

setvbuf(stdout, nil, _IOLBF, 0)

/// Builds a unix domain socket address for a path.
func makeUnixAddress(path: String) -> sockaddr_un {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let bytes = Array(path.utf8)
    withUnsafeMutablePointer(to: &address) { pointer in
        // sun_len + sun_family come first, the path follows.
        let raw = UnsafeMutableRawPointer(pointer).advanced(by: 2)
        bytes.withUnsafeBytes { source in
            if let base = source.baseAddress {
                raw.copyMemory(from: base, byteCount: bytes.count)
            }
        }
    }
    return address
}

func log(_ message: String) {
    print(message)
    fflush(stdout)
}

var servePath: String?
var capturePath: String?
var packetLoggerPath: String?
var seconds: Double = 0
var rawTextPath: String?
var statusPath: String?

let arguments = Array(CommandLine.arguments.dropFirst())
var index = 0
while index < arguments.count {
    switch arguments[index] {
    case "--serve":
        index += 1
        servePath = index < arguments.count ? arguments[index] : nil
    case "--capture":
        index += 1
        capturePath = index < arguments.count ? arguments[index] : nil
    case "--packetlogger":
        index += 1
        packetLoggerPath = index < arguments.count ? arguments[index] : nil
    case "--raw":
        index += 1
        rawTextPath = index < arguments.count ? arguments[index] : nil
    case "--status":
        index += 1
        statusPath = index < arguments.count ? arguments[index] : nil
    case "--seconds":
        index += 1
        seconds = Double(arguments[index]) ?? 0
    default:
        log("unknown argument: \(arguments[index])")
    }
    index += 1
}

// --- capture tool ----------------------------------------------------------

func locatePacketLogger() -> String? {
    var candidates: [String] = []
    if let explicit = packetLoggerPath { candidates.append(explicit) }
    if let fromEnvironment = ProcessInfo.processInfo.environment["A1962_PACKETLOGGER"] {
        candidates.append(fromEnvironment)
    }
    candidates.append("/usr/local/libexec/mac-sir/PacketLogger.app/Resources/packetlogger")
    candidates.append("/usr/local/libexec/mac-sir/PacketLogger.app/Contents/Resources/packetlogger")
    candidates.append("/Applications/PacketLogger.app/Contents/Resources/packetlogger")
    candidates.append("/Applications/Xcode.app/Contents/Developer/Applications/PacketLogger.app/Contents/Resources/packetlogger")
    candidates.append("/Applications/Xcode-beta.app/Contents/Developer/Applications/PacketLogger.app/Contents/Resources/packetlogger")
    return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
}

/// Checks that the framework the tool needs is really there.
///
/// The tool dies with a dyld error when PacketDecoder.framework is missing,
/// which is invisible unless the daemon says so. The rpath is
/// "@executable_path/../Frameworks", so the framework sits next to the
/// Resources folder of the tool.
func missingFrameworks(for tool: String) -> [String] {
    let executable = URL(fileURLWithPath: tool).deletingLastPathComponent()
    let frameworks = executable.deletingLastPathComponent().appendingPathComponent("Frameworks")
    let decoder = frameworks.appendingPathComponent("PacketDecoder.framework")
    if !FileManager.default.fileExists(atPath: decoder.path) {
        return ["PacketDecoder.framework (expected at \(decoder.path))"]
    }
    return []
}

guard let tool = locatePacketLogger() else {
    log("no packetlogger found - install 'Additional Tools for Xcode' or pass --packetlogger <path>")
    exit(2)
}
let missing = missingFrameworks(for: tool)
if !missing.isEmpty {
    log("capture tool is incomplete, missing: \(missing.joined(separator: ", "))")
    log("re-run scripts/install-hci-daemon.sh to install the tool together with its framework")
    exit(3)
}
log("capture tool: \(tool)")
log("running as uid \(getuid())")

if getuid() != 0 {
    log("WARNING: live traces require root privilege - the capture will fail")
}

// --- shared state ----------------------------------------------------------

/// The counters and the last message of the capture tool, shared between the
/// capture thread and the status writer.
final class CaptureState {
    private let lock = NSLock()
    private var packets = 0
    private var reports = 0
    private var message = ""
    private var toolState: HCIDaemonStatus.ToolState = .starting
    /// How long the last run of the tool needed to deliver its first packet.
    private var lastStartupMs: Int?

    func note(packet: Int, report: Int) {
        lock.lock()
        packets += packet
        reports += report
        lock.unlock()
    }

    func note(message: String) {
        lock.lock()
        self.message = message
        lock.unlock()
    }

    func setToolState(_ state: HCIDaemonStatus.ToolState) {
        lock.lock()
        toolState = state
        lock.unlock()
    }

    /// Remembers how long the tool needed to come up the last time.
    func setLastStartupMs(_ value: Int) {
        lock.lock()
        lastStartupMs = value
        lock.unlock()
    }

    func snapshot() -> (packets: Int, reports: Int, message: String, state: HCIDaemonStatus.ToolState, lastStartupMs: Int?) {
        lock.lock()
        defer { lock.unlock() }
        return (packets, reports, message, toolState, lastStartupMs)
    }
}

let state = CaptureState()

/// Writes the state of the capture, so the app can tell the user what is
/// wrong instead of only showing a connected socket.
final class StatusWriter {
    private let path: String?

    init(path: String?) {
        self.path = path
    }

    func write() {
        guard let path else { return }
        let snapshot = state.snapshot()
        let status = HCIDaemonStatus(toolState: snapshot.state,
                                     detail: snapshot.message,
                                     packetCount: snapshot.packets,
                                     reportCount: snapshot.reports,
                                     lastStartupMs: snapshot.lastStartupMs)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        guard let data = try? encoder.encode(status) else { return }
        // The file is written atomically: the app reads it every two
        // seconds, and a reader that catches the file in the middle of a
        // write would see an empty one.
        //
        // An atomic write replaces the file, and it was measured to keep the
        // mode and the group of the file it replaces (0644 stays 0644, 0600
        // stays 0600, the umask has no say), so nothing has to be restored
        // here.  Forcing the mode back would only widen a file somebody had
        // narrowed on purpose, and it would do that on a failed write too.
        try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}

let statusWriter = StatusWriter(path: statusPath)
// The status is written once before anybody can connect: a client that
// connects in the first second must not read the status file of the daemon
// that ran before this one and take it for an old daemon.
statusWriter.write()

// --- capture control -------------------------------------------------------

/// What the clients asked for: the daemon starts in the mode it always had
/// (capture as soon as it is up) and becomes managed on the first command.
let leases = HCICaptureLeaseRegistry()

/// The runner, built after the socket server.  The box keeps a client thread
/// that connects in between from reading a reference that is still being
/// written.
final class RunnerBox {
    private let lock = NSLock()
    private var runner: CaptureRunner?

    func set(_ value: CaptureRunner) {
        lock.lock()
        runner = value
        lock.unlock()
    }

    func get() -> CaptureRunner? {
        lock.lock()
        defer { lock.unlock() }
        return runner
    }
}

let runnerBox = RunnerBox()

// --- socket server ---------------------------------------------------------

final class SocketServer {
    private var listenDescriptor: Int32 = -1
    private var clients: [Int32] = []
    private let lock = NSLock()
    private let path: String

    init(path: String) {
        self.path = path
    }

    func start() throws {
        // macOS clears /var/run on every boot, so the directory the socket
        // lives in is gone after a restart.  Nothing else recreates it - the
        // install script only creates it once - and without it the daemon
        // cannot listen, exits, and launchd keeps restarting it forever: the
        // app then receives no touch frames at all.
        let directory = (path as NSString).deletingLastPathComponent
        if !directory.isEmpty {
            try? FileManager.default.createDirectory(atPath: directory,
                                                     withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o755])
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NSError(domain: "SocketServer", code: Int(errno)) }
        unlink(path)

        guard path.utf8.count < 100 else {
            close(fd)
            throw NSError(domain: "SocketServer", code: 1)
        }

        var address = makeUnixAddress(path: path)
        let result = withUnsafePointer(to: &address) { pointer in
            bind(fd,
                 UnsafeRawPointer(pointer).assumingMemoryBound(to: sockaddr.self),
                 socklen_t(MemoryLayout<sockaddr_un>.size))
        }
        guard result == 0 else {
            close(fd)
            throw NSError(domain: "SocketServer", code: Int(errno))
        }
        chmod(path, 0o666)
        listenDescriptor = fd
        listen(fd, 8)
        ignoreSIGPIPE(fd)
    }

    /// Keeps a write to a closed socket from killing the process.
    ///
    /// The app may be quit while the daemon is sending to it.  Without
    /// this the send() raises SIGPIPE, the daemon dies and the capture
    /// stops until launchd starts it again.
    private func ignoreSIGPIPE(_ fd: Int32) {
        var value: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &value, socklen_t(MemoryLayout<Int32>.size))
    }

    func acceptLoop() {
        while true {
            let client = accept(listenDescriptor, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                break
            }
            ignoreSIGPIPE(client)
            lock.lock()
            clients.append(client)
            let total = clients.count
            lock.unlock()
            log("client connected (\(total) total)")
            // A client that says nothing wants nothing; the tool keeps
            // running until somebody asks for it to stop.
            leases.connect(client)
            let reader = Thread { [weak self] in self?.readLoop(client) }
            reader.name = "mac-sir.daemon.client"
            reader.start()
        }
    }

    func broadcast(_ data: Data) {
        lock.lock()
        let targets = clients
        lock.unlock()
        for client in targets {
            // The list can change while this loop runs: a descriptor that was
            // closed in the meantime may be the number of a client that has
            // just connected.
            lock.lock()
            let stillConnected = clients.contains(client)
            lock.unlock()
            guard stillConnected else { continue }
            data.withUnsafeBytes { raw in
                // MSG_NOSIGNAL keeps a write to a socket whose peer is gone
                // from killing the daemon.
                let written = send(client, raw.baseAddress, data.count, Int32(MSG_NOSIGNAL))
                // A failed write means the peer is gone, and its reader thread
                // sees the end of the connection and drops it.  Closing here
                // could close the socket of a client that was given the same
                // descriptor in the meantime.
                if written < 0 { return }
            }
        }
    }

    /// Reads the commands of one client until it goes away.
    ///
    /// The commands come on the same socket the packets go back on, one
    /// line of text each.  A client that says nothing wants nothing - but
    /// the tool only stops for it once somebody has spoken to the daemon at
    /// all, so an old app keeps what it always had.
    private func readLoop(_ client: Int32) {
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 512)
        var ignored = 0
        while true {
            let count = buffer.withUnsafeMutableBytes { raw -> Int in
                read(client, raw.baseAddress, 512)
            }
            if count > 0 {
                pending.append(contentsOf: buffer[0..<count])
                while let index = pending.firstIndex(of: 0x0A) {
                    let line = String(decoding: pending[pending.startIndex..<index], as: UTF8.self)
                    pending.removeSubrange(pending.startIndex...index)
                    handle(line: line, client: client, ignored: &ignored)
                }
                continue
            }
            if count == 0 { break }
            // EINTR means the read was interrupted, not that the client is
            // gone; every other error ends the connection.
            if errno == EINTR { continue }
            break
        }
        leases.disconnect(client)
        dropClient(client)
        let shouldRun = leases.shouldRun
        log("client \(client) disconnected → capture \(shouldRun ? "on" : "off")")
        runnerBox.get()?.setWanted(shouldRun)
    }

    /// Applies one line a client sent.
    private func handle(line: String, client: Int32, ignored: inout Int) {
        guard let command = HCICaptureCommand.parse(line) else {
            // Three lines per connection are enough to see what a client is
            // sending; more of them would only fill the log.
            if ignored < 3 {
                ignored += 1
                log("client \(client): ignoring \"\(line)\"")
            }
            return
        }
        let shouldRun = leases.apply(command, from: client)
        log("client \(client): \(command.rawValue) → capture \(shouldRun ? "on" : "off") (\(leases.wantingCount)/\(leases.clientCount) want it)")
        runnerBox.get()?.setWanted(shouldRun)
    }

    /// Drops a client from the list and closes its socket - once.
    private func dropClient(_ client: Int32) {
        lock.lock()
        let known = clients.contains(client)
        if known { clients.removeAll { $0 == client } }
        lock.unlock()
        if known {
            // A reader thread may still be blocked on this descriptor:
            // closing it does not have to wake that thread, shutting it down
            // does.
            shutdown(client, SHUT_RDWR)
            close(client)
        }
    }

    func stop() {
        runnerBox.get()?.shutdown()
        lock.lock()
        for client in clients { close(client) }
        clients.removeAll()
        lock.unlock()
        if listenDescriptor >= 0 { close(listenDescriptor) }
        unlink(path)
    }
}

var server: SocketServer?
if let servePath {
    let created = SocketServer(path: servePath)
    do {
        try created.start()
        server = created
        let acceptor = Thread { created.acceptLoop() }
        acceptor.name = "mac-sir.accept"
        acceptor.start()
        log("listening on \(servePath)")
    } catch {
        log("failed to listen on \(servePath): \(error)")
        exit(1)
    }
}

var captureHandle: FileHandle?
if let capturePath {
    FileManager.default.createFile(atPath: capturePath, contents: nil)
    captureHandle = FileHandle(forWritingAtPath: capturePath)
    log("capturing to \(capturePath)")
}

var rawHandle: FileHandle?
if let rawTextPath {
    FileManager.default.createFile(atPath: rawTextPath, contents: nil)
    rawHandle = FileHandle(forWritingAtPath: rawTextPath)
}

// The raw log grows with the radio traffic - a remote that streams its
// touch surface writes a few megabytes per minute.  It is a debugging aid,
// so it is cut back when it gets too big instead of filling the disk.
let rawLogLimit = 32 * 1024 * 1024
var rawBytesWritten: Int = 0

// --- capture ---------------------------------------------------------------

/// Runs Apple's packetlogger and forwards every packet it prints.
///
/// The tool is started again when it stops, because a Bluetooth trace can
/// end when the radio is reset. Its error output is kept, so the app can
/// show the reason when the capture does not work.
///
/// The tool only runs while somebody wants the capture.  A daemon nobody
/// has talked to yet captures the way it always did - the tool runs as soon
/// as the daemon is up - and a daemon that has heard a command waits for
/// the clients that want the capture.
final class CaptureRunner {
    private let tool: String
    private let onPacket: (HCIPacket) -> Void
    private let onRawLine: (String) -> Void
    private let onToolMessage: (String) -> Void

    /// Guards the wanted flag and the running tool.
    private let condition = NSCondition()
    /// Whether the tool has to run.  True from the start: a daemon nobody
    /// talks to captures the way it always did.
    private var wanted = true
    /// The running tool, so that it can be stopped when it is not wanted.
    private var currentProcess: Process?
    /// Whether the current run was asked to stop.  A run that ends because
    /// nobody wants it any more is not a tool that crashed: it must not be
    /// reported as one, and it must not wait before the next run starts - a
    /// client that asks for the capture again while this run is still ending
    /// gets it right away.
    private var stopRequested = false
    /// Whether the daemon is going down: no command starts the tool again.
    private var shuttingDown = false

    init(tool: String,
         onPacket: @escaping (HCIPacket) -> Void,
         onRawLine: @escaping (String) -> Void,
         onToolMessage: @escaping (String) -> Void) {
        self.tool = tool
        self.onPacket = onPacket
        self.onRawLine = onRawLine
        self.onToolMessage = onToolMessage
    }

    func start() {
        let thread = Thread { [weak self] in self?.loop() }
        thread.name = "mac-sir.daemon.capture"
        thread.start()
    }

    /// Asks for the capture, or gives it up.
    ///
    /// The tool is stopped with a SIGTERM: it closes its output then, the
    /// reading loop ends and the daemon waits for the next request.  A tool
    /// that does not end on SIGTERM is killed - see `stop(_:)`.
    func setWanted(_ value: Bool) {
        condition.lock()
        // The daemon is going down: nothing may start the tool again.
        guard !shuttingDown else {
            condition.unlock()
            return
        }
        let changed = wanted != value
        wanted = value
        condition.signal()
        let process = currentProcess
        condition.unlock()
        guard changed else { return }
        log("capture tool \(value ? "requested" : "released")")
        if !value, let process, process.isRunning {
            stop(process)
        }
    }

    /// Stops the tool for good - the daemon is going down.
    ///
    /// Nobody is left to kill the tool later, so it is killed here: SIGTERM,
    /// a short wait, and SIGKILL for a tool that does not end.  A tool that
    /// ignored SIGTERM would otherwise keep capturing as an orphan - which is
    /// exactly what on-demand capture is there to prevent - and the daemon is
    /// stopped this way every time it is reinstalled.
    func shutdown() {
        condition.lock()
        // Nobody wants the capture any more: the loop must not start the tool
        // again while the daemon is going down, and a command that arrives in
        // this last moment is ignored as well.
        wanted = false
        shuttingDown = true
        let process = currentProcess
        if process != nil { stopRequested = true }
        condition.unlock()
        guard let process, process.isRunning else { return }
        process.terminate()
        let deadline = Date().addingTimeInterval(1.0)
        while process.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            log("capture tool did not stop on shutdown and was killed")
        }
    }

    /// How long a tool may take to end after it was asked to.
    private static let killAfter: TimeInterval = 3

    /// Stops one run of the tool and makes sure it really ends.
    ///
    /// SIGTERM is enough for a tool that behaves; one that ignores it would
    /// keep the capture - and the radio it slows down - alive for ever, and
    /// the daemon would never reach its standby state.  The kill is only sent
    /// while this very run is still the current one, so a pid that was
    /// recycled after the tool exited is never touched.
    private func stop(_ process: Process) {
        condition.lock()
        if currentProcess === process { stopRequested = true }
        condition.unlock()
        process.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.killAfter) { [weak self] in
            self?.killIfStillCurrent(process)
        }
    }

    /// Kills a run that did not end after it was asked to.
    private func killIfStillCurrent(_ process: Process) {
        condition.lock()
        let isCurrent = currentProcess === process
        condition.unlock()
        guard isCurrent, process.isRunning else { return }
        kill(process.processIdentifier, SIGKILL)
        log("capture tool did not stop on request and was killed")
    }

    /// Whether the tool has to run right now.
    private var isWanted: Bool {
        condition.lock()
        defer { condition.unlock() }
        return wanted
    }

    private func loop() {
        var attempt = 0
        while true {
            // Wait until somebody wants the capture.
            condition.lock()
            while !wanted { condition.wait() }
            condition.unlock()
            attempt = 0
            captureLoop: while isWanted {
                attempt += 1
                switch runOnce() {
                case .stopped:
                    // Nobody wants the capture - unless somebody asked for it
                    // again while this run was ending, and then the next run
                    // starts right away.
                    if isWanted {
                        attempt = 0
                        continue captureLoop
                    }
                    break captureLoop
                case .exited, .failedToStart:
                    // Keep trying: the trace ends when the radio is reset or
                    // the remote reconnects, and the daemon has to come back
                    // on its own.  The wait grows so a tool that cannot
                    // start does not spin.
                    let wait = min(30.0, 2.0 * Double(attempt))
                    condition.lock()
                    if wanted { condition.wait(until: Date().addingTimeInterval(wait)) }
                    condition.unlock()
                }
            }
            state.setToolState(.standby)
            state.note(message: "")
            statusWriter.write()
            log("capture tool stopped, standing by")
        }
    }

    /// How one run of the capture tool ended.
    private enum Outcome {
        /// The tool was stopped because nobody wants the capture any more.
        case stopped
        /// The tool ran and exited on its own.
        case exited(Int32)
        /// The tool could not be started at all.
        case failedToStart
    }

    private func runOnce() -> Outcome {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = ["convert", "-s", "-f", "nhdr"]
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        do {
            try process.run()
        } catch {
            let message = "failed to start \(tool): \(error)"
            state.note(message: message)
            state.setToolState(.missing)
            statusWriter.write()
            log(message)
            return .failedToStart
        }

        // From here on the tool runs - a request that came in the meantime
        // has to stop it again.
        let started = CFAbsoluteTimeGetCurrent()
        condition.lock()
        currentProcess = process
        let stillWanted = wanted
        condition.unlock()
        if !stillWanted {
            stop(process)
        }

        state.setToolState(.starting)
        state.note(message: "")
        log("capture tool started (pid \(process.processIdentifier))")
        statusWriter.write()

        // The error output is read in the background - packetlogger
        // writes its complaints there and never closes it.
        let errorReader = Thread { [weak self] in
            let handle = errPipe.fileHandleForReading
            while true {
                let data = handle.availableData
                if data.isEmpty { break }
                let text = String(decoding: data, as: UTF8.self)
                for line in text.split(separator: "\n") {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    guard !trimmed.isEmpty else { continue }
                    state.note(message: trimmed)
                    self?.onToolMessage(trimmed)
                }
            }
        }
        errorReader.name = "mac-sir.daemon.stderr"
        errorReader.start()

        let reassembler = BLEHIDReassembler()
        let handle = outPipe.fileHandleForReading
        var pending = Data()
        var sawPacket = false
        var announced = false
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            pending.append(chunk)
            // The lines are split with a cursor over the bytes.  Searching
            // a String from its start and removing from its front for
            // every line made this quadratic, and one burst of a few
            // thousand lines was enough for the daemon to fall behind:
            // the pipe of the tool filled up, the tool blocked, and the
            // kernel dropped what the radio had captured - which is what
            // a block of lost voice frames is.
            var start = pending.startIndex
            while let end = pending[start...].firstIndex(of: 0x0A) {
                let line = String(decoding: pending[start..<end], as: UTF8.self)
                start = pending.index(after: end)
                onRawLine(line)
                guard let packet = PacketLoggerTextParser.parse(line: line) else { continue }
                if !announced {
                    // The first packet says how long the tool needed to come
                    // up - that is the delay every voice session starts with.
                    announced = true
                    let startupMs = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
                    state.setLastStartupMs(startupMs)
                    state.setToolState(.running)
                    statusWriter.write()
                    log("first packet after \(startupMs) ms")
                }
                sawPacket = true
                let reports = reassembler.consume(packet).count
                state.note(packet: 1, report: reports)
                onPacket(packet)
            }
            if start > pending.startIndex {
                pending.removeSubrange(pending.startIndex..<start)
            }
        }

        process.waitUntilExit()
        let code = process.terminationStatus

        condition.lock()
        currentProcess = nil
        let wantedAfterwards = wanted
        let stoppedOnRequest = stopRequested
        stopRequested = false
        condition.unlock()

        if stoppedOnRequest || !wantedAfterwards {
            // The tool was stopped on purpose: that is not an error.
            log("capture tool stopped on request")
            return .stopped
        }

        let snapshot = state.snapshot()
        var detail = snapshot.message
        if !sawPacket && detail.isEmpty {
            detail = "抓包工具退出（状态 \(code)）"
        }
        log("capture tool exited with status \(code) after \(snapshot.packets) packets")
        state.setToolState(.exited)
        state.note(message: detail)
        statusWriter.write()
        return .exited(code)
    }
}

// Everything that writes leaves the capture thread: a send() that waits for
// a client, or a file write that waits for the disk, must never hold up the
// reading of the tool, or the kernel drops what the radio captured.
let outputQueue = DispatchQueue(label: "mac-sir.daemon.output", qos: .userInitiated)

runnerBox.set(CaptureRunner(tool: tool,
                           onPacket: { packet in
                               // The frame is made on the output queue, not on
                               // the capture thread: the encoding of a packet
                               // must not hold up the reading of the tool.
                               // The queue is serial, so the order of the
                               // records on the wire stays the same.
                               outputQueue.async {
                                   let record = HCIFrameCodec.encode(packet)
                                   captureHandle?.write(record)
                                   server?.broadcast(record)
                               }
                           },
                           onRawLine: { line in
                               let data = Data((line + "\n").utf8)
                               outputQueue.async {
                                   rawHandle?.write(data)
                                   rawBytesWritten += data.count
                                   if rawBytesWritten > rawLogLimit {
                                       // Start over instead of growing forever.
                                       rawHandle?.truncateFile(atOffset: 0)
                                       rawBytesWritten = 0
                                       log("raw log reached its size limit, truncated")
                                   }
                               }
                           },
                           onToolMessage: { message in
                               log("capture tool: \(message)")
                           }))
// A client that spoke before the runner was built is honoured now.
runnerBox.get()?.setWanted(leases.shouldRun)
runnerBox.get()?.start()

// The status file is refreshed on a timer, so the app sees the counters
// grow and the last message of the tool.
let statusTimer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
statusTimer.schedule(deadline: .now() + 1, repeating: 2)
statusTimer.setEventHandler { statusWriter.write() }
statusTimer.resume()

signal(SIGTERM) { _ in
    server?.stop()
    runnerBox.get()?.shutdown()
    captureHandle?.closeFile()
    rawHandle?.closeFile()
    exit(0)
}
signal(SIGINT) { _ in
    server?.stop()
    runnerBox.get()?.shutdown()
    exit(0)
}

if seconds > 0 {
    Thread.sleep(forTimeInterval: seconds)
    server?.stop()
    // Without a socket server nothing above stops the tool: this path has to.
    runnerBox.get()?.shutdown()
    captureHandle?.closeFile()
    rawHandle?.closeFile()
    exit(0)
}

// The main thread has to stay alive for the whole life of the daemon.
// dispatchMain() returns as soon as the main queue is empty, and nothing
// is ever queued there - the daemon would end right after its start and
// launchd would restart it in a loop.  A plain sleep does the job.
while true {
    Thread.sleep(forTimeInterval: 60)
}
