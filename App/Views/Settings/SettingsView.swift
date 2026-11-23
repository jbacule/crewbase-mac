import CrewbaseCore
import SwiftUI

/// Settings (⌘, or the rail's gear): a panel over the main window with its own header and close button.
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(SettingsSection.main) { section in
                    SettingsSidebarRow(section: section, selected: model.settingsSection == section) {
                        model.settingsSection = section
                        if section == .spaces, model.settingsSpaceId == nil { model.settingsSpaceId = model.spaces.first?.id }
                    }
                    if section == .spaces {
                        ForEach(model.spaces) { space in
                            SpaceSidebarRow(space: space,
                                            selected: model.settingsSection == .spaces && model.settingsSpaceId == space.id) {
                                model.settingsSection = .spaces
                                model.settingsSpaceId = space.id
                            }
                        }
                        Button {
                            model.settingsSection = .spaces
                            model.settingsSheet = .newSpace
                        } label: {
                            Label("New Space", systemImage: "plus")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.faint)
                                .padding(.leading, 30)
                                .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                    }
                }
                Text("This Computer".uppercased())
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(11 * 0.06)
                    .foregroundStyle(Theme.faint)
                    .padding(.horizontal, 10)
                    .padding(.top, 12)
                    .padding(.bottom, 4)
                    .accessibilityAddTraits(.isHeader)
                ForEach(SettingsSection.thisComputer) { section in
                    SettingsSidebarRow(section: section, selected: model.settingsSection == section) {
                        model.settingsSection = section
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.top, 14)
            .frame(width: 190)
            .frame(maxHeight: .infinity)
            .background(Theme.rail)

            Rectangle().fill(Theme.line).frame(width: 1)

            Group {
                switch model.settingsSection {
                case .general: GeneralSettingsView()
                case .providers: ProvidersSettingsView()
                case .spaces: SpacesSettingsView()
                case .appBehavior: AppBehaviorSettingsView()
                case .island: IslandSettingsView()
                case .agentDock: AgentDockSettingsView()
                case .keyboardShortcuts: KeyboardShortcutsSettingsView()
                case .computerUse: ComputerUseSettingsView()
                case .voice: VoiceSettingsView()
                case .mobile: MobileSettingsView()
                case .vault: VaultSettingsView()
                case .agentDefaults: AgentDefaultsSettingsView()
                case .memory: MemorySettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.ground)
        }
        .foregroundStyle(Theme.text)
        .cbSheet(isPresented: model.settingsSheet != nil) {
            if let sheet = model.settingsSheet { SettingsSheetView(sheet: sheet) }
        }
    }
}

private struct SettingsSidebarRow: View {
    let section: SettingsSection
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: section.symbol)
                    .frame(width: 18)
                    .foregroundStyle(selected ? Theme.accentText : Theme.muted)
                Text(section.title)
                Spacer()
            }
            .font(.system(size: 13, weight: selected ? .semibold : .regular))
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: Theme.buttonRadius)
                .fill(selected ? Theme.accent.opacity(0.14) : (hovering ? Theme.cardRaised : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct SpaceSidebarRow: View {
    let space: Space
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                SpaceIcon(space: space, size: 16)
                Text(space.name).lineLimit(1)
                    .foregroundStyle(space.archived ? Theme.faint : (selected ? Theme.text : Theme.muted))
                if space.archived {
                    Image(systemName: "archivebox").font(.system(size: 10)).foregroundStyle(Theme.faint)
                }
                Spacer()
            }
            .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
            .padding(.leading, 30)
            .padding(.trailing, 8)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Theme.cardRaised : (hovering ? Theme.card : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .accessibilityLabel(space.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
