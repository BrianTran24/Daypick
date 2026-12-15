import Foundation

@main struct LocalizationTests {
  private static func checkCatalogs() throws {
    func strings(_ language: AppLanguage) throws -> [String: String] {
      let file = Bundle.main.resourceURL!.appendingPathComponent(language.rawValue + ".lproj/Localizable.strings")
      return try PropertyListDecoder().decode([String: String].self, from: Data(contentsOf: file))
    }
    func arguments(_ value: String) -> [String] {
      value.matches(of: #/%[0-9]+\$@/#).map { String($0.output) }.sorted()
    }
    let source = try strings(.simplified)
    for language in [AppLanguage.english, .traditional] {
      let table = try strings(language)
      precondition(table.keys == source.keys)
      for (key, translation) in table {
        precondition(!translation.isEmpty && arguments(key) == arguments(translation), key)
      }
    }
  }

  static func main() throws {
    try checkCatalogs()
    precondition(AppLanguage.preferred(["zh-CN"]) == .simplified)
    precondition(AppLanguage.preferred(["zh-TW"]) == .traditional)
    precondition(AppLanguage.preferred(["zh-HK"]) == .traditional)
    precondition(AppLanguage.preferred(["zh-Hans-HK"]) == .simplified)
    precondition(AppLanguage.preferred(["fr", "en-US", "zh-Hant"]) == .english)
    precondition(AppLanguage.preferred(["ja"]) == .english)

    let suite = "DaypickTests-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = Localization(defaults: defaults, preferred: ["zh-TW"])
    precondition(settings.choice == .system && settings.text("添加列表") == "新增清單")
    settings.choice = .english
    precondition(Localization(defaults: defaults).text("添加列表") == "Add List")
    settings.choice = .system
    precondition(settings.text("添加列表") == "新增清單")

    let language = Localization.shared
    defer { language.choice = .system }
    language.choice = .english
    let original = BoardColumn.defaults[0]
    precondition(original.displayName == "To Do")
    precondition(original.savedName("To Do") == "待处理")
    precondition(original.savedName("Design") == "Design")
    var renamed = original
    renamed.nameChangedAt = 100
    precondition(renamed.displayName == "待处理")
    precondition(BoardColumn(id: 12, name: "今天", icon: "clock").displayName == "今天")

    let storage = WorkspaceStorage()
    let json = try storage.run("", "load")
    let workspace = try JSONDecoder().decode(Workspace.self, from: Data(json.utf8))
    precondition(workspace.space.name == "Design Studio")
    let task = workspace.space.tasks[0]
    let history = LogEntry(id: "event", title: "编辑", branch: "main", kind: "编辑", task: task)
    precondition(history.displayKind([]) == "Edit" && history.displayTitle == "编辑")
    let branch = LogEntry(id: "b", title: "创建支线「100% @ %@ 测试」", branch: "feature", kind: "fork")
    precondition(branch.displayTitle == "Created branch “100% @ %@ 测试”")
    let before = try storage.run(json, "repos")
    language.choice = .traditional
    precondition(workspace.space.displayLineTitle == "預設主線")
    precondition(original.displayName == "待處理")
    language.choice = .simplified
    precondition(workspace.space.displayLineTitle == "默认主线")
    let reopened = try storage.run(json, "load")
    let after = try storage.run(reopened, "repos")
    precondition(before == after)

    let quick = EntryHint.parse("Review Tomorrow 18:30 P1 // Notes", today: "2026-12-31")
    precondition(quick.title == "Review" && quick.day == "2027-01-01" && quick.due == 1110)
    precondition(quick.priority == 0 && quick.notes == "Notes")
    precondition(EntryHint.parse("評審 後天", today: "2026-12-31").day == "2027-01-02")
    print("Language selection, local preferences, quick entry and workspace preservation passed")
  }
}
