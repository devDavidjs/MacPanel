import AppKit
import ServiceManagement
import SwiftUI
import UserNotifications

enum Preference {
    static let menuBar = "showMenuBar"
    static let menuBarText = "showFreeSpace"
    static let lowDiskAlert = "lowDiskAlert"
    static let lowDiskThreshold = "lowDiskThresholdGB"
    static let checksUpdates = "checksUpdates"
    static let section = "section"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [menuBar: true, menuBarText: true, lowDiskAlert: false, lowDiskThreshold: 15, checksUpdates: true])
    }
    static var isMenuBarShown: Bool { UserDefaults.standard.bool(forKey: menuBar) }
    static var threshold: Int64 { Int64(UserDefaults.standard.integer(forKey: lowDiskThreshold)) * 1_000_000_000 }
}

/// Garde l'app active dans la barre des menus quand sa fenêtre est fermée.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    /// Fourni par la barre des menus, seule vue présente quand la fenêtre est fermée.
    static var openWindow: (() -> Void)?

    static var mainWindow: NSWindow? { NSApp.windows.first { $0.identifier?.rawValue == "main" } }

    func applicationWillFinishLaunching(_ notification: Notification) { Preference.registerDefaults() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: nil)
        // Ouverte automatiquement à la connexion : on reste discret dans la barre des menus.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let isLoginLaunch = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if isLoginLaunch, Preference.isMenuBarShown { DispatchQueue.main.async { Self.mainWindow?.close() } }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !Preference.isMenuBarShown }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if Self.mainWindow?.isVisible != true { Self.showWindow() }
        return true
    }

    @objc private func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow)?.identifier?.rawValue == "main", Preference.isMenuBarShown else { return }
        // Sans fenêtre, l'icône du Dock n'a plus d'utilité.
        DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
    }

    static func showWindow(_ section: AppSection? = nil) {
        if let section { UserDefaults.standard.set(section.rawValue, forKey: Preference.section) }
        NSApp.setActivationPolicy(.regular)
        openWindow?()
        NSApp.activate()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run { Self.showWindow(.cleanup) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

/// Relit l'espace libre régulièrement et prévient quand il devient faible.
@MainActor
final class DiskMonitor {
    private var alert = DiskAlert()
    private var task: Task<Void, Never>?

    func start(_ storage: StorageStore) {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                storage.refreshVolume()
                if let volume = storage.volume { self?.check(volume) }
                try? await Task.sleep(for: .seconds(60), tolerance: .seconds(15))
            }
        }
    }

    private func check(_ volume: VolumeInfo) {
        guard UserDefaults.standard.bool(forKey: Preference.lowDiskAlert),
              alert.shouldNotify(available: volume.available, threshold: Preference.threshold) else { return }
        let content = UNMutableNotificationContent()
        content.title = tr("Ton disque est presque plein")
        content.body = tr("Il reste \(volume.available.sizeText). Ouvre MacPanel pour libérer de l'espace.")
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "low-disk", content: content, trigger: nil))
    }
}

struct MenuBarLabel: View {
    let storage: StorageStore
    @AppStorage(Preference.menuBarText) private var showsText = true
    @AppStorage(Preference.lowDiskThreshold) private var threshold = 15
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let available = storage.volume?.available ?? 0
        let isLow = storage.volume != nil && available < Int64(threshold) * 1_000_000_000
        HStack {
            Image(systemName: isLow ? "externaldrive.badge.exclamationmark" : "internaldrive")
            if showsText { Text(available.roundedSizeText) }
        }
        .accessibilityLabel("MacPanel, \(available.sizeText) disponibles")
        .onAppear { AppDelegate.openWindow = { openWindow(id: "main") } }
    }
}

struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings
    @AppStorage(Preference.checksUpdates) private var checksUpdates = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let volume = model.storage.volume {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(volume.available.sizeText).font(.title2.bold()).monospacedDigit()
                        Text("disponibles").foregroundStyle(.secondary)
                    }
                    ProgressView(value: Double(volume.used), total: Double(max(volume.total, 1)))
                        .tint(volume.available < Preference.threshold ? .red : .accentColor)
                        .accessibilityLabel("Espace utilisé")
                    Text("\(volume.used.sizeText) utilisés sur \(volume.total.sizeText)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                .padding(.horizontal, 8)
            }
            VStack(spacing: 2) {
                MenuRow(section: .cleanup, value: cleanup, action: open)
                MenuRow(section: .projects, value: model.projects.hasScanned ? model.projects.size.sizeText : nil, action: open)
                MenuRow(section: .packages, value: nil, action: open)
                MenuRow(section: .threats, value: nil, action: open)
            }
            if checksUpdates, let release = model.updates.release {
                HStack {
                    Label("MacPanel \(release.version) est disponible", systemImage: "arrow.down.circle.fill")
                    Spacer()
                    Button("Télécharger") { dismiss(); NSWorkspace.shared.open(release.download) }
                }
                .padding(.horizontal, 8)
            }
            Divider()
            HStack {
                Button("Ouvrir") { open(nil) }
                Button("Réglages…") {
                    dismiss()
                    NSApp.setActivationPolicy(.regular)
                    openSettings()
                    NSApp.activate()
                }
                Spacer()
                Button("Quitter") { NSApp.terminate(nil) }
            }
            .padding(.horizontal, 8)
        }
        .padding(12)
        .frame(width: 290)
        .onAppear { model.storage.refreshVolume() }
    }

    private var cleanup: String? {
        model.cleanup.isScanning ? tr("Analyse…") : model.cleanup.hasScanned ? model.cleanup.safeSize.sizeText : nil
    }

    private func open(_ section: AppSection?) {
        dismiss()
        AppDelegate.showWindow(section)
    }
}

