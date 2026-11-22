import AppKit
import CrewbaseCore
import MarkdownUI
import QuickLookThumbnailing
import SwiftMath
import SwiftUI

// MARK: - Math

/// LaTeX to an image with SwiftMath (MIT). Images are cached per formula, size and color.
enum MathRenderer {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: NSImage] = [:]
    nonisolated(unsafe) private static var failed: Set<String> = []

    /// nil when SwiftMath can't parse the formula.
    nonisolated static func image(_ latex: String, display: Bool, fontSize: CGFloat, dark: Bool) -> NSImage? {
        let key = "\(display ? "d" : "t")|\(fontSize)|\(dark ? 1 : 0)|\(latex)"
        lock.lock()
        defer { lock.unlock() }
        if let hit = cache[key] { return hit }
        if failed.contains(key) { return nil }
        let color = dark ? NSColor(srgbRed: 0xE8 / 255, green: 0xEA / 255, blue: 0xED / 255, alpha: 1)
            : NSColor(srgbRed: 0x1F / 255, green: 0x23 / 255, blue: 0x28 / 255, alpha: 1)
        let math = MTMathImage(latex: latex, fontSize: fontSize, textColor: color,
                               labelMode: display ? .display : .text, textAlignment: .left)
        let (error, image) = math.asImage()
        guard error == nil, let image, image.size.width > 0 else {
            failed.insert(key)
            return nil
        }
        if cache.count > 400 { cache.removeAll() }
        cache[key] = image
        return image
    }
}

// MARK: - Favicons

/// Link chips' icons: `https://<host>/favicon.ico` from the link's own host only, with a short timeout,
/// cached in memory and on disk. Nothing else (no chat text) is sent.
actor FaviconStore {
    static let shared = FaviconStore()
    private var memory: [String: NSImage] = [:]
    private var missing: Set<String> = []
    private var tasks: [String: Task<NSImage?, Never>] = [:]
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 6
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    private var folder: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return caches.appendingPathComponent("app.crewbase.mac/favicons", isDirectory: true)
    }

    func icon(for host: String) async -> NSImage? {
        let host = host.lowercased()
        guard Self.isValidHost(host) else { return nil }
        if let hit = memory[host] { return hit }
        if missing.contains(host) { return nil }
        if let task = tasks[host] { return await task.value }
        let file = folder.appendingPathComponent(host + ".ico")
        let session = self.session
        let task = Task<NSImage?, Never> {
            if let data = try? Data(contentsOf: file), let image = NSImage(data: data) { return image }
            guard let url = URL(string: "https://\(host)/favicon.ico") else { return nil }
            var request = URLRequest(url: url)
            request.setValue("image/*", forHTTPHeaderField: "Accept")
            request.setValue("Crewbase/0.1 (macOS)", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse, http.statusCode == 200,
                  data.count < 512 * 1024, let image = NSImage(data: data), image.isValid else { return nil }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file)
            return image
        }
        tasks[host] = task
        let image = await task.value
        tasks[host] = nil
        if let image { memory[host] = image } else { missing.insert(host) }
        return image
    }

    static func isValidHost(_ host: String) -> Bool {
        !host.isEmpty && host.count < 254 && host.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
    }
}

// MARK: - Remote and local images

