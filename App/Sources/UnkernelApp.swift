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

        Telemetry.apply(enabled: settings.sendDiagnostics, installationID: settings.installationID)
        // A shake opens the bug report sheet (RageShake), not iOS's "Undo Typing"
        // alert, which would otherwise appear while the terminal has the keyboard.
        UIApplication.shared.applicationSupportsShakeToEdit = false
        RageShake.shared.install(settings: settings) {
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
                .environment(settings)
                .environment(vm)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { vm.enterBackground() }
        }
    }
}
