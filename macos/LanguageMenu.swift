import SwiftUI

struct LanguageMenu: View {
  var body: some View {
    let settings = Localization.shared
    Menu(L("Language"), systemImage: "globe") {
      Picker(L("Language"), selection: Binding(get: { settings.choice }, set: { settings.choice = $0 })) {
        Text(L("System Default")).tag(AppLanguage.system)
        Text(verbatim: "简体中文").tag(AppLanguage.simplified)
        Text(verbatim: "繁體中文").tag(AppLanguage.traditional)
        Text(verbatim: "English").tag(AppLanguage.english)
      }.pickerStyle(.inline)
    }
  }
}
