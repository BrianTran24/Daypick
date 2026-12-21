import Foundation

/// The raw values are saved in UserDefaults by earlier versions, so they stay as they were.
enum HeatmapDimension: String, CaseIterable {
  case assignee = "执行人"
  case priority = "优先级"
  case status = "状态"

  var title: String {
    switch self {
    case .assignee: L("Assignee")
    case .priority: L("Priority")
    case .status: L("Status")
    }
  }
}

struct HeatmapGroup: Identifiable {
  enum ID: Hashable {
    case assignee(Int64?)
    case priority(Int)
    case status(Int)
  }
  let id: ID
  let tasks: [Item]
}

struct HeatmapTasks {
  let year: String
  let selectedDay: String?
  let counts: [String: Int]
  let items: [Item]
  let deadlineCount: Int
  private let tasksPerLevel: Int

  func heatLevel(for count: Int) -> Int {
    guard count > 0 else { return 0 }
    return min(4, (count - 1) / tasksPerLevel + 1)
  }

  init(_ tasks: [Item], yearOf date: Date, filter: Int, selectedDay: String?) {
    let first = Clock.first(date, .year)
    let nextYear = Clock.add(first, 1, .year)
    let yearStart = Clock.key(first)
    let yearEnd = Clock.key(Clock.add(nextYear, -1))
    // Use the displayed task scope for every cell, independent of day selection and filters.
    tasksPerLevel = max(2, Set(tasks.flatMap { $0.assignees.map(\.id) }).count)
    var starts = [String: Int]()
    var ends = [String: Int]()
    var items = [Item]()
    var deadlineCount = 0
    for task in tasks where filter < 0 || task.priority == filter {
      guard !task.day.isEmpty else {
        if selectedDay == nil || selectedDay == "" { items.append(task) }
        continue
      }
      guard task.day >= yearStart else { continue }
      let created = task.createdAt.map { Date(timeIntervalSince1970: Double($0) / 1000) }
      let start = created.map { Clock.key(min($0, task.date)) } ?? task.day
      guard start <= yearEnd else { continue }
      let days = max(start, yearStart)...min(task.day, yearEnd)
      starts[days.lowerBound, default: 0] += 1
      ends[days.upperBound, default: 0] += 1
      if task.day <= yearEnd { deadlineCount += 1 }
      if selectedDay.map(days.contains) ?? true { items.append(task) }
    }
    var counts = [String: Int]()
    var active = 0
    var day = first
    while day < nextYear {
      let key = Clock.key(day)
      active += starts[key, default: 0]
      if active > 0 { counts[key] = active }
      active -= ends[key, default: 0]
      day = Clock.add(day, 1)
    }
    self.year = String(yearStart.prefix(4))
    self.selectedDay = selectedDay
    self.deadlineCount = deadlineCount
    self.counts = counts
    self.items = items.sorted {
      if $0.day.isEmpty != $1.day.isEmpty { return $1.day.isEmpty }
      return ($0.day, $0.due) < ($1.day, $1.due)
    }
  }

  func sections(by dimension: HeatmapDimension, columns: [BoardColumn]) -> [HeatmapGroup] {
    switch dimension {
    case .assignee:
      var people = [Int64: GitHubMember]()
      var groups = [Int64: [Item]]()
      var unassigned = [Item]()
      for item in items {
        let members = item.assignees
        if members.isEmpty { unassigned.append(item) }
        for member in members {
          people[member.id] = member
          groups[member.id, default: []].append(item)
        }
      }
      let sorted = people.values.sorted {
        ($0.login.lowercased(), $0.id) < ($1.login.lowercased(), $1.id)
      }
      var sections = sorted.map { HeatmapGroup(id: .assignee($0.id), tasks: groups[$0.id] ?? []) }
      if !unassigned.isEmpty { sections.append(HeatmapGroup(id: .assignee(nil), tasks: unassigned)) }
      return sections
    case .priority:
      let groups = Dictionary(grouping: items, by: \.priority)
      return priorityOrder.compactMap { level in
        groups[level].map { HeatmapGroup(id: .priority(level), tasks: $0) }
      }
    case .status:
      let groups = Dictionary(grouping: items, by: \.status)
      return columns.compactMap { column in
        groups[column.id].map { HeatmapGroup(id: .status(column.id), tasks: $0) }
      }
    }
  }
}
