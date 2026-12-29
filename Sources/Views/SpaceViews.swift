import SwiftUI

extension StorageSlice.Kind {
    var title: String {
        switch self {
        case .applications: tr("Apps")
        case .development: tr("Développement")
        case .documents: tr("Documents")
        case .appData: tr("Données d'apps")
        case .media: tr("Photos et médias")
        case .other: tr("macOS et autres")
        }
    }

    // Ordre et teintes vérifiés pour rester distincts en cas de daltonisme.
    var color: Color {
        switch self {
        case .applications: Color(light: 0x257DE0, dark: 0x338CED)
        case .development: Color(light: 0xF47230, dark: 0xE76624)
        case .documents: Color(light: 0x00B894, dark: 0x00A888)
        case .appData: Color(light: 0xF2A600, dark: 0xD28E05)
        case .media: Color(light: 0xEE7FAC, dark: 0xE24D8B)
        case .other: Color(nsColor: .systemGray)
        }
    }
}

struct StorageCard: View {
    let store: StorageStore
    @State private var hovered: StorageSlice.Kind?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let volume = store.volume {
                HStack(alignment: .firstTextBaseline) {
                    Text("Macintosh HD").font(.headline)
                    Spacer()
                    Text("\(volume.used.sizeText) utilisés sur \(volume.total.sizeText)").foregroundStyle(.secondary).monospacedDigit()
                }
                bar(volume)
                if store.slices.isEmpty {
                    HStack(spacing: 8) {
                        if store.isScanning { ProgressView().controlSize(.small) }
                        Text(store.isScanning ? tr("Calcul de la répartition…") : tr("\(volume.available.sizeText) disponibles")).foregroundStyle(.secondary)
                    }
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 8) {
                        ForEach(store.slices) { slice in legend(slice.kind.title, slice.bytes, slice.kind.color).opacity(hovered == nil || hovered == slice.kind ? 1 : 0.4) }
                        legend(tr("Disponible"), volume.available, Color(nsColor: .quaternaryLabelColor)).opacity(hovered == nil ? 1 : 0.4)
                    }
                }
            } else {
                Text("Impossible de lire l'espace du disque.").foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func bar(_ volume: VolumeInfo) -> some View {
        GeometryReader { geometry in
            HStack(spacing: 2) {
                if store.slices.isEmpty {
                    Rectangle().fill(.tint).frame(width: geometry.size.width * CGFloat(volume.used) / CGFloat(max(volume.total, 1)))
                }
                ForEach(store.slices.filter { $0.bytes > 0 }) { slice in
                    Rectangle().fill(slice.kind.color)
                        .frame(width: max(3, (geometry.size.width - 12) * CGFloat(slice.bytes) / CGFloat(max(volume.total, 1))))
                        .onHover { hovered = $0 ? slice.kind : nil }
                        .help("\(slice.kind.title) : \(slice.bytes.sizeText)")
                }
                Spacer(minLength: 0)
            }
            .background(.quaternary)
            .clipShape(.rect(cornerRadius: 7, style: .continuous))
        }
        .frame(height: 26)
        .accessibilityElement()
        .accessibilityLabel("\(volume.used.sizeText) utilisés sur \(volume.total.sizeText)")
    }

    private func legend(_ title: String, _ bytes: Int64, _ color: Color) -> some View {
        HStack(spacing: 7) {
            Circle().fill(color).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.callout)
                Text(bytes.sizeText).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct OverviewView: View {
    @Binding var section: AppSection
    @Environment(AppModel.self) private var model
    @AppStorage(Preference.checksUpdates) private var checksUpdates = true

    var body: some View {
        Form {
            if checksUpdates, let release = model.updates.release { Section { UpdateBanner(release: release) } }
            if !model.hasFullDiskAccess { Section { AccessBanner() } }
            Section { StorageCard(store: model.storage) }
            Section("À récupérer") {
                link(.cleanup, tr("Caches et fichiers temporaires"), value(model.cleanup, model.cleanup.safeSize))
                link(.projects, tr("Dépendances et builds de tes projets"), model.projects.folders.isEmpty ? tr("Ajouter des dossiers") : value(model.projects, model.projects.size))
                link(.large, tr("Fichiers de plus de 100 Mo"), model.files.large.hasScanned ? model.files.large.files.reduce(0) { $0 + $1.size }.sizeText : tr("Analyser"))
                link(.duplicates, tr("Fichiers en plusieurs exemplaires"), model.files.duplicates.hasScanned ? model.files.duplicates.wasted.sizeText : tr("Analyser"))
            }
            Section("Sécurité") {
                link(.packages, tr("Paquets npm, Python, Rust et Ruby"), packagesStatus)
                link(.threats, tr("Fichiers, apps et protections"), threatsStatus)
            }
        }
        .formStyle(.grouped)
        .toolbar { RescanButton(isScanning: model.storage.isScanning) { scan() } }
        .task { if !model.storage.hasScanned, !model.storage.isScanning { scan() } }
    }

    private func scan() {
        model.storage.scan()
        model.cleanup.scan()
        if !model.projects.folders.isEmpty { model.projects.scan() }
    }

    private func value(_ store: ScanStore, _ bytes: Int64) -> String {
        store.isScanning ? tr("Analyse…") : store.hasScanned ? bytes.sizeText : tr("Analyser")
    }

    private var packagesStatus: String {
        let store = model.packages
        if store.isScanning { return tr("Analyse…") }
        guard store.hasScanned else { return tr("Vérifier") }
        if store.error != nil { return tr("Vérification incomplète") }
        let alerts = store.malicious.count + store.suspicious.count
        return alerts > 0 ? tr("\(alerts) alertes") : tr("Aucun paquet infecté connu")
    }

    private var threatsStatus: String {
        let store = model.threats
        if store.isScanning { return tr("Analyse…") }
        guard store.hasScanned else { return tr("Vérifier") }
        return store.findings.isEmpty ? tr("Rien de suspect") : tr("\(store.findings.count) points à voir")
    }

    private func link(_ target: AppSection, _ detail: String, _ value: String) -> some View {
        Button { section = target } label: {
            HStack(spacing: 12) {
                IconTile(symbol: target.symbol, color: target.color)
                VStack(alignment: .leading, spacing: 1) {
                    Text(target.title)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(value).foregroundStyle(.secondary).monospacedDigit()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

struct StorageView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.storage
        Form {
            Section { StorageCard(store: store) }
            Section {
                if store.entries.isEmpty {
                    HStack { if store.isListing { ProgressView().controlSize(.small) }; Text(store.isListing ? tr("Calcul des tailles…") : tr("Dossier vide")).foregroundStyle(.secondary) }
                }
                ForEach(store.entries.prefix(200)) { row($0, largest: store.entries.first?.size ?? 1) }
            } header: {
                HStack(spacing: 4) {
                    ForEach(Array(crumbs.enumerated()), id: \.element) { index, path in
                        if index > 0 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                        Button(path == Access.home ? tr("Dossier personnel") : path.lastPathComponent) { store.folder = path }
                            .buttonStyle(.plain).foregroundStyle(path == store.folder ? .primary : .secondary)
                    }
                    Spacer()
                    if store.isListing { ProgressView().controlSize(.mini) }
                }
            } footer: {
                if store.entries.count > 200 { Text("Les 200 éléments les plus lourds sont affichés.").foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button("Dossier parent", systemImage: "chevron.left") { store.folder = store.folder.parentPath }.disabled(store.folder == Access.home)
            }
            RescanButton(isScanning: store.isScanning) { store.scan(); store.openFolder() }
        }
        .task {
            if store.slices.isEmpty, !store.isScanning { store.scan() }
            if store.entries.isEmpty, !store.isListing { store.openFolder() }
        }
    }

    private var crumbs: [String] {
        var result = [model.storage.folder]
        while let first = result.first, first != Access.home, first.hasPrefix(Access.home) { result.insert(first.parentPath, at: 0) }
        return result
    }

    private func row(_ entry: FolderEntry, largest: Int64) -> some View {
        HStack(spacing: 10) {
            FileIcon(path: entry.path, size: 22)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.name).lineLimit(1).truncationMode(.middle)
                Capsule().fill(.tint).frame(height: 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .scaleEffect(x: max(0.004, CGFloat(entry.size) / CGFloat(max(largest, 1))), anchor: .leading)
            }
            Text(entry.size.sizeText).foregroundStyle(.secondary).monospacedDigit().frame(width: 80, alignment: .trailing)
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary).opacity(entry.isDirectory ? 1 : 0)
        }
        .contentShape(.rect)
        .onTapGesture { if entry.isDirectory { model.storage.folder = entry.path } else { reveal(entry.path) } }
        .accessibilityAddTraits(.isButton)
        .contextMenu {
            FileMenu(path: entry.path)
            Divider()
            Button("Mettre à la corbeille…", systemImage: "trash", role: .destructive) {
                model.deletion.ask(DeletionRequest(title: tr("Mettre « \(entry.name) » à la corbeille ?"), items: [DeletionItem(path: entry.path, size: entry.size)]) {
                    model.storage.remove($0.removed)
                })
            }
        }
    }
}

extension CleanupCategory.ID {
    var title: String {
        switch self {
        case .appCaches: tr("Caches des apps")
        case .xcode: tr("Xcode et simulateurs")
        case .packages: tr("Gestionnaires de paquets")
        case .docker: tr("Docker")
        case .temporary: tr("Fichiers temporaires")
        case .logs: tr("Journaux")
        case .installers: tr("Installeurs et téléchargements interrompus")
        case .backups: tr("Sauvegardes d'appareils")
        case .trash: tr("Corbeille")
        }
    }
    var symbol: String {
        switch self {
        case .appCaches: "square.stack.3d.up.fill"
        case .xcode: "hammer.fill"
        case .packages: "shippingbox.fill"
        case .docker: "cube.box.fill"
        case .temporary: "clock.fill"
        case .logs: "text.alignleft"
        case .installers: "arrow.down.circle.fill"
        case .backups: "iphone"
        case .trash: "trash.fill"
        }
    }
    var color: Color {
        switch self {
        case .appCaches: .teal
        case .xcode: .blue
        case .packages: .brown
        case .docker: .blue
        case .temporary: .orange
        case .logs: .gray
        case .installers: .indigo
        case .backups: .green
        case .trash: .gray
        }
    }
}

extension Set {
    /// Liaison pour une case à cocher qui ajoute ou retire l'élément.
    @MainActor static func membership(_ value: Element, get: @escaping @MainActor () -> Set, set: @escaping @MainActor (Set) -> Void) -> Binding<Bool> {
        Binding(get: { get().contains(value) }, set: { isOn in
            var copy = get()
            if isOn { copy.insert(value) } else { copy.remove(value) }
            set(copy)
        })
    }
}

struct CleanupView: View {
    @Environment(AppModel.self) private var model
    @State private var expanded = Set<CleanupCategory.ID>()

    var body: some View {
        let store = model.cleanup
        Group {
            if store.categories.isEmpty {
                if store.isScanning { ScanProgress(title: tr("Recherche des fichiers inutiles…")) } else if store.hasScanned {
                    ScanPrompt(title: tr("Tout est propre"), symbol: "sparkles", text: tr("Aucun cache ni fichier temporaire à supprimer."), onScan: store.scan)
                } else { Color.clear }
            } else {
                Form {
                    if !model.hasFullDiskAccess { Section { AccessBanner() } }
                    ForEach(store.categories) { category in
                        Section { content(category, store) }
                    }
                }
                .formStyle(.grouped)
                .safeAreaInset(edge: .bottom) {
                    SelectionBar(count: store.selected.count, bytes: store.selected.reduce(0) { $0 + $1.size }, action: tr("Nettoyer…"), onDelete: delete) {
                        Button("Sélection sûre") { store.selection = Set(store.items.filter { $0.risk == .safe }.map(\.id)) }
                    }
                }
            }
        }
        .toolbar { RescanButton(isScanning: store.isScanning, action: store.scan) }
        .task { if !store.hasScanned, !store.isScanning { store.scan() } }
    }

    private func content(_ category: CleanupCategory, _ store: CleanupStore) -> some View {
        DisclosureGroup(isExpanded: Set.membership(category.id, get: { expanded }, set: { expanded = $0 })) {
            ForEach(category.items) { item in
                FileRow(title: item.title, detail: item.note, size: item.size, path: item.target.path,
                        isOn: Set.membership(item.id, get: { store.selection }, set: { store.selection = $0 })) {
                    if item.risk == .review { Tag(text: tr("À vérifier"), color: .orange) }
                }
            }
        } label: {
            HStack(spacing: 12) {
                let ids = Set(category.items.map(\.id))
                let count = store.selection.intersection(ids).count
                Toggle("Tout sélectionner dans \(category.id.title)", isOn: Binding(
                    get: { count > 0 },
                    // Cocher une catégorie ne prend que ce qui est sûr, sauf s'il n'y a rien d'autre à prendre.
                    set: { isOn in
                        let safe = Set(category.items.filter { $0.risk == .safe }.map(\.id))
                        if isOn { store.selection.formUnion(safe.isEmpty ? ids : safe) } else { store.selection.subtract(ids) }
                    }))
                    .toggleStyle(.checkbox).labelsHidden()
                IconTile(symbol: category.id.symbol, color: category.id.color)
                VStack(alignment: .leading, spacing: 1) {
                    Text(category.id.title)
                    Text(count == 0 ? tr("\(category.items.count) éléments") : tr("\(count.text) sur \(category.items.count.text) sélectionnés")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(category.size.sizeText).foregroundStyle(.secondary).monospacedDigit()
            }
            .contentShape(.rect)
            .onTapGesture { withAnimation { _ = expanded.contains(category.id) ? expanded.remove(category.id) : expanded.insert(category.id).memberAfterInsert } }
        }
    }

    private func delete() {
        model.deletion.ask(DeletionRequest(title: tr("Nettoyer ces fichiers ?"), items: model.cleanup.selected.map(\.target), allowsPermanent: true) {
            model.cleanup.remove($0.removed)
            model.storage.refreshVolume()
        })
    }
}

struct ProjectsView: View {
    @Environment(AppModel.self) private var model
    @State private var isPicking = false
    @State private var expanded = Set<String>()

    var body: some View {
        let store = model.projects
        Group {
            if store.folders.isEmpty {
                ContentUnavailableView {
                    Label("Ajoute tes dossiers de projets", systemImage: "hammer")
                } description: {
                    Text("MacPanel y cherche les node_modules, builds et caches que tu peux recréer. Il ne touche jamais au code ni aux fichiers suivis par Git.")
                } actions: {
                    Button("Détecter mes projets") { store.addSuggestions() }.buttonStyle(.borderedProminent)
                    Button("Choisir un dossier…") { isPicking = true }
                }
                .controlSize(.large)
            } else {
                Form {
                    Section("Dossiers suivis") {
                        ForEach(store.folders, id: \.self) { folder in
                            HStack(spacing: 10) {
                                FileIcon(path: folder, size: 20)
                                Text(folder.tildePath).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button("Ne plus suivre", systemImage: "minus.circle") { store.removeFolder(folder) }
                                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Ne plus suivre ce dossier (rien n'est supprimé)")
                            }
                        }
                    }
                    Section("Projets") {
                        if store.projects.isEmpty {
                            HStack { if store.isScanning { ProgressView().controlSize(.small) }; Text(store.isScanning ? tr("Analyse des projets…") : tr("Aucun projet trouvé")).foregroundStyle(.secondary) }
                        }
                        ForEach(store.projects) { row($0, store) }
                    }
                }
                .formStyle(.grouped)
                .safeAreaInset(edge: .bottom) {
                    SelectionBar(count: store.selected.count, bytes: store.selected.reduce(0) { $0 + $1.size }, onDelete: delete) {
                        Menu("Sélectionner") {
                            Button("Tout ce qui se régénère") { store.selectAllSafe() }
                            Button("Projets inactifs depuis 30 jours") { store.selectInactive(days: 30) }
                            Button("Projets inactifs depuis 90 jours") { store.selectInactive(days: 90) }
                            Divider()
                            Button("Rien") { store.selection = [] }
                        }
                        .fixedSize()
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem { Button("Ajouter un dossier", systemImage: "plus") { isPicking = true } }
            RescanButton(isScanning: store.isScanning, action: store.scan)
        }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { store.add(urls.map(\.path)) }
        }
        .task { if !store.folders.isEmpty, !store.hasScanned, !store.isScanning { store.scan() } }
    }

    @ViewBuilder private func row(_ project: Project, _ store: ProjectsStore) -> some View {
        if project.artifacts.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(project.name)
                Spacer()
                Text("Rien à nettoyer").foregroundStyle(.secondary)
            }
            .contextMenu { FileMenu(path: project.path) }
        } else {
            DisclosureGroup(isExpanded: Set.membership(project.id, get: { expanded }, set: { expanded = $0 })) {
                ForEach(project.artifacts) { artifact in
                    FileRow(title: artifact.relativePath, detail: artifact.isSafe ? nil : tr("Non ignoré par Git : vérifie que ce dossier se régénère"), size: artifact.size,
                            path: artifact.path, isOn: Set.membership(artifact.id, get: { store.selection }, set: { store.selection = $0 })) {
                        if !artifact.isSafe { Tag(text: tr("À vérifier"), color: .orange) }
                    }
                }
            } label: {
                HStack(spacing: 10) {
                    let safe = Set(project.artifacts.filter(\.isSafe).map(\.id))
                    let all = Set(project.artifacts.map(\.id))
                    Toggle("Sélectionner \(project.name)", isOn: Binding(
                        get: { !store.selection.isDisjoint(with: all) },
                        set: { if $0 { store.selection.formUnion(safe.isEmpty ? all : safe) } else { store.selection.subtract(all) } }))
                        .toggleStyle(.checkbox).labelsHidden()
                    VStack(alignment: .leading, spacing: 1) {
                        Text(project.name)
                        Text("Dernière activité \(project.lastActivity.relativeText)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(project.size.sizeText).foregroundStyle(.secondary).monospacedDigit()
                }
                .contextMenu { FileMenu(path: project.path) }
            }
        }
    }

    private func delete() {
        let items = model.projects.selected.map { DeletionItem(path: $0.path, size: $0.size, trashOnly: !$0.isSafe) }
        model.deletion.ask(DeletionRequest(title: tr("Nettoyer ces projets ?"), items: items, allowsPermanent: true) {
            model.projects.remove($0.removed)
            model.storage.refreshVolume()
        })
    }
}

struct LargeFilesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var store = model.files.large
        Group {
            if store.isScanning { ScanProgress(title: tr("Recherche des gros fichiers…"), onCancel: store.cancel) } else if store.files.isEmpty {
                ScanPrompt(title: store.hasScanned ? tr("Aucun gros fichier") : tr("Trouver les gros fichiers"), symbol: "doc",
                           text: tr("Dans tes dossiers personnels, hors Bibliothèque, photothèques et dépendances de projets."), onScan: store.scan)
            } else {
                Form {
                    Section {
                        ForEach(store.files.prefix(300)) { file in
                            FileRow(title: file.path.lastPathComponent, detail: tr("\(file.path.parentPath.tildePath) · utilisé \(file.lastUsed.relativeText)"), size: file.size,
                                    path: file.path, isOn: Set.membership(file.id, get: { store.selection }, set: { store.selection = $0 })) {
                                Button("Afficher dans le Finder", systemImage: "magnifyingglass") { reveal(file.path) }.labelStyle(.iconOnly).buttonStyle(.borderless)
                            }
                        }
                    } footer: {
                        if store.files.count > 300 { Text("Les 300 fichiers les plus lourds sont affichés.").foregroundStyle(.secondary) }
                    }
                }
                .formStyle(.grouped)
                .safeAreaInset(edge: .bottom) {
                    SelectionBar(count: store.selected.count, bytes: store.selected.reduce(0) { $0 + $1.size }, onDelete: {
                        model.deletion.ask(DeletionRequest(title: tr("Mettre ces fichiers à la corbeille ?"), items: store.selected.map { DeletionItem(path: $0.path, size: $0.size) }) { store.remove($0.removed) })
                    }) { EmptyView() }
                }
            }
        }
        .toolbar {
            ToolbarItem {
                Picker("Taille minimale", selection: $store.minimum) {
                    Text("Plus de 50 Mo").tag(Int64(50_000_000))
                    Text("Plus de 100 Mo").tag(Int64(100_000_000))
                    Text("Plus de 500 Mo").tag(Int64(500_000_000))
                    Text("Plus de 1 Go").tag(Int64(1_000_000_000))
                }
            }
            RescanButton(isScanning: store.isScanning, action: store.scan)
        }
    }
}

struct DuplicatesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.files.duplicates
        Group {
            if store.isScanning {
                ScanProgress(title: tr("Comparaison des fichiers…"), value: store.progress > 0 ? store.progress : nil, onCancel: store.cancel)
            } else if store.groups.isEmpty {
                ScanPrompt(title: store.hasScanned ? tr("Aucun doublon") : tr("Trouver les doublons"), symbol: "square.on.square",
                           text: tr("MacPanel compare le contenu exact des fichiers de plus de 1 Mo, pas seulement leur nom."), onScan: store.scan)
            } else {
                Form {
                    ForEach(store.groups.prefix(150)) { group in
                        Section {
                            ForEach(group.files) { file in
                                FileRow(title: file.path.lastPathComponent, detail: tr("\(file.path.parentPath.tildePath) · modifié \(file.modified.relativeText)"), size: file.size,
                                        path: file.path, isOn: Binding(get: { store.selection.contains(file.id) }, set: { _ in store.toggle(file, in: group) })) {
                                    if file == group.files.first { Tag(text: tr("Le plus ancien"), color: .blue) }
                                }
                                .disabled(!store.canSelect(file, in: group))
                            }
                        } header: { Text("\(group.files.count) exemplaires · \(group.wasted.sizeText) en trop") }
                    }
                }
                .formStyle(.grouped)
                .safeAreaInset(edge: .bottom) {
                    SelectionBar(count: store.selected.count, bytes: store.selected.reduce(0) { $0 + $1.size }, onDelete: {
                        model.deletion.ask(DeletionRequest(title: tr("Mettre ces copies à la corbeille ?"), items: store.selected.map { DeletionItem(path: $0.path, size: $0.size) }) { store.remove($0.removed) })
                    }) {
                        if store.selection.isEmpty { Button("Sélectionner les copies") { store.selectCopies() } } else { Button("Ne rien sélectionner") { store.clearSelection() } }
                    }
                }
            }
        }
        .toolbar { RescanButton(isScanning: store.isScanning, action: store.scan) }
    }
}

struct AppsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.apps
        Form {
            Section {
                ForEach(store.apps) { app in
                    HStack(spacing: 12) {
                        FileIcon(path: app.path, size: 32)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.name)
                            Text([app.version.isEmpty ? nil : tr("Version \(app.version)"), app.lastUsed.map { tr("ouverte \($0.relativeText)") }].compactMap(\.self).joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(app.size > 0 ? app.size.sizeText : "…").foregroundStyle(.secondary).monospacedDigit()
                        Button("Désinstaller…") { uninstall(app) }
                    }
                    .contextMenu { FileMenu(path: app.path) }
                }
            } footer: {
                Text("MacPanel met à la corbeille l'app et ses réglages, caches et données. Quitte l'app avant de la désinstaller.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .toolbar { RescanButton(isScanning: store.isScanning, action: store.scan) }
        .task { if !store.hasScanned, !store.isScanning { store.scan() } }
    }

    private func uninstall(_ app: InstalledApp) {
        Task {
            let leftovers = await Task.detached { AppInventory.leftovers(bundleID: app.bundleID) }.value
            let items = [DeletionItem(path: app.path, size: app.size)] + leftovers
            model.deletion.ask(DeletionRequest(title: tr("Désinstaller \(app.name) ?"), items: items) { model.apps.remove($0.removed) })
        }
    }
}
