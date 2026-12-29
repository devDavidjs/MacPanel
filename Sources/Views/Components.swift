import AppKit
import SwiftUI

/// Pastille d'icône, comme dans les Réglages Système.
struct IconTile: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 26

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.54, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: .rect(cornerRadius: size * 0.26, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Barre flottante en verre, réservée aux actions et aux messages.
struct FloatingBar<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 12) { content }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
            .padding(.horizontal, 20)
            .padding(.bottom, 14)
    }
}

struct SelectionBar<Extra: View>: View {
    let count: Int
    let bytes: Int64
    var action = "Supprimer…"
    let onDelete: () -> Void
    @ViewBuilder var extra: Extra
    @Environment(AppModel.self) private var model

    var body: some View {
        FloatingBar {
            VStack(alignment: .leading, spacing: 1) {
                Text(count == 0 ? "Aucune sélection" : bytes.sizeText).font(.headline).monospacedDigit()
                if count > 0 { Text(count.plural("élément sélectionné", "éléments sélectionnés")).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            extra
            Button(action, action: onDelete)
                .buttonStyle(.glassProminent)
                .disabled(count == 0 || model.deletion.isDeleting)
        }
        .controlSize(.large)
    }
}

struct FileIcon: View {
    let path: String
    var size: CGFloat = 26
    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// Ligne type : case à cocher, titre, détail, taille.
struct FileRow<Accessory: View>: View {
    let title: String
    let detail: String?
    let size: Int64
    let path: String
    var isOn: Binding<Bool>?
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 10) {
            if let isOn { Toggle(title, isOn: isOn).toggleStyle(.checkbox).labelsHidden() }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1).truncationMode(.middle)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle) }
            }
            Spacer(minLength: 12)
            accessory
            Text(size.sizeText).foregroundStyle(.secondary).monospacedDigit()
        }
        .contentShape(.rect)
        .onTapGesture { isOn?.wrappedValue.toggle() }
        .help(path.tildePath)
        .contextMenu { FileMenu(path: path) }
    }
}

extension FileRow where Accessory == EmptyView {
    init(title: String, detail: String?, size: Int64, path: String, isOn: Binding<Bool>?) {
        self.init(title: title, detail: detail, size: size, path: path, isOn: isOn) { EmptyView() }
    }
}

struct FileMenu: View {
    let path: String
    var body: some View {
        // Les éléments Docker n'ont pas de chemin sur le disque.
        if path.hasPrefix("/") {
            Button("Afficher dans le Finder", systemImage: "folder") { reveal(path) }
            Button("Copier le chemin", systemImage: "doc.on.doc") { copy(path) }
        }
    }
}

@MainActor func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }

@MainActor func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

struct Tag: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.caption.weight(.medium))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(0.18), in: .capsule)
    }
}

struct ScanPrompt: View {
    let title: String
    let symbol: String
    let text: String
    var action = "Analyser"
    let onScan: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(text)
        } actions: {
            Button(action, action: onScan).buttonStyle(.borderedProminent).controlSize(.large)
        }
    }
}

struct ScanProgress: View {
    let title: String
    var detail: String?
    var value: Double?
    var onCancel: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            if let value { ProgressView(value: value).frame(width: 260) } else { ProgressView().controlSize(.large) }
            Text(title).font(.headline)
            if let detail {
                Text(detail).font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).truncationMode(.middle).frame(maxWidth: 420)
            }
            if let onCancel { Button("Arrêter", action: onCancel) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct RescanButton: ToolbarContent {
    let isScanning: Bool
    let action: () -> Void
    var body: some ToolbarContent {
        ToolbarItem {
            if isScanning { ProgressView().controlSize(.small).padding(.horizontal, 8) } else {
                Button("Relancer l'analyse", systemImage: "arrow.clockwise", action: action).keyboardShortcut("r")
            }
        }
    }
}

struct AccessBanner: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if !model.hasFullDiskAccess {
            HStack(spacing: 12) {
                IconTile(symbol: "lock.fill", color: .orange, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Analyse partielle").font(.headline)
                    Text("Active l'accès complet au disque pour MacPanel, puis relance l'app.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Ouvrir les Réglages") { SystemSettings.open(.fullDiskAccess) }
            }
        }
    }
}

struct DeletionSheet: View {
    let request: DeletionRequest
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private var allIrreversible: Bool { request.irreversibleCount == request.items.count }
    private var trashOnlyCount: Int { request.items.count { $0.trashOnly } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                IconTile(symbol: "trash.fill", color: .red, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(request.title).font(.title3.bold())
                    Text("\(request.items.count.plural("élément", "éléments")) · \(request.bytes.sizeText)").foregroundStyle(.secondary)
                }
            }
            List(request.items.sorted { $0.size > $1.size }, id: \.path) { item in
                HStack {
                    Text(item.path.tildePath).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(item.size.sizeText).foregroundStyle(.secondary).monospacedDigit()
                }
                .font(.callout)
                .help(item.path)
            }
            .listStyle(.bordered)
            .frame(height: 190)

            VStack(alignment: .leading, spacing: 6) {
                if allIrreversible {
                    note("exclamationmark.triangle.fill", "Cette suppression est définitive.")
                } else {
                    note("trash", request.allowsPermanent
                        ? "La corbeille permet de revenir en arrière, mais l'espace n'est récupéré qu'une fois vidée."
                        : "Tu pourras récupérer ces éléments dans la corbeille.")
                    if request.irreversibleCount > 0 {
                        note("exclamationmark.triangle.fill", "\(request.irreversibleCount.plural("élément sera supprimé", "éléments seront supprimés")) définitivement dans tous les cas (simulateurs, Docker, corbeille).")
                    }
                    if request.allowsPermanent, trashOnlyCount > 0 {
                        note("info.circle", "\(trashOnlyCount.plural("élément passera", "éléments passeront")) par la corbeille dans tous les cas, par sécurité.")
                    }
                }
            }
            HStack {
                Button("Annuler", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if allIrreversible || request.allowsPermanent {
                    Button("Supprimer définitivement", role: .destructive) { model.deletion.perform(request, permanently: true) }
                }
                if !allIrreversible {
                    Button("Mettre à la corbeille") { model.deletion.perform(request, permanently: false) }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(width: 560)
    }

    private func note(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

enum SystemSettings {
    enum Pane: String {
        case fullDiskAccess = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles"
        case loginItems = "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        case privacy = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"
        case firewall = "x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall"
    }
    @MainActor static func open(_ pane: Pane) { if let url = URL(string: pane.rawValue) { NSWorkspace.shared.open(url) } }
}

extension Color {
    /// Deux teintes choisies séparément pour les modes clair et sombre.
    init(light: Int, dark: Int) {
        func color(_ hex: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
        self.init(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? color(dark) : color(light) })
    }
}

extension ThreatLevel {
    var color: Color { switch self { case .danger: .red; case .warning: .orange; case .info: .blue } }
    var symbol: String { switch self { case .danger: "xmark.shield.fill"; case .warning: "exclamationmark.triangle.fill"; case .info: "info.circle.fill" } }
}
