// SPDX-License-Identifier: GPL-2.0-or-later

import SwiftUI

struct ContentView: View {
    @Environment(VMController.self) private var vm
    @Environment(AppSettings.self) private var settings
    @State private var showMachines = false
    @State private var showSettings = false
    @State private var showRebootConfirm = false
    @State private var toast: String?

    var body: some View {
        if vm.machines.needsDistroChoice {
            // The terminal appears, and boots, once a distro is chosen.
            DistroChooserView()
        } else {
            terminal
        }
    }

    private var terminal: some View {
        NavigationStack {
            ZStack {
                Theme.terminalBackground.ignoresSafeArea()
                if vm.machines.active == nil {
                    ContentUnavailableView {
                        Label("No Machine Selected", systemImage: "desktopcomputer")
                    } description: {
                        if let error = vm.machines.loadError { Text(error) }
                    } actions: {
                        Button("Open Machines") { showMachines = true }
                    }
                } else if case let .unsupported(problems) = vm.phase {
                    UnsupportedView(problems: problems, showSettings: $showSettings)
                } else {
                    TerminalContainer(hostView: vm.hostView)
                        .ignoresSafeArea(.keyboard)
                    BootOverlay(openSettings: { showSettings = true })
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
            .navigationTitle(vm.machines.active?.name ?? "Unkernel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Theme.terminalBackground, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar { toolbar }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .sheet(isPresented: $showMachines) { MachinesView() }
            .machineErrorAlert(vm)
            .confirmationDialog("Restart the virtual machine?", isPresented: $showRebootConfirm, titleVisibility: .visible) {
                Button("Restart", role: .destructive) { vm.reboot() }
            } message: {
                Text(settings.persistData
                     ? "Running programs stop. Files you saved stay on the data disk."
                     : "Running programs stop, and changes to the file system are lost.")
            }
        }
        .onAppear { vm.startIfNeeded() }
        .onReceive(NotificationCenter.default.publisher(for: .bugReportSent)) { _ in
            show("Thanks, report sent")
        }
        .onChange(of: vm.notice) { _, notice in
            if let notice { show(notice.text) }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { showSettings = true } label: {
                Label("Settings", systemImage: "gearshape")
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { showMachines = true } label: {
                Label("Machines", systemImage: "desktopcomputer")
            }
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
                    Button { vm.setSelectMode(true) } label: { Label("Select Text", systemImage: "selection.pin.in.out") }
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
        return vm.machines.active != nil && !vm.transitioning
    }

    private func show(_ message: String) {
        withAnimation { toast = message }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation { toast = nil }
        }
    }
}

/// Hosts the controller's TerminalHostView (web view + keyboard bar); created once and reused.
/// The host pins itself to its keyboardLayoutGuide, so SwiftUI's own keyboard
/// avoidance is turned off for it (`.ignoresSafeArea(.keyboard)`).
struct TerminalContainer: UIViewRepresentable {
    let hostView: TerminalHostView

    func makeUIView(context: Context) -> TerminalHostView {
        hostView.removeFromSuperview()
        return hostView
    }

    func updateUIView(_ uiView: TerminalHostView, context: Context) {}
}
