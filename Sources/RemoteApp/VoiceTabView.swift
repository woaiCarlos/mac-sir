import SwiftUI
import RemoteCore

/// The voice page of the settings: the virtual microphone.
///
/// The plug-in publishes a microphone like any other; which application
/// listens to it is that application's own setting.  The page shows whether
/// the plug-in is there and draws the level of what goes into it; the
/// install itself lives in the permissions page.
struct VoiceTabView: View {

    let store: TypelessSettingsStore
    @EnvironmentObject private var level: VoiceLevelModel
    @EnvironmentObject private var actions: AppActions

    @State private var driverInstalled = false

    /// Whether the page is the one the user is on.
    ///
    /// The pages stay resident, so a page that is not visible must not keep
    /// polling the system.
    var isVisible = true

    /// The clock of the page: it only runs while the page is on screen.
    ///
    /// The page stays resident once it was built, so `onAppear` does not run
    /// again: an install done on the permissions page would leave the chip
    /// here stale.  The clock reads the cached answer, and only a change
    /// repaints the page - but only while the page is the one the user is
    /// on.
    @StateObject private var clock = VisibleRefreshClock()

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s16) {
            driverCard
            waveCard
        }
        .onAppear {
            refresh()
            clock.onTick = { tick() }
            if isVisible { clock.start() }
        }
        .onChange(of: isVisible) { visible in
            if visible {
                // The page was away: the chip has to be read again.
                refresh()
                clock.start()
            } else {
                clock.stop()
            }
        }
    }

    /// What the two second tick does while the page is on screen.
    private func tick() {
        let installed = VirtualMicrophone.isInstalledCached()
        if installed != driverInstalled {
            driverInstalled = installed
        }
    }

    /// The plug-in: whether it is there, and where it is installed.
    private var driverCard: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            HStack(spacing: Theme.Space.s12) {
                Text(L("虚拟麦克风"))
                    .font(Theme.ui(Theme.Size.s16, .semibold))
                    .foregroundStyle(Theme.fg)
                    .tracking(-0.2)
                ThemeChip(tone: driverInstalled ? .ok : .warn,
                          text: driverInstalled ? L("已安装") : L("未安装"))
                Spacer(minLength: Theme.Space.s8)
                Button(L("打开权限页…")) { actions.openPermissions() }
                    .buttonStyle(ThemeSecondaryButtonStyle())
            }
            Text(L("装好后，按住 Siri 时遥控器的声音进「mac-sir」这支输入设备；要用它的应用自己在输入设备里选它。安装入口在「设置 → 权限」里，安装时 macOS 会要求管理员密码。"))
                .font(Theme.ui(Theme.Size.s12))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .themeCard()
    }

    /// The level of what goes into the microphone.
    private var waveCard: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            HStack(spacing: Theme.Space.s8) {
                Text(L("实时波形"))
                    .font(Theme.ui(Theme.Size.s16, .semibold))
                    .foregroundStyle(Theme.fg)
                    .tracking(-0.2)
                Spacer(minLength: Theme.Space.s8)
                ThemeDot(tone: level.isRecording ? .bad : .idle)
                Text(level.isRecording ? L("正在录音") : L("没有语音输入"))
                    .font(Theme.ui(Theme.Size.s12, .semibold))
                    .foregroundStyle(level.isRecording ? Theme.dangerInk : Theme.muted)
            }
            VoiceLevelWave(level: level.level, isRecording: level.isRecording)
                .frame(height: 56)
            Text(L("按住 Siri 说话时这条线跟着声音起伏；没有语音输入时它是一条直线。"))
                .font(Theme.ui(Theme.Size.s12))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .themeCard()
    }

    private func refresh() {
        VirtualMicrophone.invalidateIsInstalledCache()
        driverInstalled = VirtualMicrophone.isInstalled()
    }
}

/// The waveform of the voice page: a line that ripples with the level of the
/// audio that goes into the virtual microphone and is flat when there is none.
///
/// The timeline only runs while there is something to show.  A timeline that
/// keeps ticking redraws thirty times a second, the settings pages stay
/// resident, and the touch frames are handled on the main thread - with the
/// settings window open the pointer then stutters badly.
private struct VoiceLevelWave: View {

    let level: Float
    let isRecording: Bool

    var body: some View {
        if isRecording || level > 0.001 {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                Canvas { context, size in
                    Self.draw(&context, size: size, level: level, isRecording: isRecording,
                              time: timeline.date.timeIntervalSinceReferenceDate)
                }
            }
        } else {
            Canvas { context, size in
                Self.draw(&context, size: size, level: 0, isRecording: false, time: 0)
            }
        }
    }

    private static func draw(_ context: inout GraphicsContext, size: CGSize,
                             level: Float, isRecording: Bool, time: Double) {
        // Everything in Double: a CGFloat and a TimeInterval in one
        // expression is what the type checker gives up on.
        let width: Double = Double(size.width)
        let middle: Double = Double(size.height) / 2
        let levelValue: Double = Double(min(max(level, 0), 1))
        let amplitude: Double = levelValue * (middle - 3)
        let wavelength: Double = 44
        var path = Path()
        var x: Double = 0
        path.move(to: CGPoint(x: 0, y: CGFloat(middle)))
        while x <= width {
            let phase: Double = x / wavelength * 2 * Double.pi + time * 7
            let y: Double = middle + amplitude * sin(phase)
            path.addLine(to: CGPoint(x: CGFloat(x), y: CGFloat(y)))
            x += 2
        }
        let colour: Color = isRecording ? Theme.accent : Theme.borderStrong
        context.stroke(path, with: .color(colour), lineWidth: 2)
    }
}