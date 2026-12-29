import Foundation

struct ProjectArtifact: Sendable, Identifiable, Hashable {
    var id: String { path }
    var path: String
    var relativePath: String
    var size: Int64
    /// Vrai si l'élément se régénère à coup sûr ; faux s'il faut vérifier avant.
    var isSafe: Bool
}

struct Project: Sendable, Identifiable {
    var id: String { path }
    var path: String
    var artifacts: [ProjectArtifact]
    var lastActivity: Date
    var name: String { path.lastPathComponent }
    var size: Int64 { artifacts.reduce(0) { $0 + $1.size } }
}

enum ProjectScanner {
    private struct Rule {
        var names: Set<String>
        /// Au moins un de ces fichiers doit se trouver à côté du dossier (vide : pas de condition).
        var markers: [String] = []
        /// Nom trop courant pour être sûr : on demande à Git si le dossier est ignoré.
        var ambiguous = false
        /// Peut contenir un vrai résultat (vidéos, exports), même si Git l'ignore.
        var alwaysReview = false
    }

    private static let gradle = ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"]
    private static let rules: [Rule] = [
        Rule(names: ["node_modules", ".next", ".nuxt", ".turbo", ".svelte-kit", ".parcel-cache", ".vite", ".angular",
                     ".astro", ".docusaurus", ".expo"], markers: ["package.json"]),
        Rule(names: ["dist", "build", "coverage", "storybook-static"], markers: ["package.json"], ambiguous: true),
        Rule(names: ["out"], markers: ["package.json"], ambiguous: true, alwaysReview: true),
        Rule(names: ["target"], markers: ["Cargo.toml"]),
        Rule(names: ["target"], markers: ["pom.xml"], ambiguous: true),
        Rule(names: [".build"], markers: ["Package.swift"]),
        Rule(names: ["Pods"], markers: ["Podfile"]),
        Rule(names: ["build"], markers: ["Podfile", "pubspec.yaml", "project.yml"] + gradle, ambiguous: true),
        Rule(names: [".gradle", ".cxx"], markers: gradle),
        Rule(names: [".dart_tool"], markers: ["pubspec.yaml"]),
        Rule(names: ["vendor"], markers: ["composer.json"], ambiguous: true),
        Rule(names: ["__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache"]),
        Rule(names: [".venv", "venv"], markers: ["pyproject.toml", "requirements.txt", "setup.py"], ambiguous: true),
    ]
    private static let artifactNames = rules.reduce(into: Set<String>()) { $0.formUnion($1.names) }

    static let projectMarkers: Set<String> = [
        "package.json", "Cargo.toml", "Package.swift", "Podfile", "pubspec.yaml", "pyproject.toml", "requirements.txt",
        "composer.json", "go.mod", "Gemfile", "pom.xml", "build.gradle", "build.gradle.kts", "project.yml",
    ]

    private static func rule(for path: String) -> Rule? {
        let name = path.lastPathComponent
        guard artifactNames.contains(name) else { return nil }
        let parent = path.parentPath
        let matching = rules.filter { rule in
            rule.names.contains(name) &&
                (rule.markers.isEmpty || rule.markers.contains { FileManager.default.fileExists(atPath: parent.appendingPath($0)) })
        }
        return matching.first { !$0.ambiguous } ?? matching.first
    }

    static func isArtifact(_ path: String) -> Bool { rule(for: path) != nil }

