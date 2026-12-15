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
    let monday = Clock.add(date, -((Clock.calendar.component(.weekday, from: date) + 5) % 7))
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    func item(_ title: String, _ day: Int, _ hour: Int, _ priority: Int = 1,
      status: Int = 0, rank: Double = 0, notes: String = "") -> Item {
      Item(id: id(), createdAt: now, title: L(title), notes: notes.isEmpty ? "" : L(notes),
        day: Clock.key(Clock.add(monday, day)), due: hour * 60, priority: priority, status: status, rank: rank)
    }
    var studio = blank(L("设计工作室"), tasks: [
      item("梳理版本需求", 0, 10, status: 2, rank: 1),
      item("整理用户访谈", 0, 11, 0, status: 2),
      item("首页改版评审", 0, 15, 0, status: 1, notes: "对比两版布局，确认首屏信息层级"),
      item("设计交接", 2, 17, rank: 2),
    ])
    func record(_ task: Item, on index: Int = 0, kind: String = "新增") {
      let branch = studio.branches[index].id
      studio.branches[index].tasks.removeAll { $0.id == task.id }
      studio.branches[index].tasks.insert(task, at: 0)
      studio.events.append(LogEntry(id: id(), title: task.title, branch: branch, kind: kind, task: task))
    }
    func fork(_ name: String) {
      let branch = Branch(base: [], id: id(), name: L(name), tasks: [], parallel: true, colorSlot: studio.branches.count)
      studio.branches.append(branch)
      studio.events.append(LogEntry(id: id(), title: "创建支线「" + branch.name + "」", branch: branch.id, kind: "fork"))
    }
    var motion = item("编写交互动效规范", 2, 16, rank: 1)
    record(motion)
    motion.status = 1
    record(motion, kind: "移至进行中")
    fork("首页探索")
    record(item("对比两版首屏", 3, 14, 0), on: 1)
    record(item("确认印刷样张", 1, 16, rank: 1))
    fork("品牌升级")
    record(item("制作品牌色板", 3, 10), on: 2)
    record(item("收集试用反馈", 4, 15, rank: -1), on: 1)
    record(item("更新组件库", 1, 11, 0, notes: "补全表单组件的深色样式"))
    record(item("导出品牌图标", 4, 17, 2, rank: -1), on: 2)
    record(item("写周报", 4, 18, 2, rank: -1))
    let travel = blank(L("旅行计划"), tasks: [
      item("比较往返车票", 5, 16), item("预订民宿", 6, 14, 0, rank: 1),
    ])
    return [studio, travel]
  }
}
