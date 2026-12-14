import AppKit
import Darwin
import Foundation
import RemoteCore

/// Runs a command with an administrator password and reports what happened.
///
/// macOS only hands a live Bluetooth trace to a privileged process, and only
/// lets a plug-in live in the system folders, so the HCI panel and the voice
/// page both need a root helper.  The two pages used to carry their own copy
/// of this pipeline and the copies drifted, so it lives here once.
///
/// The command runs through "do shell script ... with administrator
/// privileges": macOS shows its own password dialog, and there is no terminal
/// and no helper tool involved.
enum PrivilegedInstall {

    /// How many lines of the command's own output reach the user.
    static let logTailLines = 6

    /// The exit code the shell uses when the log file is not the file the
    /// app created.
    private static let logFileChangedExit = 77

    /// What the user is told when the log file was swapped.
    private static let logFileChangedMessage = L("安装日志文件被替换，安装没有执行")

    /// Whether an installer is running right now.
    ///
    /// The guard is shared by every caller: the voice page and the HCI
    /// panel each install something different, but two privileged installs
    /// at once would fight over the same password dialog and over the same
    /// system folders.
    private static let stateLock = NSLock()
    private static var running = false

    /// Whether an install is running at the moment.
    static var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running
    }

    /// Takes the installer for this run; false when another one has it.
    private static func claim() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !running else { return false }
        running = true
        return true
    }

    /// Gives the installer back.
    private static func release() {
        stateLock.lock()
        defer { stateLock.unlock() }
        running = false
    }

    /// Runs a privileged command and calls back on the main queue.
    ///
    /// - Parameters:
    ///   - command: the shell command, written as one line.
    ///   - completion: nil when the command worked; otherwise the text of
    ///     the failure - what AppleScript said, followed by what the command
    ///     itself wrote down.
    static func run(command: String, completion: @escaping (String?) -> Void) {
        // Only one installer at a time.
        guard claim() else {
            DispatchQueue.main.async { completion(L("已经有另一个安装在进行，请等它结束再试")) }
            return
        }
        let logFile = makeLogFile()
        guard let identity = FileIdentity(of: logFile) else {
            release()
            try? FileManager.default.removeItem(at: logFile)
            DispatchQueue.main.async { completion(L("无法准备安装日志文件")) }
            return
        }
        // "do shell script" only says that the command failed, not why, so
        // the command writes everything it has to say into the log file.
        // The braces keep the redirect on the whole chain of commands, not
        // only on its last one.
        //
        // The root shell checks the log file once more right before it
        // writes into it: the user still has to type the password in
        // between, and a local attacker could turn the file into a
        // symlink.  When the file is not the one the app created, the
        // shell writes nothing at all.
        let logged = "if " + identity.shellTest(logFile.path)
            + "; then { " + command + "; } > " + shellQuote(logFile.path) + " 2>&1"
            + "; else exit " + String(logFileChangedExit) + "; fi"
        let apple = "do shell script \"" + appleScriptQuote(logged) + "\" with administrator privileges"
        DispatchQueue.global(qos: .userInitiated).async {
            // A script that does not compile must not look like a success:
            // nothing would have run, and the user would never even have
            // been asked for a password.
            guard let script = NSAppleScript(source: apple) else {
                DispatchQueue.main.async {
                    release()
                    try? FileManager.default.removeItem(at: logFile)
                    completion(L("无法编译安装脚本"))
                }
                return
            }
            // The log file has to be the one the app created before the
            // password dialog opens: the root shell writes into it long
            // after that.
            guard identity.matches(logFile) else {
                DispatchQueue.main.async {
                    release()
                    try? FileManager.default.removeItem(at: logFile)
                    completion(logFileChangedMessage)
                }
                return
            }
            var error: NSDictionary?
            script.executeAndReturnError(&error)
            let failure = error?["NSAppleScriptErrorMessage"] as? String
            // The error number is the exit code of the command; the
            // message itself is translated, so it cannot be matched.
            let number = (error?["NSAppleScriptErrorNumber"] as? Int) ?? 0
            DispatchQueue.main.async {
                release()
                // The log file is looked at once more: when it is not the
                // file the app created any more, the shell refused to
                // write into it.
                let swapped = !identity.matches(logFile)
                let text = failure.map { failureText($0, logFile: logFile, number: number, swapped: swapped) }
                try? FileManager.default.removeItem(at: logFile)
                completion(text)
            }
        }
    }

    /// A path as one word for the shell, whatever it contains.
    static func shellQuote(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// A command as one string for AppleScript, whatever it contains.
    ///
    /// The shell quoting above only protects the shell layer; a path with a
    /// double quote or a backslash would still cut the AppleScript string
    /// short, and the rest of the command would never run.
    static func appleScriptQuote(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// A file the command writes its own output into.
    ///
    /// The file belongs to the user: the root shell writes into it, and the
    /// app reads it back afterwards.
    private static func makeLogFile() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-sir-install-" + UUID().uuidString + ".log")
        // The file has to exist before the root shell writes into it: the
        // shell would create it as root, and the app could not read it back.
        _ = FileManager.default.createFile(atPath: url.path, contents: Data())
        // Only the user may write into it: the root shell writes into it
        // later, and nobody else has a reason to.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }

    /// What went wrong: what AppleScript said, and what the command itself
    /// wrote down.  Without the log the user would only see "exited with 1".
    ///
    /// A log file that was swapped is never read: it is not a file of this
    /// app any more, and its content belongs to somebody else.
    private static func failureText(_ error: String, logFile: URL, number: Int, swapped: Bool) -> String {
        // The shell refused to write into a log file that was swapped: it
        // left the exit code of the refusal behind.
        if number == logFileChangedExit || swapped {
            return logFileChangedMessage
        }
        let tail = logTail(logFile)
        return tail.isEmpty ? error : error + "\n" + tail
    }

    /// The last lines the command wrote down.
    private static func logTail(_ file: URL) -> String {
        guard let data = try? Data(contentsOf: file) else { return "" }
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.suffix(logTailLines).joined(separator: "\n")
    }
}

/// The identity of the log file: the device and the inode of the file the
/// app created.
///
/// The root shell writes into the log file long after the app created it -
/// the user still has to type the password in between - so the file has to
/// be the same one all the way down.  A path that was turned into a symlink
/// is not that file any more, and it would make root write into whatever
/// the symlink points at.
private struct FileIdentity {

    /// The device the file lives on.
    let device: Int32
    /// The inode of the file.
    let inode: UInt64

    /// The identity of a file, when it is a regular file.
    ///
    /// lstat does not follow a symlink, so a path that was turned into one
    /// is not a regular file any more - and it is not this file either.
    init?(of url: URL) {
        var info = Darwin.stat()
        guard Darwin.lstat(url.path, &info) == 0 else { return nil }
        guard UInt32(info.st_mode) & UInt32(Darwin.S_IFMT) == UInt32(Darwin.S_IFREG) else { return nil }
        device = info.st_dev
        inode = info.st_ino
    }

    /// Whether the path is still the regular file with this identity.
    func matches(_ url: URL) -> Bool {
        guard let other = FileIdentity(of: url) else { return false }
        return other.device == device && other.inode == inode
    }

    /// The shell test that checks the same thing right before the root
    /// shell writes into the file.
    ///
    /// The device and the inode are the ones "stat -f '%d:%i'" prints, so
    /// the shell compares like with like.
    func shellTest(_ path: String) -> String {
        let quoted = PrivilegedInstall.shellQuote(path)
        let value = PrivilegedInstall.shellQuote("\(device):\(inode)")
        return "[ ! -L " + quoted + " ] && [ \"$(/usr/bin/stat -f '%d:%i' " + quoted
            + " 2>/dev/null)\" = " + value + " ]"
    }
}
