import SwiftUI
import RemoteCore

/// Renders a single tab of the settings window offscreen.
///
/// The TabView itself cannot be rasterised offscreen, so every tab is
/// rendered on its own.
struct SettingsTabPreview: View {

    enum Tab {
        case mapping
        case pointer
        case scroll
        case voice
        case permissions
        case diagnostics
    }

    let tab: Tab
    let status: RemoteStatus
    let mappings: MappingStore
    let pointer: PointerSettingsStore
    let profiles: AppProfileStore
    var typeless = TypelessSettingsStore()
    var momentum = ScrollMomentumSettingsStore()
    var acceleration = TrackpadAccelerationSettingsStore()
    var original = OriginalPointerSettingsStore()
    var tiers = PointerSpeedTierSettingsStore()
    var gestureSettings = ButtonGestureSettingsStore()
    var cornerSettings = TouchCornerSettingsStore()
    /// Whether a page renders its advanced section unfolded.
    var advancedOpen = false

    var body: some View {
        page
            .glassPage()
            .background(Glass.background)
    }

    @ViewBuilder
    private var page: some View {
        switch tab {
        case .mapping:
            MappingTabView(store: mappings, profiles: profiles, selection: .constant(""))
                .environmentObject(gestureSettings)
                .environmentObject(cornerSettings)
        case .pointer:
            PointerTabView(store: pointer, acceleration: acceleration,
                           original: original, tiers: tiers)
                .environmentObject(PointerTuningStore())
        case .scroll:
            ScrollTabView(store: pointer, momentum: momentum, advancedOpen: advancedOpen)
        case .voice:
            VoiceTabView(store: typeless)
        case .permissions:
            PermissionsTabView()
        case .diagnostics:
            DiagnosticsTabView()
                .environmentObject(status)
        }
    }
}
