// SPDX-License-Identifier: GPL-2.0-or-later

import SwiftUI

@main
struct UnkernelApp: App {
    @State private var settings: AppSettings
    @State private var vm: VMController
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let settings = AppSettings()
        let vm = VMController(settings: settings)
        _settings = State(initialValue: settings)
        _vm = State(initialValue: vm)

        Telemetry.start(settings: settings)
        // A shake opens the bug report sheet (RageShake), not iOS's "Undo Typing"
        // alert, which would otherwise appear while the terminal has the keyboard.
        UIApplication.shared.applicationSupportsShakeToEdit = false
        RageShake.shared.install {
            FeedbackContext(
                selectedDistro: settings.distro,
                bootDistro: vm.bootDistro,
                memoryChoice: settings.memoryChoice,
                effectiveMemoryMiB: vm.allocatedMemoryMiB ?? vm.bootMemoryMiB ?? vm.nextBootMemoryMiB,
                memoryStepDown: settings.memoryStepDown,
                appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?",
                buildNumber: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?",
                deviceModel: FeedbackContext.machineIdentifier(),
                osVersion: UIDevice.current.systemVersion,
                idiom: vm.idiom,
                physicalMemory: vm.physicalMemory,
                unkernelVersion: BuildInfo.load(from: AppSchemeHandler.bundledWebRoot).unkernel
            )
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .task { await USBSerialManager.shared.monitor() }
                .environment(settings)
                .environment(vm)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .onChange(of: vm.phase) { old, new in
                    // Boot progress updates the phase often; record only state changes.
                    let name = Self.stateName(new)
                    if name != Self.stateName(old) { Telemetry.record(.vmState(name)) }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { vm.enterBackground() }
            if phase == .active { Task { await USBSerialManager.shared.refreshAfterForegrounding() } }
            Telemetry.record(.appLifecycle(Self.stateName(phase)))
        }
    }

    /// Fixed names only: the phases' messages (and any guest output) never reach a breadcrumb.
    private static func stateName(_ phase: VMController.Phase) -> String {
        switch phase {
        case .starting: "starting"
        case .booting: "booting"
        case .running: "running"
        case .halted: "halted"
        case .failed: "failed"
        case .memoryStopped: "memoryStopped"
        case .unsupported: "unsupported"
        }
    }

    private static func stateName(_ phase: ScenePhase) -> String {
        switch phase {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "other"
        }
    }
}
