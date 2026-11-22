import CrewbaseCore
import SwiftUI

/// The 60 pt icon rail on the left edge of the main window.
struct SidebarRail: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 6) {
            Spacer().frame(height: 12)
            BrandMark(size: 28).padding(.bottom, 10)
            ForEach(Area.top) { area in
                RailButton(area: area, selected: model.area == area,
                           badge: area == .tasks ? model.tasksBadgeCount
                                : area == .workflows ? model.waitingApprovals.count : 0) { model.area = area }
            }
            Spacer()
            UsageRingsStack()
            Rectangle().fill(Theme.line).frame(width: 28, height: 1).padding(.vertical, 4)
            ForEach(Area.bottom) { area in
                RailButton(area: area, selected: model.area == area) {
                    if area == .settings {
                        model.showSettings()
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
    /// The Needs You count on Tasks; hidden at zero.
    var badge = 0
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
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Text(badge > 99 ? "99+" : "\(badge)")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Theme.accentInk)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(Capsule().fill(Theme.accent))
                            .overlay(Capsule().strokeBorder(Theme.rail, lineWidth: 2).padding(-2))
                            .offset(x: 3, y: -2)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(CBPlainFocusStyle(radius: 10))
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .help(area.title)
        .accessibilityLabel(badge > 0 ? "\(area.title), \(badge) need you" : area.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// An agent's icon: the first letter of its name on a rounded square tinted with its color.
struct AgentAvatar: View {
    let name: String
    let color: String
    var size: CGFloat = 36
    /// The agent's space color; draws a small mark at the bottom-right corner.
    var spaceColor: String?

    init(name: String, color: String, size: CGFloat = 36, spaceColor: String? = nil) {
        self.name = name
        self.color = color
        self.size = size
        self.spaceColor = spaceColor
    }

    init(agent: Agent, size: CGFloat = 36, spaceColor: String? = nil) {
        self.init(name: agent.name, color: agent.color, size: size, spaceColor: spaceColor)
    }

    /// The uppercased first letter or digit of `name`, or "?" when it has none.
    static func initial(of name: String) -> String {
        guard let first = name.first(where: { $0.isLetter || $0.isNumber }) else { return "?" }
        return String(first).uppercased()
    }

    var body: some View {
        let tint = Color(hexString: color)
        let radius = size * 12 / 44
        Text(Self.initial(of: name))
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(tint.opacity(0.18))
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(tint.opacity(0.3), lineWidth: 1)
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

/// A space's icon: the first letter of its name on a rounded square tinted with its color.
/// Personal (no space) is a "P" on a neutral gray.
struct SpaceIcon: View {
    let name: String
    let color: String
    var size: CGFloat = 16

    nonisolated static let personalColor = "#9AA3AD"

    init(name: String, color: String, size: CGFloat = 16) {
        self.name = name
        self.color = color
        self.size = size
    }

    init(space: Space?, size: CGFloat = 16) {
        self.init(name: space?.name ?? String(localized: "Personal"), color: space?.color ?? Self.personalColor, size: size)
    }

    var body: some View {
        let tint = Color(hexString: color)
        let radius = size * 0.3
        Text(AgentAvatar.initial(of: name))
            .font(.system(size: size * 0.55, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(tint.opacity(0.15)))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(tint.opacity(0.4)))
            .accessibilityHidden(true)
    }
}
