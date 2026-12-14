import SwiftUI
import RemoteCore

/// The first run guide.
struct GuideView: View {

    let onClose: () -> Void

    /// The five steps, with the text the guide has always carried.
    private static let steps: [(title: String, detail: String)] = [
        (L("授权"), L("在面板里把「输入监控」和「辅助功能」都授权，然后退出并重新打开本 app。")),
        (L("指针"), L("手指直接碰在触摸面上就能移动光标，不用按压。")),
        (L("滚轮"), L("左右侧边带上下划 = 纵向滚动，上边带左右划 = 横向滚动。")),
        (L("按键"), L("映射页给每个键绑动作；长按和双击也在那一页。")),
        (L("方向不对"), L("指针页的「水平反向」「垂直反向」可以手动翻转轴向。"))
    ]

    var body: some View {
        ThemeSheet(title: L("使用指南")) {
            VStack(alignment: .leading, spacing: Theme.Space.s8) {
                ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                    ThemeStep(number: index + 1, title: step.title, detail: step.detail)
                }
            }
        } footer: {
            Spacer(minLength: 0)
            Button(L("知道了")) { onClose() }
                .buttonStyle(ThemePrimaryButtonStyle())
        }
        .frame(width: 480)
    }
}