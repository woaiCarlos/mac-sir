import AppKit
import RemoteCore

/// One run of the pointer calibration wizard.
///
/// The app feeds it the raw touch positions while the wizard window is open;
/// it collects the movement of each step and derives the three axis
/// switches from the two movements.
@MainActor
final class CalibrationSession: ObservableObject {

    /// Where the wizard is.
    enum Step: Equatable {
        /// Waiting for the user to move the finger in a direction.
        case moving(PointerCalibration.Direction)
        /// The two steps could not be told apart.
        case failed(String)
        /// The three switches are known.
        case done(PointerCalibration.Result)
    }

    @Published private(set) var step: Step = .moving(.up)
    @Published private(set) var progress: Double = 0

    /// Called when the user applies the result.
    var onApply: ((PointerCalibration.Result) -> Void)?

    private var accumulator = PointerCalibration.Accumulator()
    private var up: PointerCalibration.Sample?
    private var allowedStep: Double = 0.15

    /// Starts over with the first step.
    func begin(allowedStep: Double) {
        self.allowedStep = allowedStep
        up = nil
        accumulator.reset()
        step = .moving(.up)
        progress = 0
    }

    /// Feeds one touch position of the surface.
    func feed(x: Double, y: Double) {
        guard case let .moving(direction) = step else { return }
        accumulator.add(x: x, y: y, allowedStep: allowedStep)
        progress = min(1, (abs(accumulator.dx) + abs(accumulator.dy)) / 0.15)
        guard accumulator.isConclusive else { return }

        let sample = accumulator.sample
        accumulator.reset()
        progress = 0
        switch direction {
        case .up:
            up = sample
            step = .moving(.right)
        case .right:
            guard let up else { return }
            if let result = PointerCalibration.derive(up: up, right: sample) {
                step = .done(result)
            } else {
                step = .failed(L("两步划的是同一条轴，判断不出哪条轴是横向。请重新开始，两步都划得直一些。"))
            }
        }
    }

    /// Applies the result, when there is one.
    func apply() {
        if case let .done(result) = step {
            onApply?(result)
        }
    }
}

/// Things the settings pages can ask the app to do.
@MainActor
final class AppActions: ObservableObject {
    var openCalibration: () -> Void = {}
    var openGuide: () -> Void = {}
    var openReleaseNotes: () -> Void = {}
    var openLearn: () -> Void = {}
    var openBackups: () -> Void = {}
    var openHCIPanel: () -> Void = {}
    /// Opens the settings window on the permissions page, where every
    /// authorization and every install lives.
    var openPermissions: () -> Void = {}
    /// Builds the virtual microphone again after the plug-in was installed.
    /// Installing restarts coreaudiod, and every device id it hands out
    /// changes with it: the objects this app holds were built on the old one.
    var rebuildVirtualMicrophone: () -> Void = {}
    /// Connects to the capture daemon again after it was installed.
    var reconnectCapture: () -> Void = {}
}