/// Images in messages: remote over https only, local only from allowed folders (`ImagePolicy`).
actor ImageStore {
    static let shared = ImageStore()
    static let maxBytes = 25 * 1024 * 1024
    private var memory: [URL: NSImage] = [:]
    private var tasks: [URL: Task<NSImage?, Never>] = [:]
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    func image(_ source: ImageSource) async -> NSImage? {
        switch source {
        case .blocked: return nil
        case .local(let url):
            if let hit = memory[url] { return hit }
            let image = await Self.loadLocal(url)
            if let image { memory[url] = image }
            return image
        case .remote(let url):
            guard url.scheme?.lowercased() == "https" else { return nil }
            if let hit = memory[url] { return hit }
            if let task = tasks[url] { return await task.value }
            let session = self.session
            let task = Task<NSImage?, Never> {
                var request = URLRequest(url: url)
                // Some image hosts (Wikimedia) refuse requests without a client name.
                request.setValue("Crewbase/0.1 (macOS)", forHTTPHeaderField: "User-Agent")
                request.setValue("image/*", forHTTPHeaderField: "Accept")
                guard let (data, response) = try? await session.data(for: request),
                      let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                      data.count <= Self.maxBytes else { return nil }
                return NSImage(data: data)
            }
            tasks[url] = task
            let image = await task.value
            tasks[url] = nil
            if let image {
                if memory.count > 100 { memory.removeAll() }
                memory[url] = image
            }
            return image
        }
    }

    /// Raster images load directly; SVG and anything else go through Quick Look thumbnails.
    static func loadLocal(_ url: URL, maxSize: CGFloat = 1400) async -> NSImage? {
        if AttachmentKind.isRaster(url.path), let image = NSImage(contentsOf: url), image.isValid { return image }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: maxSize, height: maxSize),
                                                   scale: 2, representationTypes: .thumbnail)
        guard let thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else {
            return nil
        }
        return thumbnail.nsImage
    }
}

// MARK: - MarkdownUI image providers

/// Inline images in Markdown text: math (`cbmath`), link icons (`cbfavicon`), and small remote or local
/// images. Never throws (one failure would drop every inline image in the paragraph).
struct RichInlineImageProvider: InlineImageProvider {
    var dark: Bool
    var fontSize: CGFloat = 14
    var workspace: String?
    var shared: String?

    func image(with url: URL, label: String) async throws -> Image {
        switch url.scheme {
        case InlineRewrite.mathScheme:
            let latex = InlineRewrite.latex(from: url) ?? ""
            if let image = MathRenderer.image(latex, display: false, fontSize: fontSize + 1, dark: dark) {
                return Image(nsImage: image)
            }
            return Image(systemName: "function")
        case InlineRewrite.faviconScheme:
            let host = url.host ?? ""
            if let icon = await FaviconStore.shared.icon(for: host) { return Image(nsImage: Self.resized(icon, to: 14)) }
            return Image(systemName: "globe")
        default:
            let source = ImagePolicy.resolve(url.absoluteString, workspace: workspace, shared: shared)
            if let image = await ImageStore.shared.image(source) {
                return Image(nsImage: Self.resized(image, to: min(image.size.height, 120)))
            }
            return Image(systemName: "photo")
        }
    }

    /// A copy scaled to `height` points tall, drawn lazily so it stays sharp.
    static func resized(_ image: NSImage, to height: CGFloat) -> NSImage {
        let size = image.size
        guard size.height > 0 else { return image }
        let width = size.width * height / size.height
        return NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            image.draw(in: rect)
            return true
        }
    }
}

/// Images alone in a Markdown paragraph (MarkdownUI's block images): math, or a message image.
struct RichBlockImageProvider: ImageProvider {
    var workspace: String?
    var shared: String?

    func makeImage(url: URL?) -> some View {
        BlockImage(url: url, workspace: workspace, shared: shared)
    }
}

/// Built from MarkdownUI's nonisolated image provider; the views inside are made on the main actor.
private struct BlockImage: View {
    let url: URL?
    let workspace: String?
    let shared: String?

    nonisolated init(url: URL?, workspace: String?, shared: String?) {
        self.url = url
        self.workspace = workspace
        self.shared = shared
    }

    var body: some View {
        if let url, url.scheme == InlineRewrite.mathScheme {
            MathBlockView(latex: InlineRewrite.latex(from: url) ?? "", display: false)
        } else if let url, url.scheme != InlineRewrite.faviconScheme {
            MessageImageView(source: url.absoluteString, alt: "", workspace: workspace, shared: shared)
        }
    }
}
