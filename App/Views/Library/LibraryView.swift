import AppKit
import CrewbaseCore
import QuickLookThumbnailing
import Quartz
import SwiftUI

/// Library (PRD 7.9): every file the agents keep in their workspaces.
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @AppStorage("libraryLayout") private var layout = "grid"
    @State private var dropTargeted = false

    var body: some View {
        HStack(spacing: 0) {
            LibrarySidebar()
                .frame(width: 230)
            Rectangle().fill(Theme.line).frame(width: 1)
            VStack(spacing: 0) {
                toolbar
                CBDivider()
                content
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.ground)
            .overlay {
                if dropTargeted, let agent = model.libraryUploadAgent {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                        .background(Theme.accent.opacity(0.06))
                        .overlay(Text("Drop to upload to \(agent.name)").font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.accentText))
                        .padding(10)
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard let agent = model.libraryUploadAgent else { return false }
                let files = urls.filter(\.isFileURL)
                guard !files.isEmpty else { return false }
                model.upload(files, to: agent)
                return true
            } isTargeted: { dropTargeted = $0 }
        }
        .cbSheet(isPresented: model.libraryPreview != nil) {
            if let file = model.libraryPreview { LibraryPreviewSheet(file: file) }
        }
        .task {
            while !Task.isCancelled {
                model.refreshLibrary()
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Text(scopeTitle).font(.system(size: 15, weight: .semibold))
            Text("\(files.count)").font(.system(size: 12)).foregroundStyle(Theme.faint)
            Spacer()
            CBSearchField(placeholder: String(localized: "Search files"), text: $search)
                .frame(width: 220)
            CBSegmented(selection: $layout, options: [("grid", String(localized: "Grid")), ("list", String(localized: "List"))])
            Button {
                model.chooseUploads()
            } label: {
                Label("Upload", systemImage: "arrow.up.doc")
            }
            .buttonStyle(.cb(.secondary, .small))
            .disabled(model.libraryUploadAgent == nil)
            .help(model.libraryUploadAgent.map { "Upload to \($0.name)'s uploads folder" } ?? "Upload")
        }
        .padding(.horizontal, 18)
        .frame(height: 58, alignment: .bottom)
        .padding(.bottom, 10)
    }

    @ViewBuilder private var content: some View {
        if files.isEmpty {
            BrandEmptyState(title: search.isEmpty ? String(localized: "No Files Yet") : String(localized: "No Files Match"),
                            message: search.isEmpty
                                ? String(localized: "Files your agents create and files you attach show up here. Drop files here to upload them.")
                                : nil)
                .frame(maxHeight: .infinity)
        } else if layout == "list" {
            ScrollView {
                VStack(spacing: 0) {
                    LibraryListHeader()
                    ForEach(files) { file in
                        LibraryListRow(file: file, agent: agent(file))
                        CBDivider()
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
            }
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 14)], spacing: 14) {
                    ForEach(files) { file in LibraryGridCell(file: file, agent: agent(file)) }
                }
                .padding(18)
            }
        }
    }

    private func agent(_ file: LibraryFile) -> Agent? {
        model.agents.first { $0.id == file.agentId }?.agent
    }

    private var scopeTitle: String {
        switch model.libraryScope {
        case .all: String(localized: "All Files")
        case .recent: String(localized: "Recent")
        case .uploads: String(localized: "Uploads")
        case .agent(let id): model.agents.first { $0.id == id }?.agent.name ?? String(localized: "Files")
        }
    }

    private var files: [LibraryFile] {
        let agents = Dictionary(uniqueKeysWithValues: model.agents.map { ($0.id, $0.agent) })
        let weekAgo = Date().addingTimeInterval(-7 * 24 * 3600)
        let query = search.trimmingCharacters(in: .whitespaces)
        return model.libraryFiles.filter { file in
            guard let agent = agents[file.agentId], model.librarySpaceFilter.includes(agent) else { return false }
            switch model.libraryScope {
            case .all: break
            case .recent: guard file.modified >= weekAgo else { return false }
            case .uploads: guard file.isUpload else { return false }
            case .agent(let id): guard file.agentId == id else { return false }
            }
            return query.isEmpty || file.relativePath.localizedCaseInsensitiveContains(query)
        }
    }
}

