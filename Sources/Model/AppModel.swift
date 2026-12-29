import AppKit
import Observation
import SwiftUI

enum AppSection: String, CaseIterable, Identifiable {
    case overview, storage, cleanup, projects, large, duplicates, apps, packages, threats, startup
    var id: Self { self }

    var title: String {
        switch self {
        case .overview: "Vue d'ensemble"
        case .storage: "Stockage"
        case .cleanup: "Nettoyage"
        case .projects: "Projets"
        case .large: "Gros fichiers"
        case .duplicates: "Doublons"
        case .apps: "Apps"
        case .packages: "Paquets"
        case .threats: "Fichiers et apps"
        case .startup: "Démarrage"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.50percent"
        case .storage: "internaldrive.fill"
        case .cleanup: "sparkles"
        case .projects: "hammer.fill"
        case .large: "doc.fill"
        case .duplicates: "square.on.square.fill"
        case .apps: "square.grid.2x2.fill"
        case .packages: "shippingbox.fill"
        case .threats: "checkmark.shield.fill"
        case .startup: "power"
        }
    }

    var color: Color {
        switch self {
        case .overview, .startup: .gray
        case .storage: .blue
        case .cleanup: .teal
        case .projects: .orange
        case .large: .indigo
        case .duplicates: .purple
        case .apps: .blue
        case .packages: .brown
        case .threats: .green
        }
    }
}

@MainActor @Observable
final class AppModel {
    let deletion = DeletionCenter()
    let storage = StorageStore()
    let cleanup = CleanupStore()
    let projects = ProjectsStore()
    let files = FilesStore()
    let apps = AppsStore()
    let packages = PackagesStore()
    let threats = ThreatsStore()
    let startup = StartupStore()
    let updates = UpdateStore()
    let hasFullDiskAccess = Access.hasFullDiskAccess
    @ObservationIgnored private let monitor = DiskMonitor()

    init() {
        Preference.registerDefaults()
        monitor.start(storage)
        updates.start()
    }
}

/// Cherche une nouvelle version de MacPanel une fois par jour, sauf si l'utilisateur l'a désactivé.
@MainActor @Observable
final class UpdateStore {
    static let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    /// Version plus récente que celle-ci, gardée d'un lancement à l'autre.
    private(set) var release: AppRelease?
    private(set) var isChecking = false
    private(set) var hasChecked = false
    private(set) var error: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    func start() {
        guard task == nil else { return }
        if let data = UserDefaults.standard.data(forKey: "latestRelease") { keep(try? JSONDecoder().decode(AppRelease.self, from: data)) }
        task = Task { [weak self] in
            while !Task.isCancelled {
                let last = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date ?? .distantPast
                // Une date dans le futur (horloge corrigée) ne doit pas bloquer la vérification.
                if UserDefaults.standard.bool(forKey: Preference.checksUpdates), abs(last.timeIntervalSinceNow) > 86_400 { await self?.check() }
                try? await Task.sleep(for: .seconds(3600), tolerance: .seconds(600))
            }
        }
    }

    func check() async {
        guard !isChecking else { return }
        isChecking = true
        error = nil
        defer { isChecking = false }
        do {
            let latest = try await UpdateClient().latest()
            keep(latest)
            hasChecked = true
            UserDefaults.standard.set(Date.now, forKey: "lastUpdateCheck")
            UserDefaults.standard.set(try latest.map { try JSONEncoder().encode($0) }, forKey: "latestRelease")
        } catch { self.error = error.localizedDescription }
    }

    private func keep(_ latest: AppRelease?) {
        release = latest.flatMap { UpdateClient.isNewer($0.version, than: Self.current) ? $0 : nil }
    }
}

/// Une analyse à la fois par rubrique ; la relancer annule la précédente.
@MainActor @Observable
class ScanStore {
    private(set) var isScanning = false
    private(set) var hasScanned = false
    @ObservationIgnored private var task: Task<Void, Never>?

