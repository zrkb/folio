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

/// Invisible strip over the edge of a panel that changes its width when dragged.
struct ResizeHandle: View {
    @Binding var size: Double
    let range: ClosedRange<Double>
    @State private var sizeBeforeDrag: Double?

    var body: some View {
        Color.clear
            .frame(width: 9)
            .contentShape(.rect)
            .pointerStyle(.columnResize)
            .gesture(
                // Global, because the handle itself moves during the drag.
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag in
                        let start = sizeBeforeDrag ?? size
                        sizeBeforeDrag = start
                        size = min(max(start + drag.translation.width, range.lowerBound), range.upperBound)
                    }
                    .onEnded { _ in sizeBeforeDrag = nil }
            )
            .accessibilityHidden(true)
    }
}

extension View {
    /// Shows a menu like the icon buttons next to it.
    func iconMenu() -> some View {
        menuStyle(.button).menuIndicator(.hidden).buttonStyle(IconButtonStyle()).fixedSize()
    }
}
