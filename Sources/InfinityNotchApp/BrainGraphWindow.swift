import AppKit
import InfinityCore
@preconcurrency import WebKit

/// A normal, user-opened window can take keyboard focus independently of the notch.
final class BrainGraphWindow: NSObject, WKNavigationDelegate {
    let web: WKWebView
    let window: NSWindow
    private var graph: BrainGraph
    private(set) var diskPolicy: Policy
    private(set) var revision = 0
    private var dataRevision = 0
    let projectID: String
    private var pageReady = false
    private var pageURL: URL?
    private let project: String
    var didRender: (() -> Void)?

    init(graph: BrainGraph, policy: Policy, project: String, id: String) {
        self.graph = graph
        self.diskPolicy = policy
        projectID = id
        self.project = project
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: config)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 640),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 760, height: 490)
        window.title = "세컨드 브레인 · " + project
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = web
        window.center()
        web.navigationDelegate = self
    }

    func present() throws {
        let resources = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        let url = resources.url(forResource: "BrainGraph", withExtension: "html", subdirectory: "GraphView")
        guard let url else { throw CocoaError(.fileNoSuchFile) }
        pageURL = url.standardizedFileURL
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let pageURL, action.request.url?.standardizedFileURL == pageURL,
              action.targetFrame?.isMainFrame == true else { decisionHandler(.cancel); return }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageReady = true
        renderCurrent()
    }

    func beginRefresh(hideOldContent: Bool) -> Int {
        revision += 1
        if hideOldContent { web.isHidden = true }
        return revision
    }

    func display(_ value: BrainGraph, policy: Policy) {
        if diskPolicy != policy { web.isHidden = true }
        diskPolicy = policy
        graph = value
        dataRevision = revision
        renderCurrent()
    }

    private func renderCurrent() {
        guard pageReady, dataRevision == revision else { return }
        let ticket = revision
        do {
            let data = try JSONSerialization.jsonObject(with: JSONEncoder().encode(graph))
            web.callAsyncJavaScript("renderGraph(data, project)", arguments: ["data": data, "project": project],
                                         in: nil, in: .page) { [weak self] result in
                guard let self, self.revision == ticket else { return }
                switch result {
                case .success:
                    self.web.isHidden = false
                    let ready = self.didRender
                    self.didRender = nil
                    ready?()
                case .failure: self.showError()
                }
            }
        } catch { showError() }
    }

    private func showError() {
        let field = NSTextField(wrappingLabelWithString: "관계 그래프를 표시할 수 없습니다. 노치 패널에서 다시 열어 주세요.")
        field.alignment = .center
        window.contentView = field
    }
}
