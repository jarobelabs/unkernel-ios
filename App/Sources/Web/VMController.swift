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
        /// This WebKit reports no JSPI, so it cannot run unkernel. Defensive
        /// fallback only: the deployment target, iOS 27, ships JSPI.
        case unsupported(problems: [String])
        case failed(message: String)
        case halted(message: String)
        /// The web content process stopped repeatedly; waiting for the user.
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
    /// The distro this boot uses, or a message if its image is unavailable.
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
    /// Real boot progress: `running` is only kernel entry; readiness is a later signal.
    private(set) var bootPhase: GuestBootPhase = .compile
    private(set) var guestReady = false
    private(set) var lastHeartbeat: MemoryHeartbeat?
    private(set) var bootEstimatedPeak: MemoryPeak?
    private(set) var bootTouchedPeak: MemoryPeak?
    private(set) var probeRequested = false

    @ObservationIgnored private var recovery = RecoveryPolicy()
    @ObservationIgnored private var kernelStartedAt: Date?
    @ObservationIgnored private var guestReadyAt: Date?
    @ObservationIgnored private var lastMemoryWarningAt: Date?
    @ObservationIgnored private var appState = "active"
    @ObservationIgnored private var appStateChangedAt = Date()
    /// The last terminal snapshot from the page (xterm serialize format), kept to restore after a kill.
    @ObservationIgnored private var lastScreen: String?
    /// Set when the next load should restore `lastScreen` under this note.
    @ObservationIgnored private var restoreNote: String?
    private(set) var transitioning = false
    var operationError: String?
    @ObservationIgnored private var retiringNavigation: WKNavigation?
    @ObservationIgnored private var retirement: CheckedContinuation<Void, any Error>?
    @ObservationIgnored private var pageTerminated = false
    @ObservationIgnored private var userActivityMarkedGood = false
    @ObservationIgnored private var latestProbeResult: MemoryProbeResult?

    /// The guest's sockets (web/src/nativenet.ts ⇄ NativeNetwork).
    let network = NativeNetwork()
    /// The view the terminal and keyboard bar live in.
    @ObservationIgnored private(set) var hostView: TerminalHostView!

    @ObservationIgnored let settings: AppSettings
    /// The machines; the active one is the one this controller boots.
    @ObservationIgnored let machines: MachineStore
    @ObservationIgnored private(set) var webView: TerminalWebView!
    @ObservationIgnored private let log = Logger(subsystem: "dev.jarobe.unkernel", category: "vm")
    @ObservationIgnored private var schemeHandler: AppSchemeHandler!
    @ObservationIgnored private var started = false
    /// Guest-initiated reboots in the last minute, so a reboot loop ends halted.
    @ObservationIgnored private var recentReboots: [Date] = []

    static let messageHandlerName = "uk"

    init(settings: AppSettings, machines: MachineStore) {
        self.settings = settings
        self.machines = machines
        super.init()
        schemeHandler = AppSchemeHandler(root: AppSchemeHandler.bundledWebRoot)

        let host = TerminalHostView()
        host.bar.onKey = { [weak self] key in self?.send(key) }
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

        settings.pruneMemoryHistory(appBuild: Self.appBuild, osMajor: Self.osMajor)
        NotificationCenter.default.addObserver(self, selector: #selector(memoryWarning), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }

    private func attachPage(for machine: Machine) {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(schemeHandler, forURLScheme: AppSchemeHandler.scheme)
        // Persistent store: the data disk (/data) lives in the page's IndexedDB.
        config.websiteDataStore = machine.usesLegacyDataStore ? .default() : WKWebsiteDataStore(forIdentifier: machine.id)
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
        pageTerminated = false
        hostView.bar.pasteTarget = webView.pasteReceiver
        hostView.setWebView(webView)

    }

    // MARK: - Memory

    /// Physical memory of this device.
    var physicalMemory: UInt64 { ProcessInfo.processInfo.physicalMemory }

    var idiom: MemoryPolicy.Idiom { UIDevice.current.userInterfaceIdiom == .pad ? .pad : .phone }

    /// The automatic guest RAM for this device and the active machine's distro.
    var recommendedMemoryMiB: Int {
        let distro = machines.active?.distro ?? .default
        let key = memoryHistoryKey(distro: distro, jitEnabled: true)
        let history = settings.historyEntry(for: key, appBuild: Self.appBuild)
        return MemoryPolicy.recommendedMiB(
            physicalMemory: physicalMemory, idiom: idiom, distro: distro,
            lastGoodMiB: history?.lastGoodMiB, lastBadMiB: history?.lastBad?.mib
        )
    }

    /// What the next boot will use.
    var nextBootMemoryMiB: Int {
        MemoryPolicy.effectiveMiB(
            recommended: recommendedMemoryMiB, userChoice: settings.memoryChoice,
            recoveryMiB: settings.recoveryMiB
        )
    }

    /// Clears the temporary recovery ceiling after repeated memory kills.
    func resetMemoryRecovery() {
        recovery.reset()
        settings.recoveryMiB = nil
        if let machine = machines.active {
            settings.clearJITRecovery(deviceModel: Self.deviceModel, osMajor: Self.osMajor, distro: machine.distro)
        }
    }

    @objc private func memoryWarning() {
        memoryWarnings += 1
        lastMemoryWarningAt = Date()
        appendLog("[app] iOS memory warning #\(memoryWarnings) (guest RAM \(allocatedMemoryMiB.map { "\($0) MiB" } ?? "?"))")
        log.notice("memory warning")
        // Nothing drastic: make sure the data disk is flushed in case iOS escalates.
        flush()
    }

    /// The app process's memory plus this boot's guest configuration, for Sentry breadcrumbs
    /// and the `vm` context (numbers and fixed words only).
    var memoryContext: TelemetryPolicy.MemoryContext {
        TelemetryPolicy.MemoryContext(
            host: .current(),
            guestMiB: allocatedMemoryMiB ?? bootMemoryMiB ?? nextBootMemoryMiB,
            distro: (bootDistro ?? machines.active?.distro)?.rawValue,
            jitEnabled: bootJIT,
            bootPhase: bootPhase.rawValue,
            guestTouchedBytes: lastHeartbeat?.guestTouchedBytes,
            estimatedWebContentBytes: lastHeartbeat?.estimatedFootprintBytes
        )
    }

    private func memoryHistoryKey(distro: Distro, jitEnabled: Bool) -> MemoryHistoryKey {
        MemoryHistoryKey(deviceModel: Self.deviceModel, osMajor: Self.osMajor, distro: distro, jitEnabled: jitEnabled)
    }

    private var currentHistoryKey: MemoryHistoryKey? {
        bootDistro.map { memoryHistoryKey(distro: $0, jitEnabled: bootJIT) }
    }

    var currentLastGoodMiB: Int? {
        currentHistoryKey.flatMap { settings.historyEntry(for: $0, appBuild: Self.appBuild)?.lastGoodMiB }
    }

    var currentLastBadMiB: Int? {
        currentHistoryKey.flatMap { settings.historyEntry(for: $0, appBuild: Self.appBuild)?.lastBad?.mib }
    }

    var recoveryJITDisabled: Bool {
        guard let distro = machines.active?.distro else { return false }
        return settings.recoveryJITDisabledKeys.contains(settings.jitRecoveryKey(
            deviceModel: Self.deviceModel, osMajor: Self.osMajor, distro: distro
        ))
    }

    private static func savedScreenURL(for id: UUID) throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("terminal-snapshot-\(id.uuidString.lowercased()).txt")
    }

    private func restoreScreen(for machine: Machine?) {
        lastScreen = nil
        restoreNote = nil
        guard let machine else { return }
        do {
            let url = try Self.savedScreenURL(for: machine.id)
            if machine.usesLegacyDataStore {
                let legacy = url.deletingLastPathComponent().appendingPathComponent("terminal-snapshot.txt")
                if FileManager.default.fileExists(atPath: legacy.path), !FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.moveItem(at: legacy, to: url)
                }
            }
            let data = try Data(contentsOf: url)
            if data.count <= 1 << 20 { lastScreen = String(data: data, encoding: .utf8) }
            if lastScreen != nil { restoreNote = "— \(machine.name) started \(Self.timeStamp()) —" }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return
        } catch {
            operationError = "Could not restore the terminal. \(error.localizedDescription)"
        }
    }

    private func saveScreen(for id: UUID) {
        guard let screen = lastScreen else { return }
        do {
            try Data(screen.utf8).write(to: Self.savedScreenURL(for: id), options: .atomic)
        } catch {
            operationError = "Could not save the terminal. \(error.localizedDescription)"
        }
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
        if machines.pendingDeletions.isEmpty {
            restoreScreen(for: machines.active)
            load()
        } else {
            transition { try await self.finishPendingDeletions() }
        }
    }

    func reboot() {
        guard machines.active != nil else { return }
        recordUserStopIfActive()
        cancelProbe()
        bootKills = 0
        recovery.resetBootKills()
        transition {}
    }

    func measureMemoryLimit() {
        guard !transitioning, machines.active != nil else { return }
        probeRequested = true
        settings.beginProbe()
        transition {}
    }

    func updateAppState(_ state: String) {
        guard state != appState else { return }
        appState = ["active", "inactive", "background"].contains(state) ? state : "other"
        appStateChangedAt = Date()
    }

    func switchTo(_ id: UUID) {
        guard id != machines.activeID else { return }
        recordUserStopIfActive()
        cancelProbe()
        transition { try self.machines.setActive(id: id) }
    }

    func createMachine(name: String, distro: Distro) throws {
        guard !transitioning else { return }
        let wasEmpty = machines.active == nil
        try machines.create(name: name, distro: distro)
        if wasEmpty {
            started = true
            load()
        }
    }

    func deleteMachine(_ id: UUID) {
        recordUserStopIfActive()
        cancelProbe()
        transition {
            try self.machines.delete(id: id)
            try await self.finishPendingDeletions()
        }
    }

    func eraseDataDisk() {
        guard let machine = machines.active else { return }
        transition { try await self.clearStorage(for: machine) }
    }

    /// A deleted machine remains queued until disk and snapshot cleanup succeed.
    private func finishPendingDeletions() async throws {
        for machine in machines.pendingDeletions {
            try await clearStorage(for: machine)
            try machines.finishDeletion(id: machine.id)
        }
    }

    private func clearStorage(for machine: Machine) async throws {
        if machine.usesLegacyDataStore {
            let store = WKWebsiteDataStore.default()
            await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        } else if await WKWebsiteDataStore.allDataStoreIdentifiers.contains(machine.id) {
            try await WKWebsiteDataStore.remove(forIdentifier: machine.id)
        }
        let snapshot = try Self.savedScreenURL(for: machine.id)
        try removeSnapshot(at: snapshot)
        if machine.usesLegacyDataStore {
            try removeSnapshot(at: snapshot.deletingLastPathComponent().appendingPathComponent("terminal-snapshot.txt"))
        }
    }

    private func removeSnapshot(at url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        }
    }

    /// One operation owns shutdown, page retirement and the next boot.
    private func transition(recovering: Bool = false, _ update: @escaping () async throws -> Void) {
        guard !transitioning else { return }
        transitioning = true
        hostView.isUserInteractionEnabled = false
        phase = .starting
        let previous = machines.activeID
        Task {
            defer {
                transitioning = false
                hostView.isUserInteractionEnabled = true
            }
            do {
                try await releasePage(saving: previous)
            } catch {
                phase = .failed(message: "Could not release the previous terminal. \(error.localizedDescription)")
                return
            }
            do {
                try await update()
            } catch {
                operationError = "Could not update the machine. \(error.localizedDescription)"
            }
            if !recovering {
                restoreScreen(for: machines.active)
                recoveryNote = nil
                if previous != machines.activeID {
                    recentReboots = []
                    recovery = RecoveryPolicy()
                }
            }
            load()
        }
    }

    private func releasePage(saving id: UUID?) async throws {
        guard let page = webView else { return }
        if !pageTerminated {
            let screen = await callPage("return window.UK?.snapshot?.() ?? null") as? String
            if let screen, !screen.isEmpty { lastScreen = screen }
            if await callPage("return await window.UK?.shutdown?.()") as? Bool == false {
                operationError = "Could not flush saved data for \(machines.active?.name ?? "the outgoing machine")."
            }
        }
        if let id { saveScreen(for: id) }
        network.reset()
        if !pageTerminated {
            // Wait for this specific navigation before dropping the web view.
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                guard let navigation = page.loadHTMLString("<!doctype html><title>Restarting</title>", baseURL: nil) else {
                    continuation.resume(throwing: URLError(.cannotLoadFromNetwork))
                    return
                }
                retiringNavigation = navigation
                retirement = continuation
            }
        }
        page.configuration.userContentController.removeScriptMessageHandler(forName: Self.messageHandlerName)
        page.navigationDelegate = nil
        page.uiDelegate = nil
        hostView.bar.pasteTarget = nil
        hostView.setWebView(nil)
        webView = nil
    }

    private func completeRetirement(_ error: (any Error)? = nil) {
        let continuation = retirement
        retirement = nil
        retiringNavigation = nil
        if let error { continuation?.resume(throwing: error) }
        else { continuation?.resume() }
    }

    /// Flushes the data disk when the app leaves the foreground or receives a memory warning.
    func flush() {
        guard phase == .running, let page = webView else { return }
        Task { [weak page] in
            guard !transitioning, let page, page === webView else { return }
            if await callPage("return await window.UK?.sync?.()") as? Bool == false, page === webView {
                dataDiskNote = "Could not flush saved data."
            }
        }
    }

    func enterBackground() {
        flush()
        Task { await runPage("window.UK?.backgroundHeartbeat?.()") }
        guard !transitioning, let id = machines.activeID, let page = webView else { return }
        Task { [weak page] in
            guard !transitioning, page != nil, page === webView else { return }
            let screen = await callPage("return window.UK?.snapshot?.() ?? null") as? String
            guard !transitioning, page != nil, page === webView else { return }
            if let screen, !screen.isEmpty { lastScreen = screen }
            saveScreen(for: id)
        }
    }

    private func load() {
        guard let machine = machines.active else { return }
        bootDistro = nil
        bootImage = nil
        dataDiskNote = nil
        distroNote = nil
        let image = AppSchemeHandler.bundledWebRoot.appendingPathComponent(machine.distro.fileName)
        guard Self.forceTerminal || FileManager.default.fileExists(atPath: image.path) else {
            let message = "\(machine.name) uses \(machine.distro.displayName). The image \(machine.distro.fileName) is missing from this build."
            distroNote = message
            phase = .failed(message: message)
            return
        }
        attachPage(for: machine)
        bootDistro = machine.distro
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
        bootPhase = .compile
        guestReady = false
        kernelStartedAt = nil
        guestReadyAt = nil
        lastHeartbeat = nil
        bootEstimatedPeak = nil
        bootTouchedPeak = nil
        userActivityMarkedGood = false
        latestProbeResult = nil
        installConfigScript(for: machine)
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
    private func installConfigScript(for machine: Machine) {
        bootNetwork = settings.networkEnabled
        forcedTerminal = false
        let memory = nextBootMemoryMiB
        bootMemoryMiB = memory
        let jitKey = settings.jitRecoveryKey(deviceModel: Self.deviceModel, osMajor: Self.osMajor, distro: machine.distro)
        bootJIT = MemoryPolicy.jitEnabled(idiom: idiom, memoryMiB: memory)
            && !settings.recoveryJITDisabledKeys.contains(jitKey)
        allocatedMemoryMiB = nil
        memoryFailures = []
        appendLog("[app] boot \(machine.name): \(bootDistro?.rawValue ?? "?"), \(memory) MiB guest RAM (recommended \(recommendedMemoryMiB), device \(Self.gib(physicalMemory)), \(idiom == .pad ? "iPad" : "iPhone"), recovery ceiling \(settings.recoveryMiB.map(String.init) ?? "none"), JIT \(bootJIT ? "on" : "off"))")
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
            "zram": MemoryPolicy.zram(for: machine.distro),
            "jit": bootJIT,
            "restoreScreen": restore ?? NSNull(),
            "restoreNote": note ?? NSNull(),
            "debugAllocMiB": debugAlloc,
            "debugCompileKernel": debugCompile,
            "distro": machine.distro.rawValue,
            "network": settings.networkEnabled,
            "forceTerminal": Self.forceTerminal,
            "memoryProbe": probeRequested,
            "memoryProbePass": nextProbePass.rawValue,
        ]
        let json = (try? JSONSerialization.data(withJSONObject: config)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(source: "window.UK_CONFIG = \(json);", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        if !probeRequested {
            Analytics.send(.vmBootStarted, properties: [
                "memory_mib": memory, "jit_enabled": bootJIT, "distro": machine.distro.rawValue,
                "device_ram_gb": Int((Double(physicalMemory) / Double(1 << 30)).rounded()),
            ])
        }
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
        webView?.endEditing(true)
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
        webView?.callAsyncJavaScript(body, arguments: args, in: nil, in: .page, completionHandler: nil)
    }

    private func runPage(_ body: String, arguments: [String: any Sendable] = [:]) async {
        _ = await callPage(body, arguments: arguments)
    }

    @discardableResult
    private func callPage(_ body: String, arguments: [String: any Sendable] = [:]) async -> Any? {
        do {
            return try await webView?.callAsyncJavaScript(body, arguments: arguments.mapValues { $0 as Any }, in: nil, contentWorld: .page)
        } catch {
            log.debug("page call failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    fileprivate func receive(_ body: Any, from page: WKWebView?) {
        guard let page, page === webView, !pageTerminated else { return }
        guard let message = body as? [String: Any], let type = message["type"] as? String else { return }
        guard !transitioning || type == "net" || type == "diskError" else { return }
        switch type {
        case "net":
            network.handle(message)
        case "loaded":
            phase = .booting(detail: "Starting", progress: nil)
        case "stage":
            let detail = message["detail"] as? String ?? "Booting"
            let progress = message["progress"] as? Double
            switch message["stage"] as? String {
            case "compile": bootPhase = max(bootPhase, .compile)
            case "memory": bootPhase = max(bootPhase, .memory)
            case "start", "instantiate": bootPhase = max(bootPhase, .start)
            default: break
            }
            if case .unsupported = phase { return }
            phase = .booting(detail: detail, progress: progress)
        case "bootPhase":
            if let raw = message["phase"] as? String, let reached = GuestBootPhase(rawValue: raw) {
                bootPhase = max(bootPhase, reached)
            }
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
            kernelStartedAt = Date()
            bootPhase = max(bootPhase, .kernel)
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
        case "guestReady":
            guard !guestReady else { return }
            guestReady = true
            guestReadyAt = Date()
            bootPhase = .ready
            bootKills = 0
            recovery.resetBootKills()
            if let distro = bootDistro {
                settings.clearJITRecovery(deviceModel: Self.deviceModel, osMajor: Self.osMajor, distro: distro)
            }
            let bootMS = (message["ms"] as? NSNumber)?.intValue ?? bootMilliseconds ?? 0
            appendLog("[app] guest ready after \(bootMS) ms (\(message["reason"] as? String ?? "signal"))")
            if let distro = bootDistro {
                Analytics.send(.vmBootCompleted, properties: [
                    "memory_mib": allocatedMemoryMiB ?? bootMemoryMiB ?? 0,
                    "jit_enabled": bootJIT, "distro": distro.rawValue,
                    "device_ram_gb": Int((Double(physicalMemory) / Double(1 << 30)).rounded()),
                    "boot_ms": bootMS,
                ])
            }
            scheduleLastGood()
        case "userActivity":
            guard !userActivityMarkedGood, phase == .running, let ready = guestReadyAt,
                  Date().timeIntervalSince(ready) >= RecoveryPolicy.minimumUserActivityRun else { return }
            userActivityMarkedGood = true
            markCurrentMemoryGood()
        case "exited":
            let kind = message["kind"] as? String
            let code = message["code"] as? Int
            appendLog("[app] exited kind=\(kind ?? "-") code=\(code.map(String.init) ?? "-")")
            let classification = TerminationClassifier.guestExitClassification(kind: kind).rawValue
            let rebooted = TerminationClassifier.guestExitIsReboot(kind: kind, code: code)
            if rebooted, allowGuestReboot() {
                recordVMStopped(reason: "guest_exit", classification: classification)
                transition {}
            } else {
                recordVMStopped(reason: "guest_exit", classification: classification)
                phase = .halted(message: rebooted ? "The machine rebooted too often and was stopped." : "The machine has powered off.")
            }
        case "memory":
            allocatedMemoryMiB = (message["mib"] as? NSNumber)?.intValue
            memoryFailures = message["failures"] as? [String] ?? []
            memoryMiB = allocatedMemoryMiB
            appendLog("[app] guest RAM allocated: \(allocatedMemoryMiB.map { "\($0) MiB" } ?? "?") of \((message["requestedMiB"] as? NSNumber)?.intValue ?? 0) requested\(memoryFailures.isEmpty ? "" : "; failed: " + memoryFailures.joined(separator: "; "))")
        case "screen":
            if let data = message["data"] as? String, !data.isEmpty { lastScreen = data }
        case "mem":
            if let heartbeat = Self.heartbeat(from: message) {
                lastHeartbeat = heartbeat
                updatePeaks(heartbeat)
                // UNKERNEL-IOS-4: keep the app process's footprint current in the Sentry scope,
                // so a watchdog kill reports the last values (at most one heartbeat old).
                Telemetry.updateMemoryContext(memoryContext)
            }
        case "probeProgress":
            guard let raw = message["pass"] as? String, let pass = MemoryProbeResult.Pass(rawValue: raw),
                  let reached = (message["reachedMiB"] as? NSNumber)?.intValue else { return }
            settings.persistProbeProgress(pass: pass, reachedMiB: reached)
        case "probeFinished":
            guard let result = MemoryProbeResult.parse(message) else { return }
            latestProbeResult = result
            settings.finishProbe(result)
            Analytics.send(.memoryProbeFinished, properties: ["reached_mib": result.reachedMiB, "survived": result.survived])
        case "probeEnded":
            guard probeRequested, let result = latestProbeResult else { return }
            if result.pass == .idle, result.survived {
                transition(recovering: true) {}
            } else {
                probeRequested = false
                phase = .halted(message: result.survived
                    ? "Memory probe finished. Idle and terminal-flood results are in Diagnostics."
                    : "Memory probe ended at \(result.reachedMiB) MiB during the \(result.pass.rawValue) pass.")
            }
        case "error":
            let text = message["message"] as? String ?? "Unknown error"
            appendLog("[error] \(text)")
            recordVMStopped(reason: "error", classification: "unexpected")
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
            operationError = dataDiskNote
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
        logLines.append(String(line.prefix(500)))
        if logLines.count > 400 { logLines.removeFirst(logLines.count - 400) }
    }

    private func scheduleLastGood() {
        let loads = pageLoads
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(RecoveryPolicy.stableRun))
            guard let self, self.pageLoads == loads, self.guestReady, self.phase == .running else { return }
            self.markCurrentMemoryGood()
        }
    }

    private func markCurrentMemoryGood() {
        guard guestReady, let key = currentHistoryKey, let mib = allocatedMemoryMiB ?? bootMemoryMiB else { return }
        settings.markMemoryGood(mib, for: key)
    }

    private var nextProbePass: MemoryProbeResult.Pass {
        settings.probeProgress.nextPass
    }

    private func cancelProbe() {
        guard probeRequested else { return }
        if let result = settings.probeProgress.interruptedResult {
            settings.finishProbe(result)
            Analytics.send(.memoryProbeFinished, properties: ["reached_mib": result.reachedMiB, "survived": false])
        }
        probeRequested = false
        latestProbeResult = nil
    }

    private func recordUserStopIfActive() {
        guard webView != nil, bootDistro != nil else { return }
        switch phase {
        case .starting, .booting, .running:
            recordVMStopped(reason: "user_stop", classification: "user")
        case .unsupported, .failed, .halted, .memoryStopped:
            break
        }
    }

    private func updatePeaks(_ heartbeat: MemoryHeartbeat) {
        let mib = allocatedMemoryMiB ?? bootMemoryMiB ?? 0
        if heartbeat.estimatedFootprintBytes > (bootEstimatedPeak?.bytes ?? 0) {
            bootEstimatedPeak = MemoryPeak(bytes: heartbeat.estimatedFootprintBytes, memoryMiB: mib)
        }
        if heartbeat.guestTouchedBytes > (bootTouchedPeak?.bytes ?? 0) {
            bootTouchedPeak = MemoryPeak(bytes: heartbeat.guestTouchedBytes, memoryMiB: mib)
        }
        if heartbeat.estimatedFootprintBytes > (settings.allTimeEstimatedPeak?.bytes ?? 0) {
            settings.allTimeEstimatedPeak = MemoryPeak(bytes: heartbeat.estimatedFootprintBytes, memoryMiB: mib)
        }
        if heartbeat.guestTouchedBytes > (settings.allTimeTouchedPeak?.bytes ?? 0) {
            settings.allTimeTouchedPeak = MemoryPeak(bytes: heartbeat.guestTouchedBytes, memoryMiB: mib)
        }
    }

    private static func heartbeat(from message: [String: Any]) -> MemoryHeartbeat? {
        func i64(_ value: Any?) -> Int64 { (value as? NSNumber)?.int64Value ?? 0 }
        func int(_ value: Any?) -> Int { (value as? NSNumber)?.intValue ?? 0 }
        guard let raw = message["phase"] as? String, let phase = GuestBootPhase(rawValue: raw) else { return nil }
        let jit = message["jit"] as? [String: Any] ?? [:]
        let image = message["image"] as? [String: Any] ?? [:]
        let terminal = message["terminal"] as? [String: Any] ?? [:]
        let performance = message["performance"] as? [String: Any]
        return MemoryHeartbeat(
            date: Date(), wasmBytes: i64(message["wasmBytes"]), guestTouchedBytes: i64(message["guestTouchedBytes"]),
            estimatedFootprintBytes: i64(message["estimatedFootprintBytes"]),
            jitLive: int(jit["live"]), jitMaxLive: int(jit["maxLive"]), jitRetained: int(jit["retained"]),
            jitBytes: i64(jit["bytes"]), jitFailed: int(jit["failed"]), jitRefused: int(jit["refused"]),
            imageChunks: int(image["chunks"]), imageCacheBytes: i64(image["bytes"]),
            xtermPendingBytes: i64(terminal["pendingBytes"]), scrollbackRows: int(terminal["scrollbackRows"]),
            snapshotBytes: i64(terminal["snapshotBytes"]), performanceUsedBytes: performance.map { i64($0["usedBytes"]) },
            performanceTotalBytes: performance.map { i64($0["totalBytes"]) }, phase: phase
        )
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
        guard webView === self.webView, let url = navigationAction.request.url else { return .cancel }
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
        guard webView === self.webView else { return }
        if let retiringNavigation, navigation === retiringNavigation {
            completeRetirement(error)
        } else if !transitioning {
            phase = .failed(message: error.localizedDescription)
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        self.webView(webView, didFail: navigation, withError: error)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView, let retiringNavigation, navigation === retiringNavigation else { return }
        completeRetirement()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        pageTerminated = true
        if transitioning { completeRetirement() }
        else { handleProcessKill(simulated: false) }
    }
}

extension VMController {
    /// Public WebKit APIs do not expose a termination reason. Classify from
    /// memory warnings and the page's numeric proxy, defaulting to unexpected.
    func handleProcessKill(
        simulated: Bool,
        forceDuringBoot: Bool = false,
        simulatedMemoryEvidence: Bool = false
    ) {
        guard !transitioning, webView != nil else { return }
        let now = Date()
        let duringBoot = forceDuringBoot || TerminationClassifier.duringBoot(guestReady: guestReady)
        network.reset()
        processKills += 1
        if duringBoot { bootKills += 1 }
        let used = allocatedMemoryMiB ?? bootMemoryMiB ?? nextBootMemoryMiB
        if probeRequested {
            let result = settings.probeProgress.interruptedResult
                ?? MemoryProbeResult(pass: settings.probeProgress.pass, reachedMiB: settings.probeProgress.reachedMiB, survived: false)
            let record = TerminationRecord(
                date: now, classification: .memory, phase: bootPhase, memoryMiB: result.reachedMiB,
                jitEnabled: false, secondsSinceKernelStart: nil, secondsSinceReady: nil, appState: appState,
                secondsSinceAppStateChange: max(0, Int(now.timeIntervalSince(appStateChangedAt))),
                thermalState: Self.thermalState,
                memoryWarningInLast60Seconds: lastMemoryWarningAt.map { now.timeIntervalSince($0) <= 60 } ?? false,
                appAvailableMemoryBytes: Int64(os_proc_available_memory()), heartbeat: lastHeartbeat
            )
            settings.appendTermination(record)
            Telemetry.recordWebContentTermination(record)
            settings.finishProbe(result)
            probeRequested = false
            Analytics.send(.memoryProbeFinished, properties: ["reached_mib": result.reachedMiB, "survived": false])
            phase = .memoryStopped(message: "Probe reached \(result.reachedMiB) MiB touched during the \(result.pass.rawValue) pass before iOS stopped it.")
            return
        }

        let recentWarning = lastMemoryWarningAt.map { now.timeIntervalSince($0) <= 60 } ?? false
        let ceiling = MemoryPolicy.ceilingEstimateBytes(physicalMemory: physicalMemory, idiom: idiom)
        let evidenceClassification = TerminationClassifier.classify(
            memoryWarningInLast60Seconds: recentWarning, heartbeat: lastHeartbeat,
            ceilingBytes: ceiling, probeFailure: simulatedMemoryEvidence
        )
        let sinceKernel = kernelStartedAt.map { max(0, Int(now.timeIntervalSince($0))) }
        let sinceReady = guestReadyAt.map { max(0, Int(now.timeIntervalSince($0))) }
        let knownGood = currentHistoryKey.flatMap {
            settings.historyEntry(for: $0, now: now, appBuild: Self.appBuild)?.lastGoodMiB
        }
        let safeDefault = MemoryPolicy.recommendedMiB(
            physicalMemory: physicalMemory, idiom: idiom, distro: bootDistro ?? .default
        )
        let decision = recovery.onTermination(
            at: now, classification: evidenceClassification, duringBoot: duringBoot, currentMiB: used,
            jitEnabled: bootJIT, safeDefaultMiB: safeDefault, lastGoodMiB: knownGood,
            secondsSinceReady: sinceReady.map(TimeInterval.init), mayDisableJIT: appState != "background"
        )
        // A second unexpected stop at the same size within ten minutes is the
        // one policy-based escalation allowed without direct memory evidence.
        let classification = recovery.effectiveClassification ?? evidenceClassification
        let record = TerminationRecord(
            date: now, classification: classification, phase: bootPhase, memoryMiB: used, jitEnabled: bootJIT,
            secondsSinceKernelStart: sinceKernel, secondsSinceReady: sinceReady, appState: appState,
            secondsSinceAppStateChange: max(0, Int(now.timeIntervalSince(appStateChangedAt))),
            thermalState: Self.thermalState, memoryWarningInLast60Seconds: recentWarning,
            appAvailableMemoryBytes: Int64(os_proc_available_memory()), heartbeat: lastHeartbeat
        )
        settings.appendTermination(record)
        Telemetry.recordWebContentTermination(record)
        recordVMStopped(reason: "web_process_terminated", classification: classification.rawValue)
        if classification == .memory, let key = currentHistoryKey {
            settings.markMemoryBad(used, for: key, now: now, appBuild: Self.appBuild)
        }

        let when = duringBoot ? "while booting" : "while running"
        appendLog("[app] web content process terminated \(when)\(simulated ? " (simulated)" : ""): \(classification.rawValue), phase \(bootPhase.rawValue), guest RAM set to \(used) MiB, estimated peak \(Self.mb(lastHeartbeat?.estimatedFootprintBytes)) MB, JIT \(bootJIT ? "on" : "off")")
        log.error("web content process terminated \(when, privacy: .public), classification \(classification.rawValue, privacy: .public), phase \(self.bootPhase.rawValue, privacy: .public)")
        lastKillDescription = "\(classification == .memory ? "Memory-likely" : "Unexpected") \(when), phase \(bootPhase.rawValue), \(Self.timeStamp())"

        switch decision {
        case let .restart(next, jitEnabled, steppedDown, reason):
            settings.recoveryMiB = next
            if let distro = bootDistro {
                let jitKey = settings.jitRecoveryKey(deviceModel: Self.deviceModel, osMajor: Self.osMajor, distro: distro)
                if jitEnabled { settings.recoveryJITDisabledKeys.remove(jitKey) }
                else { settings.recoveryJITDisabledKeys.insert(jitKey) }
            }
            if steppedDown {
                Analytics.send(.vmMemorySteppedDown, properties: [
                    "from_mib": used, "to_mib": next, "reason": reason?.rawValue ?? "memory_evidence",
                ])
            }
            let estimate = Self.mb(lastHeartbeat?.estimatedFootprintBytes)
            recoveryNote = classification == .unexpected
                ? "The machine stopped unexpectedly. Unkernel kept \(used) MiB\(jitEnabled ? "." : " and turned the JIT off for one boot.")"
                : "Memory evidence was present. Guest RAM changed from \(used) to \(next) MiB (estimated page peak \(estimate) MB)."
            restoreNote = classification == .unexpected
                ? "— machine stopped unexpectedly; restarting at \(next) MiB with JIT \(jitEnabled ? "unchanged" : "off") —"
                : "— machine stopped with memory evidence; restarting at \(next) MiB —"
            transition(recovering: true) {}
        case let .stop(memoryMiB, finalClassification):
            settings.recoveryMiB = memoryMiB
            if memoryMiB < used {
                Analytics.send(.vmMemorySteppedDown, properties: [
                    "from_mib": used, "to_mib": memoryMiB, "reason": RecoveryPolicy.StepReason.bootFailure.rawValue,
                ])
            }
            let estimate = Self.mb(lastHeartbeat?.estimatedFootprintBytes)
            recoveryNote = finalClassification == .memory
                ? "Stopped with memory evidence. The next Restart will use at most \(memoryMiB) MiB."
                : "Stopped unexpectedly. The next Restart will use at most \(memoryMiB) MiB."
            phase = .memoryStopped(message: finalClassification == .memory
                ? "The machine stopped with memory evidence. The next Restart will use at most \(memoryMiB) MiB; the page's estimated peak memory was \(estimate) MB (estimate)."
                : "The machine stopped unexpectedly. The next Restart will use at most \(memoryMiB) MiB; the page's estimated peak memory was \(estimate) MB (estimate). No public iOS API reports the WebContent termination reason.")
        }
    }

    private func recordVMStopped(reason: String, classification: String) {
        Analytics.send(.vmStopped, properties: AnalyticsPolicy.vmStoppedProperties(
            reason: reason, classification: classification, phase: bootPhase.rawValue,
            memoryMiB: allocatedMemoryMiB ?? bootMemoryMiB ?? 0, jitEnabled: bootJIT,
            secondsSinceReady: guestReadyAt.map { max(0, Int(Date().timeIntervalSince($0))) }
        ))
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
            self.handleProcessKill(
                simulated: true, forceDuringBoot: Self.debugFlag("UKSimulateBootKill"),
                simulatedMemoryEvidence: !Self.debugFlag("UKSimulateUnexpectedKill")
            )
        }
    }
    #endif

    static func gib(_ bytes: UInt64) -> String {
        String(format: "%.1f GB", Double(bytes) / Double(1 << 30))
    }

    static func mb(_ bytes: Int64?) -> Int { Int((Double(bytes ?? 0) / 1_000_000).rounded()) }

    private static var deviceModel: String { FeedbackContext.machineIdentifier() }
    private static var osMajor: String { UIDevice.current.systemVersion.split(separator: ".").first.map(String.init) ?? "0" }
    private static var appBuild: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0" }
    private static var thermalState: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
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
        target?.receive(message.body, from: message.webView)
    }
}
