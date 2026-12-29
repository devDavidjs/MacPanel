import CryptoKit
import Foundation

struct FoundFile: Sendable, Identifiable, Hashable {
    var id: String { path }
    let path: String
    let size: Int64
    let modified: Date
    let lastUsed: Date
}

struct DuplicateGroup: Sendable, Identifiable {
    let id: String
    /// Du plus ancien au plus récent : le premier est considéré comme l'original.
    var files: [FoundFile]
    var size: Int64 { files.first?.size ?? 0 }
    var wasted: Int64 { size * Int64(max(files.count - 1, 0)) }
}

enum FileFinder {
    /// Bibliothèques gérées par une app : y supprimer un fichier isolé les abîmerait.
    static let packages: Set<String> = [
        "app", "photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle", "logicx", "band", "bundle",
        "framework", "xcodeproj", "xcarchive", "sparsebundle", "utm", "vmwarevm", "pvm", "aplibrary",
    ]

    private static func isSkipped(_ entry: WalkEntry, home: String) -> Bool {
        guard entry.isDirectory, entry.path != home else { return false }
        let name = entry.name
        return name.hasPrefix(".") || entry.path == home + "/Library" || packages.contains(entry.ext) || ProjectScanner.isArtifact(entry.path)
    }

    private static func file(_ entry: WalkEntry) -> FoundFile {
        FoundFile(path: entry.path, size: entry.allocated, modified: entry.modified, lastUsed: max(entry.accessed, entry.modified))
    }

    static func large(in root: String = Access.home, over minimum: Int64) async -> [FoundFile] {
        var files: [FoundFile] = []
        DiskWalker.walk(root) { entry in
            if isSkipped(entry, home: root) { return .skip }
            if entry.isRegularFile, entry.allocated >= minimum { files.append(file(entry)) }
            return .proceed
        }
        return files.sorted { $0.size > $1.size }
    }

    /// Compare la taille, puis le début, puis l'empreinte complète du contenu.
    static func duplicates(in root: String = Access.home, over minimum: Int64 = 1_000_000,
                           progress: @Sendable (Double) -> Void = { _ in }) async -> [DuplicateGroup] {
        struct FileID: Hashable { let dev: dev_t; let ino: ino_t }
        var seen = Set<FileID>()
        var bySize: [Int64: [FoundFile]] = [:]
        DiskWalker.walk(root) { entry in
            if isSkipped(entry, home: root) { return .skip }
            guard entry.isRegularFile, !entry.isDataless, entry.info.st_size >= minimum,
                  seen.insert(FileID(dev: entry.info.st_dev, ino: entry.info.st_ino)).inserted else { return .proceed }
            bySize[entry.info.st_size, default: []].append(file(entry))
            return .proceed
        }
        let candidates = bySize.values.filter { $0.count > 1 }
        var groups: [DuplicateGroup] = []
        var done = 0
        for await found in concurrentStream(candidates, limit: 4, { sameContent($0) }) {
            groups += found
            done += 1
            progress(Double(done) / Double(max(candidates.count, 1)))
        }
        return groups.sorted { $0.wasted > $1.wasted }
    }

    private static func sameContent(_ files: [FoundFile]) -> [DuplicateGroup] {
        var result: [DuplicateGroup] = []
        for (_, partial) in Dictionary(grouping: files, by: { digest($0.path, limit: 65_536) }) where partial.count > 1 {
            for (hash, same) in Dictionary(grouping: partial, by: { digest($0.path, limit: nil) }) {
                guard let hash, same.count > 1 else { continue } // nil : fichier illisible
                result.append(DuplicateGroup(id: hash, files: same.sorted { $0.modified < $1.modified }))
            }
        }
        return result
    }

    static func digest(_ path: String, limit: Int?) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var hash = SHA256()
        do {
            if let limit {
                hash.update(data: try handle.read(upToCount: limit) ?? Data())
            } else {
                while !Task.isCancelled {
                    let more = try autoreleasepool { () -> Bool in
                        guard let data = try handle.read(upToCount: 4 << 20), !data.isEmpty else { return false }
                        hash.update(data: data)
                        return true
                    }
                    if !more { break }
                }
                if Task.isCancelled { return nil }
            }
        } catch { return nil }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: Apps

struct InstalledApp: Sendable, Identifiable {
    var id: String { path }
    let path: String
    let name: String
    let bundleID: String
    let version: String
    let lastUsed: Date?
    var size: Int64 = 0
}

enum AppInventory {
    static func list(home: String = Access.home) -> [InstalledApp] {
        let manager = FileManager.default
        return ["/Applications", home + "/Applications"].flatMap { manager.children(of: $0) }.flatMap { path in
            // Certaines apps sont rangées dans un sous-dossier.
            path.hasSuffix(".app") ? [path] : path.hasSuffix("/Utilities") ? [] : manager.children(of: path).filter { $0.hasSuffix(".app") }
        }.compactMap { path in
            let canonical = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            guard !canonical.hasPrefix("/System"), let bundle = Bundle(path: path), let id = bundle.bundleIdentifier, id != "com.apple.Safari" else { return nil }
            let used = MDItemCreate(nil, path as CFString).flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
            return InstalledApp(path: path, name: (path.lastPathComponent as NSString).deletingPathExtension, bundleID: id,
                                version: bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "", lastUsed: used)
        }
    }

