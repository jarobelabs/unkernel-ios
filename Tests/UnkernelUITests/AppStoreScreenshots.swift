// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

/// Drives the real app through the App Store screenshot scenes for
/// `Scripts/appstore-screenshots.sh`. The test never takes the screenshots
/// itself: at each scene it writes `<UK_SHOT_DIR>/NN-name.ready` and waits for
/// the script to write `NN-name.done`. In between, the script runs
/// `xcrun simctl io <udid> screenshot`, so the PNG is the simulator's own
/// framebuffer with the `simctl status_bar` override applied (an XCUIScreenshot
/// would not be). A scene that cannot be shot writes `NN-name.skip` with the
/// reason.
///
/// Without `UK_SHOT_DIR` (the script passes `TEST_RUNNER_UK_SHOT_DIR`, which
/// xcodebuild forwards without the prefix) the whole class is skipped, so the
/// scheme's normal `xcodebuild test` run (CI) is unaffected.
///
/// Needs a real Debian boot (JSPI, iOS 27 simulator): no `-UKForceTerminal`.
/// The script makes a fresh simulator per device, so the app starts with no
/// saved settings or data disk and the first-launch screens appear.
///
/// Privacy: only guest-side commands with the default hostname and prompt.
/// No credentials, no ssh destinations, no host paths. Scene 4 runs `ssh -V` only.
@MainActor
final class AppStoreScreenshots: XCTestCase {
    private var app: XCUIApplication!
    private var shotDir: URL!
    private var scenes: Set<Int> = []
    private var shotTimeout: TimeInterval = 30
    /// False once the terminal's text turned out not to be visible to
    /// accessibility; waits then fall back to fixed sleeps.
    private var terminalReadable = true

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    // The async variants, so the overrides can run on the main actor with the
    // rest of the class (XCUIElement APIs are main-actor isolated).
    override func setUp() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["UK_SHOT_DIR"], !dir.isEmpty else {
            throw XCTSkip("UK_SHOT_DIR is not set; run Scripts/appstore-screenshots.sh")
        }
        shotDir = URL(fileURLWithPath: dir, isDirectory: true)
        scenes = Set((env["UK_SCENES"] ?? "").split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) })
        if scenes.isEmpty { scenes = Set(1...9) }
        if let timeout = env["UK_SHOT_TIMEOUT"].flatMap(TimeInterval.init) { shotTimeout = timeout }

        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        // The keyboard bar is part of the iPhone story; keep it on screen even
        // when the simulator uses a hardware keyboard.
        if !isPad { app.launchArguments += ["-UKShowKeyboardBar", "YES"] }
        app.launch()
    }

    override func tearDown() async throws {
        XCUIDevice.shared.orientation = .portrait
        app?.terminate()
    }

    func testCaptureScenes() throws {
        // 07: the first-launch distro chooser (JAR-318) appears before any boot.
        if wants(7) {
            let chooser = app.descendants(matching: .any)["distro-chooser"]
            if chooser.waitForExistence(timeout: 10) {
                shot(7, "distro-chooser")
                let debian = chooser.buttons.matching(NSPredicate(format: "label CONTAINS 'Debian'")).firstMatch
                if debian.exists { debian.tap() }
            } else {
                skip(7, "distro-chooser", reason: "JAR-318 not merged (no first-launch distro chooser)")
            }
        }

        let terminal = terminalView()
        XCTAssertTrue(terminal.waitForExistence(timeout: 30), "terminal web view")
        XCTAssertFalse(app.staticTexts["Requires iOS 27 or later"].exists, "this simulator has no JSPI; use an iOS 27 runtime")
        waitForPrompt(timeout: 300)
        terminal.tap()

        // 01: a freshly booted Debian shell.
        if wants(1) {
            run("clear")
            sleep(1)
            shot(1, "boot")
        }

        // 02: what is running.
        if wants(2) {
            run("clear; cat /etc/os-release && uname -a")
            waitForTerminal(contains: "PRETTY_NAME", fallback: 3)
            shot(2, "os-release")
        }

        // 03: a real package from Debian's mirrors, running.
        if wants(3) {
            run("clear; apt-get update -qq && apt-get install -y -qq htop >/dev/null; clear; htop")
            waitForTerminal(contains: "Quit", timeout: 600, fallback: 240)
            sleep(2)
            shot(3, "htop")
            app.typeText("q")
            sleep(1)
        }

        // 04: ssh, installed on first use by the image's command-not-found
        // helper. Version only: never connects to a host.
        if wants(4) {
            run("clear; ssh -V")
            waitForTerminal(contains: "OpenSSH", timeout: 600, fallback: 240)
            shot(4, "ssh")
        }

        // 05: Settings with distribution, network and memory.
        if wants(5) || wants(6) {
            openSettings()
            if wants(5) {
                let memory = app.descendants(matching: .any)["memory-picker"]
                if !memory.isHittable { app.swipeUp() }
                for id in ["distro-picker", "network-toggle", "memory-picker"] {
                    XCTAssertTrue(app.descendants(matching: .any)[id].waitForExistence(timeout: 5), id)
                }
                shot(5, "settings")
            }
            if wants(6) {
                // 06: offline. Network off applies at the next restart.
                let toggle = app.switches["network-toggle"]
                XCTAssertTrue(toggle.waitForExistence(timeout: 5), "network-toggle")
                if (toggle.value as? String) == "1" {
                    // Tap the switch itself, not the row's label.
                    let control = toggle.switches.firstMatch
                    (control.exists ? control : toggle).tap()
                }
            }
            app.buttons["Done"].tap()
        }

        if wants(6) {
            restartMachine()
            terminal.tap()
            run("clear; ls /usr/bin | head -n 12; echo; echo 'Offline: no network needed.'")
            waitForTerminal(contains: "no network needed", fallback: 3)
            shot(6, "offline")
        }

        // 08: the machines list (JAR-319).
        if wants(8) {
            let machines = app.descendants(matching: .any)["machines-list"]
            let button = app.buttons["Machines"]
            if button.exists { button.tap() }
            if machines.waitForExistence(timeout: 5) {
                shot(8, "machines")
                if app.buttons["Done"].exists { app.buttons["Done"].tap() }
            } else {
                skip(8, "machines", reason: "JAR-319 not merged (no machines list)")
            }
        }

        // 09: iPad landscape. Split View cannot be scripted reliably (and the
        // app has a single scene), so the script can pause for it (--manual 09).
        if wants(9) {
            if isPad {
                XCUIDevice.shared.orientation = .landscapeLeft
                sleep(2)
                terminal.tap()
                run("clear; cat /etc/os-release && uname -a")
                waitForTerminal(contains: "PRETTY_NAME", fallback: 3)
                shot(9, "ipad-split")
            } else {
                skip(9, "ipad-split", reason: "iPad only")
            }
        }
    }

    // MARK: - App

    private func terminalView() -> XCUIElement {
        let byID = app.webViews["terminal"]
        return byID.exists ? byID : app.webViews.firstMatch
    }

    private func wants(_ scene: Int) -> Bool { scenes.contains(scene) }

    private func run(_ command: String) {
        app.typeText(command + "\n")
    }

    private func openSettings() {
        let button = app.buttons["Settings"]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "Settings button")
        button.tap()
        XCTAssertTrue(app.descendants(matching: .any)["distro-picker"].waitForExistence(timeout: 10), "Settings sheet")
    }

    private func restartMachine() {
        app.buttons["More"].tap()
        app.buttons["Restart Machine"].tap()
        let confirm = app.buttons["Restart"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "restart confirmation")
        confirm.tap()
        sleep(3)
        waitForPrompt(timeout: 300)
    }

    /// The Debian root prompt (`root@…:~#`).
    private func waitForPrompt(timeout: TimeInterval) {
        if !waitForTerminal(contains: ":~#", timeout: timeout, fallback: 120) {
            terminalReadable = false
            print("[screenshots] terminal text is not visible to accessibility; using fixed sleeps")
        }
    }

    /// Waits until the terminal shows `text`. If the terminal's text is not
    /// visible to accessibility (it depends on the xterm renderer exposing its
    /// rows), sleeps `fallback` seconds instead and returns false.
    @discardableResult
    private func waitForTerminal(contains text: String, timeout: TimeInterval = 60, fallback: UInt32) -> Bool {
        guard terminalReadable else {
            sleep(fallback)
            return false
        }
        let match = terminalView().staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        if match.waitForExistence(timeout: timeout) { return true }
        print("[screenshots] did not see \"\(text)\" within \(Int(timeout)) s; continuing")
        return false
    }

    // MARK: - Handshake with the script

    private func name(_ scene: Int, _ slug: String) -> String {
        String(format: "%02d-%@", scene, slug)
    }

    /// Asks the script to take the screenshot and waits until it has.
    private func shot(_ scene: Int, _ slug: String) {
        let base = name(scene, slug)
        let ready = shotDir.appendingPathComponent(base + ".ready")
        let done = shotDir.appendingPathComponent(base + ".done")
        XCTAssertNoThrow(try Data().write(to: ready))
        let deadline = Date().addingTimeInterval(shotTimeout)
        while !FileManager.default.fileExists(atPath: done.path) {
            XCTAssertLessThan(Date(), deadline, "the script did not take \(base) within \(Int(shotTimeout)) s")
            usleep(200_000)
        }
    }

    private func skip(_ scene: Int, _ slug: String, reason: String) {
        let url = shotDir.appendingPathComponent(name(scene, slug) + ".skip")
        XCTAssertNoThrow(try Data(reason.utf8).write(to: url))
    }
}
