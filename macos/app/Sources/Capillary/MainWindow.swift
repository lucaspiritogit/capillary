import AppKit
import CapillaryCore
import WebKit

/// The one window: a status view while there is no dashboard, and the dashboard's page after that.
@MainActor
final class MainWindow: NSObject, WKNavigationDelegate, WKUIDelegate {
    var retry: () -> Void = {}
    var showLog: () -> Void = {}
    var openLink: (URL) -> Void = { _ in }

    private let window: NSWindow
    /// The warnings, and below them the status or the page.
    private let warnings = NSTextField(wrappingLabelWithString: "")
    private let warningBar = NSView()
    private let main = NSView()
    private var shown: NSView?
    private var web: WKWebView?
    private var dashboard: URL?
    private var port: UInt16 = 0
    private var failures = 0

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 760),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Capillary"
        window.contentMinSize = NSSize(width: 480, height: 360)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        layOut()
        window.center()
        window.setFrameAutosaveName("Main")
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func layOut() {
        let content = NSView(frame: window.contentView?.frame ?? .zero)
        warnings.isSelectable = true
        warnings.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        warnings.translatesAutoresizingMaskIntoConstraints = false
        warningBar.addSubview(warnings)
        warningBar.isHidden = true
        // A hidden view in a stack view takes no room.
        let stack = NSStackView(views: [warningBar, main])
        stack.orientation = .vertical
        stack.distribution = .fill
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            warnings.leadingAnchor.constraint(equalTo: warningBar.leadingAnchor, constant: 20),
            warnings.trailingAnchor.constraint(equalTo: warningBar.trailingAnchor, constant: -20),
            warnings.topAnchor.constraint(equalTo: warningBar.topAnchor, constant: 10),
            warnings.bottomAnchor.constraint(equalTo: warningBar.bottomAnchor, constant: -10),
            warningBar.widthAnchor.constraint(equalTo: stack.widthAnchor),
            main.widthAnchor.constraint(equalTo: stack.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        window.contentView = content
    }

    /// Shows these above the page for as long as they hold. An empty list hides them.
    func showWarnings(_ all: [String]) {
        var lines = all.prefix(3).map { "\u{26A0}\u{FE0E} \($0)" }
        if all.count > lines.count { lines.append("\(all.count - lines.count) more: see Help > Show Log.") }
        warnings.stringValue = lines.joined(separator: "\n")
        warningBar.isHidden = all.isEmpty
    }

    func showAlert(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.beginSheetModal(for: window)
    }

    // MARK: Status

    func showProgress(_ title: String, _ text: String) {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.startAnimation(nil)
        showStatus([spinner, heading(title), paragraph(text)])
    }

    func showFailure(_ reason: String) {
        let retry = NSButton(title: "Retry", target: self, action: #selector(retryPressed))
        retry.keyEquivalent = "\r"
        let log = NSButton(title: "Show Log", target: self, action: #selector(logPressed))
        let buttons = NSStackView(views: [log, retry])
        buttons.spacing = 12
        showStatus([heading("Capillary is not running"), paragraph(reason), buttons])
        window.makeFirstResponder(retry)
        if !window.isVisible {
            window.orderFront(nil)
            NSApp.requestUserAttention(.informationalRequest)
        }
    }

    private func showStatus(_ views: [NSView]) {
        web?.navigationDelegate = nil
        web = nil
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 440),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: 20),
        ])
        setContent(content)
    }

    /// Replaces the status or the page without changing the size of the window.
    private func setContent(_ view: NSView) {
        shown?.removeFromSuperview()
        shown = view
        view.translatesAutoresizingMaskIntoConstraints = false
        main.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: main.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: main.trailingAnchor),
            view.topAnchor.constraint(equalTo: main.topAnchor),
            view.bottomAnchor.constraint(equalTo: main.bottomAnchor),
        ])
    }

    private func heading(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 20, weight: .semibold)
        return label
    }

    private func paragraph(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.alignment = .center
        label.preferredMaxLayoutWidth = 440
        label.textColor = .secondaryLabelColor
        return label
    }

    @objc private func retryPressed() { retry() }
    @objc private func logPressed() { showLog() }

    // MARK: Dashboard

    /// Loads the page in the background. It replaces the status view once it is there.
    func showDashboard(_ url: URL, port: UInt16) {
        dashboard = url
        self.port = port
        failures = 0
        load()
    }

    private func load() {
        guard let dashboard else { return }
        // A new view each time: the page removes the token from its address, so loading the same
        // address again would only look like a jump within the page.
        let settings = WKWebViewConfiguration()
        settings.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: main.bounds, configuration: settings)
        web.navigationDelegate = self
        web.uiDelegate = self
        self.web = web
        web.load(URLRequest(url: dashboard))
    }

    var canReload: Bool { web != nil && shown === web }

    func reload() { if canReload { web?.reload() } }

    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        guard view === web else { return }
        failures = 0
        guard shown !== view else { return }
        setContent(view)
        window.makeFirstResponder(view)
    }

    func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(view, error)
    }

    func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(view, error)
    }

    private func failed(_ view: WKWebView, _ error: Error) {
        // A stopped load is not a failure: a link was sent to the browser, or Reload was pressed twice.
        let error = error as NSError
        guard view === web, error.code != NSURLErrorCancelled, error.domain != "WebKitErrorDomain" else { return }
        failures += 1
        guard failures < 5 else { return showFailure("The dashboard could not be loaded. \(error.localizedDescription)") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            if let self, view === self.web { self.load() }
        }
    }

    func webViewWebContentProcessDidTerminate(_ view: WKWebView) {
        if view === web { load() }
    }

    // MARK: Links

    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        // Links for a new window go on to createWebViewWith below.
        guard action.targetFrame != nil else { return decisionHandler(.allow) }
        let destination = Destination(url: action.request.url, dashboardPort: port,
                                      clicked: action.navigationType == .linkActivated, newWindow: false)
        if destination == .browser, let url = action.request.url { NSWorkspace.shared.open(url) }
        decisionHandler(destination == .window ? .allow : .cancel)
    }

    /// The links to published ports have target="_blank".
    func webView(_ view: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let url = action.request.url
        if let url, Destination(url: url, dashboardPort: port, clicked: true, newWindow: true) == .browser {
            openLink(url)
        }
        return nil
    }
}
