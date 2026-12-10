import SwiftUI

struct ContentView: View {
    @Environment(VMController.self) private var vm
    @Environment(AppSettings.self) private var settings
    @State private var showSettings = false
    @State private var showRebootConfirm = false
    @State private var toast: String?

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.terminalBackground.ignoresSafeArea()
                if case let .unsupported(problems) = vm.phase {
                    UnsupportedView(problems: problems, showSettings: $showSettings)
                } else {
                    TerminalContainer(webView: vm.webView)
                        .ignoresSafeArea(.keyboard)
                        .onAppear { vm.startIfNeeded() }
                    BootOverlay()
                }
                if let toast {
                    Text(toast)
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.thinMaterial, in: Capsule())
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .navigationTitle("Unkernel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Theme.terminalBackground, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar { toolbar }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .confirmationDialog("Restart the virtual machine?", isPresented: $showRebootConfirm, titleVisibility: .visible) {
                Button("Restart", role: .destructive) { vm.reboot() }
            } message: {
                Text(settings.persistData
                     ? "Running programs stop. Files you saved stay on the data disk."
                     : "Running programs stop, and changes to the file system are lost.")
            }
        }
        .onAppear { vm.startIfNeeded() }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { showSettings = true } label: {
                Label("Settings", systemImage: "gearshape")
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if isTerminalVisible {
                Button {
                    settings.decreaseFontSize()
                    vm.applyFontSize()
                } label: {
                    Label("Smaller Text", systemImage: "textformat.size.smaller")
                }
                .disabled(settings.fontSize <= AppSettings.fontSizeRange.lowerBound)
                Button {
                    settings.increaseFontSize()
                    vm.applyFontSize()
                } label: {
                    Label("Bigger Text", systemImage: "textformat.size.larger")
                }
                .disabled(settings.fontSize >= AppSettings.fontSizeRange.upperBound)
                Menu {
                    Button { vm.paste() } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                    Button {
                        Task {
                            let result = await vm.copySelectionOrScreen()
                            show(result == .selection ? "Copied selection" : result == .screen ? "Copied screen" : "Nothing to copy")
                        }
                    } label: { Label("Copy", systemImage: "doc.on.doc") }
                    Button {
                        Task {
                            let result = await vm.copyScreen()
                            show(result == .nothing ? "Nothing to copy" : "Copied screen")
                        }
                    } label: { Label("Copy Screen", systemImage: "text.viewfinder") }
                    Divider()
                    Button { vm.focusTerminal() } label: { Label("Show Keyboard", systemImage: "keyboard") }
                    Divider()
                    Button(role: .destructive) { showRebootConfirm = true } label: {
                        Label("Restart Machine", systemImage: "arrow.clockwise")
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
        }
    }

    private var isTerminalVisible: Bool {
        if case .unsupported = vm.phase { return false }
        return true
    }

    private func show(_ message: String) {
        withAnimation { toast = message }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation { toast = nil }
        }
    }
}

/// Hosts the controller's web view; the view is created once and reused.
struct TerminalContainer: UIViewRepresentable {
    let webView: TerminalWebView

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = Theme.terminalBackgroundUI
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.removeFromSuperview()
        container.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: container.safeAreaLayoutGuide.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.safeAreaLayoutGuide.trailingAnchor),
            webView.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            // The keyboard layout guide follows the software keyboard (and its
            // accessory bar), so the terminal always ends just above it.
            webView.bottomAnchor.constraint(equalTo: container.keyboardLayoutGuide.topAnchor),
        ])
        container.keyboardLayoutGuide.usesBottomSafeArea = true
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
