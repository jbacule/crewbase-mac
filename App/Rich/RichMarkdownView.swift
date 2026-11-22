import AppKit
import CrewbaseCore
import MarkdownUI
import SwiftUI

/// Where a message's relative and local images resolve.
struct RichContext: Equatable {
    var workspace: String?
    var shared: String?
    /// A reply still streaming draws Mermaid as code until it is complete.
    var streaming = false
    /// The person's own bubble: text in the bubble's color.
    var textColor: Color?
}

/// A message's Markdown with code blocks, tables, math, Mermaid, images and link chips drawn natively
/// (PRD 7.3.6). Raw HTML stays text (MarkdownUI shows it as written).
struct RichMarkdownView: View {
    let text: String
    var context = RichContext()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let segments = RichMarkdown.segments(text)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                view(for: segment)
            }
        }
    }

    @ViewBuilder
    private func view(for segment: RichSegment) -> some View {
        switch segment {
        case .markdown(let markdown):
            Markdown(InlineRewrite.rewrite(markdown))
                .markdownTheme(.crewbase(text: context.textColor ?? Theme.text))
                .markdownInlineImageProvider(RichInlineImageProvider(dark: colorScheme == .dark,
                                                                     workspace: context.workspace,
                                                                     shared: context.shared))
                .markdownImageProvider(RichBlockImageProvider(workspace: context.workspace, shared: context.shared))
                .textSelection(.enabled)
        case let .code(language, code):
            CodeBlockView(language: language, code: code)
        case .mermaid(let code):
            MermaidBlockView(code: code, streaming: context.streaming)
        case .math(let latex):
            MathBlockView(latex: latex, display: true)
        case .table(let table):
            TableBlockView(table: table, textColor: context.textColor ?? Theme.text)
        case let .image(source, alt):
            MessageImageView(source: source, alt: alt, workspace: context.workspace, shared: context.shared)
        case let .link(url, title):
            LinkChip(url: url, title: title)
        }
    }
}

extension MarkdownUI.Theme {
    /// The basic theme with Crewbase colors and the given text color. (Block-style closures are avoided:
    /// MarkdownUI's block configuration closures trip Swift 6 isolation checks.)
    @MainActor static func crewbase(text: Color) -> MarkdownUI.Theme {
        MarkdownUI.Theme.basic
            .text {
                ForegroundColor(text)
                FontSize(14)
            }
            .link {
                ForegroundColor(Theme.accentText)
            }
            .code {
                FontFamilyVariant(.monospaced)
                FontSize(.em(0.88))
                BackgroundColor(Theme.cardRaised)
            }
    }
}

// MARK: - Block chrome

/// The frame around a code block, table or diagram: pane fill, line border, radius 10.
struct RichBlock<Header: View, Content: View>: View {
    @ViewBuilder var header: () -> Header
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header()
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// The block header: a language tag, then actions on the right, over a line.
struct RichBlockHeader<Actions: View>: View {
    let tag: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if !tag.isEmpty {
                    Text(tag.uppercased())
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .tracking(0.4)
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.cardRaised))
                }
                Spacer(minLength: 8)
                actions()
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }
}

/// "⧉ Copy" that turns into "✓ Copied" for a moment.
struct RichCopyButton: View {
    var title = String(localized: "Copy")
    /// Just the icon, for narrow headers (the dock's quick chat); the title stays in help and accessibility.
    var iconOnly = false
    let text: () -> String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text(), forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.4))
                copied = false
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 10, weight: .medium))
                if !iconOnly { Text(copied ? String(localized: "Copied") : title).lineLimit(1).fixedSize() }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(copied ? Theme.accentText : Theme.muted)
            .contentShape(Rectangle())
        }
        .buttonStyle(CBPlainFocusStyle(radius: 5))
        .focusEffectDisabled()
        .help(title)
        .accessibilityLabel(title)
    }
}

/// A small text action in a block header ("⤢ Expand").
struct RichHeaderAction: View {
    let title: String
    let symbol: String
    var iconOnly = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 10, weight: .medium))
                if !iconOnly { Text(title).lineLimit(1).fixedSize() }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.muted)
            .contentShape(Rectangle())
        }
        .buttonStyle(CBPlainFocusStyle(radius: 5))
        .focusEffectDisabled()
        .help(title)
        .accessibilityLabel(title)
    }
}

// MARK: - Code

struct CodeBlockView: View {
    let language: String
    let code: String

    var body: some View {
        RichBlock {
            RichBlockHeader(tag: SyntaxHighlighter.displayName(language)) {
                RichCopyButton { code }
            }
        } content: {
            CodeLines(code: code, language: language)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Code block \(SyntaxHighlighter.displayName(language))"))
    }
}

/// Line numbers, then the colored lines in a horizontal scroll (long lines don't wrap).
struct CodeLines: View {
    let code: String
    let language: String

