import Foundation
import Observation
import UIKit
import WebKit
import os

/// Owns the web view that runs the virtual machine and mirrors its state for
/// SwiftUI: boot progress, support check, running, halted, failed.
@Observable
final class VMController: NSObject {
    enum Phase: Equatable {
        /// The page is loading.
        case starting
        /// The page is booting the kernel.
        case booting(detail: String, progress: Double?)
        case running
        /// This WebKit cannot run unkernel (no JSPI before iOS 27).
        case unsupported(problems: [String])
        case failed(message: String)
        case halted(message: String)
    }

    private(set) var phase: Phase = .starting
    private(set) var ctrlActive = false
    /// What the page found about its environment (secure context, JSPI, ...), for Settings › Diagnostics.
    private(set) var environment: [(key: String, value: String)] = []
    private(set) var bootMilliseconds: Int?
    private(set) var memoryMiB: Int?
    private(set) var dataDiskNote: String?
    private(set) var logLines: [String] = []

    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored private(set) var webView: TerminalWebView!
    @ObservationIgnored private let log = Logger(subsystem: "dev.jarobe.unkernel", category: "vm")
    @ObservationIgnored private var schemeHandler: AppSchemeHandler!
    @ObservationIgnored private var started = false
    /// Guest-initiated reboots in the last minute, so a reboot loop ends halted.
    @ObservationIgnored private var recentReboots: [Date] = []

    static let messageHandlerName = "uk"

    init(settings: AppSettings) {
        self.settings = settings
        super.init()
        schemeHandler = AppSchemeHandler(root: AppSchemeHandler.bundledWebRoot)

        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(schemeHandler, forURLScheme: AppSchemeHandler.scheme)
        // Persistent store: the data disk (/data) lives in the page's IndexedDB.
        config.websiteDataStore = .default()
        config.suppressesIncrementalRendering = false
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.userContentController.add(WeakMessageHandler(self), name: Self.messageHandlerName)

        let webView = TerminalWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        #if DEBUG
        webView.isInspectable = true
        #endif
        webView.accessoryBar.onKey = { [weak self] key in self?.send(key) }
        webView.accessoryBar.onPaste = { [weak self] in self?.paste() }
        webView.accessoryBar.onHideKeyboard = { [weak self] in self?.hideKeyboard() }
        webView.onShortcut = { [weak self] shortcut in self?.handle(shortcut) }
        self.webView = webView
    }

    // MARK: - Lifecycle

    /// Loads the page (boots the machine) the first time it is called.
    func startIfNeeded() {
        guard !started else { return }
        started = true
        load()
    }

    /// Restarts the machine: flushes the data disk, then reloads the page,
    /// which frees the old kernel's memory and boots a new one.
    func reboot() {
        Task {
            await runPage("return await window.UK?.sync?.()")
            load()
        }
    }

