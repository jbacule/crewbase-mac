import CrewbaseCore
import SwiftUI

/// Marketplace (PRD 7.10): Apps, Agents and Skills, with the connected apps listed under Your Apps.
struct MarketplaceView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            MarketplaceNav().frame(width: 230)
            Rectangle().fill(Theme.line).frame(width: 1)
            Group {
                switch model.marketplacePage {
                case .apps: AppsPage()
                case .agents: AgentsCatalogPage()
                case .skills: SkillsPage()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.ground)
        }
    }
}

private struct MarketplaceNav: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let connected = AppID.allCases.filter { !model.connections(for: $0).isEmpty }
        VStack(alignment: .leading, spacing: 2) {
            Text("Marketplace").font(.system(size: 15, weight: .semibold))
                .padding(.horizontal, 8).padding(.bottom, 10)
                .accessibilityAddTraits(.isHeader)
            ForEach(MarketplacePage.allCases) { page in
                NavRow(title: page.title, selected: model.marketplacePage == page) {
                    Image(systemName: page.symbol).frame(width: 20)
                        .foregroundStyle(model.marketplacePage == page ? Theme.accentText : Theme.muted)
                } action: {
                    model.marketplacePage = page
                }
            }
            CBSectionLabel(String(localized: "Your Apps"), narrow: true)
                .padding(.horizontal, 8).padding(.top, 16).padding(.bottom, 4)
            if connected.isEmpty {
                Text("Connected apps show here.")
                    .font(.system(size: 12)).foregroundStyle(Theme.faint)
                    .padding(.horizontal, 8)
            }
            ForEach(connected) { app in
                let count = model.connections(for: app).count
                NavRow(title: app.info.name, trailing: count > 1 ? "\(count)" : nil, selected: false) {
                    AppMark(app: app, size: 20)
                } action: {
                    model.marketplacePage = .apps
                    model.mainSheet = .connectApp(app, spaceId: model.connections(for: app).first?.spaceId)
                }
                .help(model.connections(for: app).map(model.connectionLabel).joined(separator: "\n"))
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.top, 24)
        .padding(.bottom, 12)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.pane)
    }
}

/// A left-column navigation row.
struct NavRow<Icon: View>: View {
    let title: String
    var trailing: String?
    let selected: Bool
    @ViewBuilder var icon: () -> Icon
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                icon()
                Text(title).font(.system(size: 13, weight: selected ? .semibold : .regular)).foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer()
                if let trailing { Text(trailing).font(.system(size: 11.5)).foregroundStyle(Theme.faint) }
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: Theme.buttonRadius)
                .fill(selected ? Theme.accent.opacity(0.14) : (hovering ? Theme.cardRaised : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// An app's brand-colored mark: a rounded tile with its glyph.
struct AppMark: View {
    let app: AppID
    var size: CGFloat = 40

    var body: some View {
        let info = app.info
        Text(info.glyph)
            .font(.system(size: size * 0.45, weight: .bold, design: .rounded))
            .foregroundStyle(Color(hexString: info.markForeground))
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).fill(Color(hexString: info.markColor)))
            .overlay(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).strokeBorder(Theme.line.opacity(0.6)))
            .accessibilityHidden(true)
    }
}

/// The page header shared by the three Marketplace pages.
struct MarketplaceHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 22, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.system(size: 13)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            trailing()
        }
    }
}

extension MarketplaceHeader where Trailing == EmptyView {
    init(title: String, subtitle: String) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// A red-tinted card for a failed action, with the service's own message.
struct ErrorCard: View {
    let title: String
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.error)
                .font(.system(size: 13)).padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                Text(message).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.error.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.error.opacity(0.35)))
        .accessibilityElement(children: .combine)
    }
}
