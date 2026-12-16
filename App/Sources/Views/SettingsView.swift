// SPDX-License-Identifier: GPL-2.0-or-later

import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(VMController.self) private var vm
    @Environment(AppSettings.self) private var settings
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @State private var confirmErase = false
    @ObservedObject private var usb = USBSerialManager.shared
    private let info = BuildInfo.load(from: AppSchemeHandler.bundledWebRoot)

    private var usbStatus: String {
        switch usb.status {
        case .unsupported: "Unavailable"
        case .activationUnknown: "Check Settings › Unkernel › Drivers"
        case .driverDisabled: "Driver disabled"
        case .ready: "Ready"
        case .attached(let ports): "\(ports.count) attached"
        }
    }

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
                    Picker("Linux Distribution", selection: $settings.distro) {
                        ForEach(Distro.allCases) { distro in
                            Text(distro == .default ? "\(distro.displayName) (default)" : distro.displayName)
                                .tag(distro)
                        }
                    }
                    .accessibilityIdentifier("distro-picker")
                    if let running = vm.bootDistro {
                        LabeledContent("Running", value: vm.bootImage.map { "\(running.displayName) · \($0)" } ?? running.displayName)
                    }
                    if let note = vm.distroNote {
                        Text(note).font(.footnote).foregroundStyle(.orange)
                    }
                } header: {
                    Text("Distribution")
                } footer: {
                    Text("Applies at the next restart. Each distribution keeps its own changes on the persistent disk (/data/distros/<name>/), so switching back finds them again.")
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
                            Text("\(String(mib)) MiB").tag(mib)
                        }
                    }
                    .accessibilityIdentifier("memory-picker")
                    LabeledContent("Next Boot", value: "\(String(vm.nextBootMemoryMiB)) MiB")
                    if settings.memoryStepDown > 0 {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Lowered \(settings.memoryStepDown) step\(settings.memoryStepDown == 1 ? "" : "s") after iOS stopped the machine for memory.")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                            Button("Use the Chosen Size Again") { vm.resetMemoryStepDown() }
                                .font(.footnote)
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
                    Button("Erase Saved Data…", role: .destructive) { confirmErase = true }
                } header: {
                    Text("Machine")
                } footer: {
                    Text("With Keep Changes on, the root file system's changes and /data are saved in the app's storage and survive restarts; the setting applies at the next restart.")
                }

                Section("USB") {
                    LabeledContent("USB Serial", value: usbStatus)
                    if usb.status == .activationUnknown || usb.status == .driverDisabled {
                        Button("Open Driver Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    }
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
                    LabeledContent("Page Loads", value: "\(vm.pageLoads)")
                    NavigationLink("Log") { LogView() }
                }

                Section {
                    Toggle("Share Crash Reports", isOn: $settings.shareCrashReports)
                        .accessibilityIdentifier("crash-reports-toggle")
                        .disabled(!Telemetry.isEnabled)
                    Link(destination: URL(string: "https://unkernel.jarobe.dev/privacy")!) {
                        Label("Privacy Policy", systemImage: "hand.raised")
                    }
                } header: {
                    Text("Privacy")
                } footer: {
                    Text(Telemetry.isEnabled
                         ? "Shares anonymous crash reports starting at the next launch. You can shake to write a bug report and choose whether to send it."
                         : "Crash reporting and bug reports are unavailable in this build.")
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
