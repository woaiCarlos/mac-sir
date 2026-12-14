import SwiftUI
import RemoteCore

/// The touch surface with the regions that do not move the pointer.
///
/// The strip at the top spans the whole width and the two side bands span the
/// whole height, so they overlap in the two top corners.  Which one owns a
/// contact is decided by the direction of the first movement, not by where the
/// contact started:
///
///   * clearly **horizontal** - the strip, if the contact started in it,
///   * clearly **vertical** - the side band, if the contact started in one,
///   * anything else - the pointer.
struct EdgeScrollBandsDiagram: View {

    /// How much of the height the strip at the top covers.
    let topWidth: Double

    /// How much of the width each side band covers.
    let sideWidth: Double

    private var top: Double {
        min(max(topWidth, EdgeScrollTopWidthSettings.range.lowerBound),
            EdgeScrollTopWidthSettings.range.upperBound)
    }

    private var side: Double {
        min(max(sideWidth, PointerSettings.edgeScrollWidthRange.lowerBound),
            PointerSettings.edgeScrollWidthRange.upperBound)
    }

    /// The share of the surface each region takes; the corners count twice.
    private var topShare: Double { top }
    private var sideShare: Double { 2 * side }
    private var overlapShare: Double { 2 * side * top }
    private var pointerShare: Double { max(0, (1 - top) * (1 - 2 * side)) }

    private func percent(_ value: Double) -> String {
        String(format: "%.0f%%", value * 100)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            surface
            legend
        }
    }

    private var surface: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let sideW = width * side
            let topH = height * top
            let middleW = max(0, width - 2 * sideW)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Glass.cardRaised)

                // The strip spans the whole width.
                Rectangle()
                    .fill(Glass.orange.opacity(0.28))
                    .frame(width: width, height: topH)

                // The two side bands span the whole height.
                Rectangle()
                    .fill(Glass.blue.opacity(0.28))
                    .frame(width: sideW, height: height)
                Rectangle()
                    .fill(Glass.blue.opacity(0.28))
                    .frame(width: sideW, height: height)
                    .offset(x: width - sideW, y: 0)

                // The two top corners belong to both.
                Rectangle()
                    .fill(Glass.purple.opacity(0.42))
                    .frame(width: sideW, height: topH)
                Rectangle()
                    .fill(Glass.purple.opacity(0.42))
                    .frame(width: sideW, height: topH)
                    .offset(x: width - sideW, y: 0)

                Text(L("顶部滑动 %@", percent(top)))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Glass.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: middleW, height: topH)
                    .offset(x: sideW, y: 0)

                Text(L("侧带\n%@", percent(side)))
                    .font(.system(size: 10, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Glass.text)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .frame(width: sideW, height: height)
                Text(L("侧带\n%@", percent(side)))
                    .font(.system(size: 10, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Glass.text)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .frame(width: sideW, height: height)
                    .offset(x: width - sideW, y: 0)

                VStack(spacing: 2) {
                    Text(L("指针区"))
                        .font(.system(size: 12, weight: .semibold))
                    Text(percent(pointerShare))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Glass.textSecondary)
                }
                .foregroundStyle(Glass.text)
                .frame(width: middleW, height: max(0, height - topH))
                .offset(x: sideW, y: topH)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Glass.strokeStrong, lineWidth: 1)
            )
        }
        .frame(width: 208, height: 176)
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 6) {
            row(tint: Glass.orange,
                title: L("顶部滑动"),
                detail: L("占高度 %@，整条宽", percent(top)),
                note: L("横着划 = 横向滚动"))
            row(tint: Glass.blue,
                title: L("两条侧带"),
                detail: L("各占宽度 %@，整条高", percent(side)),
                note: L("竖着划 = 纵向滚动"))
            row(tint: Glass.purple,
                title: L("两个上角"),
                detail: L("两块都占（%@）", percent(overlapShare)),
                note: L("横着划归顶部，竖着划归侧带"))
            row(tint: Glass.cardRaised,
                title: L("指针区"),
                detail: L("面积 %@", percent(pointerShare)),
                note: L("移动指针"))
            Text(L("方向不匹配任何一块时也移动指针；只有从带里起手的接触才归带。"))
                .font(.caption)
                .foregroundStyle(Glass.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
    }

    private func row(tint: Color, title: String, detail: String, note: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(tint)
                .frame(width: 10, height: 10)
                .padding(.top, 3)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(title) · \(detail)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Glass.text)
                Text(note)
                    .font(.caption)
                    .foregroundStyle(Glass.textSecondary)
            }
        }
    }
}
