import Foundation

struct LaunchItem: Sendable, Identifiable {
    enum Scope: Sendable { case user, allUsers, system }
    var id: String { path }
    let path: String
    let label: String
    let program: String?
    let scope: Scope
    let runsAtLoad: Bool
    var isEnabled: Bool
    let issue: String?
    let issueLevel: ThreatLevel
    /// Les services système demandent un mot de passe administrateur : on les montre sans les modifier.
    var canToggle: Bool { scope != .system }
}

enum LaunchItems {
    static func load(home: String = Access.home) async -> [LaunchItem] {
        async let userDisabled = disabledLabels("gui/\(getuid())")
        async let systemDisabled = disabledLabels("system")
        let (user, system) = await (userDisabled, systemDisabled)
        let folders: [(String, LaunchItem.Scope)] = [
            (home + "/Library/LaunchAgents", .user), ("/Library/LaunchAgents", .allUsers), ("/Library/LaunchDaemons", .system),
        ]
        return folders.flatMap { folder, scope in
            FileManager.default.children(of: folder).filter { $0.hasSuffix(".plist") }.sorted().compactMap {
                parse($0, scope: scope, disabled: scope == .system ? system : user)
            }
        }
    }

    static func parse(_ path: String, scope: LaunchItem.Scope, disabled: Set<String> = []) -> LaunchItem? {
        guard let data = FileManager.default.contents(atPath: path),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        let label = plist["Label"] as? String ?? (path.lastPathComponent as NSString).deletingPathExtension
        let arguments = plist["ProgramArguments"] as? [String] ?? []
        let program = plist["Program"] as? String ?? arguments.first
        let (issue, level) = diagnose(program: program, arguments: arguments)
        return LaunchItem(path: path, label: label, program: program, scope: scope, runsAtLoad: plist["RunAtLoad"] as? Bool ?? false,
                          isEnabled: !disabled.contains(label) && plist["Disabled"] as? Bool != true, issue: issue, issueLevel: level)
    }

    static func diagnose(program: String?, arguments: [String]) -> (String?, ThreatLevel) {
        if let found = ThreatScanner.suspiciousCommand(in: arguments.joined(separator: " ")) { return (found.title, .danger) }
        guard let program, program.hasPrefix("/") else { return (nil, .info) }
        if program.hasPrefix("/tmp/") || program.hasPrefix("/private/tmp/") || program.hasPrefix("/var/tmp/") || program.hasPrefix("/Users/Shared/") {
            return (tr("Lance un programme depuis un dossier temporaire ou partagé"), .danger)
        }
        if access(program, F_OK) != 0 {
            // Sans droits administrateur, certains dossiers sont illisibles : on ne conclut pas à tort.
            return errno == EACCES ? (nil, .info) : (tr("Programme introuvable : reste d'une app désinstallée"), .warning)
        }
        if program.split(separator: "/").dropLast().contains(where: { $0.hasPrefix(".") }), CodeSignature.check(program).status == .unsigned {
            return (tr("Programme non signé dans un dossier caché"), .warning)
        }
        return (nil, .info)
    }

    private static func disabledLabels(_ domain: String) async -> Set<String> {
        parseDisabled(await Shell.run("/bin/launchctl", ["print-disabled", domain]).text)
    }

    static func parseDisabled(_ text: String) -> Set<String> {
        Set(text.matches(of: /"([^"]+)" => (?:disabled|true)/).map { String($0.1) })
    }

    /// Renvoie un message d'erreur, ou `nil` si tout s'est bien passé.
    static func setEnabled(_ item: LaunchItem, _ enabled: Bool) async -> String? {
        guard item.canToggle else { return tr("Modification réservée à un administrateur") }
        let domain = "gui/\(getuid())"
        let output = await Shell.run("/bin/launchctl", [enabled ? "enable" : "disable", "\(domain)/\(item.label)"])
        guard output.status == 0 else { return output.text }
        // Le chargement immédiat peut échouer (déjà chargé ou arrêté) sans remettre en cause le réglage.
        _ = await Shell.run("/bin/launchctl", enabled ? ["bootstrap", domain, item.path] : ["bootout", "\(domain)/\(item.label)"])
        return nil
    }
}
