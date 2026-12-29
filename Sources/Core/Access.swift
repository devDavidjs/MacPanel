import Darwin
import Foundation

enum Access {
    static let home = NSHomeDirectory()

    /// L'accès complet au disque ne se demande pas par API : on le détecte en ouvrant
    /// un fichier que seul cet accès permet de lire.
    static var hasFullDiskAccess: Bool {
        let fd = open(home + "/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }

    /// Le réglage ne prend effet qu'au redémarrage de l'app, donc une seule évaluation suffit.
    static let skippedPaths: Set<String> = hasFullDiskAccess ? [] : protectedPaths(home: home)

    /// Dossiers qui déclenchent une demande d'autorisation macOS à chaque lecture.
    static func protectedPaths(home: String) -> Set<String> {
        let library = [
            "Containers", "Group Containers", "Mail", "Messages", "Safari", "HomeKit", "Calendars", "Reminders",
            "Suggestions", "Metadata/CoreSpotlight", "Cookies", "IdentityServices", "Sharing", "PersonalizationPortrait",
            "Mobile Documents", "CloudStorage", "Accounts", "Photos", "Daemon Containers", "Biome", "StatusKit",
            "Application Support/AddressBook", "Application Support/CallHistoryDB", "Application Support/CallHistoryTransactions",
            "Application Support/com.apple.TCC", "Application Support/MobileSync", "Application Support/Knowledge",
            "Application Support/com.apple.sharedfilelist", "Application Support/FileProvider", "Application Support/CloudDocs",
        ].map { home + "/Library/" + $0 }
        return Set(library + [home + "/.Trash", home + "/Pictures/Photos Library.photoslibrary",
                              home + "/Pictures/Photothèque.photoslibrary", home + "/Music/Music"])
    }
}
