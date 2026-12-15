import Foundation

struct TaskTag: Codable, Hashable, Identifiable {
  let name, color: String
  var id: String { name.lowercased() }
  var fields: [String: String] { ["name": name, "color": color] }
}

struct Item: Codable, Identifiable, Equatable {
  let id: String
  private(set) var createdAt: Int64?
  var tags: [TaskTag]?
  var assignee: GitHubMember?
  private(set) var additionalAssignees: [GitHubMember]?
  var assignees: [GitHubMember] {
    get { assignee.map { [$0] + (additionalAssignees ?? []) } ?? [] }
    set {
      assignee = newValue.first
      additionalAssignees = newValue.count > 1 ? Array(newValue.dropFirst()) : nil
    }
  }
  var title, notes, day: String
  var due, priority, status: Int
  var rank: Double
  var date: Date { Clock.date(day.isEmpty ? Clock.today : day, due) }
  var deadline: Date? {
    get { day.isEmpty ? nil : date }
    set {
      day = newValue.map(Clock.key) ?? ""
      due = newValue.map(Clock.minutes) ?? 1439
    }
  }
  var selectedTags: [TaskTag] {
    get { tags ?? [] }
    set { tags = newValue.isEmpty ? nil : newValue }
  }
  var time: String { String(format: "%02d:%02d", due / 60, due % 60) }
  var stamp: String {
    day.isEmpty
      ? ""
      : (day == Clock.today ? "今天" : String(day.suffix(5)).replacingOccurrences(of: "-", with: "/"))
        + " " + time
  }
}
struct TaskDraft {
  let original: Item
  let item: Item

  // Dragging and reordering do not touch the fields edited in the inspector.
  func matches(_ task: Item) -> Bool {
    var base = original
    base.status = task.status
    base.rank = task.rank
    return base == task
  }
}

struct Branch: Codable, Identifiable {
  var base: [Item]?
  let id, name: String
  var tasks: [Item]
  // Keep the full legacy fork for merges. Only tasks created here belong in the detail pane.
  var ownTasks: [Item] {
    guard let base, !base.isEmpty else { return tasks }
    let inherited = Set(base.map(\.id))
    return tasks.filter { !inherited.contains($0.id) }
  }
  var parentTaskId: String?
  var parallel: Bool?
  var colorSlot: Int?
  var label: String { id == "main" ? "主线" : name }
}
// Keep task ownership out of the serialized workspace. A main-line selection
// includes its active branches, while a branch selection only includes itself.
struct TaskScope {
  private(set) var tasks = [Item]()
  private(set) var origins = [String: String]()
  private(set) var owners = [String: Selection]()
  private let columnOrder: [Int: Int]

  init(_ line: Space, selected: Branch) {
    columnOrder = Dictionary(uniqueKeysWithValues: line.boardColumns.enumerated().map { ($1.id, $0) })
    let overview = selected.id == "main"
    var seen = Set<String>()
    for branch in overview ? line.branches : [selected] {
      for task in branch.ownTasks where seen.insert(task.id).inserted {
        tasks.append(task)
        owners[task.id] = Selection(repoId: line.id, branchId: branch.id)
        if overview && branch.id != "main" { origins[task.id] = branch.name }
      }
    }
  }

