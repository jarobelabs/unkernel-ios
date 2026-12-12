import XCTest

final class MachineStoreTests: XCTestCase {
    func testMigrationPreservesDistroAndLegacyStoreAcrossRelaunch() throws {
        let url = temporaryCatalog()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("alpine", forKey: "machine.distro")

        let store = MachineStore(defaults: defaults, url: url)
        let machine = try XCTUnwrap(store.active)
        XCTAssertEqual(machine.distro, .alpine)
        XCTAssertTrue(machine.usesLegacyDataStore)

        defaults.set("debian", forKey: "machine.distro")
        XCTAssertEqual(MachineStore(defaults: defaults, url: url).active, machine)
    }

    func testSelectionRenameAndEmptyCatalogPersist() throws {
        let url = temporaryCatalog()
        let store = MachineStore(url: url)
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

    private func temporaryCatalog() -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("machines.json")
    }
}
