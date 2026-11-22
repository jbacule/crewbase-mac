import AppKit
import CrewbaseCore
import SwiftUI

/// A chat in its own window: the title strip, then the agent's or channel's chat (header, messages,
/// composer), with no rail or list. Several can be open; opening the same chat again brings its window
/// forward.
struct ChatWindowRoot: View {
    @Environment(AppModel.self) private var model
    let target: ChatWindowTarget?

    var body: some View {
        VStack(spacing: 0) {
            TitleStrip(title: title)
            Group {
                switch target {
                case .agent(let id)?:
                    if model.agent(id: id) != nil { ChatView(agentId: id) } else { gone }
                case .channel(let id)?:
                    if model.channel(id: id) != nil { ChannelChatView(channelId: id) } else { gone }
                case nil:
                    gone
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.ground)
        .ignoresSafeArea()
        .foregroundStyle(Theme.text)
        .navigationTitle(title)
        .onAppear {
            model.start()
            if let target { model.openChatWindows.insert(target) }
        }
        .onDisappear { if let target { model.openChatWindows.remove(target) } }
        .cbSheet(isPresented: model.mainSheet != nil && NSApp.keyWindow?.identifier?.rawValue != "main") {
            if let sheet = model.mainSheet { MainSheetView(sheet: sheet) }
        }
        .cbToast(model.toast) { model.dismissToast(expired: $0) }
    }

    private var title: String {
        switch target {
        case .agent(let id)?: model.agent(id: id)?.name ?? String(localized: "Chat")
        case .channel(let id)?: model.channel(id: id)?.channel.name ?? String(localized: "Channel")
        case nil: String(localized: "Chat")
        }
    }

    private var gone: some View {
        ContentUnavailableView("Chat Not Found", systemImage: "bubble.left.and.exclamationmark.bubble.right",
                               description: Text("It may have been deleted."))
    }
}
