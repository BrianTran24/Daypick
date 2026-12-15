import Foundation

/// Independent before/after snapshots from the legacy parallel-branch tests.
/// Reuse the recorded clock and identifiers, including those used for new columns.
enum CommandReplayTests {
  static func run(_ root: URL) throws {
    let cases = try String(contentsOf: root.appendingPathComponent("commands.jsonl"), encoding: .utf8)
      .split(separator: "\n")
    precondition(cases.count == 215)
    let storage = WorkspaceStorage()
    let decoder = JSONDecoder()
    func decode<T: Decodable>(_ type: T.Type, _ value: OrderedJSON) throws -> T {
      try decoder.decode(type, from: Data(value.json.utf8))
    }
    func object(_ json: String) throws -> NSDictionary {
      try JSONSerialization.jsonObject(with: Data(json.utf8)) as! NSDictionary
    }
    var failures = 0
    for (index, row) in cases.enumerated() {
      let sample = try OrderedJSON(String(row))
      let command = sample["command"], expected = sample["expected"], raw = sample["state"].json
      let action = command["action"].text!
      let label = "Command \(index) (\(action))"
      func check(_ ok: Bool, _ why: String) {
        if !ok { print(label, why); failures += 1 }
      }
      do {
        let loaded = try storage.run(raw, "load")
        let state = try decoder.decode(Workspace.self, from: Data(loaded.utf8))
        let result: String
        switch action {
        case "load":
          result = loaded
        case "timeline":
          let line = state.space
          let graph = line.timeline(active: line.branches, archived: line.history, events: line.events)
          check(try graph == decode(GraphData.self, expected), "timeline changed")
          continue
        case "lineDetail", "branchDetail":
          check(try state.detail(overview: action == "lineDetail") == decode(BranchDetail.self, expected), "detail changed")
          continue
        default:
          let fields = try JSONSerialization.jsonObject(with: Data(command.json.utf8)) as! [String: Any]
          let author: ChangeAuthor
          if command["author"] == .missing {
            author = ChangeAuthor(github: nil, localName: "版本对照")
          } else {
            // The old command API surfaced an author-specific error for bad input.
            do { try WorkspaceValidation.author(command["author"]) }
            catch { throw Issue("更新人无效，请检查协作设置。") }
            author = try decode(ChangeAuthor.self, command["author"])
          }
          var ids = sample["ids"].rows.compactMap(\.text)[...]
          var mutation = LocalCommands(state, author: author, today: command["today"].text ?? "2026-12-14",
            now: Int64(sample["now"].integer!), makeID: {
              precondition(!ids.isEmpty, label + " generated an unexpected ID")
              return ids.removeFirst()
            })
          try mutation.run(LocalAction(rawValue: action)!, fields)
          result = try storage.commit(loaded, previous: state, commands: mutation)
        }
        check(sample["error"] == .missing, "accepted an invalid command")
        if expected != .missing {
          check(try object(result) == object(expected.json), "workspace changed")
        }
      } catch {
        check(sample["error"].text == error.localizedDescription, "unexpected error \(error.localizedDescription)")
      }
    }
    precondition(failures == 0, "Command replay differences: \(failures)")
    print("All 215 recorded commands, errors, author checks and branch views matched")
  }
}
