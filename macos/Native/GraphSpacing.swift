import Foundation

/// Shared coordinates for the time axis, task buttons, hover cards and track paths.
struct GraphSpacing {
  struct Turn {
    let fork: Int
    let merge: Int?
  }

  let lane: CGFloat
  let width: CGFloat
  let centers: [CGFloat]
  let runs: [Int: CGFloat]
  let turns: [Int: Turn]
  static let clearance: CGFloat = 18

  init(viewport: CGSize, layout: GraphLayout) {
    var turns = [Int: Turn]()
    for (i, start) in layout.forks {
      let row = layout.rows[i]
      let last = max(start, layout.nodes[row.id]?.last?.column ?? start)
      turns[i] = Turn(fork: start, merge: row.rejoinsMain ? last : nil)
    }
    self.init(viewport: viewport, columns: layout.dates.count, rows: layout.rows.count,
      main: layout.main, turns: turns, layout: layout)
  }

  init(viewport: CGSize, columns: Int, rows: Int, main: Int, turns: [Int: Turn], layout: GraphLayout? = nil) {
    self.turns = turns
    let lane = min(112, max(76, viewport.height / CGFloat(max(1, rows))))
    self.lane = lane
    // A completed empty branch needs room to turn even without a dated task.
    let count = max(1, columns)
    let radii = columns > 0 ? layout?.halfWidths ?? Array(repeating: 0, count: count) : [0]
    // Gaps measure the space between the outermost icons of neighbouring columns.
    // Empty calendar days contribute no width. Widen only crowded columns and turns.
    let pitch: CGFloat = 88
    var gaps = Array(repeating: pitch, count: count + 1)
    gaps[0] = max(24, 42 - radii[0])
    gaps[count] = max(24, 42 - radii[count - 1])
    for i in 1..<count {
      gaps[i] = max(40, pitch - radii[i - 1] - radii[i])
    }
    var runs = [Int: CGFloat]()
    for (row, turn) in turns {
      let rise = CGFloat(abs(row - main)) * lane
      let run = max(116, 1.4 * rise)
      runs[row] = run
      let room = run + 2 * Self.clearance
      let first = layout.flatMap { $0.nodes[$0.rows[row].id]?.first?.column } ?? turn.fork
      if first == turn.fork {
        gaps[first] = max(gaps[first], room)
      } else {
        // The turn starts at the fork. Credit any intervening columns, even for
        // backdated deadlines, before reserving space beside the first marker.
        let gap = first > turn.fork ? first : first + 1
        let intervening = abs(first - turn.fork) - 1
        gaps[gap] = max(gaps[gap], room - CGFloat(intervening) * pitch)
      }
      // A fork and a return in the same gap can share its space.
      if let merge = turn.merge { gaps[merge + 1] = max(gaps[merge + 1], room) }
    }
    self.runs = runs
    // Centre a short timeline without stretching the distance between its dates.
    let minimum = gaps.reduce(0, +) + radii.reduce(0, +) * 2
    width = max(viewport.width, minimum)
    var x = (width - minimum) / 2
    var centers = [CGFloat]()
    for i in 0..<count {
      x += gaps[i] + radii[i]
      centers.append(x)
      x += radii[i]
    }
    self.centers = centers
  }

  func x(_ node: GraphNode) -> CGFloat { centers[node.column] + node.displacement }

  struct BranchPath {
    let origin, join: CGFloat
    let returnStart, returnEnd: CGFloat?
  }

  func path(row i: Int, layout: GraphLayout) -> BranchPath? {
    guard let turn = turns[i], let run = runs[i] else { return nil }
    let nodes = layout.nodes[layout.rows[i].id] ?? []
    let anchor = centers[turn.fork]
    let first = nodes.first.map(x) ?? anchor
    let origin: CGFloat, join: CGFloat
    if let column = nodes.first?.column, column != turn.fork {
      origin = anchor
      // Imported or backdated deadlines may precede the recorded fork.
      join = first > anchor ? min(anchor + run, first - Self.clearance)
        : max(anchor - run, first + Self.clearance)
    } else {
      join = first - Self.clearance
      origin = max(6, join - run)
    }
    let after = turn.merge.map { max(centers[$0], nodes.last.map(x) ?? anchor) + Self.clearance }
    return BranchPath(origin: origin, join: join, returnStart: after,
      returnEnd: after.map { min(width - 6, $0 + run) })
  }

