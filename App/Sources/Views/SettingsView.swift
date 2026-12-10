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
                    LabeledContent("Distribution", value: info.distroDisplayName)
                    LabeledContent("Kernel", value: "unkernel \(info.unkernel)")
                    LabeledContent("CPUs", value: "1")
                    if let mib = vm.memoryMiB {
                        LabeledContent("Memory", value: "\(mib) MiB")
                    }
                    LabeledContent("Network", value: "Off (offline)")
                    Toggle("Keep Changes in /data", isOn: $settings.persistData)
                    Button("Erase Saved Data…", role: .destructive) { confirmErase = true }
                } header: {
                    Text("Machine")
                } footer: {
                    Text("The machine has no network connection: everything runs on this device. With Keep Changes on, the root file system's changes and /data are saved in the app's storage and survive restarts; the setting applies at the next restart.")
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
                    NavigationLink("Log") { LogView() }
                }

                Section("About") {
                    NavigationLink("Acknowledgements") { AcknowledgementsView(info: info) }
                    Link(destination: URL(string: "https://unkernel.dev")!) {
                        Label("unkernel.dev", systemImage: "safari")
                    }
                    Link(destination: URL(string: info.unkernelSource)!) {
                        Label("Kernel Source Code", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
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
        let env = Dictionary(vm.environment.map { ($0.key, $0.value) }, uniquingKeysWith: { a, _ in a })
        let wanted: [(String, String)] = [
            ("JSPI (WebAssembly.Suspending)", "WebAssemblySuspending"),
            ("Secure Context", "isSecureContext"),
            ("Cross-Origin Isolated", "crossOriginIsolated"),
            ("SharedArrayBuffer", "SharedArrayBuffer"),
            ("Web Workers", "worker"),
            ("IndexedDB", "indexedDB"),
            ("Range Requests", "range"),
            ("Storage", "storage"),
        ]
        return wanted.compactMap { label, key in env[key].map { (label, $0) } }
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
