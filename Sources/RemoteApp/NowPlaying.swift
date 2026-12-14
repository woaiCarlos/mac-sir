import AppKit
import MediaPlayer
import RemoteCore

/// What the system is playing right now.
///
/// The information comes from the public MPNowPlayingInfoCenter; it is
/// read only and needs no permission.
///
/// It is polled only while somebody reads it: a reader that appears
/// gets the title at once and the polling starts, the last reader that
/// disappears lets the polling go.  Nothing reads the title today, so
/// nothing polls.
@MainActor
final class NowPlaying: ObservableObject {

    @Published private(set) var title: String?

    /// How many readers want the title right now.
    private var readers = 0

    private var timer: Timer?

    init() {
        refresh()
    }

    /// A reader appears: the title is read from the system at once, so it
    /// is never the one from the launch, and the polling starts.
    ///
    /// The polling runs only while there is a reader.  A reader that reads
    /// `title` without calling this one keeps the title of the launch: the
    /// title stays frozen until somebody observes.
    func startObserving() {
        readers += 1
        guard readers == 1 else { return }
        refresh()
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    /// A reader disappears: the last one out lets the timer go.
    func stopObserving() {
        readers = max(0, readers - 1)
        guard readers == 0 else { return }
        timer?.invalidate()
        timer = nil
    }

    /// The polling stops for good: the app is going away.
    func stop() {
        readers = 0
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        title = NowPlayingFormatter.describe(MPNowPlayingInfoCenter.default().nowPlayingInfo)
    }
}