    /// Forgets the persistent data disk (the guest's saved changes) and reboots.
    func eraseDataDisk() {
        Task {
            webView.loadHTMLString("", baseURL: nil)
            let types: Set<String> = [WKWebsiteDataTypeIndexedDBDatabases, WKWebsiteDataTypeFileSystem, WKWebsiteDataTypeLocalStorage]
            await WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast)
            appendLog("[app] erased the data disk")
            load()
        }
    }

    /// Flushes the data disk; call when the app leaves the foreground.
    func flush() {
        guard phase == .running else { return }
        Task { await runPage("return await window.UK?.sync?.()") }
    }

    private func load() {
        phase = .starting
        ctrlActive = false
        webView.accessoryBar.setControlActive(false)
        bootMilliseconds = nil
        installConfigScript()
        webView.load(URLRequest(url: Self.startURL))
    }

    /// The bundled page. DEBUG builds accept `-UKStartURL http://127.0.0.1:PORT/index.html`
    /// to compare WebKit's behaviour on a loopback HTTP origin (README, "Serving the web build").
    private static var startURL: URL {
        #if DEBUG
        if let override = UserDefaults.standard.string(forKey: "UKStartURL"), let url = URL(string: override) { return url }
        #endif
        return AppSchemeHandler.startURL
    }

    /// window.UK_CONFIG, read by the page at load (web/src/main.ts).
    private func installConfigScript() {
        let config: [String: Any] = [
            "fontSize": settings.fontSize,
            "persist": settings.persistData,
            "memoryMiB": 0,
        ]
        let json = (try? JSONSerialization.data(withJSONObject: config)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(source: "window.UK_CONFIG = \(json);", injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }

    // MARK: - Input

    func send(_ key: TerminalKey) {
        switch key {
        case .control:
            setControl(!ctrlActive)
        case let .text(text):
            Task { await runPage("window.UK?.input(text)", arguments: ["text": text]) }
        default:
            guard let name = key.pageKeyName else { return }
            Task { await runPage("window.UK?.key(name)", arguments: ["name": name]) }
        }
    }

    func setControl(_ on: Bool) {
        ctrlActive = on
        webView.accessoryBar.setControlActive(on)
        Task { await runPage("window.UK?.setCtrl(on)", arguments: ["on": on]) }
    }

    func paste() {
        guard let text = UIPasteboard.general.string, !text.isEmpty else { return }
        Task { await runPage("window.UK?.paste(text)", arguments: ["text": text]) }
    }

    /// Copies the terminal's selection; with nothing selected, the visible screen.
    /// Returns what was copied, for a confirmation.
    @discardableResult
    func copySelectionOrScreen() async -> CopyResult {
        if let selection = await callPage("return window.UK?.selection() ?? ''") as? String, !selection.isEmpty {
            UIPasteboard.general.string = selection
            return .selection
        }
        return await copyScreen()
    }

    @discardableResult
    func copyScreen() async -> CopyResult {
        guard let screen = await callPage("return window.UK?.screenText() ?? ''") as? String, !screen.isEmpty else { return .nothing }
        UIPasteboard.general.string = screen
        return .screen
    }

    enum CopyResult { case selection, screen, nothing }

    func focusTerminal() {
        Task { await runPage("window.UK?.focus()") }
    }

    func hideKeyboard() {
        Task { await runPage("window.UK?.blur()") }
        webView.endEditing(true)
    }

    func applyFontSize() {
        Task { await runPage("window.UK?.setFontSize(px)", arguments: ["px": settings.fontSize]) }
    }

    private func handle(_ shortcut: TerminalWebView.Shortcut) {
        switch shortcut {
        case .fontBigger: settings.increaseFontSize(); applyFontSize()
        case .fontSmaller: settings.decreaseFontSize(); applyFontSize()
        case .fontReset: settings.fontSize = AppSettings.defaultFontSize; applyFontSize()
        case .escape: send(.escape)
        }
    }

    // MARK: - Page bridge

    private func runPage(_ body: String, arguments: [String: any Sendable] = [:]) async {
        _ = await callPage(body, arguments: arguments)
    }

    @discardableResult
    private func callPage(_ body: String, arguments: [String: any Sendable] = [:]) async -> Any? {
        do {
            return try await webView.callAsyncJavaScript(body, arguments: arguments.mapValues { $0 as Any }, in: nil, contentWorld: .page)
        } catch {
            log.debug("page call failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    fileprivate func receive(_ body: Any) {
        guard let message = body as? [String: Any], let type = message["type"] as? String else { return }
        switch type {
        case "loaded":
            phase = .booting(detail: "Starting", progress: nil)
        case "stage":
            let detail = message["detail"] as? String ?? "Booting"
            let progress = message["progress"] as? Double
            if case .unsupported = phase { return }
            phase = .booting(detail: detail, progress: progress)
        case "environment":
            let env = message["env"] as? [String: Any] ?? [:]
            environment = env.keys.sorted().map { ($0, Self.describe(env[$0])) }
            let summary = environment.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            log.notice("web environment: \(summary, privacy: .public)")
            appendLog("[env] \(summary)")
        case "support":
            let ok = message["ok"] as? Bool ?? false
            let problems = message["problems"] as? [String] ?? []
            log.notice("checkSupport ok=\(ok) problems=\(problems.joined(separator: "; "), privacy: .public)")
            appendLog("[support] ok=\(ok) jspi=\(Self.describe(message["jspi"])) memory64=\(Self.describe(message["memory64"])) \(problems.joined(separator: "; "))")
            if !ok { phase = .unsupported(problems: problems) }
        case "running":
            bootMilliseconds = message["ms"] as? Int
            if let stats = message["stats"] as? [String: Any] {
                memoryMiB = (stats["memoryMiB"] as? Int) ?? (stats["memory"] as? [String: Any])?["mib"] as? Int
            }
            phase = .running
            appendLog("[app] running after \(bootMilliseconds ?? 0) ms")
        case "exited":
            let kind = message["kind"] as? String
            let code = message["code"] as? Int
            appendLog("[app] exited kind=\(kind ?? "-") code=\(code.map(String.init) ?? "-")")
            if kind == "reboot", allowGuestReboot() {
                load()
            } else {
                phase = .halted(message: kind == "reboot" ? "The machine rebooted too often and was stopped." : "The machine has powered off.")
            }
        case "error":
            let text = message["message"] as? String ?? "Unknown error"
            appendLog("[error] \(text)")
            phase = .failed(message: text)
        case "ctrl":
            let on = message["on"] as? Bool ?? false
            ctrlActive = on
            webView.accessoryBar.setControlActive(on)
        case "diskError":
            let text = message["message"] as? String ?? ""
            dataDiskNote = "Saving failed: \(text)"
            appendLog("[disk] \(text)")
        case "log":
            let line = message["line"] as? String ?? ""
            if line.contains("data disk") { dataDiskNote = line }
            appendLog(line)
        default:
            break
        }
    }

    private func allowGuestReboot() -> Bool {
        let now = Date()
        recentReboots = recentReboots.filter { now.timeIntervalSince($0) < 60 } + [now]
        return recentReboots.count <= 3
    }

    private func appendLog(_ line: String) {
        logLines.append(line)
        if logLines.count > 400 { logLines.removeFirst(logLines.count - 400) }
    }

    private static func describe(_ value: Any?) -> String {
        switch value {
        case nil, is NSNull: return "null"
        case let s as String: return s
        case let n as NSNumber:
            return CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? "true" : "false") : n.stringValue
        case let d as [String: Any]:
            return d.keys.sorted().map { "\($0): \(describe(d[$0]))" }.joined(separator: ", ")
        default: return String(describing: value!)
        }
    }
}

// MARK: - WebKit delegates

extension VMController: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        if url.scheme == AppSchemeHandler.scheme || url.scheme == "about" || url.scheme == "blob" { return .allow }
        #if DEBUG
        if url.host == "127.0.0.1" { return .allow }
        #endif
        // Links the guest prints (OSC 8) or anything else external: hand to the system.
        if navigationAction.navigationType == .linkActivated, ["http", "https"].contains(url.scheme ?? "") {
            await UIApplication.shared.open(url)
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        phase = .failed(message: error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        phase = .failed(message: error.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        appendLog("[app] web content process terminated")
        phase = .failed(message: "iOS stopped the virtual machine, most likely because it used too much memory.")
    }
}

/// Breaks the retain cycle WKUserContentController would make with the controller.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: VMController?
    init(_ target: VMController) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.receive(message.body)
    }
}