  func boardItem(_ id: String?, filter: Int) -> Item? {
    var first: Item?
    for task in tasks where filter < 0 || task.priority == filter {
      if task.id == id { return task }
      if let current = first,
        (columnOrder[current.status] ?? 0, current.rank) <= (columnOrder[task.status] ?? 0, task.rank)
      { continue }
      first = task
    }
    return first
  }
}
struct Archive: Codable, Identifiable {
  let id, name: String
  var state: String?
  var colorSlot: Int?
  var tasks: [Item]?
  var count: Int?
}
// A repository is one main line. Old files have a single repository per story.
struct Space: Codable, Identifiable {
  var columns: [BoardColumn]?
  var columnOrder: [Int]?
  var columnOrderChangedAt: Int64?
  var nameChangedAt: Int64?
  var lineNameChangedAt: Int64?
  var boardColumns: [BoardColumn] {
    let lists = columns ?? BoardColumn.defaults
    guard let columnOrder else { return lists }
    var remaining = Dictionary(uniqueKeysWithValues: lists.map { ($0.id, $0) })
    let ordered = columnOrder.compactMap { remaining.removeValue(forKey: $0) }
    return ordered + lists.filter { remaining[$0.id] != nil }
  }
  var spaceId, lineName: String?
  var storyID: String { spaceId ?? id }
  var lineTitle: String { lineName ?? "默认主线" }
  let id: String
  var name: String
  var branches: [Branch]
  var history: [Archive]
  var events: [LogEntry]
  var tasks: [Item] { branches[0].tasks }
  var taskCount: Int { TaskScope(self, selected: branches[0]).tasks.count }
  var branchGroups: [String?: [Branch]] {
    let ids = Set(tasks.map(\.id))
    return Dictionary(grouping: branches.dropFirst()) { branch in
      guard let id = branch.parentTaskId, ids.contains(id) else { return nil }
      return id
    }
  }
  // Older workspaces use their unfiltered position until the next structural edit.
  func colorSlot(_ id: String) -> Int {
    if id == "main" { return 0 }
    if let i = branches.firstIndex(where: { $0.id == id }) { return branches[i].colorSlot ?? i }
    if let i = history.firstIndex(where: { $0.id == id }) {
      return history[i].colorSlot ?? (branches.count + i)
    }
    return 0
  }
  func name(_ id: String) -> String {
    if id == "main" { return lineTitle }
    return branches.first { $0.id == id }?.label ?? history.first { $0.id == id }?.name ?? "任务"
  }
}
struct Story: Identifiable {
  let id, name: String
  let lines: [Space]
  var taskCount: Int { lines.reduce(0) { $0 + $1.taskCount } }
}
struct Selection: Codable, Hashable { let repoId, branchId: String }
struct SyncInfo: Codable {
  var address, head, hash: String?
  var time: Double?
  // A new device must load the existing snapshot before it can publish its own.
  var needsPull: Bool?
  var incomingHead: String?
  var repository: GitHubRepository? { address.flatMap { try? GitHubRepository($0) } }
  var dictionary: [String: Any] {
    var result: [String: Any] = [:]
    result["address"] = address
    result["head"] = head
    result["hash"] = hash
    result["time"] = time
    result["needsPull"] = needsPull
    result["incomingHead"] = incomingHead
    return result
  }
}
struct Workspace: Decodable {
  var repos: [Space], selection: Selection
  var theme: String?
  let sync: SyncInfo?
  var tagOptions: [TaskTag] {
    var seen = Set<String>()
    return lines.flatMap(\.branches).flatMap(\.tasks).flatMap { $0.tags ?? [] }
      .filter { seen.insert($0.id).inserted }
  }
  var stories: [Story] {
    let groups = Dictionary(grouping: repos, by: \.storyID)
    var seen = Set<String>()
    return repos.compactMap { r in
      guard seen.insert(r.storyID).inserted else { return nil }
      return Story(id: r.storyID, name: r.name, lines: groups[r.storyID] ?? [r])
    }
  }
  var lines: [Space] {
    let id = space.storyID
    return repos.filter { $0.storyID == id }
  }
  var space: Space { repos.first { $0.id == selection.repoId } ?? repos[0] }
  var taskScope: TaskScope { TaskScope(space, selected: branch) }
  var branch: Branch { space.branches.first { $0.id == selection.branchId } ?? space.branches[0] }
}
struct BoardColumn: Codable, Identifiable, Equatable {
  let id: Int
  var name, icon: String
  var nameChangedAt, iconChangedAt: Int64?

  static let icons = [
    ("clock", "时钟"), ("chevron.forward.2", "前进"), ("checkmark", "对勾"), ("list.bullet", "列表"),
    ("tray", "收件箱"), ("flag", "旗帜"), ("star", "星标"), ("bookmark", "书签"),
    ("lightbulb", "灵感"), ("hammer", "工具"), ("magnifyingglass", "搜索"), ("eye", "查看"),
    ("pause", "暂停"), ("hourglass", "沙漏"), ("calendar", "日历"), ("paperplane", "发送"),
  ]

  static let defaults = [
    BoardColumn(id: 0, name: "待处理", icon: "clock"),
    BoardColumn(id: 1, name: "进行中", icon: "chevron.forward.2"),
    BoardColumn(id: 2, name: "已完成", icon: "checkmark"),
  ]
}
extension Array where Element == BoardColumn {
  func column(_ id: Int) -> BoardColumn {
    first { $0.id == id } ?? BoardColumn.defaults[0]
  }
}

// Index by the stored value. Only the display order runs from low to high.
let priorities = ["高", "中", "低"]
let priorityOrder = Array(priorities.indices.reversed())

struct GitHubMember: Codable, Equatable, Identifiable, Sendable {
  let id: Int64
  let login: String
  var label: String { "@" + login }
  var fields: [String: Any] { ["id": id, "login": login] }
  var valid: Bool {
    id > 0 && id <= 9_007_199_254_740_991 &&
      login.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9_-]{0,99}$"#, options: .regularExpression) != nil
  }
}

struct ChangeAuthor: Codable, Equatable {
  let github: GitHubMember?
  let localName: String?
  var label: String { github?.label ?? localName.map { $0 + " · 本地" } ?? "未记录" }
}

extension String { var clean: String { trimmingCharacters(in: .whitespacesAndNewlines) } }
