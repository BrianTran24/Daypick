import Foundation

struct LogEntry: Codable, Equatable, Identifiable {
  let id: String
  var title: String
  let branch, kind: String
  var source: String?
  var task: Item?
  var author: ChangeAuthor?
  var count: Int?

  /// Activity kinds are saved in workspaces as Chinese verbs: 新增 Added, 编辑 Edited, 删除 Deleted,
  /// 调整顺序 Reordered, 移至<list> Moved to <list>. Display text comes from Localizable.strings.
  func displayKind(_ columns: [BoardColumn]) -> String {
    guard kind.hasPrefix("移至") else { return L(kind) }
    let destination = String(kind.dropFirst(2))
    let column = columns.first { $0.id == task?.status && $0.name == destination }
    return L("Moved to %1$@", column?.displayName ?? destination)
  }

  var displayTitle: String {
    guard task == nil, let start = title.firstIndex(of: "「"),
      let end = title.lastIndex(of: "」"), start < end else { return title }
    let name = String(title[title.index(after: start)..<end])
    switch kind {
    case "root": return title.hasPrefix("创建主线") ? L("Created main line “%1$@”", name) : L("Created story “%1$@”", name)
    case "fork": return L("Created branch “%1$@”", name)
    case "merge": return L("Merged “%1$@” into the main line", name)
    case "completed": return L("Completed branch “%1$@”", name)
    case "deleted": return L("Deleted branch “%1$@”", name)
    default: return title
    }
  }

  // Translate generated labels only. A task title belongs to the user.
  // The prefixes below are legacy stored titles: 创建事务/创建空间 "Created workspace", 创建故事 "Created story",
  // 创建支线 "Created branch", 合并/完成/删除分支 "Merged/Completed/Deleted branch", 到主线 "into the main line".
  var displayed: Self {
    guard task == nil else { return self }
    var entry = self
    func prefix(_ old: String, _ new: String) {
      if entry.title.hasPrefix(old) { entry.title = new + entry.title.dropFirst(old.count) }
    }
    if kind == "root" { prefix("创建事务", "创建空间") }
    if kind == "fork" { prefix("从主线创建", "从任务创建分支") }
    prefix("创建空间", "创建故事")
    prefix("从任务创建分支", "创建支线")
    for verb in ["合并", "完成", "删除"] { prefix(verb + "分支", verb + "支线") }
    if entry.title.hasSuffix("到空间任务") { entry.title = entry.title.dropLast(5) + "到主线" }
    return entry
  }
}

struct BranchLine: Codable, Equatable, Identifiable {
  let id, name: String
  let merged, completed: Bool
  let forkKey: String?
  let index, colorSlot: Int
  let slots: [String: [Item]]
  var rejoinsMain: Bool { completed || merged }
}
struct GraphData: Codable, Equatable {
  var dates = [String]()
  var rows = [BranchLine]()
}
struct BranchDetail: Codable, Equatable {
  let timeline: GraphData
  let events: [LogEntry]
}

extension Workspace {
  func detail(overview: Bool) -> BranchDetail {
    let line = space
    let active = overview ? line.branches : [branch]
    var archived = overview ? line.history.filter { $0.state == "completed" } : []
    var inherited = [String: Set<String>]()
    for b in active { inherited[b.id] = Set((b.base ?? []).map(\.id)) }
    if !archived.isEmpty {
      // A closed legacy fork can contain copies from another main line in the same story.
      var main = Set<String>()
      for other in lines {
        main.formUnion(other.tasks.map(\.id))
        for event in other.events where event.branch == "main" {
          if let id = event.task?.id { main.insert(id) }
        }
      }
      for i in archived.indices {
        inherited[archived[i].id] = main
        archived[i].tasks?.removeAll { main.contains($0.id) }
      }
    }
    let selected = active[0].id
    let events = line.events.filter { event in
      guard overview || event.branch == selected else { return false }
      guard let task = event.task else { return true }
      return inherited[event.branch]?.contains(task.id) != true
    }
    let graph = line.timeline(active: active, archived: archived, events: events.filter { inherited[$0.branch] != nil })
    return BranchDetail(timeline: graph, events: events.reversed().map(\.displayed))
  }
}

extension Space {
  private struct Track {
    let id, name: String
    let tasks: [Item]
    let fallback: String?
    let merged, completed: Bool
  }

  func timeline(active: [Branch], archived: [Archive], events: [LogEntry]) -> GraphData {
    var forks = [String: Int](), added = [String: Int]()
    var created = [String: Int64](), first = [String: String]()
    var snapshots = [String: [String: Item]]()
    for entry in events {
      if entry.kind == "fork" { forks[entry.branch] = forks.count }
      guard let task = entry.task else { continue }
      if added[task.id] == nil { added[task.id] = added.count }
      if created[task.id] == nil { created[task.id] = task.createdAt }
      if entry.branch == "main" { continue }
      if first[entry.branch] == nil { first[entry.branch] = task.id }
      snapshots[entry.branch, default: [:]][task.id] = entry.kind == "删除" ? nil : task
    }
    var tracks = active.map { b in
      Track(id: b.id, name: b.id == "main" ? displayLineTitle : b.name, tasks: b.tasks,
        fallback: b.id == "main" ? nil : b.ownTasks.first?.id, merged: false, completed: false)
    }
    tracks += archived.filter { $0.state != "deleted" }.map { b in
      Track(id: b.id, name: b.name, tasks: b.tasks ?? [], fallback: b.tasks?.first?.id,
        merged: b.state == nil, completed: b.state == "completed")
    }
    // Fork order controls the lane even after completion. Rank only affects the board.
    tracks[1...].sort { (forks[$0.id] ?? .max) < (forks[$1.id] ?? .max) }
    for track in tracks {
      for item in track.tasks where created[item.id] == nil { created[item.id] = item.createdAt }
    }
    func key(_ id: String) -> String { created[id].map(String.init) ?? "unknown" }
    var dates = Set<String>()
    var rows = [BranchLine]()
    for (index, track) in tracks.enumerated() {
      let items = track.id == "main" || track.completed
        ? track.tasks : Array(snapshots[track.id, default: [:]].values)
      let slots = Dictionary(grouping: items, by: { key($0.id) }).mapValues {
        $0.sorted { (added[$0.id] ?? .max) < (added[$1.id] ?? .max) }
      }
      dates.formUnion(slots.keys)
      let forkKey = (first[track.id] ?? track.fallback).map(key)
      if index > 0, let forkKey { dates.insert(forkKey) }
      rows.append(BranchLine(id: track.id, name: track.name, merged: track.merged,
        completed: track.completed, forkKey: forkKey, index: index, colorSlot: colorSlot(track.id), slots: slots))
    }
    func position(_ i: Int) -> Int { i.isMultiple(of: 2) ? i / 2 : -(i + 1) / 2 }
    rows.sort { position($0.index) < position($1.index) }
    return GraphData(dates: dates.sorted { (Int64($0) ?? .min) < (Int64($1) ?? .min) }, rows: rows)
  }
}
