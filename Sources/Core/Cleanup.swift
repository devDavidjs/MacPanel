import Foundation

enum CleanupRisk: Sendable { case safe, review }

struct CleanupItem: Sendable, Identifiable, Hashable {
    var id: String { target.path }
    var title: String
    var note: String?
    var risk: CleanupRisk
    var target: DeletionItem
    var size: Int64 { target.size }
}

struct CleanupCategory: Sendable, Identifiable {
    enum ID: String, Sendable, CaseIterable { case appCaches, xcode, packages, docker, temporary, logs, installers, backups, trash }
    let id: ID
    var items: [CleanupItem]
    var size: Int64 { items.reduce(0) { $0 + $1.size } }
}

struct CleanupScanner: Sendable {
    var home = Access.home
    var temporary = NSTemporaryDirectory()
    var applications = "/Applications"
    var skipped = Access.skippedPaths
    /// Identifiants des apps ouvertes : on ne présélectionne pas leur cache.
    var runningApps: Set<String> = []
    var docker = Docker()
    var appNames: @Sendable (String) -> String? = { _ in nil }

    static let minimumSize: Int64 = 1_000_000
    static let staleAge: TimeInterval = 3 * 86_400

    private struct Candidate: Sendable {
        var path: String
        var title: String
        var note: String?
        var risk: CleanupRisk = .safe
        var kind: DeletionItem.Kind = .path
        var trashOnly = false
        var onlyIfStale = false
    }

    func scan(_ id: CleanupCategory.ID) async -> CleanupCategory {
        if id == .docker { return await dockerItems() }
        var items: [CleanupItem] = []
        for await item in concurrentStream(await candidates(id), limit: 4, { await self.measure($0) }) {
            if let item { items.append(item) }
        }
        return CleanupCategory(id: id, items: items.sorted { $0.size > $1.size })
    }

    private func dockerItems() async -> CleanupCategory {
        guard case .running(let sizes) = await docker.state() else { return CleanupCategory(id: .docker, items: []) }
        let items = Docker.Target.allCases.compactMap { target -> CleanupItem? in
            guard let size = sizes[target], size >= Self.minimumSize else { return nil }
            // Irréversible, donc jamais présélectionné.
            return CleanupItem(title: target.title, note: target.note, risk: .review,
                               target: DeletionItem(path: target.title, size: size, kind: .docker(target)))
        }
        return CleanupCategory(id: .docker, items: items)
    }

    private func measure(_ candidate: Candidate) async -> CleanupItem? {
        let measure = DiskWalker.measure(candidate.path, skipping: skipped)
        guard measure.bytes >= Self.minimumSize else { return nil }
        if candidate.onlyIfStale, measure.newest > Date().addingTimeInterval(-Self.staleAge) { return nil }
        return CleanupItem(
            title: candidate.title, note: candidate.note, risk: candidate.risk,
            target: DeletionItem(path: candidate.path, size: measure.bytes, kind: candidate.kind, trashOnly: candidate.trashOnly)
        )
    }

    private func children(_ relative: String) -> [String] {
        FileManager.default.children(of: home.appendingPath(relative)).filter { !$0.lastPathComponent.hasPrefix(".DS_Store") }
    }

