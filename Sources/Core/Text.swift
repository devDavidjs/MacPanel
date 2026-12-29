import Foundation

/// Texte affiché dans la langue de l'app. Le français sert de clé dans `Resources/Localizable.xcstrings`.
func tr(_ text: LocalizedStringResource) -> String { String(localized: text) }
