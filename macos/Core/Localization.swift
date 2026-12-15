import Foundation
import Observation

enum AppLanguage: String, CaseIterable {
  case system
  case simplified = "zh-Hans"
  case traditional = "zh-Hant"
  case english = "en"

  static func preferred(_ languages: [String]) -> Self {
    for identifier in languages {
      let language = Locale.Language(identifier: identifier)
      switch language.languageCode?.identifier {
      case "zh": return language.script?.identifier == "Hant" ? .traditional : .simplified
      case "en": return .english
      default: continue
      }
    }
    return .english
  }
}

/// This preference belongs to the Mac, never to the shared workspace.
/// UserDefaults also provides synchronized reads to background sync and update jobs.
final class Localization: Observable {
  #if DAYPICK_INSTALLER
    // The updater runs as a separate helper inside Contents/Helpers.
    static let shared = Localization(
      defaults: UserDefaults(suiteName: "app.daypick.desktop") ?? .standard,
      resources: Bundle.main.executableURL?.deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Resources"))
  #else
    static let shared = Localization()
  #endif
  private let observation = ObservationRegistrar()
  private let defaults: UserDefaults
  private let bundles: [AppLanguage: Bundle]
  private let system: AppLanguage
  private let key = "interfaceLanguage"

  init(defaults: UserDefaults = .standard, resources: URL? = Bundle.main.resourceURL,
       preferred: [String] = Locale.preferredLanguages) {
    self.defaults = defaults
    system = AppLanguage.preferred(preferred)
    var languages = [AppLanguage: Bundle]()
    for language in AppLanguage.allCases where language != .system {
      if let folder = resources?.appendingPathComponent(language.rawValue + ".lproj") {
        languages[language] = Bundle(url: folder)
      }
    }
    bundles = languages
  }

  var choice: AppLanguage {
    get {
      observation.access(self, keyPath: \.choice)
      return AppLanguage(rawValue: defaults.string(forKey: key) ?? "") ?? .system
    }
    set {
      guard newValue != choice else { return }
      observation.withMutation(of: self, keyPath: \.choice) {
        defaults.set(newValue.rawValue, forKey: key)
      }
    }
  }

  var language: AppLanguage {
    let selected = choice
    return selected == .system ? system : selected
  }

  var locale: Locale { Locale(identifier: language.rawValue) }

  func text(_ key: String) -> String {
    bundles[language]?.localizedString(forKey: key, value: key, table: nil) ?? key
  }
}

/// Only app-owned strings are keys. Insert names and other user text as literal arguments.
func L(_ key: String, _ arguments: Any...) -> String {
  let text = Localization.shared.text(key)
  guard !arguments.isEmpty else { return text }
  return String(format: text, arguments: arguments.map { String(describing: $0) as NSString })
}
