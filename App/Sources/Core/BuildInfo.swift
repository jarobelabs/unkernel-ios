import Foundation

/// App/Web/build-info.json, written by scripts/build-web.sh: what the bundled
/// web build was made from.
struct BuildInfo: Decodable, Sendable {
    var unkernel: String
    var unkernelTag: String
    var unkernelCommit: String
    var unkernelSource: String
    var unkernelRelease: String
    var distro: String
    var distroImage: String
    var xterm: String
    var xtermAddonFit: String

    static let fallback = BuildInfo(
        unkernel: "unknown", unkernelTag: "unknown", unkernelCommit: "unknown",
        unkernelSource: "https://github.com/pithings/unkernel",
        unkernelRelease: "https://github.com/pithings/unkernel/releases",
        distro: "alpine", distroImage: "alpine", xterm: "unknown", xtermAddonFit: "unknown"
    )

    static func load(from webRoot: URL) -> BuildInfo {
        guard let data = try? Data(contentsOf: webRoot.appendingPathComponent("build-info.json")),
              let info = try? JSONDecoder().decode(BuildInfo.self, from: data)
        else { return .fallback }
        return info
    }

    /// "alpine-3.24.4-aec4c39d8fbadfdc" -> "Alpine 3.24.4"
    var distroDisplayName: String {
        let parts = distroImage.split(separator: "-")
        guard parts.count >= 2 else { return distro.capitalized }
        return "\(parts[0].capitalized) \(parts[1])"
    }
}
