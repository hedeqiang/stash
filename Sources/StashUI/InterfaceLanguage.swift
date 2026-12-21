import Foundation
import Observation
import SwiftUI

/// Local to Stash. Don't write AppleLanguages or change the user's translation preferences.
public enum InterfaceLanguage: String, CaseIterable, Sendable {
    case system
    case simplifiedChinese = "zh-Hans"
    case english = "en"

    private static let preference = Preference()

    // All modules read this, including background tasks creating localized errors.
    // Tracking the read inside the string helpers also invalidates already open SwiftUI views.
    private final class Preference: Observable, Sendable {
        private let changes = ObservationRegistrar()
        private let key = "interfaceLanguage"

        var value: InterfaceLanguage {
            get {
                changes.access(self, keyPath: \.value)
                return InterfaceLanguage(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system
            }
            set {
                guard value != newValue else { return }
                changes.withMutation(of: self, keyPath: \.value) {
                    if newValue == .system {
                        UserDefaults.standard.removeObject(forKey: key)
                    } else {
                        UserDefaults.standard.set(newValue.rawValue, forKey: key)
                    }
                }
            }
        }
    }

    public static var current: Self {
        get { preference.value }
        set { preference.value = newValue }
    }

    public var usesChinese: Bool {
        switch self {
        case .system: Locale.preferredLanguages.first?.hasPrefix("zh") == true
        case .simplifiedChinese: true
        case .english: false
        }
    }

    public var locale: Locale {
        self == .system ? .autoupdatingCurrent : Locale(identifier: rawValue)
    }

    public static func text(_ english: String, _ chinese: String) -> String {
        current.usesChinese ? chinese : english
    }
}

private struct InterfaceLocale: ViewModifier {
    weak var window: NSWindow?
    let title: (() -> String)?

    func body(content: Content) -> some View {
        let language = InterfaceLanguage.current
        return content.environment(\.locale, language.locale)
            .onChange(of: language) {
                if let window, let title { window.title = title() }
            }
    }
}

public extension View {
    /// Set up the hosting view and keep its AppKit title in sync without replacing the root view.
    @MainActor func stashLocale(in window: NSWindow? = nil, title: (() -> String)? = nil) -> some View {
        if let window, let title { window.title = title() }
        return modifier(InterfaceLocale(window: window, title: title))
    }
}
