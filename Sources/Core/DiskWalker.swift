import Darwin
import Foundation

struct WalkEntry {
    let path: String
    let isDirectory: Bool
    let isRegularFile: Bool
    let info: stat

    // Appelés pour chaque fichier du disque : on évite les conversions NSString, bien plus lentes.
    var name: String { path.utf8.lastIndex(of: 0x2F).map { String(path[path.utf8.index(after: $0)...]) } ?? path }
    var ext: String { DiskWalker.ext(of: name) }
    /// Taille réellement occupée sur le disque (pas la taille apparente).
    var allocated: Int64 { Int64(info.st_blocks) * 512 }
    var modified: Date { Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)) }
    var accessed: Date { Date(timeIntervalSince1970: TimeInterval(info.st_atimespec.tv_sec)) }
    var isExecutable: Bool { info.st_mode & 0o111 != 0 }
    var isDataless: Bool { DiskWalker.isDataless(info) }
}

enum DiskWalker {
    enum Decision { case proceed, skip, stop }

    static func ext(of name: String) -> String {
        guard let dot = name.utf8.lastIndex(of: 0x2E), dot != name.startIndex else { return "" }
        return name[name.utf8.index(after: dot)...].lowercased()
    }

    /// Fichier iCloud non téléchargé : l'ouvrir déclencherait un téléchargement.
    static func isDataless(_ info: stat) -> Bool { info.st_flags & 0x4000_0000 != 0 }

    /// Parcours récursif sans suivre les liens symboliques ni changer de volume.
    /// S'arrête si la tâche courante est annulée.
    static func walk(
        _ root: String,
        skipping skipped: Set<String> = Access.skippedPaths,
        visit: (WalkEntry) -> Decision
    ) {
        withStream(root) { stream in
            var counter = 0
            while let node = fts_read(stream) {
                counter &+= 1
                if counter & 0x3FF == 0, Task.isCancelled { return }
                let kind = Int32(node.pointee.fts_info)
                guard kind != FTS_DP, let statp = node.pointee.fts_statp,
                      kind == FTS_D || kind == FTS_F || kind == FTS_SL || kind == FTS_DEFAULT
                else { continue }
                let info = statp.pointee
                let entry = WalkEntry(
                    path: String(cString: node.pointee.fts_path),
                    isDirectory: kind == FTS_D,
                    isRegularFile: kind == FTS_F,
                    info: info
                )
                if kind == FTS_D, isDataless(info) || skipped.contains(entry.path) {
                    fts_set(stream, node, FTS_SKIP)
                    continue
                }
                switch visit(entry) {
                case .proceed: break
                case .skip: if kind == FTS_D { fts_set(stream, node, FTS_SKIP) }
                case .stop: return
                }
            }
        }
    }

    struct Measure: Sendable {
        var bytes: Int64 = 0
        var files = 0
        var newest: Date = .distantPast
    }

    /// Taille d'un fichier ou d'un dossier. Un fichier à plusieurs liens physiques compte une fois.
    static func measure(_ root: String, skipping skipped: Set<String> = Access.skippedPaths) -> Measure {
        struct FileID: Hashable { let dev: dev_t; let ino: ino_t }
        var result = Measure()
        var linked = Set<FileID>()
        var newest = 0
        withStream(root) { stream in
            var counter = 0
            while let node = fts_read(stream) {
                counter &+= 1
                if counter & 0x3FF == 0, Task.isCancelled { return }
                let kind = Int32(node.pointee.fts_info)
                guard kind == FTS_D || kind == FTS_F || kind == FTS_SL || kind == FTS_DEFAULT,
                      let info = node.pointee.fts_statp?.pointee else { continue }
                if kind == FTS_D {
                    if isDataless(info) || (!skipped.isEmpty && skipped.contains(String(cString: node.pointee.fts_path))) {
                        fts_set(stream, node, FTS_SKIP)
                        continue
                    }
                } else {
                    result.files += 1
                    if info.st_nlink > 1, !linked.insert(FileID(dev: info.st_dev, ino: info.st_ino)).inserted { continue }
                }
                newest = max(newest, info.st_mtimespec.tv_sec)
                result.bytes += Int64(info.st_blocks) * 512
            }
        }
        if newest > 0 { result.newest = Date(timeIntervalSince1970: TimeInterval(newest)) }
        return result
    }

    private static func withStream(_ root: String, _ body: (UnsafeMutablePointer<FTS>) -> Void) {
        var argv: [UnsafeMutablePointer<CChar>?] = [strdup(root), nil]
        defer { free(argv[0]) }
        guard let stream = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return }
        defer { fts_close(stream) }
        body(stream)
    }
}

/// Exécute `operation` sur chaque élément, avec un nombre limité de tâches en parallèle,
/// et livre les résultats au fur et à mesure.
func concurrentStream<T: Sendable, R: Sendable>(
    _ items: [T], limit: Int = 6, _ operation: @escaping @Sendable (T) async -> R
) -> AsyncStream<R> {
    AsyncStream { continuation in
        let task = Task.detached(priority: .userInitiated) {
            await withTaskGroup(of: R.self) { group in
                var iterator = items.makeIterator()
                for _ in 0..<limit {
                    guard let item = iterator.next() else { break }
                    group.addTask { await operation(item) }
                }
                while let result = await group.next() {
                    if Task.isCancelled { group.cancelAll(); break }
                    continuation.yield(result)
                    if let item = iterator.next() { group.addTask { await operation(item) } }
                }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
    }
}

extension FileManager {
    func children(of path: String) -> [String] {
        ((try? contentsOfDirectory(atPath: path)) ?? []).map { (path as NSString).appendingPathComponent($0) }
    }
}

extension String {
    var lastPathComponent: String { (self as NSString).lastPathComponent }
    var parentPath: String { (self as NSString).deletingLastPathComponent }
    /// Remplace le dossier de départ par « ~ » pour l'affichage.
    var tildePath: String { (self as NSString).abbreviatingWithTildeInPath }
    func appendingPath(_ component: String) -> String { (self as NSString).appendingPathComponent(component) }
}
