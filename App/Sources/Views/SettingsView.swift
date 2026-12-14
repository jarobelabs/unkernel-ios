// SPDX-License-Identifier: GPL-2.0-or-later

import SwiftUI

struct SettingsView: View {
    @Environment(VMController.self) private var vm
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var confirmErase = false
    private let info = BuildInfo.load(from: AppSchemeHandler.bundledWebRoot)

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section("Terminal") {
                    Stepper(value: $settings.fontSize, in: AppSettings.fontSizeRange) {
                        LabeledContent("Text Size", value: "\(settings.fontSize) pt")
                    }
                    .onChange(of: settings.fontSize) { _, _ in vm.applyFontSize() }
                }

                Section {
                    if let machine = vm.machines.active {
                        LabeledContent(machine.name, value: machine.distro.displayName)
                    }
                    if let image = vm.bootImage {
                        LabeledContent("Running Image", value: image)
                    }
                    if let note = vm.distroNote {
                        Text(note).font(.footnote).foregroundStyle(.orange)
                    }
                } header: {
                    Text("Distribution")
                } footer: {
                    Text("A machine keeps the distribution it was created with. To use another, create a new machine in Machines.")
                }

                Section {
                    Toggle("Network", isOn: $settings.networkEnabled)
                        .accessibilityIdentifier("network-toggle")
                    LabeledContent("This Boot", value: vm.bootNetwork ? "On" : "Off (offline)")
                    if vm.bootNetwork {
                        let stats = vm.network.stats
                        LabeledContent("Connections", value: "\(stats.active) open · \(stats.opened) total · \(stats.failed) failed")
                        LabeledContent("Traffic", value: "↓ \(Self.bytes(stats.bytesIn)) · ↑ \(Self.bytes(stats.bytesOut))")
                        LabeledContent("DNS Lookups", value: "\(stats.lookups)")
                    }
                } header: {
                    Text("Network")
                } footer: {
                    Text("Real internet access from the guest via this device's connection. Packages you install run inside the virtual machine. Applies at the next restart; turn it off to keep the machine offline.")
                }

