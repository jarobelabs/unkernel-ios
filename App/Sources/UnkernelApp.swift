import SwiftUI

@main
struct UnkernelApp: App {
    @State private var settings: AppSettings
    @State private var vm: VMController
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let settings = AppSettings()
        Telemetry.start(settings: settings)
        _settings = State(initialValue: settings)
        _vm = State(initialValue: VMController(settings: settings))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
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
