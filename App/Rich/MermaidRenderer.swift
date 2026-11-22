import AppKit
import CrewbaseCore
import WebKit

/// Draws Mermaid diagrams offline (PRD 7.3.6). One hidden web view runs the bundled, pinned
/// `mermaid.min.js` (MIT); it can load nothing else: the page is a string with the script inlined, a
/// content rule list blocks every network and file request, and navigation away is cancelled. The
/// diagram is snapshotted into an image sized to the rendered SVG, so the chat holds images, not web views.
@MainActor
final class MermaidRenderer: NSObject, WKNavigationDelegate {
    static let shared = MermaidRenderer()
    static let windowIdentifier = NSUserInterfaceItemIdentifier("mermaid-renderer")
    /// Widest a diagram is laid out.
    static let layoutWidth: CGFloat = 760

    struct Rendered {
        var image: NSImage
        var size: CGSize
    }

    enum Outcome {
        case image(Rendered)
        case failed(String)
    }

    private var webView: WKWebView?
    private var window: NSWindow?
    private var ready = false
    private var readyWaiters: [CheckedContinuation<Void, Never>] = []
    private var cache: [String: Outcome] = [:]
    private var inFlight: [String: [CheckedContinuation<Outcome, Never>]] = [:]
    /// Renders run one at a time in the one web view.
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func cached(_ code: String, dark: Bool) -> Outcome? { cache[key(code, dark)] }

    func render(_ code: String, dark: Bool) async -> Outcome {
        let key = key(code, dark)
        if let hit = cache[key] { return hit }
        if inFlight[key] != nil {
            return await withCheckedContinuation { inFlight[key, default: []].append($0) }
        }
        inFlight[key] = []
        await acquire()
        let outcome = await draw(code, dark: dark)
        release()
        cache[key] = outcome
        if cache.count > 200 { cache.removeAll() }
        for waiter in inFlight.removeValue(forKey: key) ?? [] { waiter.resume(returning: outcome) }
        return outcome
    }

    private func key(_ code: String, _ dark: Bool) -> String { (dark ? "d:" : "l:") + code }