                Section {
                    Picker("Memory", selection: memoryChoice) {
                        Text("Auto (recommended: \(String(vm.recommendedMemoryMiB)) MiB)").tag(0)
                        ForEach(MemoryPolicy.options, id: \.self) { mib in
                            Text(memoryOptionLabel(mib)).tag(mib)
                        }
                    }
                    .accessibilityIdentifier("memory-picker")
                    LabeledContent("Next Boot", value: "\(String(vm.nextBootMemoryMiB)) MiB")
                    if settings.recoveryMiB != nil || vm.recoveryJITDisabled {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(settings.recoveryMiB != nil
                                 ? "Limited to \(settings.recoveryMiB!) MiB after a stop."
                                 : "JIT was turned off after an unexpected stop; guest RAM was not lowered.")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                            Button("Use the Chosen Size Again") { vm.resetMemoryRecovery() }
                                .font(.footnote)
                            if let good = vm.currentLastGoodMiB {
                                Text("Last worked on this device: \(good) MiB")
                                    .font(.footnote)
                            }
                        }
                    }
                    if let note = vm.recoveryNote {
                        Text(note).font(.footnote).foregroundStyle(.secondary)
                    }
                    LabeledContent("CPUs", value: "1")
                } header: {
                    Text("Memory")
                } footer: {
                    Text("Guest RAM for the virtual machine, applied at the next restart. Linux uses free RAM as cache, so the machine grows toward this size; more memory can make iOS stop the machine, especially on iPad. The machine runs on one CPU: several CPUs need a cross-origin isolated page, which WKWebView doesn't give pages served by an app.")
                }

                Section {
                    LabeledContent("Kernel", value: "unkernel \(info.unkernel)")
                    Toggle("Keep Changes in /data", isOn: $settings.persistData)
                    if let note = vm.dataDiskNote {
                        Text(note).font(.footnote).foregroundStyle(.secondary)
                    }
                    Button("Erase Saved Data…", role: .destructive) { confirmErase = true }
                        .disabled(vm.machines.active == nil || vm.transitioning)
                } header: {
                    Text("Machine")
                } footer: {
                    Text("With Keep Changes on, the root file system's changes and /data are saved in the app's storage and survive restarts; the setting applies at the next restart.")
                }

                Section("Diagnostics") {
                    if vm.environment.isEmpty {
                        Text("Not reported yet").foregroundStyle(.secondary)
                    } else {
                        ForEach(diagnosticRows, id: \.0) { key, value in
                            LabeledContent(key, value: value)
                                .font(.footnote)
                        }
                    }
                    if let ms = vm.bootMilliseconds {
                        LabeledContent("Boot Time", value: "\(ms) ms")
                    }
                    LabeledContent("Device Memory", value: VMController.gib(vm.physicalMemory))
                    LabeledContent("Guest RAM", value: memoryLine)
                    LabeledContent("Memory Warnings / Stops", value: "\(vm.memoryWarnings) / \(vm.processKills) (\(vm.bootKills) during boot)")
                    if let last = vm.lastKillDescription {
                        LabeledContent("Last Stop", value: last)
                    }
                    LabeledContent("JIT", value: vm.bootJIT ? "On" : "Off (saves memory)")
                    LabeledContent("Boot Phase", value: vm.bootPhase.rawValue)
                    LabeledContent("Guest Ready", value: vm.guestReady ? "Yes" : "No")
                    LabeledContent("Estimated Footprint", value: peakLine(vm.bootEstimatedPeak))
                    LabeledContent("Guest Touched", value: peakLine(vm.bootTouchedPeak))
                    LabeledContent("All-time Estimated Peak", value: peakLine(settings.allTimeEstimatedPeak))
                    LabeledContent("All-time Guest Touched", value: peakLine(settings.allTimeTouchedPeak))
                    Text("Estimate = 120 MB baseline + guest touched high-water + 2 × JIT module bytes.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let good = vm.currentLastGoodMiB { LabeledContent("Last Good", value: "\(good) MiB") }
                    if let bad = vm.currentLastBadMiB { LabeledContent("Last Bad (memory)", value: "\(bad) MiB") }
                    ForEach(settings.terminationRecords.suffix(5).reversed()) { record in
                        LabeledContent(record.date.formatted(date: .abbreviated, time: .shortened),
                                       value: "\(record.classification.rawValue), \(record.phase.rawValue), \(record.memoryMiB) MiB")
                            .font(.footnote)
                    }
                    if let interrupted = settings.probeProgress.interruptedResult {
                        Text("Probe reached \(interrupted.reachedMiB) MiB touched during the \(interrupted.pass.rawValue) pass before iOS stopped it.")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                    ForEach(settings.probeProgress.results, id: \.pass) { result in
                        LabeledContent("Probe \(result.pass.rawValue.capitalized)",
                                       value: result.survived ? "Survived \(result.reachedMiB) MiB" : "Reached \(result.reachedMiB) MiB before stop")
                    }
                    if let reached = settings.probeProgress.results.map(\.reachedMiB).filter({ $0 > 0 }).min() {
                        LabeledContent("Probe Recommendation",
                                       value: "\(MemoryPolicy.probeRecommendation(reachedMiB: reached)) MiB or less")
                    }
                    Button("Measure memory limit…") { vm.measureMemoryLimit() }
                        .disabled(vm.transitioning || settings.probeProgress.running)
                    LabeledContent("Page Loads", value: "\(vm.pageLoads)")
                    NavigationLink("Log") { LogView() }
                }

                Section {
                    Toggle("Share Crash Reports", isOn: $settings.shareCrashReports)
                        .accessibilityIdentifier("crash-reports-toggle")
                        .disabled(!Telemetry.isEnabled)
                    Toggle("Share anonymous usage events", isOn: $settings.shareUsageEvents)
                        .accessibilityIdentifier("usage-events-toggle")
                    Link(destination: URL(string: "https://unkernel.jarobe.dev/privacy")!) {
                        Label("Privacy Policy", systemImage: "hand.raised")
                    }
                } header: {
                    Text("Privacy")
                } footer: {
                    Text("Usage events contain no identifiers, no IP address, and no terminal content. Crash reports apply at the next launch; shake to write a bug report and choose whether to send it.")
                }

                Section("About") {
                    NavigationLink("Acknowledgements") { AcknowledgementsView(info: info) }
                    Link(destination: AppLinks.privacyPolicy) {
                        Label("Privacy Policy", systemImage: "hand.raised")
                    }
                    .accessibilityIdentifier("about-privacy")
                    Link(destination: AppLinks.support) {
                        Label("Support", systemImage: "questionmark.circle")
                    }
                    .accessibilityIdentifier("about-support")
                    Link(destination: AppLinks.appSource) {
                        Label("App Source Code", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                    .accessibilityIdentifier("about-app-source")
                    Link(destination: URL(string: info.unkernelSource)!) {
                        Label("Kernel Source Code", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                    Link(destination: AppLinks.unkernelProject) {
                        Label("unkernel project", systemImage: "safari")
                    }
                    .accessibilityIdentifier("about-unkernel-project")
                    LabeledContent("Version", value: appVersion)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Erase saved data?", isPresented: $confirmErase, titleVisibility: .visible) {
                Button("Erase and Restart", role: .destructive) {
                    vm.eraseDataDisk()
                    dismiss()
                }
            } message: {
                Text("Files in /data and every change to the file system are deleted, and the machine restarts fresh.")
            }
        }
    }

    /// The environment facts worth showing, in a fixed order.
    private var diagnosticRows: [(String, String)] {
        var env = Dictionary(vm.environment.map { ($0.key, $0.value) }, uniquingKeysWith: { a, _ in a })
        if let coarse = env["pointerCoarse"] {
            env["pointers"] = "\(coarse) / \(env["pointerFine"] ?? "?") / \(env["anyPointerFine"] ?? "?")"
        }
        let wanted: [(String, String)] = [
            ("JSPI (WebAssembly.Suspending)", "WebAssemblySuspending"),
            ("Secure Context", "isSecureContext"),
            ("Cross-Origin Isolated", "crossOriginIsolated"),
            ("SharedArrayBuffer", "SharedArrayBuffer"),
            ("Web Workers", "worker"),
            ("IndexedDB", "indexedDB"),
            ("Range Requests", "range"),
            ("Storage", "storage"),
            ("SDK's Own Memory Guess (unused)", "sdkAutoMemory"),
            ("SDK Sees a Mobile Device", "sdkIsMobile"),
            ("Pointer coarse / fine / any-fine", "pointers"),
            ("User Agent", "userAgent"),
        ]
        return wanted.compactMap { label, key in env[key].map { (label, $0) } }
    }

    private var memoryChoice: Binding<Int> {
        Binding(
            get: { settings.memoryChoice ?? 0 },
            set: { settings.memoryChoice = $0 == 0 ? nil : $0 }
        )
    }

    private var memoryLine: String {
        let requested = vm.bootMemoryMiB.map { "\($0) MiB requested" } ?? "not booted"
        let allocated = vm.allocatedMemoryMiB.map { ", \($0) MiB allocated" } ?? ""
        return requested + allocated
    }

    private func memoryOptionLabel(_ mib: Int) -> String {
        let stoppedAt = [vm.currentLastBadMiB, settings.probeProgress.failedBoundaryMiB].compactMap { $0 }.min()
        if let stoppedAt, mib > stoppedAt { return "\(mib) MiB — stopped before on this device" }
        if mib >= 1536 { return "\(mib) MiB — may be stopped by iOS" }
        return "\(mib) MiB"
    }

    private func peakLine(_ peak: MemoryPeak?) -> String {
        guard let peak else { return "Not measured" }
        return "\(VMController.mb(peak.bytes)) MB at \(peak.memoryMiB) MiB"
    }

    static func bytes(_ n: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .binary)
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(version) (\(build))"
    }
}

struct LogView: View {
    @Environment(VMController.self) private var vm

    var body: some View {
        ScrollView {
            Text(vm.logLines.joined(separator: "\n"))
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("Log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    UIPasteboard.general.string = vm.logLines.joined(separator: "\n")
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
            }
        }
    }
}
