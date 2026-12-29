import Foundation
import Security

enum ThreatLevel: Int, Sendable, Comparable { case info, warning, danger
    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

struct ThreatFinding: Sendable, Identifiable {
    var id: String { path + title }
    let level: ThreatLevel
    let title: String
    let explanation: String
    let path: String
}

enum ThreatScanner {
    // MARK: Contenu des fichiers

    private static let documentExtensions: Set<String> = [
        "pdf", "jpg", "jpeg", "png", "gif", "heic", "webp", "mp3", "mp4", "mov", "m4a", "doc", "docx", "xls", "xlsx",
        "ppt", "pptx", "pages", "numbers", "key", "zip", "rtf", "epub",
    ]
    private static let scriptExtensions: Set<String> = ["command", "sh", "zsh", "bash", "tool", "terminal", ""]

    private static let programExtensions: Set<String> = ["app", "command", "scpt", "pkg", "terminal", "exe", "scr", "tool"]

    enum Magic { case machO, script, windows, other }

    static func magic(of bytes: [UInt8]) -> Magic {
        guard bytes.count >= 4 else { return .other }
        switch (bytes[0], bytes[1], bytes[2], bytes[3]) {
        case (0xCF, 0xFA, 0xED, 0xFE), (0xCE, 0xFA, 0xED, 0xFE), (0xFE, 0xED, 0xFA, 0xCE), (0xFE, 0xED, 0xFA, 0xCF), (0xCA, 0xFE, 0xBA, 0xBE): return .machO
        case (0x23, 0x21, _, _): return .script
        case (0x4D, 0x5A, _, _): return .windows
        default: return .other
        }
    }

