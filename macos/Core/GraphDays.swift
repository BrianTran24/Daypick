import Foundation

struct GraphNode: Identifiable {
  let item: Item
  let line: String
  let column: Int
  let displacement: CGFloat
  var id: String { line + "/" + item.id }
}

/// A display projection of the creation log. Changing a deadline moves only its
/// marker. Fork dates, archived snapshots and the persisted event order stay intact.
struct GraphLayout {
  let rows: [BranchLine]
  let dates: [Date?]
  let days: [Int]
  let main: Int
  var nodes = [String: [GraphNode]]()
  var forks = [Int: Int]()
  var statusCounts = [Int: Int]()
  var halfWidths = [CGFloat]()
  var hasDates: Bool { dates.last.flatMap { $0 } != nil }

  init(_ data: GraphData = GraphData()) {
    rows = data.rows
    main = rows.firstIndex { $0.index == 0 } ?? 0
    let calendar = Clock.calendar
    func creation(_ key: String) -> Date? {
      guard let ms = Int64(key) else { return nil }
      return calendar.startOfDay(for: Date(timeIntervalSince1970: Double(ms) / 1000))
    }
    var endpoints = [String: [Date?: [Item]]]()
    var known = Set<Date>()
    var needsUndated = false
    // Each slot key already includes any creation time recovered from old events.
    for key in data.dates {
      let start = creation(key)
      if let start { known.insert(start) }
      for row in rows {
        guard let items = row.slots[key] else { continue }
        for item in items {
          let deadline = item.day.isEmpty ? nil : Clock.format.date(from: item.day)
          // Legacy tasks with no recorded creation date remain together in the unlabelled group.
          let end = start.map { calendar.startOfDay(for: deadline ?? $0) }
          if let end { known.insert(end) } else { needsUndated = true }
          endpoints[row.id, default: [:]][end, default: []].append(item)
          statusCounts[item.status, default: 0] += 1
        }
      }
    }
    // Each distinct creation, fork or deadline day occupies one column.
    // Calendar offsets identify ticks across scrolling, not distances on the plot.
    let sorted = known.sorted()
    dates = (needsUndated ? [nil] : []) + sorted.map(Optional.some)
    let first = sorted.first
    days = dates.map { day in
      guard let first, let day else { return -1 }
      return calendar.dateComponents([.day], from: first, to: day).day ?? 0
    }
    halfWidths = Array(repeating: 0, count: dates.count)
    let positions = Dictionary(uniqueKeysWithValues: dates.enumerated().map { ($1, $0) })
    for (rowIndex, row) in rows.enumerated() {
      let groups = endpoints[row.id] ?? [:]
      let byColumn = groups.compactMap { date, tasks in positions[date].map { ($0, tasks) } }
        .sorted { $0.0 < $1.0 }
      for (column, tasks) in byColumn {
        // Stable ordering for equal deadlines follows the original creation order.
        let radius = CGFloat(tasks.count - 1) * 20
        halfWidths[column] = max(halfWidths[column], radius)
        let ordered = dates[column] == nil ? tasks : tasks.sorted { $0.due < $1.due }
        for (offset, item) in ordered.enumerated() {
          nodes[row.id, default: []].append(GraphNode(item: item, line: row.id, column: column,
            displacement: CGFloat(offset) * 40 - radius))
        }
      }
      if row.index != 0 {
        if let day = row.forkKey.flatMap(creation), let column = positions[day] {
          forks[rowIndex] = column
        } else if let first = nodes[row.id]?.first {
          forks[rowIndex] = first.column
        } else if row.completed || row.forkKey != nil {
          forks[rowIndex] = 0
        }
      }
    }
  }
}
