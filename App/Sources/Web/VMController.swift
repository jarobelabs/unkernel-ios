// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import Observation
import SafariServices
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
        /// iOS killed the web content process (out of memory) twice in a row; waiting for the user.
        case memoryStopped(message: String)
    }

    private(set) var phase: Phase = .starting
    private(set) var ctrlActive = false
    /// Touch selection mode in the page (bar's Select toggle, or after a long press).
    private(set) var selectMode = false
    /// Whether the terminal has a selection.
    private(set) var hasSelection = false
    /// A short confirmation for ContentView's toast ("Copied selection").
    private(set) var notice: Notice?

    struct Notice: Equatable {
        let id = UUID()
        let text: String
    }
    /// What the page found about its environment (secure context, JSPI, ...), for Settings › Diagnostics.
    private(set) var environment: [(key: String, value: String)] = []
    private(set) var bootMilliseconds: Int?
    private(set) var memoryMiB: Int?
    private(set) var dataDiskNote: String?
    private(set) var logLines: [String] = []
    /// The distro this boot uses, and why if it is not the one chosen in Settings.
    private(set) var bootDistro: Distro?
    private(set) var distroNote: String?
    /// The running image's id (e.g. debian-13.7-…), from build-info.json.
    private(set) var bootImage: String?
    /// Whether this boot has a network (Settings applies at the next boot).
    private(set) var bootNetwork = false
    /// DEBUG -UKForceTerminal: terminal-only mode without a kernel.
    private(set) var forcedTerminal = false

    // Memory (MemoryPolicy, RecoveryPolicy): what this boot asked for and got.
    /// Guest RAM requested for this boot.
    private(set) var bootMemoryMiB: Int?
    /// What the SDK actually allocated (it steps down through the fallbacks if allocation fails).
    private(set) var allocatedMemoryMiB: Int?
    private(set) var memoryFailures: [String] = []
    /// iOS memory warnings received while this app ran.
    private(set) var memoryWarnings = 0
    /// Web content process kills (out of memory) in this app session.
    private(set) var processKills = 0
    /// Page loads (boots) in this app session: rotation must never add one.
    private(set) var pageLoads = 0
    /// A notice shown in the terminal and Settings after an automatic restart.
    private(set) var recoveryNote: String?
    /// Kills that happened before the machine reported running, this launch.
    private(set) var bootKills = 0
    /// "During boot at 384 MiB, 9:41 PM" for Diagnostics.
    private(set) var lastKillDescription: String?
    /// Whether this boot runs kwemu's JIT (MemoryPolicy.jitEnabled).
    private(set) var bootJIT = true

    @ObservationIgnored private var recovery = RecoveryPolicy()
    /// The last terminal snapshot from the page (xterm serialize format), kept to restore after a kill.
    @ObservationIgnored private var lastScreen: String?
    /// Set when the next load should restore `lastScreen` under this note.
    @ObservationIgnored private var restoreNote: String?
    /// Waiting for about:blank to finish before loading the page (Restart releases the old page first).
    @ObservationIgnored private var loadAfterBlank = false

    /// The guest's sockets (web/src/nativenet.ts ⇄ NativeNetwork).
    let network = NativeNetwork()
    /// The view the terminal and keyboard bar live in.
    @ObservationIgnored private(set) var hostView: TerminalHostView!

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
        webView.onShortcut = { [weak self] shortcut in self?.handle(shortcut) }
        webView.onPasteText = { [weak self] text in self?.pasteText(text) }
        webView.onCopy = { [weak self] in self?.copySelectionWithNotice() }
        webView.onSelectAll = { [weak self] in self?.selectAll() }
        self.webView = webView

        let host = TerminalHostView(webView: webView)
        host.bar.onKey = { [weak self] key in self?.send(key) }
        host.bar.pasteTarget = webView.pasteReceiver
        host.bar.onCopy = { [weak self] in self?.copySelectionWithNotice() }
        host.bar.onSelectToggle = { [weak self] in self?.setSelectMode(!(self?.selectMode ?? false)) }
        host.bar.onHideKeyboard = { [weak self] in self?.hideKeyboard() }
        host.onSettledResize = { [weak self] in self?.refitPage() }
        #if DEBUG
        host.forceBarVisible = Self.debugFlag("UKShowKeyboardBar")
        #endif
        hostView = host

        network.sendEvent = { [weak self] id, kind, payload in
            self?.callPageInOrder("window.UKNet?.event(id, kind, payload)", ["id": id, "kind": kind, "payload": payload])
        }
        network.sendLookup = { [weak self] req, addresses, code in
            self?.callPageInOrder("window.UKNet?.resolved(req, addresses, code)", ["req": req, "addresses": addresses, "code": code])
        }

        recovery = RecoveryPolicy(stepDown: settings.memoryStepDown)
        lastScreen = Self.loadSavedScreen()
        NotificationCenter.default.addObserver(self, selector: #selector(memoryWarning), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }

    // MARK: - Memory

    /// Physical memory of this device.
    var physicalMemory: UInt64 { ProcessInfo.processInfo.physicalMemory }

    var idiom: MemoryPolicy.Idiom { UIDevice.current.userInterfaceIdiom == .pad ? .pad : .phone }

    /// The automatic guest RAM for this device and the chosen distro.
    var recommendedMemoryMiB: Int {
        MemoryPolicy.recommendedMiB(physicalMemory: physicalMemory, idiom: idiom, distro: bootDistro ?? settings.distro)
    }

    /// What the next boot will use.
    var nextBootMemoryMiB: Int {
        MemoryPolicy.effectiveMiB(recommended: recommendedMemoryMiB, userChoice: settings.memoryChoice, stepDown: settings.memoryStepDown)
    }

    /// Clears the temporary step-down after repeated memory kills.
    func resetMemoryStepDown() {
        recovery.reset()
        settings.memoryStepDown = 0
    }

    @objc private func memoryWarning() {
        memoryWarnings += 1
        appendLog("[app] iOS memory warning #\(memoryWarnings) (guest RAM \(allocatedMemoryMiB.map { "\($0) MiB" } ?? "?"))")
        log.notice("memory warning")
        // Nothing drastic: make sure the data disk is flushed in case iOS escalates.
        flush()
    }

    private static var savedScreenURL: URL? {
        try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("terminal-snapshot.txt")
    }

    private static func loadSavedScreen() -> String? {
        guard let url = savedScreenURL, let data = try? Data(contentsOf: url), data.count <= 1 << 20 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Writes the latest terminal snapshot to Application Support (on background).
    func saveScreen() {
        guard let screen = lastScreen, let url = Self.savedScreenURL else { return }
        try? Data(screen.utf8).write(to: url, options: .atomic)
    }

    #if DEBUG
    /// A DEBUG-only launch argument such as `-UKForceTerminal YES`.
    static func debugFlag(_ name: String) -> Bool {
        UserDefaults.standard.bool(forKey: name)
    }
    #endif

    /// Whether the page should show the terminal even without JSPI (DEBUG builds only).
    private static var forceTerminal: Bool {
        #if DEBUG
        return debugFlag("UKForceTerminal")
        #else
        return false
        #endif
    }

    // MARK: - Lifecycle

    /// Loads the page (boots the machine) the first time it is called.
    func startIfNeeded() {
        guard !started else { return }
        started = true
        load()
    }

    /// Restarts the machine: flushes the data disk and stops the kernel, then
    /// replaces the page with about:blank before loading a fresh one, so the
    /// old guest RAM is released before the new kernel allocates its own
    /// (never two machines in one process).
    func reboot() {
        Task {
            await runPage("await window.UK?.shutdown?.()")
            loadReleasingOldPage()
        }
    }

    private func loadReleasingOldPage() {
        network.reset()
        phase = .starting
        loadAfterBlank = true
        webView.loadHTMLString("<!doctype html><title>restarting</title>", baseURL: nil)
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

    /// Leaving the foreground: flush the disk and keep the terminal's contents.
    func enterBackground() {
        flush()
        Task {
            if let screen = await callPage("return window.UK?.snapshot?.() ?? null") as? String, !screen.isEmpty {
                lastScreen = screen
            }
            saveScreen()
        }
    }

    private func load() {
        loadAfterBlank = false
        network.reset()
        pageLoads += 1
        log.notice("page load #\(self.pageLoads)")
        phase = .starting
        ctrlActive = false
        hostView.bar.setControlActive(false)
        updateSelectMode(false)
        updateHasSelection(false)
        webView.dismissEditMenu()
        bootMilliseconds = nil
        bootImage = nil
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
        let root = AppSchemeHandler.bundledWebRoot
        let resolved = Distro.resolve(preferred: settings.distro) {
            FileManager.default.fileExists(atPath: root.appendingPathComponent($0.fileName).path)
        }
        bootDistro = resolved?.distro
        distroNote = resolved.map { $0.fellBack ? "\(settings.distro.displayName) is not in this build (\(settings.distro.fileName) missing; run Scripts/fetch-distros.sh); booting \($0.distro.displayName)." : nil } ?? "No distro image in the app bundle."
        if let note = distroNote { appendLog("[app] \(note)") }
        bootNetwork = settings.networkEnabled
        forcedTerminal = false
        let memory = nextBootMemoryMiB
        bootMemoryMiB = memory
        bootJIT = MemoryPolicy.jitEnabled(idiom: idiom, memoryMiB: memory)
        allocatedMemoryMiB = nil
        memoryFailures = []
        appendLog("[app] boot: \(bootDistro?.rawValue ?? "?"), \(memory) MiB guest RAM (recommended \(recommendedMemoryMiB), device \(Self.gib(physicalMemory)), \(idiom == .pad ? "iPad" : "iPhone"), step-down \(settings.memoryStepDown), JIT \(bootJIT ? "on" : "off"))")
        var restore: String?
        var note: String?
        if let pending = restoreNote {
            restore = lastScreen
            note = pending
            restoreNote = nil
        }
        var debugAlloc = 0
        var debugCompile = false
        #if DEBUG
        debugAlloc = UserDefaults.standard.integer(forKey: "UKDebugAllocMiB")
        debugCompile = Self.debugFlag("UKDebugCompileKernel")
        #endif
        let config: [String: Any] = [
            "fontSize": settings.fontSize,
            "persist": settings.persistData,
            "memoryMiB": memory,
            "memoryFallbackMiB": MemoryPolicy.fallbacks(below: memory),
            "zram": MemoryPolicy.zram(for: resolved?.distro ?? .alpine),
            "jit": bootJIT,
            "restoreScreen": restore ?? NSNull(),
            "restoreNote": note ?? NSNull(),
            "debugAllocMiB": debugAlloc,
            "debugCompileKernel": debugCompile,
            "distro": (resolved?.distro ?? .alpine).rawValue,
            "network": settings.networkEnabled,
            "forceTerminal": Self.forceTerminal,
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
        hostView.bar.setControlActive(on)
        Task { await runPage("window.UK?.setCtrl(on)", arguments: ["on": on]) }
    }

    /// The toolbar menu's Paste. (The keyboard bar's paste control, the edit
    /// menu and ⌘V are system pastes that reach pasteText without this read.)
    func paste() {
        guard let text = UIPasteboard.general.string else { return }
        pasteText(text)
    }

    /// The only native path for pasted text into the page: window.UK.paste
    /// (sanitizePaste, then xterm's bracketed paste). The string is passed as a
    /// typed callAsyncJavaScript argument, never through a URL or an encoder.
    func pasteText(_ text: String) {
        guard !text.isEmpty else { return }
        ctrlActive = false
        hostView.bar.setControlActive(false)
        #if DEBUG
        // UI tests (ClipboardTests) read what reached this point: xterm's rows
        // are not in the accessibility tree, and the runner cannot read the pasteboard.
        hostView.bar.accessibilityValue = "pasted: \(text)"
        #endif
        Task { await runPage("window.UK?.paste(text)", arguments: ["text": text]) }
    }

    /// Copies the terminal's selection to the pasteboard, then clears it and
    /// leaves selection mode. False when nothing is selected.
    @discardableResult
    func copySelection() async -> Bool {
        guard let selection = await callPage("return window.UK?.selection() ?? ''") as? String, !selection.isEmpty else { return false }
        UIPasteboard.general.string = selection
        await runPage("window.UK?.clearSelection?.()")
        return true
    }

    /// The bar's Copy key, the edit menu's Copy and ⌘C.
    func copySelectionWithNotice() {
        Task {
            if await copySelection() { notify("Copied selection") }
        }
    }

    /// Copies the terminal's selection; with nothing selected, the visible screen.
    /// Returns what was copied, for a confirmation.
    @discardableResult
    func copySelectionOrScreen() async -> CopyResult {
        if await copySelection() { return .selection }
        return await copyScreen()
    }

    func setSelectMode(_ on: Bool) {
        updateSelectMode(on)
        Task { await runPage("window.UK?.setSelectMode?.(on)", arguments: ["on": on]) }
    }

    func selectAll() {
        Task { await runPage("window.UK?.selectAll()") }
    }

    func notify(_ text: String) {
        notice = Notice(text: text)
    }

    private func updateSelectMode(_ on: Bool) {
        selectMode = on
        hostView.bar.setSelectActive(on)
    }

    private func updateHasSelection(_ has: Bool) {
        hasSelection = has
        webView.hasSelection = has
        hostView.bar.setCopyEnabled(has)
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

    /// After rotation / keyboard / split-view changes have settled.
    func refitPage() {
        Task { await runPage("window.UK?.refit?.()") }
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

    /// Calls the page synchronously from the main thread, so successive calls
    /// (a connection's data chunks) reach it in order; no result.
    private func callPageInOrder(_ body: String, _ arguments: [String: (any Sendable)?]) {
        let args = arguments.mapValues { $0.map { $0 as Any } ?? NSNull() }
        webView.callAsyncJavaScript(body, arguments: args, in: nil, in: .page, completionHandler: nil)
    }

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
        case "net":
            network.handle(message)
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
            let forced = message["forced"] as? Bool ?? false
            if !ok, !forced { phase = .unsupported(problems: problems) }
            if forced { forcedTerminal = true }
        case "running":
            bootMilliseconds = message["ms"] as? Int
            if let stats = message["stats"] as? [String: Any] {
                memoryMiB = (stats["memoryMiB"] as? Int) ?? (stats["memory"] as? [String: Any])?["mib"] as? Int
            }
            bootImage = bootDistro.flatMap { BuildInfo.load(from: AppSchemeHandler.bundledWebRoot).image(of: $0) }
            phase = .running
            #if DEBUG
            scheduleSimulatedMemoryKill()
            scheduleDebugRestart()
            #endif
            appendLog("[app] running \(bootDistro?.rawValue ?? "?") after \(bootMilliseconds ?? 0) ms, network \(bootNetwork ? "on" : "off")")
        case "exited":
            let kind = message["kind"] as? String
            let code = message["code"] as? Int
            appendLog("[app] exited kind=\(kind ?? "-") code=\(code.map(String.init) ?? "-")")
            if kind == "reboot", allowGuestReboot() {
                load()
            } else {
                phase = .halted(message: kind == "reboot" ? "The machine rebooted too often and was stopped." : "The machine has powered off.")
            }
        case "memory":
            allocatedMemoryMiB = (message["mib"] as? NSNumber)?.intValue
            memoryFailures = message["failures"] as? [String] ?? []
            memoryMiB = allocatedMemoryMiB
            appendLog("[app] guest RAM allocated: \(allocatedMemoryMiB.map { "\($0) MiB" } ?? "?") of \((message["requestedMiB"] as? NSNumber)?.intValue ?? 0) requested\(memoryFailures.isEmpty ? "" : "; failed: " + memoryFailures.joined(separator: "; "))")
        case "screen":
            if let data = message["data"] as? String, !data.isEmpty { lastScreen = data }
        case "error":
            let text = message["message"] as? String ?? "Unknown error"
            appendLog("[error] \(text)")
            phase = .failed(message: text)
        case "ctrl":
            let on = message["on"] as? Bool ?? false
            ctrlActive = on
            hostView.bar.setControlActive(on)
        case "selectMode":
            updateSelectMode(message["on"] as? Bool ?? false)
        case "selection":
            updateHasSelection(message["has"] as? Bool ?? false)
        case "editMenu":
            // CSS px from the page's top left: points in the web view (the page is not zoomed).
            guard let x = (message["x"] as? NSNumber)?.doubleValue, let y = (message["y"] as? NSNumber)?.doubleValue else { return }
            if let has = message["hasSelection"] as? Bool { updateHasSelection(has) }
            webView.presentEditMenu(at: CGPoint(x: x, y: y))
        case "diskError":
            let text = message["message"] as? String ?? ""
            dataDiskNote = "Saving failed: \(text)"
            appendLog("[disk] \(text)")
        case "log":
            let line = message["line"] as? String ?? ""
            if line.contains("data disk") { dataDiskNote = line }
            appendLog(line)
        case "openURL":
            // Anything that is not a plain http(s) link is dropped without a word.
            if let raw = message["url"] as? String, let url = LinkPolicy.openableURL(raw) { openLink(url) }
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
        // Not how terminal links open: the page sends those as "openURL" (see
        // openLink). This only catches any other external navigation.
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

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Restart: the old page (and its guest RAM) is gone; boot the new one.
        if loadAfterBlank { load() }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        handleProcessKill(simulated: false)
    }
}

extension VMController {
    /// iOS killed the web content process, almost always for memory (jetsam).
    /// During boot: boot again right away one memory step lower (at most
    /// RecoveryPolicy.maxBootAttempts boots per launch). While running:
    /// restart once with the same memory, restoring the terminal's contents; a
    /// second kill within RecoveryPolicy.repeatWindow lowers memory one step
    /// and waits for the user. See RecoveryPolicy.
    func handleProcessKill(simulated: Bool, forceDuringBoot: Bool = false) {
        let duringBoot = forceDuringBoot || phase != .running
        network.reset()
        loadAfterBlank = false
        processKills += 1
        if duringBoot { bootKills += 1 }
        let used = allocatedMemoryMiB ?? bootMemoryMiB
        let when = duringBoot ? "while booting" : "while running"
        appendLog("[app] web content process terminated \(when)\(simulated ? " (simulated)" : "") with \(used.map { "\($0) MiB" } ?? "?") guest RAM, JIT \(bootJIT ? "on" : "off"); kills this launch: \(processKills) (\(bootKills) during boot)")
        log.error("web content process terminated \(when, privacy: .public), guest RAM \(used ?? -1) MiB")
        lastKillDescription = "\(duringBoot ? "During boot" : "While running") at \(used.map { "\($0) MiB" } ?? "?"), \(Self.timeStamp())"
        let usedText = used.map { "up to \($0) MiB of guest RAM" } ?? "its guest RAM"
        let device = Self.gib(physicalMemory)
        let canStepDown = nextBootMemoryMiB > MemoryPolicy.floor
        let decision = recovery.onKill(at: Date(), duringBoot: duringBoot, canStepDown: canStepDown)
        settings.memoryStepDown = recovery.stepDown
        let next = nextBootMemoryMiB
        let nextJIT = MemoryPolicy.jitEnabled(idiom: idiom, memoryMiB: next) ? "" : ", JIT off"
        switch decision {
        case let .autoRestart(steppedDown):
            if steppedDown {
                recoveryNote = "iOS stopped the virtual machine while it was booting, for memory (it had \(usedText), device memory \(device)). Unkernel booted it again with \(next) MiB\(nextJIT)."
                restoreNote = "— iOS stopped the machine while booting (out of memory, \(usedText)); booting again with \(next) MiB\(nextJIT) —"
            } else {
                recoveryNote = "iOS stopped Unkernel's virtual machine because it ran out of memory. It was using \(usedText) (device memory \(device)). Unkernel restarted it with the same memory; files saved in /data were kept."
                restoreNote = "— iOS stopped the machine (out of memory, \(usedText)); restarted it automatically \(Self.timeStamp()) —"
            }
            load()
        case let .showCard(steppedDown):
            let lowered = steppedDown ? "Unkernel will start it with \(next) MiB\(nextJIT) next time." : "It is already at the smallest memory size (\(next) MiB), so Unkernel stopped trying."
            let what = duringBoot
                ? "iOS stopped Unkernel's virtual machine while it was booting, because it ran out of memory. It had \(usedText) (device memory \(device)); this happened \(bootKills) time\(bootKills == 1 ? "" : "s") during boot."
                : "iOS stopped Unkernel's virtual machine because it ran out of memory. It was using \(usedText) (device memory \(device)), and it happened again within two minutes."
            recoveryNote = steppedDown ? "Memory lowered to \(next) MiB after iOS stopped the machine \(duringBoot ? "during boot" : "repeatedly")." : "Stopped at the smallest memory size."
            phase = .memoryStopped(message: "\(what) \(lowered) You can choose the memory size in Settings; closing other apps can help.")
            restoreNote = "— iOS stopped the machine (out of memory\(duringBoot ? ", during boot" : "")); started again with \(next) MiB —"
        }
    }

    #if DEBUG
    /// DEBUG -UKDebugRestartEvery SECONDS: press Restart that long after each boot (leak checks).
    private func scheduleDebugRestart() {
        let delay = UserDefaults.standard.double(forKey: "UKDebugRestartEvery")
        guard delay > 0 else { return }
        let loads = pageLoads
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, self.pageLoads == loads, self.phase == .running else { return }
            self.reboot()
        }
    }

    /// DEBUG -UKSimulateMemoryKill SECONDS: pretend iOS killed the web content
    /// process that many seconds after each boot (exercises recovery + backoff).
    private func scheduleSimulatedMemoryKill() {
        let delay = UserDefaults.standard.double(forKey: "UKSimulateMemoryKill")
        guard delay > 0 else { return }
        let loads = pageLoads
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, self.pageLoads == loads, self.phase == .running else { return }
            self.handleProcessKill(simulated: true, forceDuringBoot: Self.debugFlag("UKSimulateBootKill"))
        }
    }
    #endif

    static func gib(_ bytes: UInt64) -> String {
        String(format: "%.1f GB", Double(bytes) / Double(1 << 30))
    }

    private static func timeStamp() -> String {
        Date().formatted(date: .omitted, time: .shortened)
    }
}

// MARK: - Links

extension VMController: SFSafariViewControllerDelegate {
    /// A link tapped in the terminal (already checked by LinkPolicy): an in-app
    /// Safari sheet, so a sign-in code can be copied and pasted back after Done.
    fileprivate func openLink(_ url: URL) {
        // Host only: OAuth URLs carry state and code challenges.
        let host = url.host ?? "?"
        appendLog("[app] open link \(host)")
        log.notice("open link \(host, privacy: .public)")
        guard var top = hostView?.window?.rootViewController else {
            UIApplication.shared.open(url)
            return
        }
        while let presented = top.presentedViewController { top = presented }
        guard !(top is SFSafariViewController) else { return }
        hideKeyboard()
        let safari = SFSafariViewController(url: url)
        safari.dismissButtonStyle = .done
        safari.delegate = self
        top.present(safari, animated: true)
    }

    func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
        // Back to the terminal with the keyboard up, ready to paste.
        focusTerminal()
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
