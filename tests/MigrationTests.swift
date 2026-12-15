import Foundation

/// Replay fixed inputs against snapshots recorded from the previous release.
/// No reference engine runs on the test machine.
enum MigrationTests {
  private final class Reference {
    struct Step: Decodable {
      let action: String
      let result, error: String?
    }
    var steps: ArraySlice<Step>
    init(_ url: URL) throws {
      steps = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map {
        try JSONDecoder().decode(Step.self, from: Data($0.utf8))
      }[...]
    }

    func run(_ action: String) throws -> String {
      let step = steps.removeFirst()
      precondition(step.action == action, "Unexpected step: " + action)
      if let error = step.error { throw Issue(error) }
      return step.result!
    }
  }
  static func run(root: URL) throws {
    let legacy = try Reference(root.appendingPathComponent("migration.jsonl"))
    let storage = WorkspaceStorage()
    let decoder = JSONDecoder()
    var raw = try String(contentsOf: root.appendingPathComponent("workspace.json"), encoding: .utf8)
    // Imported backups may include additional properties on tasks, events, and lines.
    raw = raw.replacingOccurrences(of: #""createdAt":"#, with: #""otherClient":{"flag":true},"createdAt":"#)
      .replacingOccurrences(of: #""kind":"#, with: #""externalID":101,"kind":"#)
      .replacingOccurrences(of: #""branches":"#, with: #""customLine":"retained","branches":"#)
    var serial = 0
    func nextID() -> String {
      serial += 1
      return String(format: "%012d-test", serial)
    }
    func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
      try decoder.decode(type, from: Data(json.utf8))
    }
    func reference<T: Decodable>(_ type: T.Type, _ action: String) throws -> T {
      try decode(type, legacy.run(action))
    }
    func object(_ value: String) throws -> NSDictionary {
      try JSONSerialization.jsonObject(with: Data(value.utf8)) as! NSDictionary
    }
    let author = ChangeAuthor(github: nil, localName: "版本对照")
    var state = try decode(Workspace.self, raw)
    func apply(_ action: LocalAction, _ fields: [String: Any] = [:]) throws {
      let expected = try legacy.run(action.rawValue)
      var command = LocalCommands(state, author: author, today: "2026-12-14", now: 1_800_000_000_123, makeID: nextID)
      try command.run(action, fields)
      let actual = try storage.commit(raw, previous: state, commands: command)
      let matches = try object(expected) == object(actual)
      precondition(matches, "Workspace changed during migration: \(action)")
      raw = actual
      state = command.state
    }
    func reject(_ action: LocalAction, _ fields: [String: Any], _ message: String) {
      // Both implementations can consume an ID before validation rejects an edit.
      var command = LocalCommands(state, author: author, today: "2026-12-14", now: 1_800_000_000_123, makeID: nextID)
      do {
        try command.run(action, fields)
        preconditionFailure("Accepted an invalid command: \(action)")
      } catch {
        precondition(error.localizedDescription == message)
      }
      do {
        _ = try legacy.run(action.rawValue)
        preconditionFailure("Reference accepted \(action)")
      } catch {
        precondition(error.localizedDescription.hasSuffix(message))
      }
    }

    func graphs() throws {
      for overview in [true, false] {
        let detail = try reference(BranchDetail.self, overview ? "lineDetail" : "branchDetail")
        precondition(state.detail(overview: overview) == detail)
      }
      let timeline = try reference(GraphData.self, "timeline")
      let line = state.space
      precondition(line.timeline(active: line.branches, archived: line.history, events: line.events) == timeline)
      if state.branch.id != "main" {
        let changes = try reference([Change].self, "changes")
        precondition(line.changes(state.branch) == changes)
      }
    }

    // Production storage must never handle a task command itself.
    precondition((try? storage.run(raw, "branch", ["name": "支线"])) == nil)
    for text in ["高", "   ", "单行任务 后天 0：5 P3 // 第一行\n第二行", "低 2/29",
      "日期 2028/02/29 23:59 ！2", "明天 不是日期 中", "提醒 今天 24:00", "任务 3-9 9:08 明天"] {
      let parsed = try decode(EntryHint.self, legacy.run("parse"))
      precondition(EntryHint.parse(text, today: "2026-12-14") == parsed, "Entry mismatch: \(text)")
    }
    reject(.new, ["name": "暂时没有日期"], "请设置截止时间")
    reject(.new, ["name": "非法日期 2026-02-29"], "日期无效，请检查年月日")
    reject(.select, ["repo": "missing"], "所选主线或支线已不存在")
    reject(.saveColumn, ["name": "待处理", "icon": "flag"], "列表名称已存在")
    let original = state.space
    let baseline = try storage.run(raw, "repos")
    try apply(.select, ["repo": original.id, "branch": original.branches[1].id])
    try graphs()
    try apply(.theme, ["name": "dark"])
    try apply(.select, ["repo": original.id])
    let unchanged = try storage.run(raw, "repos")
    precondition(unchanged == baseline)
    try apply(.saveColumn, ["icon": "flag", "name": "待验收"])
    let custom = state.space.boardColumns.last!.id
    try apply(.moveColumn, ["id": custom, "target": 1])
    try apply(.saveColumn, ["id": custom, "icon": "eye", "name": "验收"])
    try apply(.branch, ["name": "跨线工作"])
    let branch = state.branch.id
    try apply(.new, ["name": "检查进度 明天 高 18:30 // 附件", "column": custom])
    let task = state.branch.tasks[0].id
    try apply(.select, ["repo": original.id])
    let assignees: [[String: Any]] = [["id": 123, "login": "member1"], ["id": 987, "login": "member2"]]
    let details: [String: Any] = ["id": task, "day": "2028-02-29", "due": 75, "name": "整理验收结果",
      "priority": 2, "notes": "补充", "tags": [["name": "评审", "color": "teal"]],
      "collaborators": assignees, "assignees": assignees]
    try apply(.edit, details)
    try apply(.schedule, ["id": task, "day": "", "due": 1439])
    try apply(.move, ["id": task, "status": 1])
    try apply(.newLine, ["space": original.id, "name": "目标主线"])
    let destination = state.space.id
    try apply(.moveBranch, ["repo": original.id, "id": branch, "target": destination])
    try apply(.select, ["repo": destination, "branch": branch])
    try graphs()
    reject(.completed, [:], "请确认如何处理未完成任务")
    try apply(.completed, ["all": true])
    try graphs()
    try apply(.renameLine, ["space": original.id, "repo": destination, "name": "交付"])
    try apply(.renameSpace, ["space": original.id, "name": "验证项目"])
    try apply(.select, ["repo": original.id])
    let parent = original.tasks[0].id
    try apply(.branch, ["name": "旧版快照", "parentTaskId": parent])
    let fork = state.branch.id
    try apply(.schedule, ["id": parent, "day": "2028-03-01", "due": 500])
    try apply(.select, ["repo": original.id])
    try apply(.schedule, ["id": parent, "day": "2028-03-02", "due": 600])
    try apply(.linkBranch, ["repo": original.id, "id": fork, "parentTaskId": original.tasks[1].id])
    try graphs()
    reject(.merge, ["choices": [:] as [String: String]], "请选择冲突版本")
    try apply(.merge, ["choices": [parent: "branch"]])
    try graphs()
    try apply(.select, ["repo": original.id, "branch": original.branches[1].id])
    try apply(.merge, ["choices": [:] as [String: String]])
    try graphs()
    try apply(.project, ["name": "并行排序"])
    let extra = state.space.id
    try apply(.new, ["name": "主线任务 今天"])
    try apply(.branch, ["name": "并行"])
    let parallel = state.branch.id
    try apply(.new, ["name": "并行任务 今天"])
    let parallelTask = state.branch.tasks[0].id
    try apply(.select, ["repo": extra])
    try apply(.new, ["name": "另一任务 今天", "column": 1])
    let moved = state.branch.tasks[0].id
    try apply(.move, ["id": moved, "status": 0, "before": parallelTask])
    try apply(.remove, ["id": parallelTask])
    try graphs()
    try apply(.deleted, ["id": parallel, "all": false])
    try apply(.deleteSpace, ["space": extra])
    try graphs()
    precondition(legacy.steps.isEmpty)
    print("Swift migration matched reference workspaces, edit clocks, history, legacy forks and graph layouts")
  }
}
