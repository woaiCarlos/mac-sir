import Combine
import Foundation

/// The level of the audio that goes into the virtual microphone, for the
/// waveform of the voice page.
///
/// It rises with the peak of every pushed chunk and falls back to zero when
/// nothing is pushed any more, so the waveform shows whether the remote is
/// speaking - and is a flat line when it is not.
public final class VoiceLevelModel: ObservableObject {

    /// How many samples the waveform keeps.
    public static let historyCount = 48

    /// The level right now, 0...1.
    @Published public private(set) var level: Float = 0
    /// Whether the remote is streaming into the virtual microphone.
    @Published public private(set) var isRecording = false
    /// The last peaks, oldest first.
    @Published public private(set) var history: [Float] = Array(repeating: 0, count: historyCount)

    public init() {}

    /// A chunk was pushed; `peak` is 0...1.
    public func note(peak: Float, recording: Bool) {
        let clamped = min(max(peak, 0), 1)
        let next = max(clamped, level * 0.6)
        // Only a change is published: an assignment that writes the same value
        // still makes every view that observes the model re-evaluate its body,
        // and the touch frames are handled on the same thread.
        if next != level { level = next }
        if recording != isRecording { isRecording = recording }
        history.removeFirst()
        history.append(clamped)
    }

    /// Nothing was pushed since the last tick: the waveform goes flat.
    ///
    /// Only a change is published.  This runs twenty times a second whether
    /// or not anything is playing, and a published value that did not change
    /// still makes every view that observes the model re-evaluate its body -
    /// with the settings window open that alone cost the main thread a good
    /// part of its time, and the touch frames are handled there.
    public func decay(recording: Bool) {
        var next = level * 0.7
        if next < 0.002 { next = 0 }
        if next != level { level = next }
        if recording != isRecording { isRecording = recording }
        if next == 0, history.last != 0 {
            history.removeFirst()
            history.append(0)
        }
    }
}
