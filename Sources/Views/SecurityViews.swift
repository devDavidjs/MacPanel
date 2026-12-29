import SwiftUI
import UniformTypeIdentifiers

extension PackageRisk {
    var title: String {
        switch self {
        case .malicious: "Infectés"
        case .critical: "Failles critiques"
        case .high: "Failles élevées"
        case .moderate: "Failles modérées"
        case .low: "Failles faibles"
        case .unknown: "Failles non classées"
        }
    }
    var color: Color {
        switch self { case .malicious, .critical: .red; case .high: .orange; case .moderate: .yellow; case .low, .unknown: .gray }
    }
    var symbol: String { self == .malicious ? "xmark.shield.fill" : self >= .high ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill" }
}

struct PackagesView: View {
    @Environment(AppModel.self) private var model
    @State private var expanded: Set<PackageRisk> = [.malicious]

    var body: some View {
        let store = model.packages
        Group {
            if store.isScanning {
                switch store.phase {
                case .reading(let count): ScanProgress(title: "Lecture des paquets…", detail: "\(count.text) paquets installés lus", onCancel: store.cancel)
                case .checking(let value): ScanProgress(title: "Vérification de \(store.packageCount.text) versions…", value: value, onCancel: store.cancel)
                }
            } else if !store.hasScanned {
                ScanPrompt(title: "Vérifier tes paquets", symbol: "shippingbox",
                           text: "MacPanel cherche tous les paquets npm, Python, Rust et Ruby de ton Mac et les compare à la base publique OSV.dev. Seuls leur nom et leur version sont envoyés. Tu peux exclure des paquets privés dans les réglages (⌘,).",
                           action: "Tout vérifier", onScan: store.scan)
            } else { results(store) }
        }
        .toolbar {
            if store.hasScanned {
                ToolbarItem {
                    Button("Exporter en CSV…", systemImage: "square.and.arrow.up") { export(store) }
                        .help("Enregistrer la liste des failles pour un tableur ou un assistant")
                        .disabled(store.isScanning || (store.findings.isEmpty && store.suspicious.isEmpty))
                }
                RescanButton(isScanning: store.isScanning, action: store.scan)
            }
        }
        .task { if DebugOptions.autoscan, !store.hasScanned { store.scan() } }
    }

