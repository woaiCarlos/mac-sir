import AppKit
import RemoteCore
import SwiftUI

/// The picture of one button of the remote: a real crop of the button, cut
/// out of a photo of the A1962 (see scripts/make-icons.py).
struct RemoteButtonIconView: View {

    let button: RemoteButton
    var size: CGFloat = 30

    var body: some View {
        if let image = Self.image(for: button) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }

    /// The decoded icons, built once.
    private static let images: [RemoteButton: NSImage] = {
        var result: [RemoteButton: NSImage] = [:]
        for button in RemoteButtonIcon.buttons {
            if let data = RemoteButtonIcon.pngData(for: button),
               let image = NSImage(data: data) {
                result[button] = image
            }
        }
        return result
    }()

    private static func image(for button: RemoteButton) -> NSImage? {
        images[button]
    }
}
