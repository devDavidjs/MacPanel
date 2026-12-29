import Foundation

/// Export des failles en CSV : une ligne par faille, pour un tableur ou un assistant.
enum FlawReport {
    static func csv(
        _ findings: [PackageFinding], suspicious: [SuspiciousPackage],
        separator: String = Locale.current.decimalSeparator == "," ? ";" : ","
    ) -> String {
        var rows = [[tr("Gravité"), tr("Écosystème"), tr("Paquet"), tr("Version installée"), tr("Corrigé dans"), tr("Faille"), tr("Description"), tr("Lien"), tr("Emplacements")]]
        for finding in findings {
            let places = finding.locations.map(\.tildePath).sorted().joined(separator: " | ")
            for advisory in finding.advisories {
                rows.append([label(advisory.risk), finding.ref.ecosystem.rawValue, finding.ref.name, finding.ref.version, advisory.fixedIn ?? "",
                             advisory.id, advisory.summary, advisory.url?.absoluteString ?? "", places])
            }
        }
        for item in suspicious {
            rows.append([tr("Suspect"), "npm", item.name, "", "", "", item.reason, "", item.path.tildePath])
        }
        // Excel attend un point-virgule là où la virgule sert aux décimales, et la marque UTF-8 pour les accents.
        return "\u{FEFF}" + rows.map { $0.map(cell).joined(separator: separator) }.joined(separator: "\r\n") + "\r\n"
    }

    static func label(_ risk: PackageRisk) -> String {
        switch risk {
        case .malicious: tr("Infecté")
        case .critical: tr("Critique")
        case .high: tr("Élevée")
        case .moderate: tr("Modérée")
        case .low: tr("Faible")
        case .unknown: tr("Non classée")
        }
    }

    /// Ces textes viennent d'Internet ou de paquets : un tableur ne doit pas les exécuter comme des formules.
    private static func cell(_ text: String) -> String {
        let isScopedName = text.wholeMatch(of: /@[\w.~-]+\/[\w.~-]+(?: [\w.+-]+)?/) != nil
        let isFormula = text.first.map { "=+-@\t\r".contains($0) } == true && !isScopedName
        return "\"" + (isFormula ? "'" : "") + text.replacing("\"", with: "\"\"") + "\""
    }
}
