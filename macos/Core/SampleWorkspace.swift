import Foundation

/// Sample titles are translated once, only when creating a workspace.
enum SampleWorkspace {
  static func blank(_ name: String, tasks: [Item] = []) -> Space {
    let main = Branch(id: "main", name: "任务", tasks: tasks)
    let root = LogEntry(id: id(), title: "创建空间「" + name + "」", branch: "main", kind: "root")
    let entries = tasks.map { LogEntry(id: id(), title: $0.title, branch: "main", kind: "新增", task: $0) }
    return Space(id: id(), name: name, branches: [main], history: [], events: [root] + entries)
  }

  private static func id() -> String { UUID().uuidString.lowercased() }

  static func make(today: String = Clock.today) -> [Space] {
    let date = Clock.date(today, 720)
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    let practice = TaskTag(name: L("练习"), color: "teal")
    let teamwork = TaskTag(name: L("协作"), color: "blue")
    func card(_ title: String, _ notes: String, day: Int = 0, status: Int = 0,
      rank: Double = 0, tag: TaskTag? = nil) -> Item {
      Item(id: id(), createdAt: now, tags: tag.map { [$0] }, title: title, notes: notes,
        day: Clock.key(Clock.add(date, day)), due: 1439, priority: 1, status: status, rank: rank)
    }
    var story = blank(L("快速上手"), tasks: [
      card(L("把这张卡片拖到「进行中」"), L("试着在看板上拖动卡片。完成后，把它移到「已完成」。"), tag: practice),
      card(L("给任务换个标签"), L("点开卡片，在详情里选择标签。也可以新建标签，挑一个喜欢的颜色。"),
        day: 1, rank: 1, tag: practice),
      card(L("看看「加入协作」支线"), L("在左侧栏选择支线，只看它的任务。选回主线，就能看到所有进行中的支线。"),
        status: 1, tag: teamwork),
      card(L("打开 Daypick 看板"), L("点任意一列的「＋」，创建自己的第一张卡片。"), status: 2),
    ])
    let invite = card(L("从邀请加入故事"), L("点右上角头像登录 GitHub，在「收到的邀请」里接受邀请。输入邀请人提供的加密口令，勾选要加入的故事。只在本机使用时可跳过。"),
      day: 2, tag: teamwork)
    let branch = Branch(base: [], id: id(), name: L("加入协作"), tasks: [invite], parallel: true, colorSlot: 1)
    story.branches.append(branch)
    story.events.append(LogEntry(id: id(), title: "创建支线「" + branch.name + "」", branch: branch.id, kind: "fork"))
    story.events.append(LogEntry(id: id(), title: invite.title, branch: branch.id, kind: "新增", task: invite))
    return [story]
  }
}