private struct MenuRow: View {
    let section: AppSection
    let value: String?
    let action: (AppSection?) -> Void
    @State private var isHovered = false

    var body: some View {
        Button { action(section) } label: {
            HStack(spacing: 10) {
                IconTile(symbol: section.symbol, color: section.color, size: 24)
                Text(section.title)
                Spacer()
                if let value { Text(value).foregroundStyle(.secondary).monospacedDigit() }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(isHovered ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

struct UpdateBanner: View {
    let release: AppRelease
    var body: some View {
        HStack(spacing: 12) {
            IconTile(symbol: "arrow.down.circle.fill", color: .blue, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text("MacPanel \(release.version) est disponible").font(.headline)
                Text("Télécharge le fichier .dmg, quitte MacPanel, puis glisse la nouvelle version dans Applications.").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Télécharger") { NSWorkspace.shared.open(release.download) }
        }
    }
}

struct UpdateSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Preference.checksUpdates) private var checksUpdates = true

    var body: some View {
        let updates = model.updates
        Section {
            Toggle("Chercher les mises à jour chaque jour", isOn: $checksUpdates)
            LabeledContent("Version \(UpdateStore.current)") {
                HStack {
                    if updates.isChecking { ProgressView().controlSize(.small) } else if let error = updates.error {
                        Text(error).foregroundStyle(.secondary)
                    } else if let release = updates.release {
                        Text("Version \(release.version) disponible").foregroundStyle(.secondary)
                    } else if updates.hasChecked { Text("À jour").foregroundStyle(.secondary) }
                    if let release = updates.release, !updates.isChecking {
                        Button("Télécharger") { NSWorkspace.shared.open(release.download) }
                    } else {
                        Button("Rechercher maintenant") { Task { await updates.check() } }.disabled(updates.isChecking)
                    }
                }
            }
        } header: { Text("Mises à jour") } footer: {
            Text("MacPanel demande à GitHub le numéro de la dernière version, sans rien envoyer sur toi ni sur tes fichiers.").foregroundStyle(.secondary)
        }
    }
}

struct MenuBarSettings: View {
    @AppStorage(Preference.menuBar) private var showsMenuBar = true
    @AppStorage(Preference.menuBarText) private var showsText = true
    @AppStorage(Preference.lowDiskAlert) private var alerts = false
    @AppStorage(Preference.lowDiskThreshold) private var threshold = 15
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var error: String?

    var body: some View {
        Section("Barre des menus") {
            Toggle("Afficher MacPanel dans la barre des menus", isOn: $showsMenuBar)
            Toggle("Afficher l'espace libre à côté de l'icône", isOn: $showsText).disabled(!showsMenuBar)
            Toggle("Ouvrir à la connexion", isOn: Binding(get: { opensAtLogin }, set: setLogin))
        }
        Section {
            Toggle("Me prévenir quand le disque est presque plein", isOn: Binding(get: { alerts }, set: setAlerts))
            Picker("Seuil", selection: $threshold) { ForEach([5, 10, 15, 20, 30, 50], id: \.self) { Text("\($0) Go").tag($0) } }
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.secondary) }
        } header: { Text("Alerte") } footer: {
            Text("L'icône de la barre des menus change aussi sous ce seuil.").foregroundStyle(.secondary)
        }
    }

    private func setLogin(_ isOn: Bool) {
        error = nil
        do { if isOn { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { self.error = error.localizedDescription }
        opensAtLogin = SMAppService.mainApp.status == .enabled
        if isOn, SMAppService.mainApp.status == .requiresApproval { SystemSettings.open(.loginItems) }
    }

    private func setAlerts(_ isOn: Bool) {
        error = nil
        guard isOn else { alerts = false; return }
        Task {
            let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
            alerts = granted
            if !granted { error = tr("Autorise les notifications de MacPanel dans les Réglages Système.") }
        }
    }
}
