import Combine
import Foundation
import os

enum AppLanguage: String, CaseIterable {
  case system
  case chinese = "zh-Hans"
  case english = "en"

  var label: String {
    switch self {
    case .system: tr("跟随系统")
    case .chinese: "简体中文"
    case .english: "English"
    }
  }

  func resolved(preferred: [String]) -> AppLanguage {
    guard self == .system else { return self }
    for identifier in preferred {
      switch Locale(identifier: identifier).language.languageCode?.identifier {
      case "zh": return .chinese
      case "en": return .english
      default: continue
      }
    }
    return .english
  }
}

// LocalizedError and history rows can be evaluated off the main actor.
private let resolvedLanguage = OSAllocatedUnfairLock(
  initialState: AppLanguage.system.resolved(preferred: Locale.preferredLanguages))
private let english = Bundle.main.url(forResource: "en", withExtension: "lproj").flatMap(
  Bundle.init(url:))

func tr(_ key: String, _ arguments: CVarArg...) -> String {
  let useEnglish = resolvedLanguage.withLock { $0 == .english }
  let text = useEnglish ? english?.localizedString(forKey: key, value: nil, table: nil) ?? key : key
  return arguments.isEmpty ? text : String(format: text, arguments: arguments)
}

@MainActor final class LanguageSettings: NSObject, ObservableObject {
  static let shared = LanguageSettings()
  static let changed = Notification.Name("PinKitLanguageChanged")
  private static let key = "interfaceLanguage"
  @Published private(set) var selection = AppLanguage.system
  nonisolated static var locale: Locale {
    Locale(identifier: resolvedLanguage.withLock { $0.rawValue })
  }

  private override init() {
    super.init()
    NotificationCenter.default.addObserver(
      self, selector: #selector(localeChanged),
      name: NSLocale.currentLocaleDidChangeNotification, object: nil)
  }

  func load(from defaults: UserDefaults) {
    apply(defaults.string(forKey: Self.key).flatMap(AppLanguage.init(rawValue:)) ?? .system)
  }

  func select(_ choice: AppLanguage, in defaults: UserDefaults) {
    defaults.set(choice.rawValue, forKey: Self.key)
    apply(choice)
  }

  @objc private func localeChanged() {
    if selection == .system { apply(.system) }
  }

  func apply(_ choice: AppLanguage, preferred: [String] = Locale.preferredLanguages) {
    let language = choice.resolved(preferred: preferred)
    resolvedLanguage.withLock { $0 = language }
    selection = choice
    NotificationCenter.default.post(name: Self.changed, object: self)
  }
}
