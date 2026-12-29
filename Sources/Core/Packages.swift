import Foundation

enum Ecosystem: String, Sendable, Codable { case npm, PyPI, crates = "crates.io", RubyGems }

struct PackageRef: Hashable, Sendable {
    let ecosystem: Ecosystem
    let name: String
    let version: String
}

struct SuspiciousPackage: Sendable, Identifiable {
    var id: String { path + reason }
    let name: String
    let path: String
    let reason: String
}

struct PackageInventory: Sendable {
    /// Où chaque paquet a été trouvé : dossier installé ou fichier de verrouillage.
    var locations: [PackageRef: [String]] = [:]
    var suspicious: [SuspiciousPackage] = []

    mutating func add(_ ref: PackageRef, at path: String) {
        // Seules les vraies versions publiées ont un sens pour la base de vulnérabilités.
        guard ref.version.first?.isNumber == true, !ref.name.isEmpty, ref.name.count < 215 else { return }
        locations[ref, default: []].append(path)
    }

    mutating func merge(_ other: PackageInventory) {
        locations.merge(other.locations) { $0 + $1 }
        suspicious += other.suspicious
    }
}

enum PackageScanner {
    static let lockfiles: Set<String> = ["package-lock.json", "npm-shrinkwrap.json", "pnpm-lock.yaml", "yarn.lock", "bun.lock",
                                         "Cargo.lock", "poetry.lock", "uv.lock", "Gemfile.lock"]

    /// Racines par défaut : tout le compte, plus les paquets installés globalement.
    /// Le compte est découpé par dossier pour être lu en parallèle.
    static var defaultRoots: [String] {
        FileManager.default.children(of: Access.home).filter { $0 != Access.home + "/Library" } + [Access.home + "/Library/pnpm/global", "/opt/homebrew/lib", "/usr/local/lib"]
            .filter { FileManager.default.fileExists(atPath: $0) }
    }

    static func scan(_ root: String, progress: @Sendable (Int) -> Void = { _ in }) -> PackageInventory {
        var inventory = PackageInventory()
        var seen = 0
        let library = Access.home + "/Library"
        DiskWalker.walk(root) { entry in
            if entry.isDirectory {
                let name = entry.name
                if entry.path == library || name == ".git" || name == "_cacache" || name == ".Trash" { return .skip }
                if name.hasSuffix(".dist-info"), let dash = name.dropLast(10).lastIndex(of: "-") {
                    let project = name[..<dash].lowercased().replacing("_", with: "-")
                    let version = name[name.index(after: dash)...].dropLast(10)
                    inventory.add(PackageRef(ecosystem: .PyPI, name: project, version: String(version)), at: entry.path)
                    return .skip
                }
                return .proceed
            }
            guard entry.isRegularFile, !entry.isDataless else { return .proceed }
            let name = entry.name
            if name == "package.json" {
                if isPackageRoot(entry.path.parentPath) {
                    readInstalled(entry.path, into: &inventory)
                    seen += 1
                    if seen % 500 == 0 { progress(seen) }
                }
            } else if lockfiles.contains(name) || (name.hasPrefix("requirements") && name.hasSuffix(".txt")) {
                // Les fichiers de verrouillage livrés dans des paquets ne décrivent pas ce qui est installé.
                if !entry.path.contains("/node_modules/"), let text = try? String(contentsOfFile: entry.path, encoding: .utf8) {
                    for ref in LockfileParser.parse(name: name, text: text) { inventory.add(ref, at: entry.path) }
                }
            } else if name == "shai-hulud-workflow.yml" || name == "shai-hulud.yaml" {
                inventory.suspicious.append(.init(name: name, path: entry.path, reason: tr("Fichier laissé par le ver npm « Shai-Hulud »")))
            }
            return .proceed
        }
        return inventory
    }

    /// `…/node_modules/nom` ou `…/node_modules/@portée/nom`.
    static func isPackageRoot(_ directory: String) -> Bool {
        let parent = directory.parentPath
        if parent.lastPathComponent == "node_modules" { return !directory.lastPathComponent.hasPrefix("@") }
        return parent.lastPathComponent.hasPrefix("@") && parent.parentPath.lastPathComponent == "node_modules"
    }

