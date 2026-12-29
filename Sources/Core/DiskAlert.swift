import Foundation

/// Prévient une seule fois quand l'espace passe sous le seuil, puis se réarme
/// quand il est nettement remonté, pour ne pas répéter l'alerte autour du seuil.
struct DiskAlert: Sendable {
    private var isArmed = true

    mutating func shouldNotify(available: Int64, threshold: Int64) -> Bool {
        if available < threshold {
            defer { isArmed = false }
            return isArmed
        }
        if Double(available) > Double(threshold) * 1.1 { isArmed = true }
        return false
    }
}
