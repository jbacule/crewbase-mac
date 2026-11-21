import CrewbaseCore
import SwiftUI

@main
struct CrewbaseApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("Crewbase", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
                .onAppear { model.start() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Chat") { model.newChat() }
                    .keyboardShortcut("n")
                Button("New Agent") { model.createAgent() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandMenu("Chat") {
                Button("Stop Run") { model.stop() }
                    .keyboardShortcut(".")
                    .disabled(!model.isThreadBusy(model.selectedThreadId))
                Button("Search Chats") {
                    model.area = .agents
                    model.searchFocusToken += 1
                }
                .keyboardShortcut("f")
            }
            CommandGroup(after: .sidebar) {
                ForEach(Array(Area.allCases.enumerated()), id: \.element) { index, area in
                    Button(area.title) { model.area = area }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                }
            }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            SidebarRail()
            Rectangle().fill(Theme.line).frame(width: 1)
            Group {
                if let error = model.launchError {
                    ContentUnavailableView("Crewbase Couldn't Open Its Data",
                                           systemImage: "exclamationmark.triangle",
                                           description: Text(error))
                } else {
                    switch model.area {
                    case .agents: AgentsView()
                    default: ComingSoonView(area: model.area)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.ground)
        }
        .background(Theme.ground)
        .ignoresSafeArea()
        .foregroundStyle(Theme.text)
    }
}

struct ComingSoonView: View {
    let area: Area

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: area.symbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.faint)
            Text(area.title)
                .font(.title2.weight(.semibold))
            Text("Coming in a later phase.")
                .foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