    private static func head(_ path: String, _ count: Int) -> Data {
        guard let handle = FileHandle(forReadingAtPath: path) else { return Data() }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: count)) ?? Data()
    }

    /// Programme déguisé en document, d'après son nom ou son contenu.
    static func disguise(name: String, header: [UInt8]) -> (level: ThreatLevel, title: String, explanation: String)? {
        let ext = DiskWalker.ext(of: name)
        if name.utf8.contains(0xE2), name.unicodeScalars.contains("\u{202E}") {
            return (.danger, tr("Nom de fichier truqué"), tr("Un caractère invisible inverse une partie du nom pour cacher la vraie extension."))
        }
        if programExtensions.contains(ext), name.lowercased().contains(/\.(pdf|docx?|xlsx?|jpe?g|png|mp[34]|mov|txt)\.(app|command|scpt|pkg|terminal|exe|scr|tool)$/) {
            return (.danger, tr("Double extension"), tr("Ce fichier se fait passer pour un document, mais c'est un programme."))
        }
        guard documentExtensions.contains(ext) else { return nil }
        switch magic(of: header) {
        case .machO, .script: return (.danger, tr("Programme déguisé en document"), tr("L'extension annonce un document, mais le contenu est exécutable."))
        case .windows: return (.warning, tr("Programme Windows déguisé"), tr("Sans effet sur un Mac, mais ce fichier est probablement malveillant."))
        case .other: return nil
        }
    }

    static func suspiciousCommand(in script: String) -> (level: ThreatLevel, title: String, explanation: String)? {
        let checks: [(Regex<Substring>, ThreatLevel, String, String)] = [
            (/spctl\s+--(?:master|global)-disable/, .danger, tr("Script qui désactive Gatekeeper"), tr("Il coupe la protection de macOS contre les apps non vérifiées. Souvent fourni avec des logiciels piratés.")),
            (/(?i)osascript[^\n]*display dialog[^\n]*(?:password|mot de passe|hidden answer)/, .danger, tr("Fausse demande de mot de passe"), tr("Méthode courante pour voler le mot de passe de la session.")),
            (/dscl\s+\S+\s+-?authonly/, .danger, tr("Script qui teste ton mot de passe"), tr("Méthode courante des logiciels voleurs de données.")),
            (/login\.keychain-db/, .warning, tr("Script qui accède au trousseau"), tr("Le trousseau contient tes mots de passe.")),
            (/(?i)base64\s+(?:-d|-D|--decode)[^\n]*\|\s*(?:sudo\s+)?(?:ba|z)?sh\b/, .danger, tr("Script qui exécute du code masqué"), tr("Il décode un contenu caché puis le lance.")),
            (/csrutil\s+disable/, .danger, tr("Script qui désactive la protection système"), tr("Il cherche à couper la protection de l'intégrité du système.")),
            (/(?:curl|wget)\b[^\n|]*\|\s*(?:sudo\s+)?(?:\/bin\/)?(?:ba|z)?sh\b/, .warning, tr("Script qui télécharge et exécute du code"), tr("Courant pour des installeurs légitimes, mais vérifie la source.")),
            (/xattr\s+-(?:d|rd|dr|c|cr|rc)\s/, .warning, tr("Script qui lève la quarantaine"), tr("Il retire le marquage qui permet à macOS de vérifier un téléchargement.")),
        ]
        for (pattern, level, title, explanation) in checks where script.contains(pattern) { return (level, title, explanation) }
        return nil
    }

    /// Dossiers où arrivent les fichiers venus de l'extérieur : les scripts et programmes y sont examinés de près.
    static func arrivalZones(home: String = Access.home) -> [String] {
        ["Downloads", "Desktop", "Documents", "Public"].map { home + "/" + $0 } + ["/Applications", "/Users/Shared", "/private/tmp"]
    }

    static func inspect(_ path: String, isExecutable: Bool, size: Int64, inArrivalZone: Bool) -> ThreatFinding? {
        let name = path.utf8.lastIndex(of: 0x2F).map { String(path[path.utf8.index(after: $0)...]) } ?? path
        let ext = DiskWalker.ext(of: name)
        let mayBeScript = inArrivalZone && scriptExtensions.contains(ext) && (isExecutable || !ext.isEmpty)
        let isDocument = documentExtensions.contains(ext)
        let header = isDocument || mayBeScript ? [UInt8](head(path, 8)) : []

        if let found = disguise(name: name, header: header) {
            return ThreatFinding(level: found.level, title: found.title, explanation: found.explanation, path: path)
        }
        guard mayBeScript else { return nil }
        switch magic(of: header) {
        case .machO:
            guard getxattr(path, "com.apple.quarantine", nil, 0, 0, 0) >= 0, CodeSignature.check(path).status != .trusted else { return nil }
            return ThreatFinding(level: .warning, title: tr("Programme téléchargé sans développeur identifié"),
                                 explanation: tr("Aucune signature ne permet de savoir qui l'a créé."), path: path)
        case .windows: return nil
        case .script, .other:
            guard size < 5_000_000,
                  let found = suspiciousCommand(in: String(decoding: head(path, 262_144), as: UTF8.self)) else { return nil }
            return ThreatFinding(level: found.level, title: found.title, explanation: found.explanation, path: path)
        }
    }

    enum Event: Sendable {
        /// Nombre de fichiers vérifiés depuis le dernier point, et chemin courant.
        case progress(Int, String)
        case finding(ThreatFinding)
    }

    /// Découpe le compte et sa Bibliothèque par dossier, pour les lire en parallèle.
    static func defaultUnits(home: String = Access.home) -> [String] {
        let library = home + "/Library"
        let manager = FileManager.default
        return manager.children(of: home).filter { $0 != library } + manager.children(of: library) + ["/Applications", "/Users/Shared", "/private/tmp"]
    }

    /// Vérifie tous les fichiers accessibles des dossiers donnés. Lecture seule.
    static func scanFiles(_ units: [String], zones: [String] = arrivalZones()) -> AsyncStream<Event> {
        AsyncStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                for await _ in concurrentStream(units, { scanUnit($0, zones: zones.map { $0 + "/" }) { continuation.yield($0) } }) {}
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func scanUnit(_ unit: String, zones: [String], emit: (Event) -> Void) {
        let developer = Access.home + "/Library/Developer"
        var count = 0
        DiskWalker.walk(unit) { entry in
            let path = entry.path
            if entry.isDirectory {
                let name = entry.name
                // Les noms de paquets d'apps comptent aussi (« facture.pdf.app »).
                if entry.ext == "app" {
                    if let found = disguise(name: name, header: []) {
                        emit(.finding(.init(level: found.level, title: found.title, explanation: found.explanation, path: path)))
                    }
                    return .skip // la signature couvre tout le contenu, voir checkApp
                }
                return name == ".git" || name == "node_modules" || path == developer ? .skip : .proceed
            }
            guard entry.isRegularFile, !entry.isDataless else { return .proceed }
            count += 1
            if count == 1000 { emit(.progress(count, path)); count = 0 }
            let arrival = zones.contains { path.hasPrefix($0) }
            if let finding = inspect(path, isExecutable: entry.isExecutable, size: entry.info.st_size, inArrivalZone: arrival) { emit(.finding(finding)) }
            return .proceed
        }
        if count > 0 { emit(.progress(count, unit)) }
    }

    static func scanShellProfiles(home: String = Access.home) -> [ThreatFinding] {
        [".zshrc", ".zprofile", ".zshenv", ".zlogin", ".bashrc", ".bash_profile", ".profile"].compactMap { name in
            let path = home + "/" + name
            guard let text = try? String(contentsOfFile: path, encoding: .utf8), let found = suspiciousCommand(in: text) else { return nil }
            return ThreatFinding(level: found.level, title: found.title,
                                 explanation: tr("Exécuté à chaque ouverture du Terminal. ") + found.explanation, path: path)
        }
    }

    static func checkApp(_ path: String) -> ThreatFinding? {
        let identifier = Bundle(path: path)?.bundleIdentifier ?? ""
        // Vérifier chaque ressource de Xcode prendrait plusieurs minutes.
        let signature = CodeSignature.check(path, includingResources: !identifier.hasPrefix("com.apple."))
        switch signature.status {
        case .trusted: return nil
        case .revoked: return .init(level: .danger, title: tr("Certificat révoqué par Apple"), explanation: tr("Apple a retiré sa confiance au développeur de cette app. Supprime-la."), path: path)
        case .unsigned: return .init(level: .warning, title: tr("App non signée"), explanation: tr("Impossible de savoir qui l'a créée ni si elle a été modifiée."), path: path)
        case .adHoc: return .init(level: .warning, title: tr("Développeur non identifié"), explanation: tr("App signée localement, sans certificat Apple. Normal si tu l'as compilée toi-même."), path: path)
        case .altered: return .init(level: .warning, title: tr("App modifiée depuis sa signature"), explanation: tr("Peut venir d'une mise à jour incomplète. Réinstalle-la depuis le site officiel."), path: path)
        }
    }
}