    private func existing(_ list: [Candidate]) -> [Candidate] {
        list.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func candidates(_ id: CleanupCategory.ID) async -> [Candidate] {
        switch id {
        case .appCaches: appCaches()
        case .xcode: await xcode()
        case .packages: packages()
        case .docker: []
        case .temporary: FileManager.default.children(of: temporary)
            .filter { !$0.lastPathComponent.hasPrefix("com.apple.") }
            .map { Candidate(path: $0, title: $0.lastPathComponent, note: tr("Inutilisé depuis plus de 3 jours"), onlyIfStale: true) }
        case .logs: children("Library/Logs")
            .filter { !$0.lastPathComponent.hasPrefix("com.apple.") }
            .map { Candidate(path: $0, title: $0.lastPathComponent) }
        case .installers: installers()
        case .backups: skipped.contains(home + "/Library/Application Support/MobileSync") ? [] :
            children("Library/Application Support/MobileSync/Backup").map {
                Candidate(path: $0, title: tr("Sauvegarde d'iPhone ou iPad"), note: $0.lastPathComponent, risk: .review, trashOnly: true)
            }
        case .trash: skipped.contains(home + "/.Trash") ? [] :
            [Candidate(path: home + "/.Trash", title: tr("Contenu de la corbeille"), note: tr("Suppression définitive"), risk: .review, kind: .trash)]
        }
    }

    private func appCaches() -> [Candidate] {
        // Caches gérés par macOS lui-même : les vider n'apporte rien et peut ralentir le système.
        let system: Set<String> = ["CloudKit", "GeoServices", "FamilyCircle", "PassKit", "Animoji", "askpermissiond", "Metadata"]
        // Longs à retélécharger : à l'utilisateur de décider.
        let heavy: Set<String> = ["ms-playwright", "ms-playwright-go", "huggingface", "Cypress"]
        return children("Library/Caches").compactMap { path in
            let name = path.lastPathComponent
            guard !name.hasPrefix("com.apple."), !system.contains(name) else { return nil }
            let running = runningApps.contains { name == $0 || name.hasPrefix($0 + ".") }
            return Candidate(
                path: path, title: appNames(name) ?? name,
                note: running ? tr("App ouverte : ferme-la avant de vider son cache") : heavy.contains(name) ? tr("Sera retéléchargé au besoin") : nil,
                risk: running || heavy.contains(name) ? .review : .safe
            )
        }
    }

    private func xcode() async -> [Candidate] {
        let base = home + "/Library/Developer"
        var list = children("Library/Developer/Xcode/DerivedData").map { path in
            // « MonProjet-abcdefghijkl… » : on retire l'identifiant ajouté par Xcode.
            let name = path.lastPathComponent.replacing(/-[a-z]{28}$/, with: "")
            return Candidate(path: path, title: "DerivedData · \(name)", note: tr("Recréé à la prochaine compilation"))
        }
        for platform in ["iOS", "watchOS", "tvOS"] {
            list += children("Library/Developer/Xcode/\(platform) DeviceSupport").map {
                Candidate(path: $0, title: tr("Symboles \($0.lastPathComponent)"), note: tr("Recopiés au prochain branchement de l'appareil"))
            }
        }
        list += existing([Candidate(path: base + "/CoreSimulator/Caches", title: tr("Caches des simulateurs"))])
        list += children("Library/Developer/Xcode/Archives").map {
            Candidate(path: $0, title: tr("Archives du \($0.lastPathComponent)"), note: tr("Utiles pour lire les rapports de crash des versions publiées"), risk: .review, trashOnly: true)
        }
        list += children("Library/Developer/CoreSimulator/Devices").compactMap { path in
            guard let data = FileManager.default.contents(atPath: path + "/device.plist"),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let name = plist["name"] as? String, let udid = plist["UDID"] as? String else { return nil }
            let runtime = (plist["runtime"] as? String)?.components(separatedBy: "SimRuntime.").last?
                .replacing("-", with: " ", maxReplacements: 1).replacing("-", with: ".") ?? ""
            return Candidate(path: path, title: tr("Simulateur \(name)"), note: tr("\(runtime) · ses apps et données seront effacées définitivement"),
                             risk: .review, kind: .simulator(udid: udid))
        }
        return list
    }

    private func packages() -> [Candidate] {
        func at(_ path: String, _ title: String, _ note: String? = tr("Retéléchargé au besoin"), _ risk: CleanupRisk = .safe) -> Candidate {
            Candidate(path: home.appendingPath(path), title: title, note: note, risk: risk)
        }
        var list = [
            at(".npm/_cacache", tr("Cache npm")), at(".npm/_npx", tr("Paquets npx")), at(".npm/_logs", tr("Journaux npm"), nil),
            at("Library/pnpm/store", tr("Magasin pnpm"), tr("Partagé par tes projets : il faudra peut-être relancer pnpm install"), .review),
            at(".bun/install/cache", tr("Cache Bun")), at(".gradle/caches", tr("Cache Gradle")), at(".nvm/.cache", tr("Cache nvm")),
            at(".cargo/registry/cache", tr("Cache Cargo")), at(".cargo/registry/src", tr("Sources Cargo")), at(".cocoapods/repos", tr("Dépôts CocoaPods")),
        ]
        list += children(".expo").filter { $0.hasSuffix("-cache") }.map {
            Candidate(path: $0, title: "Expo · \($0.lastPathComponent)", note: tr("Retéléchargé au besoin"))
        }
        let light: Set<String> = ["pip", "uv", "yarn", "node-gyp", "typescript", "go-build", "node", "pre-commit"]
        list += children(".cache").map {
            let safe = light.contains($0.lastPathComponent)
            return Candidate(path: $0, title: "Cache · \($0.lastPathComponent)", note: safe ? tr("Retéléchargé au besoin") : tr("Vérifie que tu n'en as plus besoin"), risk: safe ? .safe : .review)
        }
        return existing(list)
    }

    private func installers() -> [Candidate] {
        let images: Set<String> = ["dmg", "pkg", "iso", "xip", "mpkg"]
        let partial: Set<String> = ["crdownload", "download", "part"]
        let found = (children("Downloads") + children("Desktop") + FileManager.default.children(of: applications))
            .filter { images.contains(($0 as NSString).pathExtension.lowercased()) }
            .map { Candidate(path: $0, title: $0.lastPathComponent, note: $0.parentPath.tildePath, risk: .review, trashOnly: true) }
        let unfinished = children("Downloads")
            .filter { partial.contains(($0 as NSString).pathExtension.lowercased()) }
            .map { Candidate(path: $0, title: $0.lastPathComponent, note: tr("Téléchargement interrompu"), risk: .review, trashOnly: true, onlyIfStale: true) }
        return found + unfinished
    }
}
