import AppKit
import RemoteCore

/// Entry point of the menu bar app.
///
/// The delegate is kept alive by the local binding for as long as the run
/// loop runs.
@main
struct MacSirApp {

    @MainActor
    static func main() {
        // Before anything reads a setting: the app used to carry another name,
        // and both its preferences domain and the prefix of every key carried
        // that name too.
        let moved = LegacySettingsMigration.run()
        if moved > 0 { NSLog("mac-sir: moved \(moved) settings from the old name") }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
