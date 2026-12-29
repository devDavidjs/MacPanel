import Foundation

/// Décide si un chemin peut être supprimé. Tout ce qui n'est pas explicitement autorisé est refusé.
struct DeletionGuard: Sendable {
    var home = Access.home
    var temporary = NSTemporaryDirectory()
    var applications = "/Applications"

    /// Dossiers du compte qu'on ne supprime jamais en bloc (leur contenu peut l'être).
    private static let protectedFolders: Set<String> = [
        "Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public", "Sites",
        "Applications", "Developer", ".Trash", ".config", ".local", ".npm", ".cache", ".nvm", ".docker",
        ".zshrc", ".zprofile", ".zshenv", ".bashrc", ".bash_profile", ".profile", ".gitconfig", ".npmrc",
    ]

    /// Arborescences entièrement interdites : identifiants, messages, données synchronisées.
    private static let protectedTrees = [
        ".ssh", ".gnupg", ".aws", ".kube", "Library/Keychains", "Library/Mail", "Library/Messages", "Library/Accounts",
        "Library/Mobile Documents", "Library/CloudStorage", "Library/Safari", "Library/Calendars", "Library/Photos",
        "Library/Application Support/com.apple.TCC", "Library/Application Support/AddressBook",
        "Library/Application Support/CloudDocs", "Library/Application Support/FileProvider",
    ]

    /// Emplacements dont le contenu se régénère tout seul : les seuls à accepter une suppression définitive.
    private static let regenerableTrees = [
        "Library/Caches", "Library/Logs", "Library/Developer/Xcode/DerivedData",
        "Library/Developer/Xcode/iOS DeviceSupport", "Library/Developer/Xcode/watchOS DeviceSupport",
        "Library/Developer/Xcode/tvOS DeviceSupport", "Library/Developer/CoreSimulator/Caches",
        "Library/pnpm/store", ".npm/_cacache", ".npm/_npx", ".npm/_logs", ".cache", ".bun/install/cache",
        ".gradle/caches", ".cargo/registry", ".cocoapods/repos", ".nvm/.cache", ".expo", ".Trash",
    ]

    /// Résout les liens des dossiers parents, mais pas l'élément lui-même :
    /// supprimer un lien symbolique ne doit jamais toucher sa cible.
    static func canonical(_ path: String) -> String? {
        let name = path.lastPathComponent
        guard path.hasPrefix("/"), !path.contains("\0"), !["", "/", ".", ".."].contains(name),
              let parent = realpath(path.parentPath, nil) else { return nil }
        defer { free(parent) }
        return String(cString: parent).appendingPath(name)
    }

    private static func resolved(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }

    private static func relative(_ path: String, to root: String) -> String? {
        let root = resolved(root)
        guard path.hasPrefix(root + "/") else { return nil }
        return String(path.dropFirst(root.count + 1))
    }

    private static func isInside(_ path: String, _ tree: String) -> Bool {
        path.lowercased() == tree.lowercased() || path.lowercased().hasPrefix(tree.lowercased() + "/")
    }

    /// `nil` si la suppression est permise, sinon la raison du refus.
    func refusal(for path: String, permanently: Bool = false) -> String? {
        guard let target = Self.canonical(path) else { return tr("Chemin invalide") }
        if Self.isInside(Self.resolved(Bundle.main.bundlePath), target) { return tr("MacPanel ne peut pas se supprimer lui-même") }
        if target.split(separator: "/").contains(".git") { return tr("Historique Git protégé") }

        if Self.relative(target, to: temporary) != nil { return nil }

        if Self.relative(target, to: applications) != nil {
            return permanently ? tr("Passe obligatoirement par la corbeille") : nil
        }
        guard let relative = Self.relative(target, to: home) else { return tr("Hors de ton dossier personnel") }
        let parts = relative.split(separator: "/").map(String.init)

        if parts.count == 1, Self.protectedFolders.contains(where: { $0.caseInsensitiveCompare(parts[0]) == .orderedSame }) {
            return tr("Dossier essentiel du compte")
        }
        if parts.count == 2, parts[0].caseInsensitiveCompare("Library") == .orderedSame { return tr("Dossier système de la Bibliothèque") }
        if Self.protectedTrees.contains(where: { Self.isInside(relative, $0) }) { return tr("Données personnelles protégées") }

        if permanently {
            let regenerable = Self.regenerableTrees.contains { Self.isInside(relative, $0) && relative.lowercased() != ".expo" }
            guard regenerable || ProjectScanner.isArtifact(target) else { return tr("Passe obligatoirement par la corbeille") }
        }
        return nil
    }
}

struct DeletionItem: Sendable, Hashable {
    enum Kind: Sendable, Hashable { case path, simulator(udid: String), docker(Docker.Target), trash }
    var path: String
    var size: Int64
    var kind: Kind = .path
    /// Passe par la corbeille même si l'utilisateur a choisi la suppression définitive.
    var trashOnly = false
}

struct DeletionReport: Sendable {
    struct Failure: Sendable, Identifiable { let id = UUID(); let path: String; let reason: String }
    var removed: Set<String> = []
    var bytes: Int64 = 0
    var failures: [Failure] = []
}

enum Deleter {
    static func delete(
        _ items: [DeletionItem], permanently: Bool, guardian: DeletionGuard = DeletionGuard(), docker: Docker = Docker(),
        progress: @Sendable (Int) -> Void = { _ in }
    ) async -> DeletionReport {
        var report = DeletionReport()
        // La corbeille d'abord : sinon on effacerait aussi ce qu'on vient d'y mettre.
        let ordered = items.filter { $0.kind == .trash } + items.filter { $0.kind != .trash }
        for (index, item) in ordered.enumerated() {
            if Task.isCancelled { break }
            progress(index)
            if let reason = await remove(item, permanently: permanently && !item.trashOnly, guardian: guardian, docker: docker) {
                report.failures.append(.init(path: item.path, reason: reason))
            } else {
                report.removed.insert(item.path)
                report.bytes += item.size
            }
        }
        return report
    }

    private static func remove(_ item: DeletionItem, permanently: Bool, guardian: DeletionGuard, docker: Docker) async -> String? {
        let manager = FileManager.default
        switch item.kind {
        case .simulator(let udid):
            guard UUID(uuidString: udid) != nil else { return tr("Identifiant de simulateur invalide") }
            let output = await Shell.run("/usr/bin/xcrun", ["simctl", "delete", udid])
            return output.status == 0 ? nil : output.text.trimmingCharacters(in: .whitespacesAndNewlines)

        case .docker(let target):
            return await docker.prune(target)

        case .trash:
            var failed = 0
            for child in manager.children(of: guardian.home.appendingPath(".Trash")) {
                if guardian.refusal(for: child, permanently: true) != nil { failed += 1; continue }
                do { try manager.removeItem(atPath: child) } catch { failed += 1 }
            }
            return failed == 0 ? nil : tr("\(failed) éléments de la corbeille n'ont pas pu être supprimés")

        case .path:
            if let reason = guardian.refusal(for: item.path, permanently: permanently) { return reason }
            do {
                if permanently {
                    try manager.removeItem(atPath: item.path)
                } else {
                    try manager.trashItem(at: URL(fileURLWithPath: item.path), resultingItemURL: nil)
                }
                return nil
            } catch {
                return error.localizedDescription
            }
        }
    }
}
