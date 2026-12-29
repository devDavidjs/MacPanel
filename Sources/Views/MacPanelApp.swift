import SwiftUI

@main
struct MacPanelApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()
    @AppStorage(Preference.menuBar) private var showsMenuBar = true

    var body: some Scene {
        Window("MacPanel", id: "main") {
            ContentView()
                .environment(model)
                .environment(\.locale, Locale(identifier: "fr_FR"))
        }
        .defaultSize(width: 980, height: 700)
        .windowToolbarStyle(.unified)

        MenuBarExtra(isInserted: $showsMenuBar) {
            MenuBarPanel()
                .environment(model)
                .environment(\.locale, Locale(identifier: "fr_FR"))
        } label: {
            MenuBarLabel(storage: model.storage)
        }
        .menuBarExtraStyle(.window)
        .onChange(of: showsMenuBar) {
            // Icône retirée sans fenêtre ouverte : l'app deviendrait invisible.
            if !showsMenuBar, AppDelegate.mainWindow?.isVisible != true { NSApp.terminate(nil) }
        }

        Settings { SettingsView().environment(model).environment(\.locale, Locale(identifier: "fr_FR")) }
    }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("section") private var section = AppSection.overview
    @AppStorage("welcomed") private var welcomed = false

    var body: some View {
        @Bindable var deletion = model.deletion
        NavigationSplitView {
            List(selection: Binding(get: { section }, set: { if let new = $0 { section = new } })) {
                row(.overview)
                Section("Espace") { ForEach([AppSection.storage, .cleanup, .projects, .large, .duplicates, .apps], content: row) }
                Section("Sécurité") { ForEach([AppSection.packages, .threats], content: row) }
                Section("Système") { row(.startup) }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            Group {
                if welcomed { detail } else { Color.clear }
            }
            .navigationTitle(section.title)
            .safeAreaInset(edge: .bottom) { notice }
        }
        .frame(minWidth: 820, minHeight: 540)
        .sheet(isPresented: Binding(get: { !welcomed }, set: { welcomed = !$0 })) {
            WelcomeView { welcomed = true }.interactiveDismissDisabled()
        }
        .sheet(item: $deletion.request) { DeletionSheet(request: $0) }
        .alert("Certains éléments n'ont pas été supprimés", isPresented: Binding(get: { !deletion.failures.isEmpty }, set: { if !$0 { deletion.failures = [] } })) {
            Button("OK") {}
        } message: {
            Text(deletion.failures.prefix(5).map { "\($0.path.lastPathComponent) : \($0.reason)" }.joined(separator: "\n")
                + (deletion.failures.count > 5 ? "\n… et \(deletion.failures.count - 5) de plus" : ""))
        }
    }

    private func row(_ item: AppSection) -> some View {
        Label { Text(item.title) } icon: { IconTile(symbol: item.symbol, color: item.color, size: 20) }.tag(item)
    }

    @ViewBuilder private var detail: some View {
        switch section {
        case .overview: OverviewView(section: $section)
        case .storage: StorageView()
        case .cleanup: CleanupView()
        case .projects: ProjectsView()
        case .large: LargeFilesView()
        case .duplicates: DuplicatesView()
        case .apps: AppsView()
        case .packages: PackagesView()
        case .threats: ThreatsView()
        case .startup: StartupView()
        }
    }

    @ViewBuilder private var notice: some View {
        let deletion = model.deletion
        if deletion.isDeleting {
            FloatingBar { ProgressView().controlSize(.small); Text("Suppression en cours…"); Spacer() }
        } else if let text = deletion.notice {
            FloatingBar {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(text)
                Spacer()
                Button("OK") { deletion.notice = nil }
            }
        }
    }
}

struct WelcomeView: View {
    var onContinue: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 88, height: 88)
            Text("Bienvenue dans MacPanel").font(.largeTitle.bold())
            VStack(alignment: .leading, spacing: 18) {
                point("lock.open.fill", .blue, "Accès complet au disque", "Sans lui, macOS cache une partie de tes fichiers et l'analyse reste incomplète. Tu peux l'activer dans les Réglages.")
                point("trash.fill", .teal, "Rien n'est supprimé sans ton accord", "Tu vois chaque élément avant, et tes fichiers personnels passent toujours par la corbeille.")
                point("network", .brown, "Tes fichiers restent sur ton Mac", "Seuls le nom et la version de tes paquets sont envoyés, à OSV.dev. MacPanel demande aussi à GitHub si une mise à jour existe.")
            }
            HStack {
                Button("Ouvrir les Réglages") { SystemSettings.open(.fullDiskAccess) }
                Button("Commencer", action: onContinue).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(36)
        .frame(width: 520)
    }

    private func point(_ symbol: String, _ color: Color, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            IconTile(symbol: symbol, color: color, size: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct SettingsView: View {
    @AppStorage("privatePackages") private var privatePackages = ""

    var body: some View {
        Form {
            MenuBarSettings()
            UpdateSettings()
            Section {
                TextField("Paquets privés", text: $privatePackages, prompt: Text("@monentreprise/, mon-paquet"))
            } footer: {
                Text("Les paquets dont le nom commence ainsi ne sont jamais envoyés à OSV.dev. Sépare-les par des virgules.")
                    .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Accès complet au disque") {
                    HStack {
                        Text(Access.hasFullDiskAccess ? "Activé" : "Désactivé").foregroundStyle(.secondary)
                        Button("Ouvrir les Réglages") { SystemSettings.open(.fullDiskAccess) }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }
}
