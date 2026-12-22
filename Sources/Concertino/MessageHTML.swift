import SwiftUI
import WebKit

enum LocalPreview {
    enum Mode {
        case staticHTML, figure, math
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    /// Local figures are opaque frames. No inherited file URL, storage,
    /// navigation, popups, native command bridge or remote dependencies.
    static func page(_ source: String, mode: Mode) -> String {
        let interactive = mode == .figure
        let policy = "default-src 'none'; script-src \(interactive ? "'unsafe-inline'" : "'none'"); " +
            "style-src 'unsafe-inline'; img-src data:; font-src data:; connect-src 'none'; " +
            "worker-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'"
        let head = """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="x-dns-prefetch-control" content="off">
        <meta name="referrer" content="no-referrer">
        <meta http-equiv="Content-Security-Policy" content="\(policy); frame-src 'none'">
        """
        let styles = mode == .math ? FormulaResources.assets?.style ?? "" : ""
        let content = "\(head)<style>\(styles)\n\(InlineTheme.css)</style>\(source)"
        guard interactive else { return content }
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(policy); frame-src about:">
        <meta http-equiv="x-dns-prefetch-control" content="off">
        <style>html,body,iframe{margin:0;width:100%;height:100%;border:0;display:block;color-scheme:light dark}</style>
        </head><body><iframe title="Figure" sandbox="allow-scripts" referrerpolicy="no-referrer" srcdoc="\(escape(content))"></iframe></body></html>
        """
    }

    static func allowed(_ url: URL?, mainFrame: Bool) -> Bool {
        url?.absoluteString == (mainFrame ? "about:blank" : "about:srcdoc")
    }

    static func height(_ value: Double) -> CGFloat? {
        guard value.isFinite, value >= 0 else { return nil }
        return min(1200, max(18, ceil(value)))
    }
}

struct MessageHTML: View {
    @Environment(\.appLanguage) private var lang
    let source: String
    let mode: LocalPreview.Mode
    var fallback: String?
    var terms: [String] = []
    @ViewState private var visible = false
    @ViewState private var height: CGFloat?
    @ViewState private var failed = false

    var body: some View {
        if failed {
            Text(fallback ?? lang.text("Preview unavailable.")).foregroundStyle(.secondary).textSelection(.enabled)
        } else {
            Group {
                if visible {
                    IsolatedHTML(source: source, mode: mode, terms: terms, height: $height, failed: $failed)
                        .id(mode).id(terms)
                } else { Color.clear }
            }
            .frame(height: height ?? (mode == .math ? 40 : 140))
            .onGeometryChange(for: Bool.self) { proxy in
                guard let viewport = proxy.bounds(of: .scrollView) else { return true }
                return viewport.insetBy(dx: 0, dy: -300).intersects(CGRect(origin: .zero, size: proxy.size))
            } action: { visible = $0 }
            .onDisappear { visible = false }
        }
    }
}

struct IsolatedHTML: NSViewRepresentable {
    let source: String
    let mode: LocalPreview.Mode
    let terms: [String]
    @Binding var height: CGFloat?
    @Binding var failed: Bool

    func makeCoordinator() -> PreviewDelegate { PreviewDelegate(mode: mode, height: $height, failed: $failed) }

    // Only our private world can measure the rendered frame. The web page
    // has no handler to call, even when a figure runs its own JavaScript.
    @MainActor static func configuration(for delegate: PreviewDelegate, terms: [String] = []) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = delegate.mode == .figure
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsAirPlayForMediaPlayback = false
        let controller = configuration.userContentController
        controller.add(delegate, contentWorld: .defaultClient, name: "measure")
        let script = """
        (() => {
          if (!document.body || (window === top) === \(delegate.mode == .figure)) return;
          \(delegate.mode == .math ? FormulaResources.assets?.script ?? "" : "")
          \(delegate.mode == .math ? searchScript(terms) : "")
          let previous = -1;
          const measure = () => {
            const height = Math.ceil(document.body.getBoundingClientRect().height);
            if (height !== previous) {
              previous = height;
              window.webkit.messageHandlers.measure.postMessage(height);
            }
          };
          new ResizeObserver(measure).observe(document.body);
          document.fonts.ready.then(measure);
          measure();
        })();
        """
        controller.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: false, in: .defaultClient))
        return configuration
    }

    /// Highlight just the prose. Replacing the contents of a typeset span
    /// would break selection, alignment and the accessible MathML subtree.
    private static func searchScript(_ terms: [String]) -> String {
        let query = terms.prefix(12).filter { !$0.isEmpty && $0.utf8.count <= 1024 }
        guard !query.isEmpty, let encoded = try? JSONEncoder().encode(query) else { return "" }
        return """
        (() => {
          const terms = \(String(decoding: encoded, as: UTF8.self));
          const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          const nodes = [];
          while (walker.nextNode()) {
            if (!walker.currentNode.parentElement.closest('[data-tex]')) nodes.push(walker.currentNode);
          }
          let left = 80;
          for (let node of nodes) {
            while (left && node.length) {
              let start = Infinity, size = 0;
              const text = node.data.toLowerCase();
              for (const term of terms) {
                const index = text.indexOf(term.toLowerCase());
                if (index >= 0 && index < start) { start = index; size = term.length; }
              }
              if (start + size > node.length) break;
              const hit = node.splitText(start);
              node = hit.splitText(size);
              const mark = document.createElement('mark');
              mark.style.cssText = 'background:rgba(255,204,0,.32);color:inherit';
              hit.replaceWith(mark); mark.append(hit); left--;
            }
          }
        })();
        """
    }

    @MainActor private static let rules = Task<WKContentRuleList?, Never> {
        let json = """
        [
          {"trigger":{"url-filter":".*"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}},
          {"trigger":{"url-filter":"^about:"},"action":{"type":"ignore-previous-rules"}}
        ]
        """
        return try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "ConcertinoLocalOnly", encodedContentRuleList: json)
    }

    @MainActor static func load(_ page: String, into view: WKWebView, delegate: PreviewDelegate) async {
        guard let rules = await rules.value else { delegate.fail(); return }
        guard !Task.isCancelled, view.navigationDelegate === delegate else { return }
        view.configuration.userContentController.add(rules)
        view.loadHTMLString(page, baseURL: nil)
    }

    func makeNSView(context: Context) -> WKWebView {
        let delegate = context.coordinator
        let view = WKWebView(frame: .zero, configuration: Self.configuration(for: delegate, terms: terms))
        view.navigationDelegate = delegate
        view.uiDelegate = delegate
        view.allowsLinkPreview = false
        view.allowsBackForwardNavigationGestures = false
        view.underPageBackgroundColor = .clear
        delegate.task = Task { @MainActor [weak view, weak delegate] in
            guard let view, let delegate else { return }
            await Self.load(LocalPreview.page(source, mode: mode), into: view, delegate: delegate)
        }
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}

    static func dismantleNSView(_ view: WKWebView, coordinator: PreviewDelegate) {
        coordinator.task?.cancel()
        view.configuration.userContentController.removeScriptMessageHandler(forName: "measure", contentWorld: .defaultClient)
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.stopLoading()
    }

    @MainActor final class PreviewDelegate: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        let mode: LocalPreview.Mode
        var task: Task<Void, Never>?
        private let height: Binding<CGFloat?>
        private let failed: Binding<Bool>
        private var loadedPage = false
        private var loadedFrame = false
        init(mode: LocalPreview.Mode, height: Binding<CGFloat?>, failed: Binding<Bool>) {
            self.mode = mode
            self.height = height
            self.failed = failed
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "measure", message.frameInfo.isMainFrame == (mode != .figure),
                  let number = message.body as? Double, let bounded = LocalPreview.height(number) else { return }
            // A long derivation belongs to the outer scroll, like prose.
            let measured = mode == .math ? min(12_000, max(18, ceil(number))) : bounded
            guard measured != height.wrappedValue else { return }
            height.wrappedValue = measured
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let target = action.targetFrame, action.navigationType == .other, !action.shouldPerformDownload,
                  LocalPreview.allowed(action.request.url, mainFrame: target.isMainFrame),
                  target.isMainFrame ? !loadedPage : (mode == .figure && loadedPage && !loadedFrame && action.sourceFrame.isMainFrame)
            else { decisionHandler(.cancel); return }
            if target.isMainFrame { loadedPage = true } else { loadedFrame = true }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
            completionHandler(nil)
        }

        func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                     initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                     decisionHandler: @escaping (WKPermissionDecision) -> Void) {
            decisionHandler(.deny)
        }

        func fail() { failed.wrappedValue = true }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { fail() }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as? URLError)?.code != .cancelled { fail() }
        }
    }
}