    func run(_ work: @escaping @MainActor () async -> Void) {
        task?.cancel()
        isScanning = true
        task = Task {
            await work()
            guard !Task.isCancelled else { return }
            isScanning = false
            hasScanned = true
        }
    }

    func cancel() {
        task?.cancel()
        isScanning = false
    }
}

// MARK: Suppression

struct DeletionRequest: Identifiable {
    let id = UUID()
    let title: String
    let items: [DeletionItem]
    /// Propose aussi la suppression définitive, pour les fichiers qui se régénèrent.
    var allowsPermanent = false
    var onFinish: @MainActor (DeletionReport) -> Void = { _ in }

    var bytes: Int64 { items.reduce(0) { $0 + $1.size } }
    /// Simulateurs et corbeille : macOS ne permet pas de revenir en arrière.
    var irreversibleCount: Int { items.count { $0.kind != .path } }
}

@MainActor @Observable
final class DeletionCenter {
    var request: DeletionRequest?
    var failures: [DeletionReport.Failure] = []
    var notice: String?
    private(set) var isDeleting = false

    func ask(_ request: DeletionRequest) {
        guard !request.items.isEmpty, !isDeleting else { return }
        self.request = request
    }

    func perform(_ request: DeletionRequest, permanently: Bool) {
        self.request = nil
        isDeleting = true
        notice = nil
        Task {
            let report = await Task.detached { await Deleter.delete(request.items, permanently: permanently) }.value
            isDeleting = false
            failures = report.failures
            request.onFinish(report)
            guard !report.removed.isEmpty else { return }
            let trashed = request.items.contains { report.removed.contains($0.path) && $0.kind == .path && (!permanently || $0.trashOnly) }
            notice = trashed ? "\(report.bytes.sizeText) traités. Vide la corbeille pour récupérer l'espace." : "\(report.bytes.sizeText) libérés"
        }
    }
}

// MARK: Rubriques

@MainActor @Observable
final class StorageStore: ScanStore {
    private(set) var volume = VolumeInfo.current()
    private(set) var slices: [StorageSlice] = []
    var folder = Access.home { didSet { if folder != oldValue { openFolder() } } }
    private(set) var entries: [FolderEntry] = []
    private(set) var isListing = false
    @ObservationIgnored private var listing: Task<Void, Never>?

    func refreshVolume() { volume = VolumeInfo.current() }

    func scan() {
        refreshVolume()
        guard let used = volume?.used else { return }
        run { [weak self] in
            let slices = await Task.detached(priority: .userInitiated) { await StorageAnalyzer.slices(used: used) }.value
            if !Task.isCancelled { self?.slices = slices }
        }
    }

    func openFolder() {
        listing?.cancel()
        entries = []
        isListing = true
        listing = Task {
            for await entry in StorageAnalyzer.contents(of: folder) where entry.size > 0 {
                guard !Task.isCancelled else { return }
                let index = entries.firstIndex { $0.size < entry.size } ?? entries.endIndex
                entries.insert(entry, at: index)
            }
            if !Task.isCancelled { isListing = false }
        }
    }

    func remove(_ paths: Set<String>) {
        entries.removeAll { paths.contains($0.path) }
        refreshVolume()
    }
}

@MainActor @Observable
final class CleanupStore: ScanStore {
    private(set) var categories: [CleanupCategory] = []
    var selection = Set<String>()

    var items: [CleanupItem] { categories.flatMap(\.items) }
    var selected: [CleanupItem] { items.filter { selection.contains($0.id) } }
    var safeSize: Int64 { items.filter { $0.risk == .safe }.reduce(0) { $0 + $1.size } }

