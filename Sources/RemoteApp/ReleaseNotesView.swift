import SwiftUI
import RemoteCore

/// What changed in each version.
struct ReleaseNotesView: View {

    let onClose: () -> Void

    var body: some View {
        ThemeSheet(title: L("版本说明")) {
            // The list outgrew the fixed window many versions ago.  Without a
            // scroll view the window centres the overflow: the newest
            // versions are clipped away above the top edge and the close
            // button ends up below the bottom one.
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.s12) {
                    ForEach(ReleaseNotes.entries) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.version)
                                .font(Theme.ui(Theme.Size.s14, .semibold))
                                .foregroundStyle(Theme.fg)
                            ForEach(entry.changes, id: \.self) { change in
                                Text("· \(change)")
                                    .font(Theme.ui(Theme.Size.s12))
                                    .foregroundStyle(Theme.fg2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
        } footer: {
            Spacer(minLength: 0)
            Button(L("关闭")) { onClose() }
                .buttonStyle(ThemeSecondaryButtonStyle())
        }
        .frame(width: 520)
    }
}