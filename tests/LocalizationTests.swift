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
    precondition(settings.choice == .system && settings.text("Add List") == "新增清單")
    settings.choice = .english
    precondition(Localization(defaults: defaults).text("Add List") == "Add List")
    settings.choice = .system
    precondition(settings.text("Add List") == "新增清單")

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
    // Opening a saved workspace must not replace either of the previous sample stories.
    do {
      let old = [SampleWorkspace.blank(L("Design Studio")), SampleWorkspace.blank(L("Travel Plans"))]
      let saved: OrderedJSON = ["repos": try OrderedJSON(encoding: old)]
      let loaded = try storage.run(saved.json, "load")
      let workspace = try JSONDecoder().decode(Workspace.self, from: Data(loaded.utf8))
      precondition(workspace.space.name == "Design Studio")
      precondition(workspace.initialSampleHash == nil)
      precondition(workspace.stories.map(\.id) == old.map(\.id))
      let unchanged = try storage.run(loaded, "repos")
      precondition(unchanged == saved["repos"].json)
    }
    let json = try storage.run("", "load")
    let workspace = try JSONDecoder().decode(Workspace.self, from: Data(json.utf8))
    precondition(workspace.space.name == "Quick Start" && workspace.stories.count == 1)
    precondition(workspace.connections.isEmpty && workspace.space.branches.count == 2)
    let branchTasks = workspace.space.branches[1].ownTasks
    precondition(branchTasks.count == 1 && branchTasks[0].notes.contains("GitHub"))
    precondition(workspace.space.branches[1].name == "Join a Team")
    precondition(Set(workspace.tagOptions.map(\.name)) == ["Practice", "Teamwork"])
    precondition(workspace.taskScope.tasks.count == 5 && workspace.space.tasks.count == 4)
    precondition(Set(workspace.space.tasks.map(\.status)) == [0, 1, 2])
    precondition(workspace.taskScope.tasks.allSatisfy { !$0.notes.isEmpty && $0.assignees.isEmpty })
    let task = workspace.space.tasks[0]
    let history = LogEntry(id: "event", title: "编辑", branch: "main", kind: "编辑", task: task)
    precondition(history.displayKind([]) == "Edit" && history.displayTitle == "编辑")
    let branch = LogEntry(id: "b", title: "创建支线「100% @ %@ 测试」", branch: "feature", kind: "fork")
    precondition(branch.displayTitle == "Created branch “100% @ %@ 测试”")
    let before = try storage.run(json, "repos")
    language.choice = .traditional
    let sample = SampleWorkspace.make(today: "2026-12-31")
    precondition(sample[0].branches[1].name == "加入協作")
    precondition(sample[0].branches[1].ownTasks[0].day == "2027-01-02")
    precondition(workspace.space.displayLineTitle == "預設主線")
    precondition(original.displayName == "待處理")
    language.choice = .simplified
    precondition(SampleWorkspace.make().map(\.name) == ["快速上手"])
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