    /// Fichiers laissés par une app. Correspondance exacte sur l'identifiant,
    /// pour ne jamais toucher aux données d'une autre app du même éditeur.
    static func leftovers(bundleID: String, home: String = Access.home) -> [DeletionItem] {
        guard bundleID.split(separator: ".").count >= 2, !bundleID.hasPrefix("com.apple."), !bundleID.contains("/") else { return [] }
        let library = home + "/Library/"
        return [
            "Application Support/\(bundleID)", "Caches/\(bundleID)", "Containers/\(bundleID)", "HTTPStorages/\(bundleID)",
            "HTTPStorages/\(bundleID).binarycookies", "Logs/\(bundleID)", "Preferences/\(bundleID).plist",
            "Saved Application State/\(bundleID).savedState", "WebKit/\(bundleID)", "Application Scripts/\(bundleID)",
            "LaunchAgents/\(bundleID).plist",
        ].map { library + $0 }.filter { FileManager.default.fileExists(atPath: $0) }.map {
            DeletionItem(path: $0, size: DiskWalker.measure($0).bytes)
        }
    }
}

// MARK: Stockage

struct StorageSlice: Sendable, Identifiable {
    enum Kind: Int, Sendable, CaseIterable { case applications, development, documents, appData, media, other }
    var id: Kind { kind }
    let kind: Kind
    let bytes: Int64
}

struct VolumeInfo: Sendable {
    let total: Int64
    let available: Int64
    var used: Int64 { total - available }

    static func current() -> VolumeInfo? {
        let url = URL(fileURLWithPath: Access.home)
        guard let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
              let total = values.volumeTotalCapacity, let available = values.volumeAvailableCapacityForImportantUsage else { return nil }
        return VolumeInfo(total: Int64(total), available: available)
    }
}

struct FolderEntry: Sendable, Identifiable {
    var id: String { path }
    let path: String
    let isDirectory: Bool
    let size: Int64
    var name: String { path.lastPathComponent }
}

enum StorageAnalyzer {
    private struct Part: Sendable { let kind: StorageSlice.Kind; let path: String }

    static func slices(used: Int64, home: String = Access.home) async -> [StorageSlice] {
        var parts = [Part(kind: .applications, path: "/Applications"), Part(kind: .applications, path: home + "/Applications")]
        let media: Set<String> = ["Pictures", "Movies", "Music"]
        for path in FileManager.default.children(of: home) {
            let name = path.lastPathComponent
            if name == "Applications" || name == ".Trash" { continue }
            if name == "Library" {
                for child in FileManager.default.children(of: path) {
                    parts.append(Part(kind: ["Developer", "pnpm", "Android"].contains(child.lastPathComponent) ? .development : .appData, path: child))
                }
                continue
            }
            let isProject = name == "Developer" || name.hasPrefix(".") || FileManager.default.children(of: path).contains {
                $0.lastPathComponent == ".git" || ProjectScanner.projectMarkers.contains($0.lastPathComponent)
            }
            parts.append(Part(kind: media.contains(name) ? .media : isProject ? .development : .documents, path: path))
        }
        var totals: [StorageSlice.Kind: Int64] = [:]
        for await (kind, bytes) in concurrentStream(parts, { ($0.kind, DiskWalker.measure($0.path).bytes) }) { totals[kind, default: 0] += bytes }
        // Tout ce qu'on ne peut pas attribuer : macOS, mémoire virtuelle, instantanés, dossiers non autorisés.
        totals[.other] = max(0, used - totals.values.reduce(0, +))
        return StorageSlice.Kind.allCases.map { StorageSlice(kind: $0, bytes: totals[$0] ?? 0) }
    }

    static func contents(of folder: String) -> AsyncStream<FolderEntry> {
        concurrentStream(FileManager.default.children(of: folder)) { path in
            var info = stat()
            lstat(path, &info)
            return FolderEntry(path: path, isDirectory: info.st_mode & S_IFMT == S_IFDIR, size: DiskWalker.measure(path).bytes)
        }
    }
}
