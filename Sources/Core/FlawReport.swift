import Foundation

/// Export des failles en CSV : une ligne par faille, pour un tableur ou un assistant.
enum FlawReport {
    static func csv(_ findings: [PackageFinding], suspicious: [SuspiciousPackage]) -> String {
        var rows = [["Gravité", "Écosystème", "Paquet", "Version installée", "Corrigé dans", "Faille", "Description", "Lien", "Emplacements"]]
        for finding in findings {
            let places = finding.locations.map(\.tildePath).sorted().joined(separator: " | ")
            for advisory in finding.advisories {
                rows.append([label(advisory.risk), finding.ref.ecosystem.rawValue, finding.ref.name, finding.ref.version, advisory.fixedIn ?? "",
                             advisory.id, advisory.summary, advisory.url?.absoluteString ?? "", places])
            }
        }
        for item in suspicious {
            rows.append(["Suspect", "npm", item.name, "", "", "", item.reason, "", item.path.tildePath])
        }
        // Point-virgule et marque UTF-8 : sans eux, Excel en français met tout dans une colonne et casse les accents.
        return "\u{FEFF}" + rows.map { $0.map(cell).joined(separator: ";") }.joined(separator: "\r\n") + "\r\n"
    }

    static func label(_ risk: PackageRisk) -> String {
        switch risk {
        case .malicious: "Infecté"
        case .critical: "Critique"
        case .high: "Élevée"
        case .moderate: "Modérée"
        case .low: "Faible"
        case .unknown: "Non classée"
        }
    }

    /// Ces textes viennent d'Internet ou de paquets : un tableur ne doit pas les exécuter comme des formules.
    private static func cell(_ text: String) -> String {
        let isScopedName = text.wholeMatch(of: /@[\w.~-]+\/[\w.~-]+(?: [\w.+-]+)?/) != nil
        let isFormula = text.first.map { "=+-@\t\r".contains($0) } == true && !isScopedName
        return "\"" + (isFormula ? "'" : "") + text.replacing("\"", with: "\"\"") + "\""
    }
}
