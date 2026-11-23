import CrewbaseMobileKit
import SwiftUI
import OSLog
import UserNotifications

@main
struct CrewbaseMobileApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var store = MobileStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .onOpenURL { url in
                    // crewbase://pair?d=… from the Mac's QR code or Copy Link.
                    if let offer = PairingOffer(url: url) {
                        if store.pairing != nil { store.unpair() }
                        store.pair(with: offer)
                    }
                }
                .onAppear {
                    #if DEBUG
                    // `-debugPairLink <crewbase-dev://pair?d=…>`: pairs like opening the link, without the
                    // system's Open prompt (Simulator checks without tapping).
                    if let link = UserDefaults.standard.string(forKey: "debugPairLink"), store.pairing == nil,
                       let url = URL(string: link), let offer = PairingOffer(url: url) {
                        store.pair(with: offer)
                    }
                    #endif
                    delegate.store = store
                    if let token = delegate.pendingToken { store.setAPNSToken(token) }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                store.setActive(true)
                if store.pairing != nil { AppDelegate.registerForPushes() }
            case .background:
                // The Mac sends pushes while the phone is away.
                store.setActive(false)
            default:
                break
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    @MainActor var store: MobileStore?
    @MainActor var pendingToken: String?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    @MainActor static func registerForPushes() {
        Task {
            let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
            if granted { UIApplication.shared.registerForRemoteNotifications() }
        }
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.hexString
        MainActor.assumeIsolated {
            pendingToken = token
            store?.setAPNSToken(token)
        }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Logger(subsystem: "app.crewbase.ios", category: "push").error("APNs registration failed: \(error.localizedDescription, privacy: .public)")
    }

    /// While the app is open the chat updates live, so a push only shows as a banner.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

/// iPhone: tabs (Chats, Needs You, Settings). iPad: a split view, list on the left, chat on the right.
struct RootView: View {
    @Environment(MobileStore.self) private var store
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var tab = Tab.chats
    @State private var path: [ChatTarget] = []
    @State private var sidebarPage = SidebarPage.chats

    enum Tab: Hashable { case chats, needsYou, settings }
    enum SidebarPage: Hashable { case chats, needsYou, settings }

    var body: some View {
        Group {
            if store.pairing == nil {
                PairView()
            } else if sizeClass == .regular {
                splitView
            } else {
                tabs
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        #if DEBUG
        // `-debugOpenChat <agent name>`: opens that agent's main chat once the Mac's snapshot arrives
        // (Simulator checks without tapping).
        .task(id: store.snapshot?.agents.count) {
            guard let name = UserDefaults.standard.string(forKey: "debugOpenChat"), store.openChat == nil,
                  let agent = store.snapshot?.agents.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })
            else { return }
            let target = ChatTarget.agent(agentId: agent.id, threadId: agent.mainThreadId)
            if sizeClass == .regular { store.open(target) } else { open(target) }
        }
        #endif
        .overlay(alignment: .top) {
            if let error = store.error {
                Text(error).font(.system(size: 13.5)).foregroundStyle(Theme.text)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.error.opacity(0.5)))
                    .padding(.horizontal, 16).padding(.top, 6)
                    .onTapGesture { store.error = nil }
                    .task(id: error) {
                        try? await Task.sleep(for: .seconds(5))
                        if store.error == error { store.error = nil }
                    }
                    .accessibilityAddTraits(.isStaticText)
            }
        }
    }

    // MARK: iPhone

    private var tabs: some View {
        TabView(selection: $tab) {
            NavigationStack(path: $path) {
                ChatsListView(selected: nil, onOpen: open, onNeedsYou: { tab = .needsYou })
                    .toolbar(.hidden, for: .navigationBar)
                    .navigationDestination(for: ChatTarget.self) { target in
                        ChatView(target: store.openChat ?? target)
                            .onDisappear { if path.isEmpty { store.open(nil) } }
                    }
            }
            .tabItem { Label(String(localized: "Chats"), systemImage: "bubble.left.and.bubble.right") }
            .tag(Tab.chats)

            NavigationStack {
                NeedsYouView(onOpen: { target in
                    tab = .chats
                    open(target)
                })
            }
            .tabItem { Label(String(localized: "Needs You"), systemImage: "bell") }
            .badge(store.needsYou.count)
            .tag(Tab.needsYou)

            NavigationStack { PhoneSettingsView() }
                .tabItem { Label(String(localized: "Settings"), systemImage: "gearshape") }
                .tag(Tab.settings)
        }
    }

    private func open(_ target: ChatTarget) {
        store.open(target)
        path = [target]
    }

    // MARK: iPad

    /// A flat two-column layout like the Mac app: one background, the list on the left and a hairline
    /// between it and the chat. (The system split view's floating sidebar card clashed with the dark theme.)
    private var splitView: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 340)
            Rectangle().fill(Theme.line).frame(width: 1).ignoresSafeArea()
            NavigationStack {
                if let target = store.openChat {
                    ChatView(target: target).id(target.id)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "bubble.left.and.bubble.right").font(.system(size: 36)).foregroundStyle(Theme.faint)
                        Text("Pick a chat").font(.system(size: 15)).foregroundStyle(Theme.muted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.bg)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .background(Theme.bg.ignoresSafeArea())
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            switch sidebarPage {
            case .chats:
                ChatsListView(selected: store.openChat, onOpen: { store.open($0) }, onNeedsYou: { sidebarPage = .needsYou })
            case .needsYou:
                NeedsYouView(onOpen: { target in
                    sidebarPage = .chats
                    store.open(target)
                })
            case .settings:
                NavigationStack { PhoneSettingsView() }
            }
            HStack(spacing: 22) {
                sidebarButton(String(localized: "Chats"), .chats)
                sidebarButton(String(localized: "Needs You") + (store.needsYou.isEmpty ? "" : " · \(store.needsYou.count)"), .needsYou)
                sidebarButton(String(localized: "Settings"), .settings)
            }
            .font(.system(size: 13.5))
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        }
        .background(Theme.bg.ignoresSafeArea())
    }

    private func sidebarButton(_ title: String, _ page: SidebarPage) -> some View {
        Button(title) { sidebarPage = page }
            .foregroundStyle(sidebarPage == page ? Theme.accent : Theme.muted)
            .accessibilityAddTraits(sidebarPage == page ? .isSelected : [])
    }
}
