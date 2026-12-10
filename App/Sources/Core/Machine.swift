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

    var machines: [Machine] { catalog.machines }
    var activeID: UUID? { catalog.activeID }
    var pendingDeletions: [Machine] { catalog.pendingDeletions }
    var active: Machine? { activeID.flatMap(machine) }

    init(defaults: UserDefaults = .standard, url: URL? = nil) {
        self.url = url ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("machines.json")
        do {
            guard let url = self.url else { throw Failure.unavailable }
            do {
                catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url))
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                let distro = defaults.string(forKey: "machine.distro").flatMap(Distro.init(rawValue:)) ?? .default
                let machine = Machine(id: UUID(), name: "Linux", distro: distro, usesLegacyDataStore: true)
                try save(Catalog(machines: [machine], activeID: machine.id))
            }
        } catch {
            loadError = "Could not load the machine catalog. \(error.localizedDescription)"
        }
    }

    func machine(_ id: UUID) -> Machine? { machines.first { $0.id == id } }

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
    }
}
