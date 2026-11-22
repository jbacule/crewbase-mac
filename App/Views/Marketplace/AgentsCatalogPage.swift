import CrewbaseCore
import SwiftUI

/// Marketplace › Agents: seven ready-made agents. "Add" creates one in the space the agents list shows,
/// with its instructions and skills, and opens it.
struct AgentsCatalogPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                MarketplaceHeader(title: String(localized: "Agents"),
                                  subtitle: String(localized: "Ready-made agents with instructions and skills. Add one, then make it yours.")) {
                    CBChip {
                        if let space = model.space(id: model.spaceFilter.spaceId) {
                            Circle().fill(Color(hexString: space.color)).frame(width: 7, height: 7)
                        }
                        Text("Adds to \(model.catalogTargetName)").foregroundStyle(Theme.muted)
                    }
                    .help("New agents go into the space chosen in the agents list.")
                }
                CBSectionLabel(String(localized: "Featured"))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 14, alignment: .top)], alignment: .leading,
                          spacing: 14) {
                    ForEach(AgentCatalog.featured) { entry in FeaturedAgentCard(entry: entry) }
                }
                ForEach(AgentCatalog.categories, id: \.self) { category in
                    let entries = AgentCatalog.all.filter { $0.category == category }
                    VStack(alignment: .leading, spacing: 8) {
                        CBSectionLabel(category)
                        CBCard {
                            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                                if index > 0 { CBDivider() }
                                CatalogAgentRow(entry: entry)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 26)
            .frame(maxWidth: 980, alignment: .leading)
        }
    }
}

private struct FeaturedAgentCard: View {
    @Environment(AppModel.self) private var model
    let entry: CatalogAgent

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AgentAvatar(emoji: entry.avatar, color: entry.color, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name).font(.system(size: 15, weight: .semibold))
                Text(entry.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.text.opacity(0.85))
            }
            Text(entry.summary).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            SkillChips(names: entry.skillNames)
            Spacer(minLength: 0)
            Button(String(localized: "Add Agent")) { model.addCatalogAgent(entry) }
                .buttonStyle(.cb(.primary, .small))
                .accessibilityLabel("Add \(entry.name)")
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 230, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.line))
        .accessibilityElement(children: .contain)
    }
}

private struct CatalogAgentRow: View {
    @Environment(AppModel.self) private var model
    let entry: CatalogAgent

    var body: some View {
        HStack(spacing: 12) {
            AgentAvatar(emoji: entry.avatar, color: entry.color, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.name).font(.system(size: 14, weight: .semibold))
                    Text(entry.title).font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Text(entry.summary).font(.system(size: 12.5)).foregroundStyle(Theme.faint).lineLimit(1)
            }
            Spacer(minLength: 10)
            SkillChips(names: entry.skillNames)
            Button(String(localized: "Add")) { model.addCatalogAgent(entry) }
                .buttonStyle(.cb(.secondary, .small))
                .accessibilityLabel("Add \(entry.name)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .accessibilityElement(children: .contain)
    }
}

struct SkillChips: View {
    let names: [String]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(names, id: \.self) { name in
                CBChip {
                    Image(systemName: "sparkles").font(.system(size: 9)).foregroundStyle(Theme.accentText)
                    Text(name).foregroundStyle(Theme.muted)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Skills: \(names.joined(separator: ", "))")
    }
}