    var body: some View {
        let lines = SyntaxHighlighter.highlight(code.hasSuffix("\n") ? String(code.dropLast()) : code, language: language)
        let digits = String(lines.count).count
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .trailing, spacing: 0) {
                ForEach(lines.indices, id: \.self) { index in
                    Text(String(index + 1))
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(Theme.groupLabel)
                        .frame(height: 20)
                }
            }
            .frame(minWidth: CGFloat(digits) * 8 + 4, alignment: .trailing)
            .padding(.leading, 10)
            .padding(.trailing, 10)
            .accessibilityHidden(true)
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(lines.indices, id: \.self) { index in
                        Text(Self.attributed(lines[index]))
                            .font(.system(size: 12.5, design: .monospaced))
                            .lineLimit(1)
                            .fixedSize()
                            .frame(height: 20, alignment: .leading)
                    }
                }
                .padding(.trailing, 12)
                .textSelection(.enabled)
            }
        }
        .padding(.vertical, 8)
    }

    static func attributed(_ runs: [SyntaxRun]) -> AttributedString {
        var out = AttributedString()
        for run in runs {
            var part = AttributedString(run.text)
            part.foregroundColor = color(run.kind)
            out += part
        }
        if runs.isEmpty { out = AttributedString(" ") }
        return out
    }

    static func color(_ kind: SyntaxKind) -> Color {
        switch kind {
        case .plain: Theme.text
        case .keyword: Theme.syntaxKeyword
        case .type: Theme.syntaxType
        case .string: Theme.syntaxString
        case .number: Theme.syntaxNumber
        case .comment: Theme.faint
        }
    }
}

extension Theme {
    // Code colors from the Rich Messages board (purple keywords, teal types, amber strings).
    static let syntaxKeyword = Color.dynamic(dark: 0xC792EA, light: 0x8B3FC9)
    static let syntaxType = Color.dynamic(dark: 0x5EEAD4, light: 0x0F8F80)
    static let syntaxString = Color.dynamic(dark: 0xFBBF24, light: 0xA15C00)
    static let syntaxNumber = Color.dynamic(dark: 0xFB923C, light: 0xC2410C)
    /// Files an agent attached (the board's pink chip).
    static let agentFile = Color(hex: 0xF472B6)
}

// MARK: - Tables

struct TableBlockView: View {
    let table: MarkdownTable
    var textColor: Color = Theme.text

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            RichBlock {
                EmptyView()
            } content: {
                ScrollView(.horizontal, showsIndicators: false) {
                    Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                        GridRow {
                            ForEach(table.header.indices, id: \.self) { column in
                                cell(table.header[column], column: column, header: true)
                            }
                        }
                        ForEach(table.rows.indices, id: \.self) { row in
                            Rectangle().fill(Theme.line).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                            GridRow {
                                ForEach(table.rows[row].indices, id: \.self) { column in
                                    cell(table.rows[row][column], column: column, header: false)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            HStack(spacing: 14) {
                RichCopyButton(title: String(localized: "Copy as Markdown")) { table.markdown() }
                RichCopyButton(title: String(localized: "Copy as CSV")) { table.csv() }
            }
            .padding(.trailing, 2)
        }
    }

    private func cell(_ text: String, column: Int, header: Bool) -> some View {
        let align = table.alignments.indices.contains(column) ? table.alignments[column] : .leading
        return Text(Self.inline(text))
            .font(.system(size: 12.5, weight: header ? .semibold : .regular))
            .foregroundStyle(header ? Theme.muted : textColor)
            .textSelection(.enabled)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minWidth: 60, maxWidth: 320,
                   alignment: align == .trailing ? .trailing : (align == .center ? .center : .leading))
            .gridColumnAlignment(align == .trailing ? .trailing : (align == .center ? .center : .leading))
    }

    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

// MARK: - Math

struct MathBlockView: View {
    let latex: String
    var display = true
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let image = MathRenderer.image(latex, display: display, fontSize: display ? 19 : 15, dark: colorScheme == .dark) {
            ScrollView(.horizontal, showsIndicators: false) {
                Image(nsImage: image)
                    .padding(.vertical, display ? 6 : 0)
            }
            .frame(maxWidth: .infinity, alignment: display ? .center : .leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(String(localized: "Math: \(latex)"))
        } else {
            Text(display ? "$$\(latex)$$" : "$\(latex)$")
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(Theme.muted)
                .textSelection(.enabled)
        }
    }
}

// MARK: - Mermaid

struct MermaidBlockView: View {
    @Environment(AppModel.self) private var model
    /// The dock's 380 pt panel: Copy and Expand as icons, so Preview and Code keep their full labels.
    @Environment(\.compactChat) private var compact
    let code: String
    var streaming = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var mode = Mode.preview
    @State private var outcome: MermaidRenderer.Outcome?

    enum Mode: Hashable { case preview, code }

    var body: some View {
        let dark = colorScheme == .dark
        RichBlock {
            RichBlockHeader(tag: "Mermaid") {
                RichSegmentToggle(selection: $mode, options: [(.preview, String(localized: "Preview")),
                                                              (.code, String(localized: "Code"))])
                RichCopyButton(iconOnly: compact) { code }
                RichHeaderAction(title: String(localized: "Expand"), symbol: "arrow.up.left.and.arrow.down.right",
                                 iconOnly: compact) {
                    model.openViewer(.mermaid(code: code))
                }
            }
        } content: {
            if mode == .code || streaming {
                CodeLines(code: code, language: "mermaid")
            } else {
                switch outcome ?? MermaidRenderer.shared.cached(code, dark: dark) {
                case .image(let rendered)?:
                    Image(nsImage: rendered.image)
                        .resizable()
                        .aspectRatio(rendered.size, contentMode: .fit)
                        // Tall diagrams shrink to 340 points; the width follows so nothing pads them.
                        .frame(maxWidth: rendered.size.width * min(1, 340 / max(rendered.size.height, 1)))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 4)
                        .onTapGesture(count: 2) { model.openViewer(.mermaid(code: code)) }
                        .accessibilityLabel(String(localized: "Diagram"))
                case .failed(let error)?:
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.waiting)
                            Text("Couldn't draw this diagram: \(error)").lineLimit(2)
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                        CodeLines(code: code, language: "mermaid")
                    }
                case nil:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Drawing diagram…").font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }
                    .frame(maxWidth: .infinity, minHeight: 80)
                }
            }
        }
        .task(id: "\(dark)|\(streaming)|\(code)") {
            guard !streaming else { return }
            outcome = await MermaidRenderer.shared.render(code, dark: dark)
        }
    }
}

