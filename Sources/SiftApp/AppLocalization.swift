import SwiftUI
import SiftCore

private struct InterfaceLanguageKey: EnvironmentKey {
    static let defaultValue = InterfaceLanguage.ko
}

extension EnvironmentValues {
    var interfaceLanguage: InterfaceLanguage {
        get { self[InterfaceLanguageKey.self] }
        set { self[InterfaceLanguageKey.self] = newValue }
    }
}

extension View {
    func siftInterfaceLanguage(_ language: InterfaceLanguage) -> some View {
        environment(\.interfaceLanguage, language)
            .environment(\.locale, language.locale)
    }
}
