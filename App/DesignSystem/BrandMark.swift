import SwiftUI

/// The Crewbase mark (docs/brand/logo-mark.svg): a teal front tile with two eyes and a deeper tile
/// peeking out behind it, separated by a transparent gap. Drawn on the mark's 64-unit grid.
struct BrandMark: View {
    var size: CGFloat = 28

    var body: some View {
        Canvas { context, canvas in
            let s = canvas.width / 64
            func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
                CGRect(x: x * s, y: y * s, width: w * s, height: h * s)
            }
            let ink = Color(hex: 0x052E2A)
            // Back tile, with the front tile's outline (plus the gap) cut away.
            context.drawLayer { layer in
                layer.fill(Path(roundedRect: rect(24, 6, 34, 34), cornerRadius: 11 * s), with: .color(Color(hex: 0x14B8A6)))
                layer.fill(Path(ellipseIn: rect(42 - 2.4, 13 - 2.4, 4.8, 4.8)), with: .color(ink))
                layer.fill(Path(ellipseIn: rect(50 - 2.4, 13 - 2.4, 4.8, 4.8)), with: .color(ink))
                layer.blendMode = .destinationOut
                layer.fill(Path(roundedRect: rect(3, 17, 46, 44), cornerRadius: 15 * s), with: .color(.black))
            }
            context.fill(Path(roundedRect: rect(6, 20, 40, 38), cornerRadius: 12 * s), with: .color(Theme.accent))
            context.fill(Path(ellipseIn: rect(20 - 3.2, 39 - 4.2, 6.4, 8.4)), with: .color(ink))
            context.fill(Path(ellipseIn: rect(32 - 3.2, 39 - 4.2, 6.4, 8.4)), with: .color(ink))
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Crewbase")
    }
}

/// An empty state: the mark in muted opacity, a title and a line of help.
struct BrandEmptyState<Actions: View>: View {
    let title: String
    var message: String?
    var markSize: CGFloat = 48
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 10) {
            BrandMark(size: markSize).opacity(0.45).accessibilityHidden(true)
            Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
            if let message {
                Text(message).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            actions()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }
}

extension BrandEmptyState where Actions == EmptyView {
    init(title: String, message: String? = nil, markSize: CGFloat = 48) {
        self.init(title: title, message: message, markSize: markSize) { EmptyView() }
    }
}
