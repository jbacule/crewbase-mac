import CrewbaseCore
import SwiftUI

/// One binary, three modes: `--mcp-server` runs the stdio tool server for agent runs (no UI),
/// `--permission-hook` answers one Auto Mode hook call; anything else starts the app.
@main
enum CrewbaseMain {
    @MainActor
    static func main() {
        // Auto Mode's PreToolUse hook: one decision, then exit (PRD 7.18).
        if CommandLine.arguments.contains(PermissionHook.flag) {
            PermissionHook.run()
            exit(0)
        }
        if CommandLine.arguments.contains(ToolServerLaunch.flag) {
            Task.detached {
                do {
                    try await ToolServer.run()
                } catch {
                    FileHandle.standardError.write(Data("crewbase tool server: \(error.localizedDescription)\n".utf8))
                    exit(1)
                }
                exit(0)
            }
            dispatchMain()
        }
        CrewbaseApp.main()
    }
}

/// Keeps Crewbase running with its windows closed (dock, menu bar and runs carry on) and brings the
/// main window back from the Dock icon. Quit is explicit (⌘Q or the menu bar's Quit).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.devServerManager?.stopAll()
        model.stopWebhookServer()
        model.commitPendingDeletes()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if model.mainWindow?.isVisible != true { model.showMainWindow() }
        return true
    }
}

struct CrewbaseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @AppStorage(MenuBarIcon.defaultsKey) private var showMenuBarIcon = true

    private var model: AppModel { appDelegate.model }

    var body: some Scene {
        Window("Crewbase", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
                .centersWindowButtons()
                .onAppear { model.start() }
                .captureOpenWindow(model)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .appInfo) {
                AboutCommand()
                Button("Check for Updates…") {
                    model.openSettings(.general)
                    Task { await model.updates.check(userInitiated: true) }
                }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { model.showSettings() }
                    .keyboardShortcut(",")
            }
            CommandGroup(replacing: .help) {
                Button("Keyboard Shortcuts") { model.showKeyboardShortcuts() }
                    .keyboardShortcut("/")
                if let url = CrewbaseInfo.repositoryURL {
                    Button("Crewbase on GitHub") { NSWorkspace.shared.open(url) }
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("New Thread") { model.newChat() }
                    .keyboardShortcut("n")
                Button("New Agent") { _ = model.createAgent() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("New Thread Tab") { model.newChat() }
                    .keyboardShortcut("t")
                Button("New Channel…") { model.mainSheet = .newChannel(spaceId: model.spaceFilter.spaceId) }
            }
            CommandGroup(replacing: .saveItem) {
                Button("Close Tab") { model.closeCurrentTab() }
                    .keyboardShortcut("w")
            }
            CommandMenu("Chat") {
                Button("Stop Run") { model.stop() }
                    .keyboardShortcut(".")
                    .disabled(!(model.selectedChannelId.map(model.isChannelBusy) ?? model.isThreadBusy(model.selectedThreadId)))
                Button("Search Chats") {
                    model.area = .agents
                    model.searchFocusToken += 1
                }
                .keyboardShortcut("f")
                Divider()
                Button("Next Agent") { model.selectAdjacentAgent(forward: true) }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                Button("Previous Agent") { model.selectAdjacentAgent(forward: false) }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                Divider()
                Button("Next Tab") { model.cycleTab(forward: true) }
                    .keyboardShortcut(.tab, modifiers: [.control])
                Button("Previous Tab") { model.cycleTab(forward: false) }
                    .keyboardShortcut(.tab, modifiers: [.control, .shift])
            }
            CommandGroup(after: .sidebar) {
                // Settings has its own ⌘, shortcut.
                ForEach(Array(Area.allCases.filter { $0 != .settings }.enumerated()), id: \.element) { index, area in
                    Button(area.title) { model.area = area }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                }
            }
        }

        // Open in New Window: one agent's or channel's chat on its own (PRD 7.3.1).
        WindowGroup(for: ChatWindowTarget.self) { $target in
            ChatWindowRoot(target: target)
                .environment(model)
                .frame(minWidth: 520, minHeight: 420)
                .centersWindowButtons()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 760, height: 700)

        Window("About Crewbase", id: "about") {
            AboutView()
                .captureOpenWindow(model)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .defaultPosition(.center)

        MenuBarExtra(isInserted: $showMenuBarIcon) {
            MenuBarContent()
                .environment(model)
                .captureOpenWindow(model)
        } label: {
            Image(MenuBarIcon.imageName)
                .accessibilityLabel("Crewbase")
        }
        .menuBarExtraStyle(.window)
    }
}

enum MenuBarIcon {
    static let defaultsKey = "showMenuBarIcon"
    /// docs/brand/menubar-template.svg in the asset catalog, rendered as a template image.
    static let imageName = "MenuBarIcon"
}

private struct CaptureOpenWindow: ViewModifier {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear {
            guard model.openMainWindowAction == nil else { return }
            let open = openWindow
            model.openMainWindowAction = { open(id: "main") }
            model.openAboutAction = { open(id: "about") }
            model.openChatWindowAction = { open(value: $0) }
        }
    }
}

extension View {
    /// Lets AppKit code (the Dock icon, the dock panel) reopen the main window after it was closed.
    func captureOpenWindow(_ model: AppModel) -> some View { modifier(CaptureOpenWindow(model: model)) }
}

/// Crewbase › About Crewbase opens the custom About window.
private struct AboutCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("About Crewbase") { openWindow(id: "about") }
    }
}

/// The strip across the top of the main window (design: 38 px, rail fill, bottom border): the window
/// buttons on the left and the area's name in the middle. Empty space here drags the window.
struct TitleStrip: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity)
            .frame(height: Theme.titleBarHeight)
            .background(Theme.rail)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
            .accessibilityAddTraits(.isHeader)
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            TitleStrip(title: model.area.title)
            if let release = model.updates.bannerRelease {
                UpdateBanner(release: release)
            }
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
                    case .tasks: TasksView()
                    case .schedule: ScheduleView()
                    case .workflows: WorkflowsView()
                    case .usage: UsageView()
                    case .library: LibraryView()
                    case .marketplace: MarketplaceView()
                    default: ComingSoonView(area: model.area)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.ground)
            }
        }
        .background(Theme.ground)
        .ignoresSafeArea()
        .foregroundStyle(Theme.text)
        .settingsOverlay(isPresented: model.settingsOpen)
        .cbSheet(isPresented: model.mainSheet != nil) {
            if let sheet = model.mainSheet { MainSheetView(sheet: sheet) }
        }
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