/// The board's small Preview / Code switch inside a block header.
struct RichSegmentToggle<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(Value, String)]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, label in
                let on = value == selection
                Button { selection = value } label: {
                    Text(label)
                        .font(.system(size: 11.5, weight: on ? .medium : .regular))
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(on ? Theme.text : Theme.muted)
                        .padding(.horizontal, 8)
                        .frame(height: 20)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(on ? Theme.cardRaised : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(1)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.ground))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.line))
    }
}

// MARK: - Images

/// A message image: full width, rounded; clicking opens the viewer.
struct MessageImageView: View {
    @Environment(AppModel.self) private var model
    let source: String
    let alt: String
    var workspace: String?
    var shared: String?
    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        let resolved = ImagePolicy.resolve(source, workspace: workspace, shared: shared)
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(image.size, contentMode: .fit)
                    .frame(maxWidth: image.size.width)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line))
                    .contentShape(Rectangle())
                    .onTapGesture { model.openViewer(.image(source: source, workspace: workspace)) }
                    .help(alt.isEmpty ? String(localized: "Open Image") : alt)
                    .accessibilityLabel(alt.isEmpty ? String(localized: "Image") : alt)
                    .accessibilityAddTraits(.isButton)
            } else if failed || resolved == .blocked {
                HStack(spacing: 6) {
                    Image(systemName: resolved == .blocked ? "photo.badge.exclamationmark" : "photo")
                    Text(resolved == .blocked ? String(localized: "Image not shown: \(Self.short(source))")
                         : (alt.isEmpty ? Self.short(source) : alt))
                        .lineLimit(1).truncationMode(.middle)
                }
                .font(.system(size: 12))
                .foregroundStyle(Theme.faint)
                .help(resolved == .blocked ? String(localized: "Images load over https, or from the agent's workspace and Shared.") : source)
            } else {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.cardRaised)
                    .frame(height: 140)
                    .overlay(ProgressView().controlSize(.small))
            }
        }
        .task(id: source) {
            guard resolved != .blocked else { return }
            image = await ImageStore.shared.image(resolved)
            failed = image == nil
        }
    }

    static func short(_ source: String) -> String {
        source.count > 60 ? String(source.prefix(57)) + "…" : source
    }
}

// MARK: - Link chips

/// A link alone on its line: a chip with the site's icon and the link's text.
struct LinkChip: View {
    let url: URL
    let title: String
    @State private var icon: NSImage?
    @State private var hovering = false

    var body: some View {
        Button {
            NSWorkspace.shared.open(url)
        } label: {
            HStack(spacing: 6) {
                Group {
                    if let icon {
                        Image(nsImage: icon).resizable().interpolation(.high)
                    } else {
                        Image(systemName: "globe").font(.system(size: 10)).foregroundStyle(Theme.muted)
                    }
                }
                .frame(width: 14, height: 14)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                Text(title).font(.system(size: 12.5)).foregroundStyle(Theme.accentHoverText).lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Theme.hoverFill : Theme.cardRaised))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.lineStrong))
            .contentShape(Rectangle())
        }
        .buttonStyle(CBPlainFocusStyle(radius: 7))
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .help(url.absoluteString)
        .accessibilityLabel(String(localized: "Link: \(title)"))
        .task(id: url.host) {
            guard url.scheme?.lowercased() == "https", let host = url.host else { return }
            icon = await FaviconStore.shared.icon(for: host)
        }
    }
}

extension Theme {
    /// Link chip text: Accent Light on dark, the deeper teal on light.
    static let accentHoverText = Color.dynamic(dark: 0x5EEAD4, light: 0x0F8F80)
}
