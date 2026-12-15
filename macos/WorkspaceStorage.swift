import Foundation
import JavaScriptCore

/// Immutable log entries, fork bases and closed snapshots stay in their original
/// representation. Moving a branch is the only operation that reorders old events.
private struct WorkspaceWrite: Encodable {
  struct Update: Encodable {
    var line: Space
    var eventOrder: [String]?
    var reuseTasks = [String]()
  }

  let selection: Selection
  let theme: String?
  let order: [String]
  let updates: [Update]
  let movedBranch: Selection?
  let integratedFrom: [String: String]
  let now: Int64

  init(previous: Workspace, commands: LocalCommands) {
    let next = commands.state
    selection = next.selection
    theme = next.theme
    order = next.repos.map(\.id)
    now = commands.now
    movedBranch = commands.movedBranch
    integratedFrom = commands.integratedFrom
    updates = next.repos.filter { commands.touched.contains($0.id) }.map { line in
      var update = Update(line: line)
      guard let old = previous.repos.first(where: { $0.id == line.id }) else { return update }
      if commands.movedBranch == nil {
        update.line.events = Array(line.events.dropFirst(old.events.count))
      } else {
        update.eventOrder = line.events.map(\.id)
        update.line.events = []
      }
      let active = Dictionary(uniqueKeysWithValues: old.branches.map { ($0.id, $0) })
      let closed = Set(old.history.map(\.id))
      for (i, branch) in line.branches.enumerated() {
        guard let previous = active[branch.id] else { continue }
        update.line.branches[i].base = nil
        if previous.tasks == branch.tasks {
          update.reuseTasks.append(branch.id)
          update.line.branches[i].tasks = []
        }
      }
      for i in line.history.indices where closed.contains(line.history[i].id) {
        update.line.history[i].tasks = nil
      }
      return update
    }
  }
}

final class WorkspaceStorage {
  private let context = JSContext()!
  init(_ source: URL) throws {
    let uuid: @convention(block) () -> String = { UUID().uuidString.lowercased() }
    context.setObject(uuid, forKeyedSubscript: "uuid" as NSString)
    context.evaluateScript("const crypto = {randomUUID: uuid};")
    context.evaluateScript(try String(contentsOf: source, encoding: .utf8))
    if let e = context.exception { throw Issue(e.toString()) }
  }
  func run(_ json: String, _ action: String, _ fields: [String: Any] = [:]) throws -> String {
    var args = fields
    args["action"] = action
    args["today"] = Clock.today
    let request = String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)
    return try invoke("run", json, request)
  }

  func commit(_ json: String, previous: Workspace, commands: LocalCommands) throws -> String {
    let patch = WorkspaceWrite(previous: previous, commands: commands)
    return try invoke("commit", json, String(decoding: JSONEncoder().encode(patch), as: UTF8.self))
  }

  private func invoke(_ method: String, _ json: String, _ request: String) throws -> String {
    context.exception = nil
    let result = context.objectForKeyedSubscript("Domain").invokeMethod(
      method, withArguments: [json, request])
    if let e = context.exception { throw Issue(e.toString()) }
    guard let value = result?.toString(), value != "undefined" else { throw Issue("工作区操作失败") }
    return value
  }
}
