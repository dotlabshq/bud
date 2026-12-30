import Foundation

/// Interface language. English by default; can be changed in Settings › Language.
enum Language: String, CaseIterable {
    case english = "en", turkish = "tr"

    private static let key = "language"

    static var current: Language {
        get { UserDefaults.standard.string(forKey: key).flatMap(Language.init) ?? .english }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    var name: String { self == .english ? "English" : "Türkçe" }
    var locale: Locale { Locale(identifier: self == .english ? "en_US" : "tr_TR") }
}

/// An interface text in both languages. Keeping them side by side makes a missing translation impossible.
func L(_ english: String, _ turkish: String) -> String {
    Language.current == .turkish ? turkish : english
}

/// "42%" / "%42"
func percentText(_ value: Double) -> String {
    let n = Int(value.rounded())
    return L("\(n)%", "%\(n)")
}
