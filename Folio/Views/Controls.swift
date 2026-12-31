import SwiftUI

/// Borderless icon button with a rounded hover background.
struct IconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: 14))
            .foregroundStyle(Color(\.text).opacity(isEnabled ? 0.85 : 0.3))
            .frame(minWidth: 28, minHeight: 28)
            .background(Color(\.hover).opacity(isEnabled && (isHovering || configuration.isPressed) ? 1 : 0), in: .rect(cornerRadius: 6))
            .contentShape(.rect)
            .onHover { isHovering = $0 }
    }
}

/// Invisible strip over the edge of a panel that changes its size when dragged.
struct ResizeHandle: View {
    let axis: Axis
    @Binding var size: Double
    let range: ClosedRange<Double>
    /// Whether the panel is after the handle, so dragging away from it makes it bigger.
    var isBeforePanel = false
    @State private var sizeBeforeDrag: Double?

    var body: some View {
        Color.clear
            .frame(width: axis == .horizontal ? 9 : nil, height: axis == .vertical ? 9 : nil)
            .contentShape(.rect)
            .pointerStyle(axis == .horizontal ? .columnResize : .rowResize)
            .gesture(
                // Global, because the handle itself moves during the drag.
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag in
                        let start = sizeBeforeDrag ?? size
                        sizeBeforeDrag = start
                        let distance = axis == .horizontal ? drag.translation.width : drag.translation.height
                        size = min(max(start + (isBeforePanel ? -distance : distance), range.lowerBound), range.upperBound)
                    }
                    .onEnded { _ in sizeBeforeDrag = nil }
            )
            .accessibilityHidden(true)
    }
}

/// Lays its content out in rows, as many as it needs.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(of: subviews, in: proposal.width ?? .infinity)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(of: subviews, in: bounds.width)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(of subviews: Subviews, in width: CGFloat) -> [CGRect] {
        var origin = CGPoint.zero, rowHeight: CGFloat = 0
        return subviews.map { subview in
            let size = subview.sizeThatFits(.unspecified)
            if origin.x > 0, origin.x + size.width > width {
                origin = CGPoint(x: 0, y: origin.y + rowHeight + spacing)
                rowHeight = 0
            }
            defer {
                origin.x += size.width + spacing
                rowHeight = max(rowHeight, size.height)
            }
            return CGRect(origin: origin, size: size)
        }
    }
}

extension View {
    /// Shows a menu like the icon buttons next to it.
    func iconMenu() -> some View {
        menuStyle(.button).menuIndicator(.hidden).buttonStyle(IconButtonStyle()).fixedSize()
    }
}
