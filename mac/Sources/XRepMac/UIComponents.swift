import SwiftUI
import XRepMacCore

/// Consistent top-of-page header used across every main screen.
struct PageHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: Trailing

    init(_ title: String, subtitle: String? = nil, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.largeTitle.bold())
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
    }
}

/// Consistent card surface across Dashboard, Review & Send, Bookmarks, and Logs.
struct AppCard<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.18)))
    }
}

/// Small coloured status dot with label, used in the top bar status pill.
struct StatusDot: View {
    let on: Bool
    let label: String

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(on ? Color.green : Color.secondary.opacity(0.45))
                .frame(width: 7, height: 7)
            Text(label)
                .foregroundStyle(on ? Color.primary : Color.secondary)
        }
    }
}

/// Platform-coloured capsule badge shared across Dashboard, Review & Send, and Bookmarks.
struct PlatformChip: View {
    let label: String
    let platform: SocialPlatform

    var body: some View {
        Text(label)
            .font(.caption.bold())
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(
                platform == .x ? Color.blue.opacity(0.18) : Color.indigo.opacity(0.24),
                in: Capsule()
            )
    }
}

/// Wrapping horizontal layout so chip bars adapt cleanly to narrow windows without clipping.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // An unbounded proposal (nil or infinity) must never come back as an infinite width:
        // SwiftUI then draws nothing in the whole window (blank window, Dec 18 2026).
        let bounded = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let maxWidth = bounded ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
            widest = max(widest, x - spacing)
        }
        return CGSize(width: bounded ?? widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
    }
}
