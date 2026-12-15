import Foundation

enum HeatmapDimension: String, CaseIterable {
  case assignee = "执行人"
  case priority = "优先级"
  case status = "状态"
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

/// Count each deadline once before expanding tasks shared by several people.
struct HeatmapTasks {
  let year: String
  let selectedDay: String?
  let counts: [String: Int]
  let items: [Item]
  var deadlineCount: Int { counts.values.reduce(0, +) }

  init(_ tasks: [Item], yearOf date: Date, filter: Int, selectedDay: String?) {
    let year = String(Clock.key(date).prefix(4))
    var counts = [String: Int]()
    var items = [Item]()
    for task in tasks where filter < 0 || task.priority == filter {
      if !task.day.isEmpty {
        guard task.day.hasPrefix(year) else { continue }
        counts[task.day, default: 0] += 1
      }
      if selectedDay == nil || selectedDay == task.day { items.append(task) }
    }
    self.year = year
    self.selectedDay = selectedDay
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
