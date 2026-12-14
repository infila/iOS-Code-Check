import Foundation

enum AppLanguage: String, CaseIterable, Identifiable {
    case english = "en"
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case japanese = "ja"
    case spanish = "es"

    var id: String { rawValue }
    var locale: Locale { Locale(identifier: rawValue) }
    var nativeName: String {
        switch self {
        case .english: return "English"
        case .simplifiedChinese: return "简体中文"
        case .traditionalChinese: return "繁體中文"
        case .japanese: return "日本語"
        case .spanish: return "Español"
        }
    }
}

/// Shared by SwiftUI, scanner messages and exported report prose.
enum L10n {
    static let languagePreferenceKey = "appLanguage"

    /// Explicit app preference, independent of the Mac's preferred languages.
    static var language: AppLanguage {
        get { AppLanguage(rawValue: UserDefaults.standard.string(forKey: languagePreferenceKey) ?? "") ?? .english }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: languagePreferenceKey) }
    }

    private static let bundles: [AppLanguage: Bundle] = Dictionary(uniqueKeysWithValues: AppLanguage.allCases.map { language in
        guard let path = Bundle.main.path(forResource: language.rawValue, ofType: "lproj"),
              let bundle = Bundle(path: path) else {
            preconditionFailure("Missing localization resources: \(language.rawValue)")
        }
        return (language, bundle)
    })

    /// Also keeps legacy report enum values independent of the display language.
    private static var sourceBundle: Bundle { bundles[.simplifiedChinese]! }

    /// Reports retain their original prose for export. Keep the message recipes
    /// in memory so changing the UI language can render cached results again.
    /// Literal arguments (paths, API names, diagnostics) are never translated.
    private indirect enum Message {
        case literal(String)
        case localized(String, [Message])
        case joined([Message], String)

        func render(in language: AppLanguage) -> String {
            switch self {
            case .literal(let value): return value
            case .localized(let key, let arguments):
                let template = translated(key, in: language)
                return arguments.isEmpty ? template : String(format: template, locale: language.locale,
                    arguments: arguments.map { $0.render(in: language) })
            case .joined(let messages, let separator):
                return messages.map { $0.render(in: language) }.joined(separator: separator)
            }
        }
    }

    private final class Messages {
        private let lock = NSLock()
        private var values: [String: Message] = [:]

        func remember(_ message: Message, as value: String) {
            lock.lock(); defer { lock.unlock() }
            values[value] = message
        }

        func message(for value: String) -> Message {
            lock.lock(); defer { lock.unlock() }
            return values[value] ?? .literal(value)
        }
    }

    private static let messages = Messages()

    static func source(_ key: String) -> String {
        let value = sourceBundle.localizedString(forKey: key, value: nil, table: "Localizable")
        precondition(value != key, "Missing localization key: \(key)")
        return value
    }

    static func text(_ key: String) -> String {
        let value = translated(key, in: language)
        messages.remember(.localized(key, []), as: value)
        return value
    }

    private static func translated(_ key: String, in language: AppLanguage) -> String {
        let fallback = bundles[.english]!.localizedString(forKey: key, value: source(key), table: "Localizable")
        return bundles[language]!.localizedString(forKey: key, value: fallback, table: "Localizable")
    }

    /// Arguments are already rendered strings; positional placeholders permit reordering.
    static func format(_ key: String, _ arguments: String..., localizing: Set<Int> = []) -> String {
        let language = language
        let value = String(format: translated(key, in: language), locale: language.locale, arguments: arguments)
        let parts = arguments.enumerated().map { index, argument in
            localizing.contains(index) ? messages.message(for: argument) : .literal(argument)
        }
        messages.remember(.localized(key, parts), as: value)
        return value
    }

    static func join(_ values: [String], separator: String = "\n") -> String {
        let value = values.joined(separator: separator)
        messages.remember(.joined(values.map { messages.message(for: $0) }, separator), as: value)
        return value
    }

    /// Use only for generated prose. Source lines and user/tool input stay literal.
    static func display(_ value: String) -> String {
        messages.message(for: value).render(in: language)
    }
}