  func undatedTicks(_ layout: GraphLayout, offset: CGFloat, width: CGFloat) -> [CGFloat] {
    guard layout.days.first == -1 else { return [] }
    let points = Set(layout.nodes.values.joined().filter { $0.column == 0 }.map(x)).sorted()
    var axis = GraphTimeAxis()
    axis.append(key: "unknown", columns: points.indices)
    return axis.undatedTicks(centers: points, offset: offset, width: width)
  }

  func dayTicks(_ layout: GraphLayout, offset: CGFloat, width: CGFloat, now: Date = Date()) -> [GraphTimeAxis.Tick] {
    guard layout.hasDates, width > 0 else { return [] }
    var axis = GraphTimeAxis()
    for i in layout.dates.indices {
      let x = centers[i] + offset
      if x > width { break }
      guard x >= 0, let date = layout.dates[i] else { continue }
      let previous = i > 0 ? layout.dates[i - 1] : nil
      let startsYear = previous.map { !Clock.calendar.isDate($0, equalTo: date, toGranularity: .year) } ?? false
      axis.appendDay(date, column: i, day: layout.days[i], startsYear: startsYear)
    }
    return axis.ticks(centers: centers, offset: offset, width: width, now: now)
  }

  func y(_ row: Int) -> CGFloat { (CGFloat(row) + 0.5) * lane }
}

/// Formats both event timestamps and calendar ticks for the visible viewport.
/// Only visible columns participate in grouping so the date survives scrolling.
struct GraphTimeAxis {
  private struct Stamp {
    let column: Int
    let date: Date
    let day: Date
    let time: String
    var dayIndex: Int?
    var startsYear = false
  }

  struct Tick: Identifiable {
    let id: Int
    let x: CGFloat
    let date: Date
    let day: String?
    let time: String?
    let today: Bool
  }

  private var stamps = [Stamp]()
  private var undated = 0..<0
  var isEmpty: Bool { stamps.isEmpty }

  mutating func appendDay(_ date: Date, column: Int, day: Int, startsYear: Bool) {
    stamps.append(Stamp(column: column, date: date, day: date, time: "", dayIndex: day, startsYear: startsYear))
  }

  mutating func append(key: String, columns: Range<Int>) {
    if key == "unknown" {
      undated = columns
      return
    }
    guard let ms = Double(key), ms.isFinite else { return }
    let date = Date(timeIntervalSince1970: ms / 1000)
    let day = Clock.calendar.startOfDay(for: date)
    let minutes = Clock.minutes(date)
    let time = String(format: "%02d:%02d", minutes / 60, minutes % 60)
    for column in columns {
      stamps.append(Stamp(column: column, date: date, day: day, time: time))
    }
  }

  func undatedTicks(centers: [CGFloat], offset: CGFloat, width: CGFloat) -> [CGFloat] {
    undated.compactMap { column in
      let x = centers[column] + offset
      return x >= 0 && x <= width ? x : nil
    }
  }

  func ticks(centers: [CGFloat], offset: CGFloat, width: CGFloat, now: Date = Date()) -> [Tick] {
    let calendar = Clock.calendar
    let today = calendar.startOfDay(for: now)
    let year = calendar.component(.year, from: today)
    var previous: Stamp?
    var result = [Tick]()
    for stamp in stamps {
      let x = centers[stamp.column] + offset
      if x < 0 { continue }
      if x > width { break }
      let fits = x >= 14 && x <= width - 14
      let startsDay = previous?.day != stamp.day
      let isToday = stamp.day == today
      if let index = stamp.dayIndex {
        let parts = calendar.dateComponents([.year, .month, .day], from: stamp.day)
        let month = parts.month ?? 1, day = parts.day ?? 1
        let newYear = month == 1 && day == 1
        let showYear = stamp.startsYear || newYear || (index == 0 && parts.year != year)
        let title = showYear ? "\(parts.year ?? year).\(month).\(day)" : "\(month).\(day)"
        result.append(Tick(id: index, x: x, date: stamp.date,
          day: fits ? title : nil, time: nil, today: isToday))
        continue
      }
      var title: String?
      if fits && startsDay {
        let stampYear = calendar.component(.year, from: stamp.day)
        let month = calendar.component(.month, from: stamp.day)
        let day = calendar.component(.day, from: stamp.day)
        if isToday {
          title = L("Today")
        } else if stampYear == year {
          title = L("%1$@/%2$@", month, day)
        } else {
          title = "\(stampYear)/\(month)/\(day)"
        }
      }
      let showTime = fits && (startsDay || previous?.time != stamp.time)
      result.append(Tick(id: stamp.column, x: x, date: stamp.date, day: title,
        time: showTime ? stamp.time : nil, today: isToday))
      if fits { previous = stamp }
    }
    return result
  }
}