// MARK: - Sidebar

private struct LibrarySidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let inSpace = model.libraryFiles.filter { file in
            model.agents.first { $0.id == file.agentId }.map { model.librarySpaceFilter.includes($0.agent) } ?? false
        }
        let weekAgo = Date().addingTimeInterval(-7 * 24 * 3600)
        VStack(alignment: .leading, spacing: 2) {
            CBSelect(label: String(localized: "Space"),
                     selection: Binding(get: { model.librarySpaceFilter.rawValue },
                                        set: { model.librarySpaceFilter = SpaceFilter(rawValue: $0) }),
                     options: [("all", String(localized: "All Spaces"))]
                        + model.activeSpaces.map { ("space:\($0.id)", $0.name) }
                        + [("personal", String(localized: "Personal"))])
                .padding(.bottom, 10)
            ScopeRow(title: String(localized: "All Files"), symbol: "doc.on.doc", count: inSpace.count, scope: .all)
            ScopeRow(title: String(localized: "Recent"), symbol: "clock", count: inSpace.filter { $0.modified >= weekAgo }.count,
                     scope: .recent)
            ScopeRow(title: String(localized: "Uploads"), symbol: "tray.and.arrow.down", count: inSpace.filter(\.isUpload).count,
                     scope: .uploads)
            CBSectionLabel(String(localized: "Agents"), narrow: true).padding(.top, 14).padding(.bottom, 4).padding(.horizontal, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(model.visibleAgents.filter { model.librarySpaceFilter.includes($0.agent) }) { summary in
                        ScopeRow(title: summary.agent.name, agent: summary.agent,
                                 count: inSpace.filter { $0.agentId == summary.id }.count, scope: .agent(summary.id))
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 58 - 34)
        .padding(.bottom, 12)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.pane)
    }
}

private struct ScopeRow: View {
    @Environment(AppModel.self) private var model
    let title: String
    var symbol: String?
    var agent: Agent?
    let count: Int
    let scope: LibraryScope
    @State private var hovering = false

