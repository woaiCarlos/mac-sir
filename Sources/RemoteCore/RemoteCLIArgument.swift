import Foundation

/// The arguments of the command line tool.
///
/// An option that takes a value must not swallow the token behind it.  A
/// protection switch like --no-enable stood behind a value argument and was
/// eaten silently: the tool then still wrote the input-enable report to the
/// remote, although the switch said the opposite.  The helper below hands
/// out the value of an option only when the token behind it really is a
/// value and not another option - so the option behind it stays an option.
public enum RemoteCLIArgument {
    /// The value that follows the option at `index`, or nil when there is
    /// none or when the next token is another option.
    ///
    /// A plain value is handed out as it is, a negative number included.
    /// The array of the arguments is not changed.
    public static func value(after index: Int, in args: [String]) -> String? {
        let next = index + 1
        guard index >= 0, next < args.count, !args[next].hasPrefix("--") else { return nil }
        return args[next]
    }
}
