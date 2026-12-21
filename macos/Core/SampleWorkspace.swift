import Foundation

/// Sample titles are translated once, only when creating a workspace.
enum SampleWorkspace {
  static func blank(_ name: String, tasks: [Item] = []) -> Space {
    // "任务" is the stored name of the main branch (Tasks).
    let main = Branch(id: "main", name: "任务", tasks: tasks)
    let root = LogEntry(id: id(), title: "创建空间「" + name + "」", branch: "main", kind: "root")
    let entries = tasks.map { LogEntry(id: id(), title: $0.title, branch: "main", kind: "新增", task: $0) }
    return Space(id: id(), name: name, branches: [main], history: [], events: [root] + entries)
  }

  private static func id() -> String { UUID().uuidString.lowercased() }

  static func make(today: String = Clock.today) -> [Space] {
    let date = Clock.date(today, 720)
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    let practice = TaskTag(name: L("Practice"), color: "teal")
    let teamwork = TaskTag(name: L("Teamwork"), color: "blue")
    func card(_ title: String, _ notes: String, day: Int = 0, status: Int = 0,
      rank: Double = 0, tag: TaskTag? = nil) -> Item {
      Item(id: id(), createdAt: now, tags: tag.map { [$0] }, title: title, notes: notes,
        day: Clock.key(Clock.add(date, day)), due: 1439, priority: 1, status: status, rank: rank)
    }
    var story = blank(L("Quick Start"), tasks: [
      card(L("Drag this card to In Progress"), L("Try dragging a card across the board. When you finish, move it to Done."), tag: practice),
      card(L("Change a task’s tag"), L("Open the card and choose a tag in the details pane. You can also create a tag and pick a color."),
        day: 1, rank: 1, tag: practice),
      card(L("Explore the Join a Team branch"), L("Select a branch in the sidebar to see just its tasks. Select the main line again to see all active branches."),
        status: 1, tag: teamwork),
      card(L("Open the Daypick board"), L("Click + in any column to create your first card."), status: 2),
    ])
    let invite = card(L("Join a story by invitation"), L("Click the avatar at the top right to sign in to GitHub. Accept an invitation under Received Invitations, enter the encryption passphrase from your host and select the stories to join. Skip this step to work locally."),
      day: 2, tag: teamwork)
    let branch = Branch(base: [], id: id(), name: L("Join a Team"), tasks: [invite], parallel: true, colorSlot: 1)
    story.branches.append(branch)
    story.events.append(LogEntry(id: id(), title: "创建支线「" + branch.name + "」", branch: branch.id, kind: "fork"))
    story.events.append(LogEntry(id: id(), title: invite.title, branch: branch.id, kind: "新增", task: invite))
    return [story]
  }
}
