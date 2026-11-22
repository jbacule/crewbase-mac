import SwiftUI

extension View {
    /// Shows Settings as a large panel over the main window, with the window dimmed behind it.
    func settingsOverlay(isPresented: Bool) -> some View {
        modifier(SettingsOverlay(isPresented: isPresented))
    }
}

private struct SettingsOverlay: ViewModifier {
    let isPresented: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay {
            if isPresented {
                GeometryReader { proxy in
                    ZStack {
                        // A click outside the panel closes Settings.
                        Color.black.opacity(0.55)
                            .contentShape(Rectangle())
                            .onTapGesture { model.closeSettings() }
                            .accessibilityHidden(true)
                        SettingsPanel()
                            .frame(width: min(1000, proxy.size.width - 80),
                                   height: min(700, proxy.size.height - 72))
                            .accessibilityAddTraits(.isModal)
                            .transition(.scale(scale: reduceMotion ? 1 : 0.98).combined(with: .opacity))
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
                .ignoresSafeArea()
                .transition(.opacity)
            }
        }
        .animation(Theme.motion(reduceMotion), value: isPresented)
    }
}

private struct SettingsPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Settings")
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { model.closeSettings() } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                }
                .buttonStyle(CBIconButtonStyle(size: 28))
                .help("Close Settings (Esc)")
                .accessibilityLabel("Close Settings")
                // Esc closes a dialog inside Settings first, then Settings.
                .keyboardShortcut(model.settingsSheet == nil ? .cancelAction : nil)
            }
            .padding(.leading, 18)
            .padding(.trailing, 12)
            .frame(height: 50)
            .background(Theme.rail)

            Rectangle().fill(Theme.line).frame(height: 1)

            SettingsView()
        }
        .background(Theme.ground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.lineStrong, lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 30, y: 12)
    }
}