    func scan() {
        var scanner = CleanupScanner()
        scanner.runningApps = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        scanner.appNames = { id in
            guard id.contains("."), let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
            return url.deletingPathExtension().lastPathComponent
        }
        categories = []
        selection = []
        let ready = scanner
        run { [weak self] in
            for await category in concurrentStream(CleanupCategory.ID.allCases, limit: 3, { await ready.scan($0) }) {
                guard let self, !Task.isCancelled else { return }
                guard !category.items.isEmpty else { continue }
                categories.append(category)
                categories.sort { $0.size > $1.size }
                selection.formUnion(category.items.filter { $0.risk == .safe }.map(\.id))
            }
        }
    }

    func remove(_ paths: Set<String>) {
        for index in categories.indices { categories[index].items.removeAll { paths.contains($0.id) } }
        categories.removeAll { $0.items.isEmpty }
        selection.subtract(paths)
    }
}

@MainActor @Observable
final class ProjectsStore: ScanStore {
    private(set) var folders = UserDefaults.standard.stringArray(forKey: "projectFolders") ?? [] {
        didSet { UserDefaults.standard.set(folders, forKey: "projectFolders") }
    }
    private(set) var projects: [Project] = []
    var selection = Set<String>()

    var artifacts: [ProjectArtifact] { projects.flatMap(\.artifacts) }
    var selected: [ProjectArtifact] { artifacts.filter { selection.contains($0.id) } }
    var size: Int64 { projects.reduce(0) { $0 + $1.size } }

    func add(_ paths: [String]) {
        // Un dossier déjà couvert par un autre serait compté deux fois.
        let all = Set(folders + paths)
        folders = all.filter { path in !all.contains { path != $0 && path.hasPrefix($0 + "/") } }.sorted()
        scan()
    }

    func addSuggestions() { add(ProjectScanner.suggestions()) }

    func removeFolder(_ path: String) {
        folders.removeAll { $0 == path }
        projects.removeAll { $0.path == path || $0.path.hasPrefix(path + "/") }
        selection.formIntersection(artifacts.map(\.id))
    }

    func scan() {
        projects = []
        selection = []
        let folders = folders
        run { [weak self] in
            for await found in concurrentStream(folders, limit: 4, { await ProjectScanner.scan($0) }) {
                guard let self, !Task.isCancelled else { return }
                projects = (projects + found).sorted { $0.size > $1.size }
            }
        }
    }

    func selectInactive(days: Int) {
        let limit = Date().addingTimeInterval(-Double(days) * 86_400)
        selection = Set(projects.filter { $0.lastActivity < limit }.flatMap(\.artifacts).filter(\.isSafe).map(\.id))
    }

    func selectAllSafe() { selection = Set(artifacts.filter(\.isSafe).map(\.id)) }

    func remove(_ paths: Set<String>) {
        for index in projects.indices { projects[index].artifacts.removeAll { paths.contains($0.path) } }
        selection.subtract(paths)
    }
}

@MainActor @Observable
final class FilesStore {
    let large = LargeFilesStore()
    let duplicates = DuplicatesStore()
}

@MainActor @Observable
final class LargeFilesStore: ScanStore {
    private(set) var files: [FoundFile] = []
    var selection = Set<String>()
    var minimum: Int64 = 100_000_000 { didSet { if minimum != oldValue { scan() } } }
    var selected: [FoundFile] { files.filter { selection.contains($0.id) } }

    func scan() {
        selection = []
        let minimum = minimum
        run { [weak self] in
            let task = Task.detached(priority: .userInitiated) { await FileFinder.large(over: minimum) }
            let files = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            if !Task.isCancelled { self?.files = files }
        }
    }

    func remove(_ paths: Set<String>) {
        files.removeAll { paths.contains($0.path) }
        selection.subtract(paths)
    }
}

@MainActor @Observable
final class DuplicatesStore: ScanStore {
    private(set) var groups: [DuplicateGroup] = []
    private(set) var progress = 0.0
    private(set) var selection = Set<String>()
    var wasted: Int64 { groups.reduce(0) { $0 + $1.wasted } }
    var selected: [FoundFile] { groups.flatMap(\.files).filter { selection.contains($0.id) } }