    var body: some View {
        let selected = model.libraryScope == scope
        Button {
            model.libraryScope = scope
        } label: {
            HStack(spacing: 9) {
                if let agent {
                    AgentAvatar(emoji: agent.avatar, color: agent.color, size: 22, spaceColor: model.spaceColor(for: agent))
                } else if let symbol {
                    Image(systemName: symbol).frame(width: 22).foregroundStyle(selected ? Theme.accentText : Theme.muted)
                }
                Text(title).font(.system(size: 13, weight: selected ? .semibold : .regular)).foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer()
                Text("\(count)").font(.system(size: 11.5)).foregroundStyle(Theme.faint)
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
        .accessibilityLabel("\(title), \(count) files")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Grid and list

private struct LibraryGridCell: View {
    @Environment(AppModel.self) private var model
    let file: LibraryFile
    let agent: Agent?
    @State private var hovering = false

    var body: some View {
        Button {
            model.libraryPreview = file
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                FileThumbnail(file: file)
                    .frame(height: 110)
                    .frame(maxWidth: .infinity)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.cardRaised))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(file.name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.text)
                    .lineLimit(1).truncationMode(.middle)
                HStack(spacing: 5) {
                    if let agent { AgentAvatar(emoji: agent.avatar, color: agent.color, size: 16) }
                    Text([agent?.name ?? "", RelativeTime.string(fromMillis: Int64(file.modified.timeIntervalSince1970 * 1000))]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .fill(hovering ? Theme.cardRaised : Theme.card))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .accessibilityLabel("\(file.name), \(agent?.name ?? "")")
    }
}

private struct LibraryListHeader: View {
    var body: some View {
        HStack(spacing: 12) {
            Text("Name").frame(maxWidth: .infinity, alignment: .leading)
            Text("Agent").frame(width: 120, alignment: .leading)
            Text("Folder").frame(width: 110, alignment: .leading)
            Text("Size").frame(width: 70, alignment: .trailing)
            Text("Modified").frame(width: 80, alignment: .trailing)
            Spacer().frame(width: 28)
        }
        .font(.system(size: 11.5, weight: .semibold))
        .foregroundStyle(Theme.muted)
        .padding(.vertical, 8)
        .padding(.horizontal, 8)
    }
}

private struct LibraryListRow: View {
    @Environment(AppModel.self) private var model
    let file: LibraryFile
    let agent: Agent?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: file.url.path)).resizable().frame(width: 18, height: 18)
                Text(file.name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(agent?.name ?? "").frame(width: 120, alignment: .leading).lineLimit(1)
            Text(file.folder.isEmpty ? "—" : file.folder).frame(width: 110, alignment: .leading).lineLimit(1)
                .truncationMode(.head)
            Text(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)).frame(width: 70, alignment: .trailing)
            Text(RelativeTime.string(fromMillis: Int64(file.modified.timeIntervalSince1970 * 1000)))
                .frame(width: 80, alignment: .trailing)
            Button {
                model.mainSheet = .deleteFile(file)
            } label: {
                Image(systemName: "trash").font(.system(size: 11))
            }
            .buttonStyle(CBIconButtonStyle(size: 26))
            .opacity(hovering ? 1 : 0.5)
            .help("Move to Trash")
            .accessibilityLabel("Move \(file.name) to Trash")
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.muted)
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? Theme.card : .clear))
        .contentShape(Rectangle())
        .onTapGesture { model.libraryPreview = file }
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
    }
}

/// A Quick Look thumbnail, falling back to the file-type icon with its extension.
private struct FileThumbnail: View {
    let file: LibraryFile
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).padding(6)
            } else {
                VStack(spacing: 6) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: file.url.path)).resizable().frame(width: 40, height: 40)
                    Text(file.fileExtension.isEmpty ? "FILE" : file.fileExtension.uppercased())
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint)
                }
            }
        }
        .task(id: "\(file.id)-\(file.modified.timeIntervalSince1970)") {
            let request = QLThumbnailGenerator.Request(fileAt: file.url, size: CGSize(width: 180, height: 120),
                                                       scale: NSScreen.main?.backingScaleFactor ?? 2,
                                                       representationTypes: .thumbnail)
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                image = rep.nsImage
            }
        }
    }
}

// MARK: - Preview

private struct LibraryPreviewSheet: View {
    @Environment(AppModel.self) private var model
    let file: LibraryFile

    var body: some View {
        let agent = model.agents.first { $0.id == file.agentId }?.agent
        CBSheetPanel(title: file.name, width: 720, close: { model.libraryPreview = nil }) {
            QuickLookPreview(url: file.url)
                .frame(height: 440)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.ground))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            Text([agent?.name ?? "", file.relativePath,
                  ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)].filter { !$0.isEmpty }
                .joined(separator: " · "))
                .font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
        } footer: {
            Button("Move to Trash") {
                model.libraryPreview = nil
                model.mainSheet = .deleteFile(file)
            }
            .buttonStyle(.cb(.danger, .small))
            Spacer()
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
                .buttonStyle(.cb(.secondary, .small))
            Button("Open") { NSWorkspace.shared.open(file.url) }
                .buttonStyle(.cb(.primary, .small))
                .keyboardShortcut(.defaultAction)
        }
    }
}

struct QuickLookPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .compact) ?? QLPreviewView()
        view.autostarts = true
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL) as URL? != url { view.previewItem = url as NSURL }
    }
}