    /// Trouve les projets d'un dossier et leurs fichiers régénérables. Lecture seule.
    static func scan(_ root: String) async -> [Project] {
        struct Found { var path: String; var ambiguous: Bool; var alwaysReview: Bool }
        var found: [Found] = []
        var gitRoots = Set<String>()
        var markerRoots = Set<String>()

        DiskWalker.walk(root) { entry in
            let name = entry.name
            if name == ".git" { gitRoots.insert(entry.path.parentPath); return .skip }
            guard entry.isDirectory else {
                if projectMarkers.contains(name) { markerRoots.insert(entry.path.parentPath) }
                return .proceed
            }
            if entry.path == root { return .proceed }
            if let rule = rule(for: entry.path) {
                found.append(Found(path: entry.path, ambiguous: rule.ambiguous, alwaysReview: rule.alwaysReview))
                return .skip
            }
            // node_modules orphelin, paquets d'apps et dossiers cachés : rien à y chercher.
            let isBundle = ["app", "framework", "photoslibrary", "xcodeproj"].contains(entry.ext)
            return name == "node_modules" || name == "Library" || name.hasPrefix(".") || isBundle ? .skip : .proceed
        }

        func owner(of path: String) -> String {
            var topMarker: String?
            var current = path
            while current.hasPrefix(root) {
                if gitRoots.contains(current) { return current }
                if markerRoots.contains(current) { topMarker = current }
                if current == root { break }
                current = current.parentPath
            }
            return topMarker ?? path
        }

        var groups: [String: [Found]] = [:]
        for project in gitRoots.union(markerRoots) { groups[owner(of: project), default: []] += [] }
        for item in found { groups[owner(of: item.path.parentPath), default: []].append(item) }

        var projects: [Project] = []
        for (path, items) in groups {
            if Task.isCancelled { break }
            let isGit = gitRoots.contains(path)
            let relatives = items.map { String($0.path.dropFirst(path.count + 1)) }
            let tracked = isGit ? await git(path, ["ls-files", "-z", "--"] + relatives, isEmpty: relatives.isEmpty) : []
            let ambiguous = zip(items, relatives).filter { $0.0.ambiguous }.map(\.1)
            let ignored = isGit ? Set(await git(path, ["check-ignore", "--"] + ambiguous, isEmpty: ambiguous.isEmpty)) : []

            var artifacts: [ProjectArtifact] = []
            for (item, relative) in zip(items, relatives) {
                // Versionné dans Git : ce n'est pas un fichier régénérable, on n'y touche pas.
                if tracked.contains(where: { $0.hasPrefix(relative + "/") }) { continue }
                let size = DiskWalker.measure(item.path).bytes
                guard size >= 100_000 else { continue }
                artifacts.append(ProjectArtifact(path: item.path, relativePath: relative, size: size,
                                                 isSafe: !item.alwaysReview && (!item.ambiguous || ignored.contains(relative))))
            }
            projects.append(Project(path: path, artifacts: artifacts.sorted { $0.size > $1.size }, lastActivity: lastActivity(path)))
        }
        return projects.sorted { $0.size > $1.size }
    }

    private static func git(_ directory: String, _ arguments: [String], isEmpty: Bool) async -> [String] {
        if isEmpty { return [] }
        // fsmonitor désactivé : la config d'un dépôt ne doit pas pouvoir lancer de programme.
        let output = await Shell.run("/usr/bin/git", ["-c", "core.fsmonitor=false", "-c", "core.quotepath=false", "-C", directory] + arguments)
        guard output.status == 0 else { return [] }
        return output.text.split(whereSeparator: { $0 == "\0" || $0 == "\n" }).map(String.init)
    }

    private static func lastActivity(_ path: String) -> Date {
        [".git/logs/HEAD", ".git/index", "package.json", "Cargo.toml", "Package.swift", ""].compactMap {
            (try? FileManager.default.attributesOfItem(atPath: path.appendingPath($0)))?[.modificationDate] as? Date
        }.max() ?? .distantPast
    }

    /// Propose les dossiers du compte qui ressemblent à des projets, sur trois niveaux.
    static func suggestions(home: String = Access.home) -> [String] {
        let ignored: Set<String> = ["Library", "Applications", "Movies", "Music", "Pictures", "Public"]
        var result: [String] = []
        func explore(_ directory: String, depth: Int) {
            for child in FileManager.default.children(of: directory) {
                let name = child.lastPathComponent
                guard !name.hasPrefix("."), !(depth == 0 && ignored.contains(name)), name != "node_modules" else { continue }
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: child, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
                let names = Set((try? FileManager.default.contentsOfDirectory(atPath: child)) ?? [])
                if names.contains(".git") || !names.isDisjoint(with: projectMarkers) || names.contains(where: { $0.hasSuffix(".xcodeproj") }) {
                    result.append(child)
                } else if depth < 2 {
                    explore(child, depth: depth + 1)
                }
            }
        }
        explore(home, depth: 0)
        return result.sorted()
    }
}