    private static func readInstalled(_ path: String, into inventory: inout PackageInventory) {
        guard let data = FileManager.default.contents(atPath: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = json["name"] as? String, let version = json["version"] as? String else { return }
        let directory = path.parentPath
        if json["private"] as? Bool != true {
            inventory.add(PackageRef(ecosystem: .npm, name: name, version: version), at: directory)
        }
        if let scripts = json["scripts"] as? [String: Any], let reason = suspiciousScript(scripts.compactMapValues { $0 as? String }) {
            inventory.suspicious.append(.init(name: "\(name) \(version)", path: directory, reason: reason))
        }
        for file in ["setup_bun.js", "bun_environment.js"] where FileManager.default.fileExists(atPath: directory.appendingPath(file)) {
            inventory.suspicious.append(.init(name: "\(name) \(version)", path: directory, reason: tr("Contient \(file), signature du ver npm « Shai-Hulud »")))
        }
    }

    /// Repère un script qui s'exécute tout seul à l'installation et fait quelque chose d'inhabituel.
    static func suspiciousScript(_ scripts: [String: String]) -> String? {
        for hook in ["preinstall", "install", "postinstall"] {
            guard let command = scripts[hook] else { continue }
            let checks: [(Regex<Substring>, String)] = [
                (/(?i)\b(?:curl|wget)\b[^|;&]*\|\s*(?:sudo\s+)?(?:ba|z)?sh\b/, tr("télécharge et exécute un script")),
                (/(?i)\bbase64\b\s+(?:-d|-D|--decode)/, tr("décode du code masqué")),
                (/(?i)\beval\s*\(|\beval\s+["$]/, tr("évalue du code dynamique")),
                (/(?i)(?:webhook\.site|pastebin\.com|discord(?:app)?\.com\/api\/webhooks)/, tr("contacte un service utilisé pour exfiltrer des données")),
                (/^node\s+(?:\.\/)?bundle\.js$/, tr("lance bundle.js, comme le ver npm « Shai-Hulud »")),
            ]
            for (pattern, meaning) in checks where command.contains(pattern) {
                return tr("Le script \(hook) \(meaning)")
            }
        }
        return nil
    }
}

enum LockfileParser {
    static func parse(name: String, text: String) -> Set<PackageRef> {
        switch name {
        case "package-lock.json", "npm-shrinkwrap.json": npm(text)
        case "pnpm-lock.yaml": pnpm(text)
        case "yarn.lock": yarn(text)
        case "bun.lock": bun(text)
        case "Cargo.lock": toml(text, .crates)
        case "poetry.lock", "uv.lock": toml(text, .PyPI)
        case "Gemfile.lock": gems(text)
        default: name.hasPrefix("requirements") ? requirements(text) : []
        }
    }

    private static func isPublic(_ resolved: String?) -> Bool {
        guard let resolved, !resolved.isEmpty else { return true }
        return resolved.contains("registry.npmjs.org") || resolved.contains("registry.yarnpkg.com")
    }

    private static func npm(_ text: String) -> Set<PackageRef> {
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return [] }
        var refs = Set<PackageRef>()
        if let packages = json["packages"] as? [String: [String: Any]] {
            for (path, info) in packages {
                guard let range = path.range(of: "node_modules/", options: .backwards), info["link"] as? Bool != true,
                      let version = info["version"] as? String, isPublic(info["resolved"] as? String) else { continue }
                refs.insert(PackageRef(ecosystem: .npm, name: info["name"] as? String ?? String(path[range.upperBound...]), version: version))
            }
            return refs
        }
        func visit(_ dependencies: [String: Any]?) {
            for case let (name, info as [String: Any]) in dependencies ?? [:] {
                if let version = info["version"] as? String, isPublic(info["resolved"] as? String) {
                    refs.insert(split(version.hasPrefix("npm:") ? String(version.dropFirst(4)) : "\(name)@\(version)"))
                }
                visit(info["dependencies"] as? [String: Any])
            }
        }
        visit(json["dependencies"] as? [String: Any])
        return refs
    }

    /// « @portée/nom@1.2.3 » → nom et version.
    private static func split(_ spec: String) -> PackageRef {
        guard let at = spec.lastIndex(of: "@"), at != spec.startIndex else { return PackageRef(ecosystem: .npm, name: spec, version: "") }
        return PackageRef(ecosystem: .npm, name: String(spec[..<at]), version: String(spec[spec.index(after: at)...]))
    }

    private static func pnpm(_ text: String) -> Set<PackageRef> {
        var refs = Set<PackageRef>()
        var active = false
        for line in text.split(separator: "\n") {
            if !line.hasPrefix(" ") { active = line.hasPrefix("packages:") || line.hasPrefix("snapshots:"); continue }
            guard active, line.hasPrefix("  "), !line.hasPrefix("   ") else { continue }
            var key = line.trimmingCharacters(in: .whitespaces)
            guard let colon = key.range(of: ":", options: .backwards) else { continue }
            key = String(key[..<colon.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            if let peers = key.firstIndex(of: "(") { key = String(key[..<peers]) }
            if key.hasPrefix("/") { key.removeFirst() }
            // Ancien format : « nom/1.2.3_pair@1.0.0 ».
            if let match = key.wholeMatch(of: /((?:@[^\/]+\/)?[^\/@]+)\/(\d[^_\/]*)(_.*)?/) { key = "\(match.1)@\(match.2)" }
            let ref = split(key)
            if ref.version.first?.isNumber == true { refs.insert(ref) }
        }
        return refs
    }

    private static func yarn(_ text: String) -> Set<PackageRef> {
        var refs = Set<PackageRef>()
        for block in text.components(separatedBy: "\n\n") {
            if let match = block.firstMatch(of: /\n\s+resolution: "?((?:@[^\/"]+\/)?[^@"]+)@npm:([^"\n]+)"?/) {
                refs.insert(PackageRef(ecosystem: .npm, name: String(match.1), version: String(match.2)))
                continue
            }
            guard !block.contains("\n  resolution:"),
                  let version = block.firstMatch(of: /\n\s+version "([^"]+)"/)?.1,
                  isPublic(block.firstMatch(of: /\n\s+resolved "([^"]+)"/).map { String($0.1) }),
                  let header = block.split(separator: "\n").first(where: { !$0.hasPrefix("#") && !$0.hasPrefix(" ") }) else { continue }
            let spec = header.split(separator: ",")[0].trimmingCharacters(in: CharacterSet(charactersIn: " \":"))
            let real = spec.range(of: "@npm:").map { String(spec[$0.upperBound...]) } ?? spec
            refs.insert(PackageRef(ecosystem: .npm, name: split(real).name, version: String(version)))
        }
        return refs
    }

    private static func bun(_ text: String) -> Set<PackageRef> {
        Set(text.matches(of: /": \["((?:@[^\/"]+\/)?[^@"]+)@(\d[^"]*)"/).map {
            PackageRef(ecosystem: .npm, name: String($0.1), version: String($0.2))
        })
    }

    private static func toml(_ text: String, _ ecosystem: Ecosystem) -> Set<PackageRef> {
        var refs = Set<PackageRef>()
        for block in text.components(separatedBy: "[[package]]").dropFirst() {
            guard let name = block.firstMatch(of: /(?m)^name = "([^"]+)"/)?.1,
                  let version = block.firstMatch(of: /(?m)^version = "([^"]+)"/)?.1 else { continue }
            let source = block.firstMatch(of: /(?m)^source = (.+)$/).map { String($0.1) }
            switch ecosystem {
            case .crates: guard source?.contains("crates.io") == true else { continue }
            default: if let source, !source.contains("pypi.org") { continue }
                if block.contains("[package.source]") { continue }
            }
            refs.insert(PackageRef(ecosystem: ecosystem, name: String(name), version: String(version)))
        }
        return refs
    }

    private static func gems(_ text: String) -> Set<PackageRef> {
        var refs = Set<PackageRef>()
        var active = false
        for line in text.split(separator: "\n") {
            if !line.hasPrefix(" ") { active = line == "GEM"; continue }
            if active, let match = line.wholeMatch(of: /\ {4}(\S+) \((\d[^)]*)\)/) {
                refs.insert(PackageRef(ecosystem: .RubyGems, name: String(match.1), version: String(match.2)))
            }
        }
        return refs
    }

    private static func requirements(_ text: String) -> Set<PackageRef> {
        Set(text.matches(of: /(?m)^\s*([A-Za-z0-9._-]+)(?:\[[^\]]*\])?\s*==\s*(\d[^\s;#,\\]*)/).map {
            PackageRef(ecosystem: .PyPI, name: $0.1.lowercased().replacing("_", with: "-"), version: String($0.2))
        })
    }
}
