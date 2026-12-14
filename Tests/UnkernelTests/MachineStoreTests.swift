import XCTest

final class MachineStoreTests: XCTestCase {
    func testMigrationPreservesDistroAndLegacyStoreAcrossRelaunch() throws {
        let url = temporaryCatalog()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("alpine", forKey: "machine.distro")

        let store = MachineStore(defaults: defaults, url: url, library: emptyLibrary())
        XCTAssertFalse(store.needsDistroChoice)
        let machine = try XCTUnwrap(store.active)
        XCTAssertEqual(machine.distro, .alpine)
        XCTAssertTrue(machine.usesLegacyDataStore)

        defaults.set("debian", forKey: "machine.distro")
        XCTAssertEqual(MachineStore(defaults: defaults, url: url, library: emptyLibrary()).active, machine)
    }

    func testSelectionRenameAndEmptyCatalogPersist() throws {
        let url = temporaryCatalog()
        let store = MachineStore(url: url, library: emptyLibrary())
        try store.chooseFirstDistro(.debian)
        let original = try XCTUnwrap(store.active)
        try store.create(name: " Work ", distro: original.distro)
        let created = try XCTUnwrap(store.machines.last)
        XCTAssertNotEqual(created.id, original.id)
        XCTAssertFalse(created.usesLegacyDataStore)
        XCTAssertEqual(created.name, "Work")
        try store.rename(id: created.id, to: "Server")
        try store.setActive(id: created.id)

        let reloaded = MachineStore(url: url)
        XCTAssertEqual(reloaded.activeID, created.id)
        XCTAssertEqual(reloaded.active?.name, "Server")
        XCTAssertEqual(reloaded.active?.distro, original.distro)
        try reloaded.delete(id: created.id)
        XCTAssertEqual(reloaded.activeID, original.id)
        try reloaded.delete(id: original.id)
        let empty = MachineStore(url: url)
        XCTAssertTrue(empty.machines.isEmpty)
        XCTAssertNil(empty.active)
        XCTAssertEqual(empty.pendingDeletions.map(\.id), [created.id, original.id])
        try empty.finishDeletion(id: created.id)
        XCTAssertEqual(MachineStore(url: url).pendingDeletions.map(\.id), [original.id])
        try empty.create(name: "New", distro: .alpine)
        XCTAssertEqual(MachineStore(url: url).active, empty.active)
    }

    func testUnreadableCatalogIsPreserved() throws {
        let url = temporaryCatalog()
        let invalid = Data("invalid catalog".utf8)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try invalid.write(to: url)
        let store = MachineStore(url: url)
        XCTAssertNotNil(store.loadError)
        XCTAssertThrowsError(try store.create(name: "New", distro: .debian))
        XCTAssertEqual(try Data(contentsOf: url), invalid)
    }

    func testFreshInstallAsksAndSavesNothingBeforeAChoice() {
        let url = temporaryCatalog()
        let store = MachineStore(defaults: emptyDefaults(), url: url, library: emptyLibrary())
        XCTAssertTrue(store.needsDistroChoice)
        XCTAssertNil(store.active)
        XCTAssertNil(store.loadError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        // Quitting on the chooser asks again.
        XCTAssertTrue(MachineStore(defaults: emptyDefaults(), url: url, library: emptyLibrary()).needsDistroChoice)
    }

    func testChosenDistroCreatesFirstMachineAndPersists() throws {
        for distro in Distro.allCases {
            let url = temporaryCatalog()
            let store = MachineStore(defaults: emptyDefaults(), url: url, library: emptyLibrary())
            try store.chooseFirstDistro(distro)
            XCTAssertFalse(store.needsDistroChoice)
            let machine = try XCTUnwrap(store.active)
            XCTAssertEqual(machine.distro, distro)
            XCTAssertEqual(machine.name, "Linux")
            XCTAssertTrue(machine.usesLegacyDataStore)

            let reloaded = MachineStore(defaults: emptyDefaults(), url: url, library: emptyLibrary())
            XCTAssertFalse(reloaded.needsDistroChoice)
            XCTAssertEqual(reloaded.machines, [machine])
            XCTAssertEqual(reloaded.activeID, machine.id)
        }
    }

    func testSecondChoiceIsIgnored() throws {
        let store = MachineStore(defaults: emptyDefaults(), url: temporaryCatalog(), library: emptyLibrary())
        try store.chooseFirstDistro(.alpine)
        try store.chooseFirstDistro(.debian)
        XCTAssertEqual(store.machines.map(\.distro), [.alpine])
    }

    func testLegacyDataWithoutSettingKeepsDefaultDistroAndSkipsChooser() throws {
        let library = emptyLibrary()
        try FileManager.default.createDirectory(at: library.appendingPathComponent("WebKit"), withIntermediateDirectories: true)
        let store = MachineStore(defaults: emptyDefaults(), url: temporaryCatalog(), library: library)
        XCTAssertFalse(store.needsDistroChoice)
        XCTAssertEqual(store.active?.distro, .debian)
        XCTAssertEqual(store.active?.usesLegacyDataStore, true)
    }

    func testExistingCatalogSkipsChooserEvenWhenEmpty() throws {
        let url = temporaryCatalog()
        let store = MachineStore(defaults: emptyDefaults(), url: url, library: emptyLibrary())
        try store.chooseFirstDistro(.alpine)
        try store.delete(id: XCTUnwrap(store.activeID))
        let reloaded = MachineStore(defaults: emptyDefaults(), url: url, library: emptyLibrary())
        XCTAssertFalse(reloaded.needsDistroChoice)
        XCTAssertTrue(reloaded.machines.isEmpty)
    }

    func testUnreadableCatalogDoesNotAsk() throws {
        let url = temporaryCatalog()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("invalid".utf8).write(to: url)
        XCTAssertFalse(MachineStore(defaults: emptyDefaults(), url: url, library: emptyLibrary()).needsDistroChoice)
    }

    /// Defaults with no legacy `machine.distro`.
    private func emptyDefaults() -> UserDefaults {
        let suite = UUID().uuidString
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        return UserDefaults(suiteName: suite)!
    }

    /// A Library directory with nothing in it (no WebKit data).
    private func emptyLibrary() -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func temporaryCatalog() -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("machines.json")
    }
}