    private func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func release() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
    }

    // MARK: Web view

    private func prepare() async -> WKWebView? {
        if let webView, ready { return webView }
        if webView == nil {
            guard let url = Bundle.main.url(forResource: "mermaid.min", withExtension: "js"),
                  let script = try? String(contentsOf: url, encoding: .utf8) else {
                log.error("Mermaid script missing from the app bundle")
                return nil
            }
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.suppressesIncrementalRendering = true
            do {
                guard let rules = try await WKContentRuleListStore.default().compileContentRuleList(
                    forIdentifier: "crewbase-mermaid-offline", encodedContentRuleList: Self.blockEverything) else { return nil }
                config.userContentController.add(rules)
            } catch {
                log.error("Mermaid content rules failed: \(error.localizedDescription, privacy: .public)")
                return nil
            }
            let view = WKWebView(frame: NSRect(x: 0, y: 0, width: Self.layoutWidth + 40, height: 400), configuration: config)
            view.navigationDelegate = self
            let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: Self.layoutWidth + 40, height: 400),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.identifier = Self.windowIdentifier
            window.isReleasedWhenClosed = false
            window.ignoresMouseEvents = true
            window.collectionBehavior = [.transient, .ignoresCycle, .stationary]
            window.contentView = view
            self.window = window
            self.webView = view
            view.loadHTMLString(Self.page(script: script), baseURL: nil)
        }
        if !ready { await withCheckedContinuation { readyWaiters.append($0) } }
        return webView
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        log.error("Mermaid page failed: \(error.localizedDescription, privacy: .public)")
        finishLoading()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        log.error("Mermaid page failed to start: \(error.localizedDescription, privacy: .public)")
        finishLoading()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishLoading()
    }

    private func finishLoading() {
        ready = true
        for waiter in readyWaiters { waiter.resume() }
        readyWaiters = []
    }

    /// Only the page itself loads; links in a diagram never navigate.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        let url = navigationAction.request.url?.absoluteString ?? ""
        decisionHandler(url == "about:blank" ? .allow : .cancel)
    }

    private func draw(_ code: String, dark: Bool) async -> Outcome {
        log.info("Mermaid render start ready=\(self.ready)")
        guard let webView = await prepare(), let window else {
            return .failed(String(localized: "The diagram renderer isn't available."))
        }
        do {
            let result = try await webView.callAsyncJavaScript(
                "return await window.cbRender(code, config, background, width, minSlice);",
                // Pie slices under 5% name their share in the legend and lose the in-slice label (PRD 7.17).
                arguments: ["code": MermaidPie.prepared(code), "config": MermaidTheme.config(dark: dark),
                            "minSlice": MermaidPie.smallSlicePercent,
                            "background": dark ? MermaidTheme.Dark.block : MermaidTheme.Light.block,
                            "width": Double(Self.layoutWidth)],
                contentWorld: .page)
            guard let dict = result as? [String: Any] else { return .failed(String(localized: "Couldn't draw this diagram.")) }
            if let error = dict["error"] as? String { return .failed(error) }
            let width = CGFloat((dict["width"] as? Double) ?? 0)
            let height = CGFloat((dict["height"] as? Double) ?? 0)
            guard width > 4, height > 4 else { return .failed(String(localized: "The diagram is empty.")) }
            let frame = NSRect(x: 0, y: 0, width: max(width, Self.layoutWidth + 40), height: height)
            window.setContentSize(frame.size)
            webView.frame = frame
            _ = try? await webView.callAsyncJavaScript("await new Promise(r => setTimeout(() => r(1), 30)); return 1;",
                                                       arguments: [:], contentWorld: .page)
            let snapshot = WKSnapshotConfiguration()
            snapshot.rect = NSRect(x: 0, y: 0, width: width, height: height)
            snapshot.afterScreenUpdates = true
            snapshot.snapshotWidth = NSNumber(value: Double(width * 2))
            log.info("Mermaid laid out \(Int(width))x\(Int(height)); snapshotting")
            let image = try await webView.takeSnapshot(configuration: snapshot)
            image.size = NSSize(width: width, height: height)
            return .image(Rendered(image: image, size: CGSize(width: width, height: height)))
        } catch {
            log.error("Mermaid render failed: \(String(describing: error), privacy: .public)")
            return .failed(String(localized: "Couldn't draw this diagram."))
        }
    }

    /// Blocks every request the page could make (the page itself is a string, not a request).
    /// (Content rule filters have no alternation, so one rule per scheme.)
    static let blockEverything: String = {
        let rules = ["^https?:", "^wss?:", "^ftp:", "^file:", "^blob:", "^data:"].map { filter in
            #"{"trigger":{"url-filter":"\#(filter)"},"action":{"type":"block"}}"#
        }
        return "[" + rules.joined(separator: ",") + "]"
    }()

    static func page(script: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; font-src data:; connect-src 'none'">
        <style>html,body{margin:0;padding:0;overflow:hidden}#out{display:inline-block;padding:12px 14px}#out svg{display:block}</style>
        <script>\(script)</script>
        <script>
        window.cbRender = async function(code, config, background, width, minSlice) {
          document.documentElement.style.background = background;
          document.body.style.background = background;
          mermaid.initialize(config);
          const out = document.getElementById('out');
          out.innerHTML = '';
          out.style.width = width + 'px';
          try { await mermaid.parse(code); } catch (e) { return { error: String((e && e.message) || e).split('\\n')[0] }; }
          try {
            const id = 'cb' + Math.random().toString(36).slice(2);
            const { svg } = await mermaid.render(id, code);
            out.innerHTML = svg;
          } catch (e) { return { error: String((e && e.message) || e).split('\\n')[0] }; }
          const el = out.querySelector('svg');
          if (!el) { return { error: 'empty' }; }
          // Pie: percentages of tiny slices would overlap ("2%%"); their share is in the legend instead.
          const slices = Array.from(el.querySelectorAll('text.slice'));
          if (slices.length) {
            const total = slices.reduce((s, t) => s + ((t.__data__ && t.__data__.data && t.__data__.data.value) || 0), 0);
            for (const t of slices) {
              const v = t.__data__ && t.__data__.data ? t.__data__.data.value : NaN;
              const pct = total > 0 && !isNaN(v) ? v / total * 100 : parseFloat(t.textContent);
              if (!(pct >= minSlice)) { t.remove(); }
            }
          }
          out.style.width = 'auto';
          // Crop to the drawing (pie and some charts carry empty space in their viewBox).
          let natural = parseFloat(el.style.maxWidth || '0');
          try {
            const bb = el.getBBox();
            if (bb.width > 0 && bb.height > 0) {
              const pad = 8;
              el.setAttribute('viewBox', (bb.x - pad) + ' ' + (bb.y - pad) + ' ' + (bb.width + 2 * pad) + ' ' + (bb.height + 2 * pad));
              natural = bb.width + 2 * pad;
            }
          } catch (e) {}
          el.style.maxWidth = 'none';
          el.style.width = Math.min(natural > 0 ? natural : width, width) + 'px';
          el.removeAttribute('height');
          const r = out.getBoundingClientRect();
          return { width: Math.ceil(r.width), height: Math.ceil(r.height) };
        };
        </script></head><body><div id="out"></div></body></html>
        """
    }
}

/// Crewbase colors for Mermaid (DESIGN.md tokens). Pie slices and chart series use the agent palette so
/// neighbours always differ.
enum MermaidTheme {
    static let palette = ["#2DD4BF", "#60A5FA", "#A78BFA", "#F472B6", "#FB923C", "#FBBF24", "#34D399", "#F87171",
                          "#5EEAD4", "#93C5FD", "#C4B5FD", "#F9A8D4"]

    enum Dark {
        static let block = "#14171A"
        static let node = "#22272D"
        static let line = "#9AA3AD"
        static let border = "#2DD4BF"
        static let text = "#E8EAED"
        static let muted = "#9AA3AD"
        static let secondary = "#1F3B37"
        static let tertiary = "#1C2025"
        static let cluster = "#1C2025"
        static let clusterBorder = "#323840"
    }

    enum Light {
        static let block = "#FBFBFA"
        static let node = "#FFFFFF"
        static let line = "#5E6670"
        static let border = "#0F8F80"
        static let text = "#1F2328"
        static let muted = "#5E6670"
        static let secondary = "#D9F4EF"
        static let tertiary = "#F0F0EE"
        static let cluster = "#F7F7F6"
        static let clusterBorder = "#D3D3CF"
    }

    static func config(dark: Bool) -> [String: Any] {
        let bg = dark ? Dark.block : Light.block
        let node = dark ? Dark.node : Light.node
        let line = dark ? Dark.line : Light.line
        let border = dark ? Dark.border : Light.border
        let text = dark ? Dark.text : Light.text
        let muted = dark ? Dark.muted : Light.muted
        let secondary = dark ? Dark.secondary : Light.secondary
        let tertiary = dark ? Dark.tertiary : Light.tertiary
        let cluster = dark ? Dark.cluster : Light.cluster
        let clusterBorder = dark ? Dark.clusterBorder : Light.clusterBorder
        var vars: [String: Any] = [
            "darkMode": dark,
            "background": bg,
            "fontFamily": "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Helvetica Neue', sans-serif",
            "fontSize": "13px",
            "primaryColor": node,
            "primaryBorderColor": border,
            "primaryTextColor": text,
            "secondaryColor": secondary,
            "secondaryBorderColor": border,
            "secondaryTextColor": text,
            "tertiaryColor": tertiary,
            "tertiaryBorderColor": clusterBorder,
            "tertiaryTextColor": text,
            "lineColor": line,
            "textColor": text,
            "mainBkg": node,
            "nodeBorder": border,
            "nodeTextColor": text,
            "clusterBkg": cluster,
            "clusterBorder": clusterBorder,
            "titleColor": text,
            "edgeLabelBackground": bg,
            "noteBkgColor": tertiary,
            "noteBorderColor": clusterBorder,
            "noteTextColor": text,
            "actorBkg": node,
            "actorBorder": border,
            "actorTextColor": text,
            "actorLineColor": line,
            "signalColor": line,
            "signalTextColor": text,
            "labelBoxBkgColor": node,
            "labelBoxBorderColor": border,
            "labelTextColor": text,
            "loopTextColor": text,
            "activationBkgColor": secondary,
            "activationBorderColor": border,
            "sequenceNumberColor": dark ? "#052E2A" : "#FFFFFF",
            "pieTitleTextColor": text,
            "pieSectionTextColor": "#0E1012",
            "pieSectionTextSize": "13px",
            "pieLegendTextColor": text,
            "pieLegendTextSize": "13px",
            "pieStrokeColor": bg,
            "pieStrokeWidth": "2px",
            "pieOuterStrokeColor": bg,
            "pieOuterStrokeWidth": "1px",
            "pieOpacity": "1",
            "xyChart": [
                "backgroundColor": bg,
                "titleColor": text,
                "xAxisLabelColor": muted,
                "xAxisTitleColor": muted,
                "xAxisTickColor": line,
                "xAxisLineColor": line,
                "yAxisLabelColor": muted,
                "yAxisTitleColor": muted,
                "yAxisTickColor": line,
                "yAxisLineColor": line,
                "plotColorPalette": palette.joined(separator: ", "),
            ] as [String: Any],
        ]
        for (index, color) in palette.enumerated() {
            vars["pie\(index + 1)"] = color
            vars["cScale\(index)"] = color
            vars["cScaleLabel\(index)"] = "#0E1012"
            if index < 8 { vars["git\(index)"] = color }
        }
        return [
            "startOnLoad": false,
            "securityLevel": "strict",
            "theme": "base",
            "deterministicIds": true,
            "htmlLabels": true,
            "themeVariables": vars,
            "flowchart": ["useMaxWidth": true, "htmlLabels": true, "curve": "basis"] as [String: Any],
            "sequence": ["useMaxWidth": true] as [String: Any],
            "pie": ["useMaxWidth": true, "textPosition": 0.72] as [String: Any],
            "xyChart": ["useMaxWidth": true, "width": 640, "height": 320] as [String: Any],
        ]
    }
}
