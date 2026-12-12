import ConcertinoCore
import SwiftUI

struct WindowUsage {
    let count: Int
    private let incomplete: Bool
    var unavailable: Bool { incomplete && count == 0 }
    var lowerBound: Bool { incomplete && count > 0 }

    init(_ profile: Profile?, since start: Date, through end: Date, includingStart: Bool = false) {
        count = profile?.tokens(since: start, through: end, includingStart: includingStart) ?? 0
        incomplete = profile?.hasIncompleteUsage(since: start, through: end, includingStart: includingStart) ?? true
    }

    init(combining readings: [Self]) {
        count = readings.reduce(0) { $0 + $1.count }
        incomplete = readings.isEmpty || readings.contains { $0.incomplete }
    }

    func compact(in language: AppLanguage, includeUnit: Bool = false) -> String {
        guard !unavailable else { return "—" }
        let number = count.formatted(.number.notation(.compactName).locale(language.locale))
        let amount = includeUnit ? language.text(count == 1 ? "%@ token" : "%@ tokens", number) : number
        return lowerBound ? language.text("At least %@", amount) : amount
    }

    func description(in language: AppLanguage) -> String {
        if unavailable { return language.text("Unavailable") }
        return lowerBound ? language.text("At least %@", language.tokens(count)) : language.tokens(count)
    }
}

enum AppResources {
    static var bundle: Bundle {
        #if SWIFT_PACKAGE
        if Bundle.main.bundleURL.pathExtension != "app" { return .module }
        #endif
        return .main
    }
}

enum AppLanguage: String, CaseIterable {
    case english = "en", simplifiedChinese = "zh-Hans", traditionalChinese = "zh-Hant", japanese = "ja"

    var name: String {
        switch self {
        case .english: return "English"
        case .simplifiedChinese: return "简体中文"
        case .traditionalChinese: return "繁體中文"
        case .japanese: return "日本語"
        }
    }

    var locale: Locale { Locale(identifier: self == .english ? "en_US" : rawValue) }

    private static let bundles: [Self: Bundle] = {
        var result: [Self: Bundle] = [:]
        for language in allCases {
            func translation(in bundle: Bundle) -> Bundle? {
                for code in [language.rawValue, language.rawValue.lowercased()] {
                    if let directory = bundle.resourceURL?.appendingPathComponent(code + ".lproj", isDirectory: true),
                       FileManager.default.fileExists(atPath: directory.appendingPathComponent("Localizable.strings").path) {
                        return Bundle(url: directory)
                    }
                }
                return nil
            }
            result[language] = translation(in: AppResources.bundle)
        }
        return result
    }()

    func text(_ key: String, _ values: String...) -> String {
        let format = Self.bundles[self]?.localizedString(forKey: key, value: key, table: nil) ?? key
        return values.isEmpty ? format : String(format: format, locale: locale, arguments: values)
    }
    func timestamp(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day().hour().minute().locale(locale))
    }

    func compactDateOrTime(_ date: Date, relativeTo now: Date) -> String {
        if Calendar.current.isDate(date, inSameDayAs: now) {
            return date.formatted(.dateTime.hour().minute().locale(locale))
        }
        return date.formatted(.dateTime.month(self == .japanese ? .defaultDigits : .abbreviated).day().locale(locale))
    }
    func number(_ value: Int) -> String { value.formatted(.number.locale(locale)) }
    func sessionCount(_ count: Int) -> String {
        text(count == 1 ? "%@ session" : "%@ sessions", number(count))
    }
    func linkedPairCount(_ count: Int) -> String {
        text(count == 1 ? "%@ linked pair" : "%@ linked pairs", number(count))
    }
    func connectedProjectCount(_ count: Int) -> String {
        text(count == 1 ? "%@ project connected" : "%@ projects connected", number(count))
    }
    func currentProjectCount(_ count: Int) -> String {
        text(count == 1 ? "%@ current project" : "%@ current projects", number(count))
    }
    func tokens(_ count: Int, compact: Bool = false) -> String {
        let format = IntegerFormatStyle<Int>.number.notation(.compactName)
            .precision(.significantDigits(1...3)).locale(locale)
        return text(count == 1 ? "%@ token" : "%@ tokens", compact ? count.formatted(format) : number(count))
    }
    func percent(_ value: Double) -> String {
        (value.rounded() / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }
    func quotaWindow(_ minutes: Int) -> String {
        switch minutes {
        case 300: text("5-hour")
        case 10080: text("Weekly")
        default: text("%@ minutes", number(minutes))
        }
    }
    func diagnostic(_ message: String) -> String {
        for (prefix, suffix, key) in [("Missing local usage files for ", " recent sessions.", "Missing local usage files for %@ recent sessions."),
                                      ("Could not read ", ".", "Could not read %@."),
                                      ("Unsupported local index format (", ").", "Unsupported local index format (%@).")] {
            if message.hasPrefix(prefix), message.hasSuffix(suffix) {
                return text(key, String(message.dropFirst(prefix.count).dropLast(suffix.count)))
            }
        }
        return text(message)
    }
}

private struct LanguageKey: EnvironmentKey {
    static let defaultValue = AppLanguage.english
}
extension EnvironmentValues {
    var appLanguage: AppLanguage {
        get { self[LanguageKey.self] }
        set { self[LanguageKey.self] = newValue }
    }
}

struct AppEnvironment: ViewModifier {
    @ObservedObject var store: AppStore
    func body(content: Content) -> some View {
        content.environmentObject(store).environment(\.appLanguage, store.language).environment(\.locale, store.language.locale)
    }
}