struct CodeSignature: Sendable {
    enum Status: Sendable { case trusted, adHoc, unsigned, altered, revoked }
    let status: Status

    static func check(_ path: String, includingResources: Bool = true) -> CodeSignature {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code else {
            return .init(status: .unsigned)
        }
        var flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures)
        if !includingResources { flags.insert(SecCSFlags(rawValue: kSecCSDoNotValidateResources)) }
        switch SecStaticCodeCheckValidity(code, flags, nil) {
        case errSecSuccess: break
        case errSecCSUnsigned: return .init(status: .unsigned)
        case OSStatus(CSSMERR_TP_CERT_REVOKED): return .init(status: .revoked)
        default: return .init(status: .altered)
        }
        // Une signature valide ne suffit pas : elle doit remonter à un certificat émis par Apple.
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple generic" as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return .init(status: .adHoc) }
        let basic = SecCSFlags(rawValue: kSecCSBasicValidateOnly)
        return .init(status: SecStaticCodeCheckValidity(code, basic, requirement) == errSecSuccess ? .trusted : .adHoc)
    }
}

// MARK: Protections de macOS

struct Protection: Sendable, Identifiable {
    enum ID: Sendable { case gatekeeper, integrity, fileVault, firewall }
    let id: ID
    let name: String
    let detail: String
    /// `nil` quand l'état n'a pas pu être lu.
    let isOn: Bool?
}

enum Protections {
    static func check() async -> [Protection] {
        async let gatekeeper = Shell.run("/usr/sbin/spctl", ["--status"])
        async let integrity = Shell.run("/usr/bin/csrutil", ["status"])
        async let vault = Shell.run("/usr/bin/fdesetup", ["status"])
        async let firewall = Shell.run("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"])
        func state(_ text: String, on: String, off: String) -> Bool? { text.contains(on) ? true : text.contains(off) ? false : nil }
        return await [
            Protection(id: .gatekeeper, name: "Gatekeeper", detail: tr("Bloque les apps non vérifiées"), isOn: state(gatekeeper.text, on: "assessments enabled", off: "assessments disabled")),
            Protection(id: .integrity, name: tr("Intégrité du système"), detail: tr("Protège les fichiers de macOS"), isOn: state(integrity.text, on: "status: enabled", off: "status: disabled")),
            Protection(id: .fileVault, name: "FileVault", detail: tr("Chiffre ton disque"), isOn: state(vault.text, on: "FileVault is On", off: "FileVault is Off")),
            Protection(id: .firewall, name: tr("Coupe-feu"), detail: tr("Filtre les connexions entrantes"), isOn: state(firewall.text, on: "enabled", off: "disabled")),
        ]
    }
}

// MARK: ClamAV (facultatif)

