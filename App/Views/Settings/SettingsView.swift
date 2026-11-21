import CrewbaseCore
import SwiftUI

/// The Settings window (⌘, or the rail's gear). Only Providers is built in Phase 2.
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(SettingsSection.allCases) { section in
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
                case .providers: ProvidersSettingsView()
                default: SettingsPlaceholder(section: model.settingsSection)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.ground)
        }
        .frame(width: 920, height: 640)
        .foregroundStyle(Theme.text)
        .cbSheet(isPresented: model.settingsSheet != nil) {
            if let sheet = model.settingsSheet { SettingsSheetView(sheet: sheet) }
        }
        .navigationTitle(model.settingsSection.title)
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

private struct SettingsPlaceholder: View {
    let section: SettingsSection

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: section.symbol)
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(Theme.faint)
            Text(section.title).font(.title3.weight(.semibold))
            Text("These settings arrive in a later phase.")
                .foregroundStyle(Theme.muted)
        }
    }
}

