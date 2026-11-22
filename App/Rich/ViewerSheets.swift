import AppKit
import CrewbaseCore
import SwiftUI

/// An image or a Mermaid diagram at full size: zoom, Download and Close (PRD 7.3.6).
struct ViewerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    let item: ViewerItem
    @State private var image: NSImage?
    @State private var localURL: URL?
    @State private var zoom: CGFloat = 1
    @State private var failed = false

    private var title: String {
        switch item {
        case let .image(source, _): (source as NSString).lastPathComponent
        case .mermaid: String(localized: "Diagram")
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let width = min(geometry.size.width - 80, 1100)
            let height = min(geometry.size.height - 80, 820)
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 10)
                    Button { zoom = max(0.25, zoom / 1.25) } label: { Image(systemName: "minus.magnifyingglass") }
                        .buttonStyle(CBIconButtonStyle(size: 28))
                        .help("Zoom Out")
                        .accessibilityLabel("Zoom Out")
                    Button { zoom = 1 } label: {
                        Text("\(Int((zoom * 100).rounded()))%").font(.system(size: 12, weight: .medium, design: .monospaced))
                            .frame(minWidth: 44)
                    }
                    .buttonStyle(CBIconButtonStyle(size: 28))
                    .help("Actual Size")
                    .accessibilityLabel("Actual Size")
                    Button { zoom = min(6, zoom * 1.25) } label: { Image(systemName: "plus.magnifyingglass") }
                        .buttonStyle(CBIconButtonStyle(size: 28))
                        .help("Zoom In")
                        .accessibilityLabel("Zoom In")
                    Rectangle().fill(Theme.line).frame(width: 1, height: 18).padding(.horizontal, 4)
                    Button(String(localized: "Download")) { download() }
                        .buttonStyle(.cb(.secondary, .small))
                        .disabled(image == nil)
                    Button { model.mainSheet = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(CBIconButtonStyle(size: 28))
                        .keyboardShortcut(.cancelAction)
                        .accessibilityLabel("Close")
                }
                .padding(.horizontal, 14)
                .frame(height: 48)
                CBDivider()
                ZStack {
                    Theme.pane
                    if let image {
                        ScrollView([.horizontal, .vertical]) {
                            Image(nsImage: image)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: image.size.width * zoom * fit(image, width, height),
                                       height: image.size.height * zoom * fit(image, width, height))
                                .padding(20)
                                // Centered while it fits; scrolls once zoomed past the window.
                                .frame(minWidth: width, minHeight: height - 49)
                        }
                        .gesture(MagnifyGesture().onChanged { value in zoom = min(6, max(0.25, value.magnification)) })
                    } else if failed {
                        Text("Couldn't load this image.").foregroundStyle(Theme.muted)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .frame(width: width, height: height)
            .background(RoundedRectangle(cornerRadius: Theme.sheetRadius, style: .continuous).fill(Theme.panel))
            .clipShape(RoundedRectangle(cornerRadius: Theme.sheetRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.sheetRadius, style: .continuous).strokeBorder(Theme.lineStrong))
            .shadow(color: .black.opacity(0.5), radius: 20, y: 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: item.id) { await load() }
    }

    /// 100% fits the image to the window: large ones shrink, small ones grow up to 2×.
    private func fit(_ image: NSImage, _ width: CGFloat, _ height: CGFloat) -> CGFloat {
        let w = image.size.width, h = image.size.height
        guard w > 0, h > 0 else { return 1 }
        return min(2, (width - 40) / w, (height - 89) / h)
    }

    private func load() async {
        switch item {
        case let .image(source, workspace):
            let resolved = ImagePolicy.resolve(source, workspace: workspace, shared: model.database?.paths.sharedDir.path)
            if case .local(let url) = resolved { localURL = url }
            image = await ImageStore.shared.image(resolved)
        case .mermaid(let code):
            if case .image(let rendered) = await MermaidRenderer.shared.render(code, dark: colorScheme == .dark) {
                image = rendered.image
            }
        }
        failed = image == nil
    }

    private func download() {
        if let localURL {
            model.download(localURL)
        } else if let image {
            let base = (title as NSString).deletingPathExtension
            model.download(image, name: (base.isEmpty ? "image" : base) + ".png")
        }
    }
}

/// Send to Channel: the quoted message, an optional note (which starts routing), then Send.
struct SendToChannelSheet: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let agentId: String
    let channelId: String
    @State private var note = ""

    var body: some View {
        let agentName = model.agent(id: agentId)?.name ?? String(localized: "Agent")
        let channelName = model.channel(id: channelId)?.channel.name ?? String(localized: "Channel")
        CBSheetPanel(title: String(localized: "Send to \(channelName)"), width: 480, close: { model.mainSheet = nil }) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Shared from \(agentName)").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.accentText)
                Text(Reactions.excerpt(message.content, limit: 280))
                    .font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(4)
            }
            .padding(.leading, 10)
            .overlay(alignment: .leading) { Rectangle().fill(Theme.accent.opacity(0.7)).frame(width: 2) }
            CBFieldLabel(title: String(localized: "Add a Message")) {
                CBTextField(placeholder: String(localized: "Optional: ask the channel something about it"), text: $note) {
                    send()
                }
            }
            Text(ChannelShare.routes(note: note)
                 ? "Your message goes to the channel's lead, or to whoever you mention."
                 : "Without a message, it's posted for the members to see; nobody is asked to reply.")
                .font(.system(size: 12)).foregroundStyle(Theme.faint)
                .fixedSize(horizontal: false, vertical: true)
        } footer: {
            Button(String(localized: "Cancel")) { model.mainSheet = nil }.buttonStyle(.cbGhost)
            Button(String(localized: "Send")) { send() }.buttonStyle(.cbPrimary)
        }
    }

    private func send() {
        model.mainSheet = nil
        model.share(message, fromAgent: agentId, toChannel: channelId, note: note)
    }
}
