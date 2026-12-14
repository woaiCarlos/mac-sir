import Foundation
#if canImport(Darwin)
import Darwin
#endif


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

/// Reads captured HCI packets from the privileged capture daemon.
///
/// The daemon runs as root because macOS only hands out live Bluetooth traces
/// to a privileged process ("Live traces require root privilege."). It pushes
/// every packet over a unix domain socket in the HCIFrameCodec format.
public final class HCISocketSource {

    /// Where the install script puts the socket.
    public static let defaultSocketPath = "/var/run/mac-sir/hci.sock"

    public var onEvent: ((RemoteEvent) -> Void)?
    public var onLog: ((String) -> Void)?

    /// Every decoded packet, before it is reassembled into HID reports.
    public var onPacket: ((HCIPacket) -> Void)?

    /// Called when the connection to the daemon comes up or goes down.
    public var onConnectionChange: ((Bool) -> Void)?

    /// Decides whether the **reports** of a device are used; nil accepts
    /// every device.  The capture names the device, so the filter works on
    /// that name.
    ///
    /// The filter is applied after the reassembler, never per packet: a
    /// notification is reassembled from several packets, and dropping one of
    /// them before the reassembler loses the whole notification.
    private let filterLock = NSLock()
    private var diagnosticPackets = 0
    private var diagnosticReports = 0
    private var diagnosticEvents = 0
    private var diagnosticFiltered = 0
    private var diagnosticUnmapped = 0
    private var storedFilter: ((String) -> Bool)?
    private var handleNames: [UInt16: String] = [:]

    public var deviceFilter: ((String) -> Bool)? {
        get {
            filterLock.lock()
            defer { filterLock.unlock() }
            return storedFilter
        }
        set {
            filterLock.lock()
            storedFilter = newValue
            filterLock.unlock()
        }
    }

    /// Every device name the capture has shown so far.
    public func seenDeviceNames() -> Set<String> {
        filterLock.lock()
        defer { filterLock.unlock() }
        return Set(handleNames.values.filter { !$0.isEmpty })
    }

    /// Called for every report of an accepted device, after the reassembler.
    public var onReport: ((HIDReport) -> Void)?

    private let path: String
    /// What the app asked the daemon for, and the descriptor the commands go
    /// out on.  The read loop keeps using `descriptor`; this one is guarded so
    /// a command sent from the main thread cannot race a reconnect.
    private let commandLock = NSLock()
    private var captureWanted = false
    private var commandDescriptor: Int32 = -1
    /// Set when a new capture starts: the stream may begin in the middle of a
    /// PDU, and what the last capture left in the buffer must not be glued to
    /// it.
    private var needsResync = false
    /// The descriptor the read loop reads on, and the reads that are
    /// running on it.
    ///
    /// They have a lock of their own: the read loop and `stop()` both use
    /// them, and a descriptor that has been closed is handed out again by
    /// the system - the read loop must not read on a descriptor that belongs
    /// to somebody else by now.
    private let descriptorCondition = NSCondition()
    private var descriptor: Int32 = -1
    /// How many reads of the read loop are running right now.
    private var runningReads = 0
    private var thread: Thread?
    private var running = false
    private let reconnectLock = NSLock()
    private var reconnectThread: Thread?
    private var reconnectAttempt = 0
    private let reassembler = BLEHIDReassembler()
    /// The packet diagnostics that were already written to the log.
    private var loggedPacketDiagnostics: Set<String> = []

    public init(socketPath: String = HCISocketSource.defaultSocketPath) {
        self.path = socketPath
    }

    /// Connects to the daemon.
    public func start() throws {
        try openSocket()
    }

    /// Opens the socket to the daemon.
    private func openSocket() throws {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw HCISourceError.socketFailed(errno) }

        guard path.utf8.count < 100 else {
            close(fd)
            throw HCISourceError.pathTooLong
        }

        var address = makeUnixAddress(path: path)
        let result = withUnsafePointer(to: &address) { pointer in
            connect(fd,
                    UnsafeRawPointer(pointer).assumingMemoryBound(to: sockaddr.self),
                    socklen_t(MemoryLayout<sockaddr_un>.size))
        }
        guard result == 0 else {
            let code = errno
            close(fd)
            throw HCISourceError.connectFailed(code)
        }

        // The descriptor is set under its lock: the read loop takes it under
        // the same lock.
        descriptorCondition.lock()
        descriptor = fd
        descriptorCondition.unlock()
        running = true
        reconnectAttempt = 0
        // The daemon is told again what the app wants on every connection:
        // a daemon that was restarted in between comes back into the right
        // mode, and a daemon that never saw a command keeps the behaviour of
        // the versions before on-demand capture.
        commandLock.lock()
        commandDescriptor = fd
        let wanted = captureWanted
        // A new connection resynchronises the reassembler anyway, so the
        // pending flag of the previous connection is not needed.
        needsResync = false
        sendCommand(wanted ? .on : .off, to: fd)
        commandLock.unlock()
        // The daemon restarts its capture tool without dropping the socket,
        // and macOS hands out the same connection handle again: a fragment
        // left over from the previous capture must not be glued to the first
        // notification of the next one.  A capture that is already running
        // hands out the tail of a PDU first, so the reassembler also has to
        // find its way back onto a boundary before it accepts anything.
        reassembler.markResync()