enum ClamAV {
    static let installCommand = "brew install clamav && cp /opt/homebrew/etc/clamav/freshclam.conf.sample /opt/homebrew/etc/clamav/freshclam.conf && sed -i '' 's/^Example/#Example/' /opt/homebrew/etc/clamav/freshclam.conf && freshclam"

    static var executable: String? {
        ["/opt/homebrew/bin/clamscan", "/usr/local/bin/clamscan"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    enum Event: Sendable {
        case updating
        case progress(scanned: Int, total: Int)
        case infected(ThreatFinding)
        /// `unreadable` : fichiers que ClamAV n'a pas pu ouvrir.
        case finished(scanned: Int, unreadable: Int)
        case failed(String)
    }

    static func parse(_ line: String) -> ThreatFinding? {
        guard line.hasSuffix(" FOUND"), let colon = line.range(of: ": ", options: .backwards) else { return nil }
        let signature = line[colon.upperBound...].dropLast(6)
        return ThreatFinding(level: .danger, title: tr("Fichier infecté"), explanation: tr("Signature ClamAV : \(signature)"), path: String(line[..<colon.lowerBound]))
    }

    /// Met à jour les signatures. Une panne de réseau n'empêche pas d'utiliser la base déjà présente.
    private static func updateDatabase(_ executable: String) async -> String? {
        let prefix = executable.parentPath.parentPath
        _ = await Shell.run(executable.parentPath.appendingPath("freshclam"), ["--quiet"], timeout: 600)
        let files = FileManager.default.children(of: prefix.appendingPath("var/lib/clamav"))
        let hasDatabase = files.contains { $0.hasSuffix(".cvd") || $0.hasSuffix(".cld") }
        return hasDatabase ? nil : tr("La base de virus est absente. Lance « freshclam » dans le Terminal, puis réessaie.")
    }

    /// Liste les fichiers nous-mêmes : ClamAV ouvrirait aussi les fichiers iCloud non téléchargés, ce qui les téléchargerait.
    static func files(in roots: [String]) -> [String] {
        var result: [String] = []
        for root in roots {
            DiskWalker.walk(root) { entry in
                if entry.isRegularFile, !entry.isDataless, entry.info.st_size > 0, !entry.path.contains("\n") { result.append(entry.path) }
                return .proceed
            }
        }
        return result
    }

    static func scan(_ roots: [String], executable: String, updatesDatabase: Bool = true) -> AsyncStream<Event> {
        AsyncStream { continuation in
            let task = Task.detached {
                defer { continuation.finish() }
                if updatesDatabase {
                    continuation.yield(.updating)
                    if let problem = await updateDatabase(executable) { continuation.yield(.failed(problem)); return }
                }
                let files = files(in: roots)
                guard !Task.isCancelled else { return }
                guard !files.isEmpty else { continuation.yield(.finished(scanned: 0, unreadable: 0)); return }
                let list = NSTemporaryDirectory().appendingPath("macpanel-clamav-\(UUID().uuidString).txt")
                defer { try? FileManager.default.removeItem(atPath: list) }
                do { try files.joined(separator: "\n").write(toFile: list, atomically: true, encoding: .utf8) } catch {
                    continuation.yield(.failed(error.localizedDescription)); return
                }
                continuation.yield(.progress(scanned: 0, total: files.count))
                var scanned = 0, unreadable = 0, lastMessage = ""
                for await line in Shell.lines(executable, ["--no-summary", "--file-list=" + list]) {
                    switch line {
                    case .text(let text):
                        if let finding = parse(text) { scanned += 1; continuation.yield(.infected(finding)) }
                        else if text.hasSuffix(": OK") { scanned += 1 }
                        else if text.hasPrefix("/"), text.hasSuffix("ERROR") || text.contains(": Can't") || text.contains(": Access denied") { unreadable += 1 }
                        else if text.hasPrefix("ERROR") || text.hasPrefix("LibClamAV Error") { lastMessage = text }
                        if scanned % 50 == 0 { continuation.yield(.progress(scanned: scanned, total: files.count)) }
                    // 0 : rien trouvé, 1 : fichiers infectés, 2 : erreurs, par exemple un fichier effacé entre-temps.
                    case .exit(let status):
                        if status == 0 || status == 1 || (status == 2 && scanned > 0) {
                            continuation.yield(.finished(scanned: scanned, unreadable: max(unreadable, files.count - scanned)))
                        } else {
                            continuation.yield(.failed(lastMessage.isEmpty ? tr("ClamAV s'est arrêté (code \(status))") : lastMessage))
                        }
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
