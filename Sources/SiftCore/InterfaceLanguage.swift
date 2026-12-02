import Foundation

/// Language used for controls and formatting, independent of the language of a recording.
public enum InterfaceLanguage: String, CaseIterable, Codable, Hashable, Sendable {
    case system, ko, en

    public var resolvedCode: String { resolvedCode(preferredLanguages: Locale.preferredLanguages) }

    public func resolvedCode(preferredLanguages: [String]) -> String {
        guard self == .system else { return rawValue }
        for identifier in preferredLanguages {
            if let code = Locale(identifier: identifier).language.languageCode?.identifier,
               code == "en" || code == "ko" { return code }
        }
        return "en"
    }

    public var locale: Locale { Locale(identifier: resolvedCode) }

    public func text(_ korean: String, _ english: String) -> String {
        resolvedCode == "ko" ? korean : english
    }
}