    private func export(_ store: PackagesStore) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Failles \(Date.now.formatted(.iso8601.year().month().day())).csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(FlawReport.csv(store.findings, suspicious: store.suspicious).utf8).write(to: url, options: .atomic)
        } catch { NSAlert(error: error).runModal() }
    }

    private func results(_ store: PackagesStore) -> some View {
        Form {
            Section { summary(store) }
            if !store.suspicious.isEmpty {
                Section("Comportement suspect") {
                    ForEach(store.suspicious) { item in
                        FindingRow(level: .warning, title: item.name, text: item.reason, path: item.path)
                    }
                }
            }
            ForEach(PackageRisk.allCases.reversed(), id: \.self) { risk in
                let findings = store.findings.filter { $0.risk == risk }
                if !findings.isEmpty {
                    Section {
                        DisclosureGroup(isExpanded: Set.membership(risk, get: { expanded }, set: { expanded = $0 })) {
                            ForEach(findings.prefix(200)) { PackageRow(finding: $0) }
                        } label: {
                            HStack(spacing: 12) {
                                IconTile(symbol: risk.symbol, color: risk.color)
                                Text(risk.title)
                                Spacer()
                                Text(findings.count.plural("paquet", "paquets")).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private func summary(_ store: PackagesStore) -> some View {
        if let error = store.error {
            StatusRow(symbol: "wifi.exclamationmark", color: .orange, title: "Vérification impossible", text: "\(error) Les paquets n'ont pas pu être comparés à la base : relance l'analyse.")
        } else if !store.malicious.isEmpty {
            StatusRow(symbol: "xmark.shield.fill", color: .red, title: store.malicious.count.plural("paquet infecté", "paquets infectés"),
                      text: "Supprime-les, puis change les mots de passe et clés d'accès utilisés sur ce Mac (npm, GitHub, cloud).")
        } else {
            StatusRow(symbol: "checkmark.shield.fill", color: .green, title: "Aucun paquet infecté connu",
                      text: "\(store.packageCount.text) versions vérifiées. " + (store.findings.isEmpty ? "Aucune faille connue." : "\(store.findings.count.plural("paquet a", "paquets ont")) une faille connue : une mise à jour suffit le plus souvent."))
        }
    }
}

struct PackageRow: View {
    let finding: PackageFinding

    var body: some View {
        DisclosureGroup {
            ForEach(finding.advisories) { advisory in
                HStack(alignment: .firstTextBaseline) {
                    Text(advisory.summary).font(.callout).lineLimit(3)
                    Spacer()
                    if let url = advisory.url { Link(advisory.id, destination: url).font(.caption) }
                }
            }
            ForEach(finding.locations.prefix(20), id: \.self) { path in
                HStack {
                    Text(path.tildePath).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Afficher dans le Finder", systemImage: "magnifyingglass") { reveal(path) }.labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(finding.ref.name).fontWeight(.medium)
                    Text(finding.ref.version).foregroundStyle(.secondary)
                    Spacer()
                    Text(finding.locations.count.plural("emplacement", "emplacements")).font(.caption).foregroundStyle(.secondary)
                }
                if let fixed { Text("Corrigé dans la version \(fixed)").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    /// Version qui corrige toutes les failles dont on connaît le correctif.
    private var fixed: String? {
        finding.advisories.compactMap(\.fixedIn).max { $0.compare($1, options: .numeric) == .orderedAscending }
    }
}

struct StatusRow: View {
    let symbol: String
    let color: Color
    let title: String
    let text: String
    var body: some View {
        HStack(spacing: 14) {
            IconTile(symbol: symbol, color: color, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title3.bold())
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }
}

struct FindingRow: View {
    let level: ThreatLevel
    let title: String
    let text: String
    let path: String
    var onDelete: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: level.symbol).foregroundStyle(level.color).font(.title3).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(path.tildePath).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Button("Afficher", action: { reveal(path) })
            if let onDelete { Button("Supprimer…", action: onDelete) }
        }
        .contextMenu { FileMenu(path: path) }
    }
}

struct ThreatsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.threats
        Form {
            if !model.hasFullDiskAccess { Section { AccessBanner() } }
            Section { status(store) }
            if !store.findings.isEmpty {
                Section("À regarder") {
                    ForEach(store.findings) { finding in
                        FindingRow(level: finding.level, title: finding.title, text: finding.explanation, path: finding.path, onDelete: deletable(finding) ? { delete(finding) } : nil)
                    }
                }
            }
            Section("Protections de macOS") {
                ForEach(store.protections) { protection in
                    LabeledContent {
                        switch protection.isOn {
                        case true?: Label("Activé", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        case false?: Button("Activer…") { SystemSettings.open(protection.name == "Coupe-feu" ? .firewall : .privacy) }
                        case nil: Text("Inconnu").foregroundStyle(.secondary)
                        }
                    } label: {
                        Text(protection.name)
                        Text(protection.detail)
                    }
                }
            }
            ClamSection(store: store.clam)
        }
        .formStyle(.grouped)
        .toolbar { if store.hasScanned { RescanButton(isScanning: store.isScanning, action: store.scan) } }
        .task {
            await store.loadProtections()
            store.clam.refresh()
            if DebugOptions.autoscan, !store.hasScanned { store.scan() }
        }
    }

    @ViewBuilder private func status(_ store: ThreatsStore) -> some View {
        if store.isScanning {
            HStack(spacing: 14) {
                ProgressView().controlSize(.small).frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Vérification en cours…").font(.title3.bold())
                    Text("\(store.fileCount.plural("fichier", "fichiers")) · \(store.appCount.plural("app", "apps"))").foregroundStyle(.secondary).monospacedDigit()
                    Text(store.currentPath.tildePath).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Button("Arrêter", action: store.cancel)
            }
        } else if store.hasScanned {
            let dangers = store.findings.count { $0.level == .danger }
            let counts = "\(store.fileCount.plural("fichier vérifié", "fichiers vérifiés")) et \(store.appCount.plural("app vérifiée", "apps vérifiées"))."
            if dangers > 0 {
                StatusRow(symbol: "xmark.shield.fill", color: .red, title: dangers.plural("élément dangereux", "éléments dangereux"), text: counts)
            } else if !store.findings.isEmpty {
                StatusRow(symbol: "exclamationmark.triangle.fill", color: .orange, title: store.findings.count.plural("point à voir", "points à voir"), text: counts)
            } else {
                StatusRow(symbol: "checkmark.shield.fill", color: .green, title: "Rien de suspect", text: counts)
            }
        } else {
            HStack {
                StatusRow(symbol: "shield.fill", color: .gray, title: "Vérifier tous tes fichiers",
                          text: "Programmes déguisés en documents, scripts dangereux, apps modifiées ou sans développeur identifié, éléments cachés au démarrage.")
                Spacer()
                Button("Tout vérifier", action: store.scan).buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
    }

    private func deletable(_ finding: ThreatFinding) -> Bool { DeletionGuard().refusal(for: finding.path) == nil }

    private func delete(_ finding: ThreatFinding) {
        let size = DiskWalker.measure(finding.path).bytes
        model.deletion.ask(DeletionRequest(title: "Mettre « \(finding.path.lastPathComponent) » à la corbeille ?", items: [DeletionItem(path: finding.path, size: size)]) {
            model.threats.remove($0.removed)
        })
    }
}

/// Recherche de virus connus avec ClamAV, si l'utilisateur l'a installé.
struct ClamSection: View {
    let store: ClamStore
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            if store.executable == nil {
                LabeledContent {
                    Button("Copier la commande") { copy(ClamAV.installCommand) }
                } label: {
                    Text("ClamAV n'est pas installé")
                    Text("Colle la commande dans le Terminal pour l'installer avec Homebrew.")
                }
            } else if store.isScanning {
                HStack(spacing: 14) {
                    if store.total > 0 {
                        ProgressView(value: Double(min(store.scanned, store.total)), total: Double(store.total)) {
                            Text("Recherche de virus…")
                        } currentValueLabel: {
                            Text("\(store.scanned.text) sur \(store.total.text) fichiers").monospacedDigit()
                        }
                    } else {
                        ProgressView().controlSize(.small)
                        Text(store.isUpdating ? "Mise à jour de la base de virus…" : "Préparation de la liste des fichiers…")
                        Spacer()
                    }
                    Button("Arrêter", action: store.cancel)
                }
            } else {
                LabeledContent {
                    Menu("Rechercher") {
                        Button("Téléchargements et Bureau") { store.scan(["Downloads", "Desktop"].map { Access.home + "/" + $0 }) }
                        Button("Tout le dossier personnel (plusieurs heures)") { store.scan([Access.home]) }
                    }
                    .fixedSize()
                } label: {
                    Text(store.error != nil ? "Recherche interrompue" : store.hasScanned ? (store.infected.isEmpty ? "Aucun virus connu" : store.infected.count.plural("fichier infecté", "fichiers infectés")) : "ClamAV est prêt")
                    if let error = store.error { Text(error) } else if store.hasScanned {
                        Text(store.scanned.plural("fichier vérifié", "fichiers vérifiés") + (store.unreadable > 0 ? " · \(store.unreadable.plural("illisible", "illisibles"))" : ""))
                    }
                }
            }
            ForEach(store.infected) { finding in
                FindingRow(level: .danger, title: finding.title, text: finding.explanation, path: finding.path) {
                    model.deletion.ask(DeletionRequest(title: "Mettre ce fichier à la corbeille ?", items: [DeletionItem(path: finding.path, size: DiskWalker.measure(finding.path).bytes)]) { store.remove($0.removed) })
                }
            }
        } header: { Text("Antivirus") } footer: {
            Text("La vérification ci-dessus repère des comportements suspects, pas les virus connus. macOS s'en charge avec XProtect ; ClamAV, gratuit, ajoute une seconde vérification.").foregroundStyle(.secondary)
        }
    }
}

struct StartupView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var store = model.startup
        Form {
            group("Pour ton compte", store.items.filter { $0.scope == .user })
            group("Pour tous les utilisateurs", store.items.filter { $0.scope == .allUsers })
            group("Services système", store.items.filter { $0.scope == .system }, footer: "Leur modification demande un mot de passe administrateur : passe par les Réglages Système.")
            Section {
                LabeledContent {
                    Button("Ouvrir les Réglages") { SystemSettings.open(.loginItems) }
                } label: {
                    Text("Apps ouvertes à la connexion")
                    Text("macOS réserve leur gestion aux Réglages Système.")
                }
            }
        }
        .formStyle(.grouped)
        .toolbar { RescanButton(isScanning: store.isScanning, action: store.scan) }
        .task { if !store.hasScanned, !store.isScanning { store.scan() } }
        .alert("Modification impossible", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) { Button("OK") {} } message: { Text(store.error ?? "") }
    }

    @ViewBuilder private func group(_ title: String, _ items: [LaunchItem], footer: String? = nil) -> some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { item in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.label).lineLimit(1).truncationMode(.middle)
                            if let issue = item.issue {
                                Label(issue, systemImage: item.issueLevel.symbol).font(.caption).foregroundStyle(item.issueLevel.color)
                            } else if let program = item.program {
                                Text(program.tildePath).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        }
                        Spacer()
                        if item.canToggle {
                            Toggle("Activer \(item.label)", isOn: Binding(get: { item.isEnabled }, set: { model.startup.setEnabled(item, $0) })).toggleStyle(.switch).labelsHidden()
                        } else {
                            Text(item.isEnabled ? "Actif" : "Inactif").foregroundStyle(.secondary)
                        }
                    }
                    .contextMenu {
                        FileMenu(path: item.path)
                        if item.scope == .user {
                            Divider()
                            Button("Mettre à la corbeille…", systemImage: "trash", role: .destructive) {
                                model.deletion.ask(DeletionRequest(title: "Supprimer « \(item.label) » ?", items: [DeletionItem(path: item.path, size: 0)]) { model.startup.remove($0.removed) })
                            }
                        }
                    }
                }
            } header: { Text(title) } footer: { if let footer { Text(footer).foregroundStyle(.secondary) } }
        }
    }
}

/// `open MacPanel.app --args -autoscan YES` lance les analyses dès l'ouverture d'une rubrique (version de développement).
enum DebugOptions {
    static var autoscan: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "autoscan")
        #else
        false
        #endif
    }
}
