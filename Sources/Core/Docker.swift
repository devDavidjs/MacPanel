import Foundation

/// Nettoyage de Docker par ses propres commandes. Les volumes ne sont jamais proposés :
/// ils contiennent les données des bases locales.
struct Docker: Sendable {
    enum Target: String, Sendable, Hashable, CaseIterable {
        case buildCache = "Build Cache", images = "Images", containers = "Containers"

        var title: String {
            switch self {
            case .buildCache: tr("Docker · cache de build")
            case .images: tr("Docker · images inutilisées")
            case .containers: tr("Docker · conteneurs arrêtés")
            }
        }
        var note: String {
            switch self {
            case .buildCache: tr("Recréé au prochain build · suppression définitive")
            case .images: tr("À retélécharger ou à reconstruire · suppression définitive")
            case .containers: tr("Leurs fichiers internes seront perdus · suppression définitive")
            }
        }
        var command: [String] {
            switch self {
            case .buildCache: ["builder", "prune", "--all", "--force"]
            case .images: ["image", "prune", "--all", "--force"]
            case .containers: ["container", "prune", "--force"]
            }
        }
    }

    enum State: Sendable { case absent, stopped, running([Target: Int64]) }

    var executable: String? = ["/usr/local/bin/docker", "/opt/homebrew/bin/docker", Access.home + "/.docker/bin/docker"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    func state() async -> State {
        guard let executable else { return .absent }
        let output = await Shell.run(executable, ["system", "df", "--format", "{{json .}}"], timeout: 20)
        return output.status == 0 ? .running(Self.parse(output.text)) : .stopped
    }

    /// Renvoie un message d'erreur, ou `nil` si tout s'est bien passé.
    func prune(_ target: Target) async -> String? {
        guard let executable else { return tr("Docker est introuvable") }
        let output = await Shell.run(executable, target.command, timeout: 600)
        return output.status == 0 ? nil : output.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Une ligne JSON par type ; « Reclaimable » vaut par exemple « 1.837GB (24%) ».
    static func parse(_ text: String) -> [Target: Int64] {
        struct Row: Decodable { let `Type`: String; let Reclaimable: String }
        var result: [Target: Int64] = [:]
        for line in text.split(separator: "\n") {
            guard let row = try? JSONDecoder().decode(Row.self, from: Data(line.utf8)), let target = Target(rawValue: row.Type) else { continue }
            result[target] = bytes(row.Reclaimable)
        }
        return result
    }

    static func bytes(_ text: String) -> Int64 {
        guard let match = text.firstMatch(of: /^([0-9.]+)\s*([kKMGT]?)B/), let value = Double(match.1) else { return 0 }
        let factor: Double = switch match.2.uppercased() { case "K": 1e3; case "M": 1e6; case "G": 1e9; case "T": 1e12; default: 1 }
        return Int64(value * factor)
    }
}
