// SPDX-License-Identifier: GPL-2.0-or-later

import SwiftUI

@main
struct UnkernelApp: App {
    @State private var settings: AppSettings
    @State private var vm: VMController
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let settings = AppSettings()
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
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { vm.enterBackground() }
        }
    }
}