    func scan() {
        selection = []
        groups = []
        progress = 0
        run { [weak self] in
            let task = Task.detached(priority: .userInitiated) {
                await FileFinder.duplicates { value in Task { @MainActor in self?.progress = value } }
            }
            let groups = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            if !Task.isCancelled { self?.groups = groups }
        }
    }

    /// Au moins un exemplaire de chaque fichier reste toujours hors de la sélection.
    func canSelect(_ file: FoundFile, in group: DuplicateGroup) -> Bool {
        selection.contains(file.id) || group.files.count { !selection.contains($0.id) } > 1
    }

    func toggle(_ file: FoundFile, in group: DuplicateGroup) {
        if selection.contains(file.id) { selection.remove(file.id) } else if canSelect(file, in: group) { selection.insert(file.id) }
    }

    func selectCopies() { selection = Set(groups.flatMap { $0.files.dropFirst() }.map(\.id)) }
    func clearSelection() { selection = [] }

    func remove(_ paths: Set<String>) {
        for index in groups.indices { groups[index].files.removeAll { paths.contains($0.path) } }
        groups.removeAll { $0.files.count < 2 }
        selection.subtract(paths)
    }
}

@MainActor @Observable
final class AppsStore: ScanStore {
    private(set) var apps: [InstalledApp] = []

    func scan() {
        run { [weak self] in
            let list = await Task.detached { AppInventory.list() }.value
            self?.apps = list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            for await (path, size) in concurrentStream(list, limit: 4, { ($0.path, DiskWalker.measure($0.path).bytes) }) {
                guard let self, !Task.isCancelled else { return }
                if let index = apps.firstIndex(where: { $0.path == path }) { apps[index].size = size }
            }
            self?.apps.sort { $0.size > $1.size }
        }
    }

    func remove(_ paths: Set<String>) { apps.removeAll { paths.contains($0.path) } }
}

@MainActor @Observable
final class PackagesStore: ScanStore {
    enum Phase: Equatable { case reading(Int), checking(Double) }
    private(set) var phase = Phase.reading(0)
    private(set) var findings: [PackageFinding] = []
    private(set) var suspicious: [SuspiciousPackage] = []
    private(set) var packageCount = 0
    private(set) var error: String?

    var malicious: [PackageFinding] { findings.filter { $0.risk == .malicious } }