        let worker = Thread { [weak self] in self?.readLoop() }
        worker.name = "mac-sir.HCISocket"
        worker.start()
        thread = worker

        onLog?("connected to \(path)")
        onConnectionChange?(true)
    }

    /// Closes the connection.
    public func stop() {
        running = false
        reassembler.reset()
        reconnectLock.lock()
        reconnectThread = nil
        reconnectLock.unlock()
        // The command descriptor goes first and under the lock, so a command
        // that is being written cannot land on a descriptor that is closed.
        commandLock.lock()
        commandDescriptor = -1
        commandLock.unlock()
        // The descriptor of the read loop goes first and under its own lock:
        // the loop must not take it again, and a descriptor that is closed
        // may be handed out to somebody else by the system.
        descriptorCondition.lock()
        let fd = descriptor
        descriptor = -1
        descriptorCondition.unlock()
        if fd >= 0 {
            // The read that is waiting on the socket is woken up before the
            // descriptor is closed: a read that starts after the close runs
            // on whatever the system handed the number out to.
            shutdown(fd, SHUT_RDWR)
            // The close waits for the reads that are running: the
            // descriptor cannot be closed under the feet of the read loop.
            descriptorCondition.lock()
            while runningReads > 0 {
                descriptorCondition.wait()
            }
            close(fd)
            descriptorCondition.unlock()
        }
    }

    /// Tells the daemon whether its capture tool has to run.
    ///
    /// The daemon keeps running; only Apple's packetlogger is started and
    /// stopped.  The state is remembered and sent again on every reconnect,
    /// so a daemon that was restarted comes back into the right mode.
    public func setCaptureWanted(_ wanted: Bool) {
        commandLock.lock()
        let changed = captureWanted != wanted
        captureWanted = wanted
        // A capture that starts again may begin in the middle of a PDU, so
        // the read thread has to throw the old tail away.
        if changed, wanted { needsResync = true }
        // The command goes out while the lock is held, so `stop()` cannot
        // close the descriptor in the middle of the write.  The daemon reads
        // what its clients send as soon as it arrives, so this does not wait.
        if changed, commandDescriptor >= 0 {
            sendCommand(wanted ? .on : .off, to: commandDescriptor)
        }
        commandLock.unlock()
    }

    /// Writes one command to the daemon.  MSG_NOSIGNAL keeps a daemon that
    /// went away from killing this process with SIGPIPE.
    ///
    /// The method is not called `send`: a method of that name would take the
    /// place of the global `send` inside its own body and call itself.
    ///
    /// The caller holds `commandLock`.
    private func sendCommand(_ command: HCICaptureCommand, to fd: Int32) {
        let bytes = Array(command.line.utf8)
        var written = 0
        while written < bytes.count {
            let count = bytes.withUnsafeBytes { raw -> Int in
                Darwin.send(fd, raw.baseAddress!.advanced(by: written), bytes.count - written, Int32(MSG_NOSIGNAL))
            }
            // A signal interrupted the write: nothing was sent and nothing is
            // wrong, so the same bytes are written again.
            if count < 0, errno == EINTR { continue }
            if count <= 0 {
                onLog?("could not send \(command.rawValue): \(String(cString: strerror(errno)))")
                return
            }
            written += count
        }
        onLog?("asked the daemon: \(command.rawValue)")
    }

    /// A pause between two reads of the capture socket that is reported: a
    /// stall of the daemon or of the socket shows up here, and a loss that
    /// leaves no pause here never reached this process at all.
    public static let diagnosticReadGap: TimeInterval = 0.05

    private func readLoop() {
        descriptorCondition.lock()
        let startedOn = descriptor
        descriptorCondition.unlock()
        onLog?("read loop started on fd \(startedOn)")
        var buffer = Data()
        var lastRead = CFAbsoluteTimeGetCurrent()
        // The read buffer is filled again by every read, so it is made once
        // and reused: before, every read made a new one and cleared it.
        var chunk = [UInt8](repeating: 0, count: 4096)
        while running {
            // The descriptor is taken under the lock, and the read that
            // follows is announced: `stop()` wakes the read up and waits
            // for it before it closes the descriptor, so the loop never
            // reads on a descriptor that has been closed - and a closed
            // descriptor is handed out again by the system.
            descriptorCondition.lock()
            let fd = descriptor
            if fd >= 0 { runningReads += 1 }
            descriptorCondition.unlock()
            let count = fd >= 0 ? read(fd, &chunk, chunk.count) : -1
            if fd >= 0 {
                descriptorCondition.lock()
                runningReads -= 1
                descriptorCondition.broadcast()
                descriptorCondition.unlock()
            }
            if count <= 0 {
                if running { onLog?("capture daemon closed the connection") }
                break
            }
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastRead > Self.diagnosticReadGap {
                onLog?("hci: read gap \(Int((now - lastRead) * 1000)) ms, \(buffer.count) bytes were waiting")
            }
            lastRead = now

            // A capture that has just been started again may hand out the tail
            // of the old one first: the bytes that were already waiting in the
            // buffer belong to the previous capture and must not be glued to
            // the first notification of the new one.  The chunk that was just
            // read is kept - when the socket was idle it is the first data of
            // the new capture, and dropping it would lose the beginning of
            // the voice stream.
            commandLock.lock()
            let resync = needsResync
            needsResync = false
            commandLock.unlock()
            if resync {
                buffer.removeAll(keepingCapacity: true)
                reassembler.markResync()
                onLog?("a new capture started: resynchronising")
            }
            buffer.append(contentsOf: chunk[0..<count])

            // The records of the buffer are read one after the other with
            // a cursor: the buffer is neither copied nor moved for every
            // one of them.
            var offset = 0
            while true {
                guard let (packet, consumed) = HCIFrameCodec.decode(buffer, at: offset) else { break }
                offset += consumed
                onPacket?(packet)

                // Every packet reaches the reassembler - also the ones of a
                // device the filter rejects - and the filter is applied to the
                // reports it produces.
                filterLock.lock()
                // A packet without a device name must not erase the name the
                // connection was known by: the filter would then drop every
                // report of that connection.
                if !packet.deviceName.isEmpty {
                    handleNames[packet.connectionHandle] = packet.deviceName
                }
                let filter = storedFilter
                filterLock.unlock()

                for line in reassembler.packetDiagnostics where !loggedPacketDiagnostics.contains(line) {
                    loggedPacketDiagnostics.insert(line)
                    onLog?("hci: packet \(line)")
                }
                for (handle, report) in reassembler.consumeTagged(packet) {
                    diagnosticReports += 1
                    if let filter, !filter(handleNames[handle] ?? "") {
                        diagnosticFiltered += 1
                        continue
                    }
                    if let event = A1962ReportMapper.event(for: report) {
                        diagnosticEvents += 1
                        onEvent?(event)
                    } else {
                        diagnosticUnmapped += 1
                        if diagnosticUnmapped <= 5 {
                            onLog?("hci: report id=0x\(String(format: "%02X", report.reportID)) "
                                   + "len=\(report.payload.count) handle=0x\(String(format: "%04X", report.attributeHandle)) "
                                   + "was not mapped to an event")
                        }
                    }
                    onReport?(report)
                }
                diagnosticPackets += 1
                if diagnosticPackets % 200 == 0 {
                    onLog?("hci: packets=\(diagnosticPackets) reports=\(diagnosticReports) "
                           + "events=\(diagnosticEvents) filtered=\(diagnosticFiltered) "
                           + "unmapped=\(diagnosticUnmapped) \(reassembler.diagnostics)")
                }
            }

            // What was read is dropped once the round is over: the bytes
            // that are left are the ones the next record continues with.
            if offset > 0 {
                buffer.removeSubrange(buffer.startIndex..<buffer.index(buffer.startIndex, offsetBy: offset))
            }
        }

        if running {
            onLog?("capture daemon connection lost")
            onConnectionChange?(false)
            scheduleReconnect()
        }
    }

    /// Tries the socket again, so the app picks the daemon up when it is
    /// installed or restarted later on.
    private func scheduleReconnect() {
        reconnectLock.lock()
        defer { reconnectLock.unlock() }
        guard reconnectThread == nil, running else { return }

        reconnectAttempt += 1
        let delay = min(10.0, 1.0 + Double(reconnectAttempt) * 0.5)
        let worker = Thread { [weak self] in
            Thread.sleep(forTimeInterval: delay)
            guard let self, self.running else { return }
            self.reconnectLock.lock()
            self.reconnectThread = nil
            self.reconnectLock.unlock()
            do {
                try self.openSocket()
            } catch {
                self.onLog?("reconnect failed: \(error)")
                self.scheduleReconnect()
            }
        }
        worker.name = "mac-sir.HCIReconnect"
        reconnectThread = worker
        worker.start()
    }

    public enum HCISourceError: Error, CustomStringConvertible {
        case socketFailed(Int32)
        case connectFailed(Int32)
        case pathTooLong

        public var description: String {
            switch self {
            case let .socketFailed(code):
                return "socket() failed: \(String(cString: strerror(code)))"
            case let .connectFailed(code):
                return "connect() failed: \(String(cString: strerror(code)))"
            case .pathTooLong:
                return "socket path is too long"
            }
        }
    }
}

/// Reads a capture file written by the capture daemon.
public enum HCICaptureFile {

    /// Decodes every record of a capture file.
    public static func packets(in data: Data) -> [HCIPacket] {
        var packets: [HCIPacket] = []
        var offset = 0
        // The records are read with a cursor: the file is not copied for
        // every one of them.
        while offset < data.count {
            guard let (packet, consumed) = HCIFrameCodec.decode(data, at: offset) else { break }
            packets.append(packet)
            offset += consumed
        }
        return packets
    }

    /// Decodes every record and extracts the HID reports.
    public static func reports(in data: Data) -> [HIDReport] {
        let reassembler = BLEHIDReassembler()
        return packets(in: data).flatMap { reassembler.consume($0) }
    }

}
