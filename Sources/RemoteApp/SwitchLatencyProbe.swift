import AppKit
import OSLog
import QuartzCore

/// Measures how long a page switch of the settings window takes, from the
/// click on the rail to the moment the main loop is free again.
///
/// `sample` cannot tell a slow switch from an idle application: it aggregates
/// the whole window.  This probe timestamps every switch instead, so the
/// number in the log is the one the application itself costs; what is left
/// over is the rendering of the window server.
@MainActor
final class SwitchLatencyProbe {

    static let shared = SwitchLatencyProbe()

    private let log = Logger(subsystem: "com.mac-sir.app", category: "driver")
    private var timer: Timer?

    /// Starts timing a switch to `page`.
    func begin(_ page: String) {
        // The measurement belongs to this switch: the start and the page
        // are taken here and travel with the timer, so a second switch
        // that follows right away cannot change what this one reports.
        let start = CACurrentMediaTime()
        timer?.invalidate()
        // A frame of a 120 Hz display: the timer fires as soon as the main
        // loop is free again, so everything the switch costs on the main
        // thread is inside the measurement.
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 120.0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.report(start, page) }
        }
    }

    private func report(_ start: CFTimeInterval, _ page: String) {
        let elapsed = CACurrentMediaTime() - start
        log.info("switch \(page, privacy: .public): main loop free after \(elapsed, privacy: .public) s")
        // The timer is not cleared here: a switch that follows right away
        // has already put its own timer there, and clearing it would
        // leave that one behind as an orphan.
    }
}