    func scan() {
        findings = []
        suspicious = []
        error = nil
        phase = .reading(0)
        let excluded = (UserDefaults.standard.string(forKey: "privatePackages") ?? "")
            .split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
        run { [weak self] in
            var inventory = PackageInventory()
            for await part in concurrentStream(PackageScanner.defaultRoots, { root in
                PackageScanner.scan(root) { count in
                    Task { @MainActor in
                        if let self, case .reading(let known) = self.phase { self.phase = .reading(max(known, count)) }
                    }
                }
            }) { inventory.merge(part) }
            guard let self, !Task.isCancelled else { return }
            suspicious = inventory.suspicious
            packageCount = inventory.locations.count
            phase = .checking(0)
            do {
                let result = try await OSVClient().check(inventory, excluding: excluded) { value in
                    Task { @MainActor in
                        if case .checking(let known) = self.phase { self.phase = .checking(max(known, value)) }
                    }
                }
                if !Task.isCancelled { findings = result }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

@MainActor @Observable
final class ThreatsStore: ScanStore {
    private(set) var findings: [ThreatFinding] = []
    private(set) var protections: [Protection] = []
    private(set) var fileCount = 0
    private(set) var appCount = 0
    private(set) var currentPath = ""
    let clam = ClamStore()

    func loadProtections() async { protections = await Protections.check() }

    func scan() {
        findings = []
        fileCount = 0
        appCount = 0
        run { [weak self] in
            await self?.loadProtections()
            async let apps: Void = self?.scanApps() ?? ()
            let profiles = await Task.detached { ThreatScanner.scanShellProfiles() }.value
            self?.add(profiles)
            for item in await LaunchItems.load() {
                if let issue = item.issue {
                    self?.add([ThreatFinding(level: item.issueLevel, title: issue, explanation: "Élément lancé au démarrage : \(item.label)", path: item.path)])
                }
            }
            for await event in ThreatScanner.scanFiles(ThreatScanner.defaultUnits()) {
                guard let self, !Task.isCancelled else { return }
                switch event {
                case .progress(let count, let path): fileCount += count; currentPath = path
                case .finding(let finding): add([finding])
                }
            }
            await apps
        }
    }

    private func scanApps() async {
        let paths = await Task.detached { AppInventory.list().map(\.path) }.value
        for await finding in concurrentStream(paths, limit: 3, { ThreatScanner.checkApp($0) }) {
            guard !Task.isCancelled else { return }
            appCount += 1
            if let finding { add([finding]) }
        }
    }

    private func add(_ new: [ThreatFinding]) {
        let known = Set(findings.map(\.id))
        findings = (findings + new.filter { !known.contains($0.id) }).sorted { $0.level > $1.level }
    }

    func remove(_ paths: Set<String>) { findings.removeAll { paths.contains($0.path) } }
}

@MainActor @Observable
final class ClamStore: ScanStore {
    private(set) var infected: [ThreatFinding] = []
    private(set) var isUpdating = false
    private(set) var scanned = 0
    private(set) var total = 0
    private(set) var unreadable = 0
    private(set) var error: String?
    private(set) var executable = ClamAV.executable

    func refresh() { executable = ClamAV.executable }

    func scan(_ roots: [String]) {
        guard let executable else { return }
        infected = []
        error = nil
        (scanned, total, unreadable) = (0, 0, 0)
        run { [weak self] in
            for await event in ClamAV.scan(roots, executable: executable) {
                guard let self, !Task.isCancelled else { return }
                switch event {
                case .updating: isUpdating = true
                case .progress(let scanned, let total): (self.scanned, self.total, isUpdating) = (scanned, total, false)
                case .infected(let finding): infected.append(finding)
                case .failed(let message): (error, isUpdating) = (message, false)
                case .finished(let scanned, let unreadable): (self.scanned, self.unreadable, isUpdating) = (scanned, unreadable, false)
                }
            }
        }
    }

    func remove(_ paths: Set<String>) { infected.removeAll { paths.contains($0.path) } }
}

@MainActor @Observable
final class StartupStore: ScanStore {
    private(set) var items: [LaunchItem] = []
    var error: String?

    func scan() { run { [weak self] in self?.items = await LaunchItems.load() } }

    func setEnabled(_ item: LaunchItem, _ enabled: Bool) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].isEnabled = enabled
        Task {
            if let message = await LaunchItems.setEnabled(item, enabled) {
                error = message
                scan()
            }
        }
    }

    func remove(_ paths: Set<String>) { items.removeAll { paths.contains($0.path) } }
}

// MARK: Format

private let french = Locale(identifier: "fr_FR")

extension Int64 {
    var sizeText: String { formatted(.byteCount(style: .file, spellsOutZero: false).locale(french)) }
}

extension Int64 {
    /// Sans décimale, pour la barre des menus.
    var roundedSizeText: String {
        self >= 1_000_000_000 ? "\((Double(self) / 1e9).formatted(.number.precision(.fractionLength(0)).locale(french))) Go" : sizeText
    }
}

extension Int {
    var text: String { formatted(.number.locale(french)) }
    func plural(_ one: String, _ many: String) -> String { "\(text) \(self < 2 ? one : many)" }
}

extension Date {
    var relativeText: String { formatted(.relative(presentation: .named).locale(french)) }
}
