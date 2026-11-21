import SwiftUI

/// The 60 pt icon rail on the left edge of the main window.
struct SidebarRail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 6) {
            // Room for the window's traffic-light buttons.
            Spacer().frame(height: 40)
            BrandMark(size: 28).padding(.bottom, 10)
            ForEach(Area.top) { area in
                RailButton(area: area, selected: model.area == area) { model.area = area }
            }
            Spacer()
            UsageRingsStack()
            Rectangle().fill(Theme.line).frame(width: 28, height: 1).padding(.vertical, 4)
            ForEach(Area.bottom) { area in
                RailButton(area: area, selected: model.area == area) {
                    if area == .settings {
                        openSettings()
                    } else {
                        model.area = area
                    }
                }
            }
            Spacer().frame(height: 12)
        }
        .frame(width: Theme.railWidth)
        .frame(maxHeight: .infinity)
        .background(Theme.rail)
    }
}

private struct RailButton: View {
    let area: Area
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: area.symbol)
                .font(.system(size: 17, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Theme.accentText : (hovering ? Theme.text : Theme.muted))
                .frame(width: 40, height: 40)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(selected ? Theme.accent.opacity(0.14) : (hovering ? Theme.cardRaised : .clear))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(area.title)
        .accessibilityLabel(area.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct AgentAvatar: View {
    let emoji: String
    let color: String
    var size: CGFloat = 36
    /// The agent's space color; draws a small mark at the bottom-right corner.
    var spaceColor: String?

    var body: some View {
        let tint = Color(hexString: color)
        Text(emoji)
            .font(.system(size: size * 0.5))
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .fill(tint.opacity(0.16))
            )
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .strokeBorder(tint.opacity(0.4), lineWidth: 1)
            )
            .overlay(alignment: .bottomTrailing) {
                if let spaceColor {
                    let mark = max(8, size * 0.28)
                    RoundedRectangle(cornerRadius: mark * 0.3, style: .continuous)
                        .fill(Color(hexString: spaceColor))
                        .frame(width: mark, height: mark)
                        .overlay(RoundedRectangle(cornerRadius: mark * 0.3 + 2, style: .continuous)
                            .strokeBorder(Theme.pane, lineWidth: 2).padding(-2))
                        .offset(x: 3, y: 3)
                }
            }
            .accessibilityHidden(true)
    }
}

/// A space's icon on a tinted rounded square.
struct SpaceIcon: View {
    let icon: String
    let color: String
    var size: CGFloat = 16

    var body: some View {
        let tint = Color(hexString: color)
        Image(systemName: icon)
            .font(.system(size: size * 0.55, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.3, style: .continuous).fill(tint.opacity(0.15)))
            .overlay(RoundedRectangle(cornerRadius: size * 0.3, style: .continuous).strokeBorder(tint.opacity(0.4)))
            .accessibilityHidden(true)
    }
}
