import Foundation
import Observation

struct Machine: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String
    let distro: Distro
    let usesLegacyDataStore: Bool
}

/// The catalog and selection are committed together before publishing changes.
@Observable
final class MachineStore {
    private struct Catalog: Codable {
        var machines: [Machine]
        var activeID: UUID?
        var pendingDeletions: [Machine] = []
    }

    enum Failure: LocalizedError {
        case notFound, unavailable
        var errorDescription: String? {
            switch self {
            case .notFound: "The machine no longer exists."
            case .unavailable: "The machine catalog is unavailable."
            }
        }
    }

    private var catalog = Catalog(machines: [], activeID: nil)
    private let url: URL?
    private(set) var loadError: String?
    /// True on a fresh install until the first distro is chosen. Nothing is
    /// saved before then, so quitting on the chooser shows it again.
    private(set) var needsDistroChoice = false

    var machines: [Machine] { catalog.machines }
    var activeID: UUID? { catalog.activeID }
    var pendingDeletions: [Machine] { catalog.pendingDeletions }
    var active: Machine? { activeID.flatMap(machine) }

    /// `library` is the app's Library directory, searched for data left by
    /// versions that had no machine catalog.
    init(defaults: UserDefaults = .standard, url: URL? = nil, library: URL? = nil) {
        self.url = url ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("machines.json")
        do {
            guard let url = self.url else { throw Failure.unavailable }
            do {
                catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url))
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                let legacyDistro = defaults.string(forKey: "machine.distro").flatMap(Distro.init(rawValue:))
                // Older builds stored nothing until a setting changed, but any
                // boot left WebKit's directory (the data disk) behind.
                let library = library ?? FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
                let booted = library.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("WebKit").path) } ?? false
                if legacyDistro != nil || booted {
                    try saveFirstMachine(legacyDistro ?? .default)
                } else {
                    needsDistroChoice = true
                }
            }
        } catch {
            loadError = "Could not load the machine catalog. \(error.localizedDescription)"
        }
    }

    func machine(_ id: UUID) -> Machine? { machines.first { $0.id == id } }

    func chooseFirstDistro(_ distro: Distro) throws {
        guard needsDistroChoice else { return }
        try saveFirstMachine(distro)
    }

    /// The first machine uses WebKit's default data store, which is also where
    /// versions without a catalog kept their data.
    private func saveFirstMachine(_ distro: Distro) throws {
        let machine = Machine(id: UUID(), name: "Linux", distro: distro, usesLegacyDataStore: true)
        try save(Catalog(machines: [machine], activeID: machine.id))
    }

    func create(name: String, distro: Distro) throws {
        let machine = Machine(id: UUID(), name: displayName(name, distro: distro), distro: distro, usesLegacyDataStore: false)
        var updated = catalog
        updated.machines.append(machine)
        if updated.activeID == nil { updated.activeID = machine.id }
        try save(updated)
    }

    func rename(id: UUID, to name: String) throws {
        var updated = catalog
        guard let index = updated.machines.firstIndex(where: { $0.id == id }) else { throw Failure.notFound }
        updated.machines[index].name = displayName(name, distro: updated.machines[index].distro)
        try save(updated)
    }

    func delete(id: UUID) throws {
        guard let machine = machine(id) else { throw Failure.notFound }
        var updated = catalog
        updated.pendingDeletions.append(machine)
        updated.machines.removeAll { $0.id == id }
        if updated.activeID == id { updated.activeID = updated.machines.first?.id }
        try save(updated)
    }

    func finishDeletion(id: UUID) throws {
        var updated = catalog
        updated.pendingDeletions.removeAll { $0.id == id }
        try save(updated)
    }

    func setActive(id: UUID) throws {
        guard machine(id) != nil else { throw Failure.notFound }
        var updated = catalog
        updated.activeID = id
        try save(updated)
    }

    private func displayName(_ name: String, distro: Distro) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "\(distro.shortName) machine" : trimmed
    }

    private func save(_ updated: Catalog) throws {
        guard loadError == nil, let url else { throw Failure.unavailable }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(updated).write(to: url, options: .atomic)
        catalog = updated
        needsDistroChoice = false
    }
}
