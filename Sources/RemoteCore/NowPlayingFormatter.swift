import Foundation

/// Turns the now playing information of the system into one line.
///
/// The keys are the raw values of the MPMediaItem property constants
/// ("title", "artist", "album"), so this can be checked without playing
/// anything.
public enum NowPlayingFormatter {

    /// One line for the panel, or nil when nothing is playing.
    public static func describe(_ info: [String: Any]?) -> String? {
        guard let info else { return nil }
        let title = trimmed(info["title"])
        guard let title else { return nil }
        var parts = [title]
        if let artist = trimmed(info["artist"]) { parts.append(artist) }
        if let album = trimmed(info["album"]) { parts.append(album) }
        return parts.joined(separator: " — ")
    }

    private static func trimmed(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
