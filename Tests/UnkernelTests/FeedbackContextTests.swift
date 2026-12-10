// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

final class FeedbackContextTests: XCTestCase {
    private func context(distro: Distro, booted: Distro?, choice: Int?, effective: Int) -> FeedbackContext {
        FeedbackContext(
            selectedDistro: distro,
            bootDistro: booted,
            memoryChoice: choice,
            effectiveMemoryMiB: effective,
            memoryStepDown: 0,
            appVersion: "1.0.0",
            buildNumber: "42",
            deviceModel: "iPhone15,2",
            osVersion: "18.1",
            idiom: .phone,
            physicalMemory: 6 << 30,
            unkernelVersion: "0.9.0"
        )
    }

    func testAutoMemoryDebian() {
        let values = context(distro: .debian, booted: .debian, choice: nil, effective: 512).values
        XCTAssertEqual(values["distro"], "debian")
        XCTAssertEqual(values["distro_selected"], "debian")
        XCTAssertEqual(values["distro_booted"], "debian")
        XCTAssertEqual(values["memory_setting"], "auto")
        XCTAssertEqual(values["memory_effective_mib"], "512")
        XCTAssertEqual(values["memory_stepdown"], "0")
        XCTAssertEqual(values["build_number"], "42")
        XCTAssertEqual(values["app_version"], "1.0.0")
        XCTAssertEqual(values["device_model"], "iPhone15,2")
        XCTAssertEqual(values["os_version"], "18.1")
        XCTAssertEqual(values["idiom"], "phone")
        XCTAssertEqual(values["physical_memory_gib"], "6.0")
        XCTAssertEqual(values["unkernel_version"], "0.9.0")
    }

    func testFixedMemoryAlpineBeforeBoot() {
        var ctx = context(distro: .alpine, booted: nil, choice: 768, effective: 384)
        ctx.memoryStepDown = 2
        ctx.idiom = .pad
        let values = ctx.values
        XCTAssertEqual(values["distro"], "alpine")
        XCTAssertEqual(values["distro_booted"], "not booted")
        XCTAssertEqual(values["memory_setting"], "768")
        XCTAssertEqual(values["memory_effective_mib"], "384")
        XCTAssertEqual(values["memory_stepdown"], "2")
        XCTAssertEqual(values["idiom"], "pad")
    }

    func testDistroIsTheBootedOneWhenTheyDiffer() {
        let values = context(distro: .alpine, booted: .debian, choice: nil, effective: 512).values
        XCTAssertEqual(values["distro"], "debian")
        XCTAssertEqual(values["distro_selected"], "alpine")
    }

    func testOnlyKnownKeysAndTags() {
        let ctx = context(distro: .debian, booted: .debian, choice: 1024, effective: 1024)
        XCTAssertEqual(Set(ctx.values.keys), [
            "distro", "distro_selected", "distro_booted", "memory_setting", "memory_effective_mib",
            "memory_stepdown", "build_number", "app_version", "device_model", "os_version", "idiom",
            "physical_memory_gib", "unkernel_version",
        ])
        XCTAssertEqual(ctx.tags, [
            "distro": "debian", "memory_setting": "1024", "build_number": "42", "device_model": "iPhone15,2",
        ])
        // Nothing free-form: no device name, no user text.
        XCTAssertFalse(ctx.values.keys.contains { $0.contains("name") || $0.contains("message") })
    }

    func testMachineIdentifierPrefersSimulatedModelAndIsNeverEmpty() {
        XCTAssertEqual(FeedbackContext.machineIdentifier(environment: ["SIMULATOR_MODEL_IDENTIFIER": "iPhone17,1"]), "iPhone17,1")
        XCTAssertFalse(FeedbackContext.machineIdentifier(environment: [:]).isEmpty)
    }

    func testInstallationIDIsStableAndRandom() {
        let name = "uk-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let first = AppSettings(defaults: defaults).installationID
        XCTAssertNotNil(UUID(uuidString: first))
        XCTAssertEqual(AppSettings(defaults: defaults).installationID, first)

        let other = "uk-tests-\(UUID().uuidString)"
        let otherDefaults = UserDefaults(suiteName: other)!
        otherDefaults.removePersistentDomain(forName: other)
        XCTAssertNotEqual(AppSettings(defaults: otherDefaults).installationID, first)
    }

    func testSendDiagnosticsDefaultsOnAndPersists() {
        let name = "uk-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        XCTAssertTrue(AppSettings(defaults: defaults).sendDiagnostics)
        AppSettings(defaults: defaults).sendDiagnostics = false
        XCTAssertFalse(AppSettings(defaults: defaults).sendDiagnostics)
    }
}
