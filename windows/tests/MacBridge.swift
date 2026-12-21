import Foundation

// Compiled only by the isolated interoperability test. No account or Keychain calls.
@main struct MacBridge {
  static func main() throws {
    let temp = URL(fileURLWithPath: CommandLine.arguments[1])
    guard let password = ProcessInfo.processInfo.environment["DAYPICK_TEST_PASSPHRASE"] else {
      fatalError("Missing test key")
    }
    let git = try GitStore(folder: temp.appendingPathComponent("mac-cache"),
      remote: temp.appendingPathComponent("remote.git").path)
    guard let head = try git.remoteHead() else { fatalError("Missing branch") }
    let catalog = try RepositoryCatalog(git: git, head: head, password: password)
    let id = catalog.directory.stories[0].id
    let rows = try catalog.content([id], git: git, password: password)
    _ = try JSONDecoder().decode([Space].self, from: Data(rows.json.utf8))
    var lines = rows.rows
    precondition(lines[0]["branches"].rows.count == 2 && catalog.directory.displayNames["72"] == "Rain")
    var branches = lines[0]["branches"].rows
    var tasks = branches[0]["tasks"].rows
    precondition(tasks[0]["title"].text == "From Windows")
    precondition(lines.count == 2 && lines[1]["lineName"].text == "Review line")
    precondition(tasks[0]["assignee"]["id"].integer == 72)
    precondition(tasks[0]["additionalAssignees"].rows.first?["id"].integer == 73)
    if CommandLine.arguments[2] == "verify" {
      precondition(tasks[0]["notes"].text == "Updated on Mac" && tasks[0]["priority"].integer == 0)
      print("Mac verified Windows merge and directory")
      return
    }
    let previous = branches[0]
    tasks[0]["notes"] = .string("Updated on Mac")
    branches[0]["tasks"] = .array(tasks)
    WorkspaceMerge.stamp(&branches[0], previous: previous, now: 1800000000000)
    lines[0]["branches"] = .array(branches)
    let (next, _) = try catalog.stage(lines, changing: [id], git: git, password: password, signature:nil)
    try git.publish(next,base:head)
    print("Mac published new notes to isolated Git")
  }
}
