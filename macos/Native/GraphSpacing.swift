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
  private var dayStep: CGFloat = 0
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
    var gaps = Array(repeating: CGFloat(76), count: count + 1)
    gaps[0] = 46
    gaps[count] = 46
    var runs = [Int: CGFloat]()
    for (row, turn) in turns {
      let rise = CGFloat(abs(row - main)) * lane
      let run = max(116, 1.4 * rise)
      runs[row] = run
      // A fork and a return in the same gap can share its space.
      let room = run + 2 * Self.clearance
      gaps[turn.fork] = max(gaps[turn.fork], room)
      if let merge = turn.merge { gaps[merge + 1] = max(gaps[merge + 1], room) }
    }
    self.runs = runs
    if let layout, columns > 0 {
      // Up to three icons fit inside a day without shifting any other date.
      // A larger group widens only its own day, not every day in a long project.
      let radius = layout.halfWidths.map { min($0, 40) }
      let overflow = layout.halfWidths.map { max(0, $0 - 40) }
      var left = max(42, radius[0] + 24)
      var right = max(42, radius[columns - 1] + 24)
      var step = max(88, (radius.max() ?? 0) * 2 + 40)
      for (i, turn) in turns {
        let row = layout.rows[i]
        let first = layout.nodes[row.id]?.first?.column ?? turn.fork
        let run = runs[i] ?? 0
        let distance = abs(layout.days[first] - layout.days[turn.fork])
        if distance > 0 {
          // The curve starts at creation and reaches the lane before its first deadline.
          step = max(step, min(120, (run + Self.clearance) / CGFloat(distance)))
        } else if first == 0 {
          left = max(left, run + 2 * Self.clearance + radius[0])
        }
        if turn.merge == columns - 1 {
          right = max(right, run + 2 * Self.clearance + radius[columns - 1])
        }
      }
      let extra = overflow.reduce(0, +) * 2
      let intervals = layout.days[columns - 1] - layout.days[0]
      let free = max(0, viewport.width - left - right - extra)
      if intervals > 0 { step = max(step, free / CGFloat(intervals)) }
      dayStep = step
      var x = left + (intervals == 0 ? free / 2 : 0)
      var positions = [CGFloat]()
      for i in 0..<columns {
        if i > 0 { x += step * CGFloat(layout.days[i] - layout.days[i - 1]) }
        x += overflow[i]
        positions.append(x)
        x += overflow[i]
      }
      centers = positions
      width = max(viewport.width, x + right)
      return
    }
    let minimum = gaps.reduce(0, +)
    let extra = min(72, max(0, viewport.width - minimum) / CGFloat(count))
    var x = gaps[0] + extra / 2
    var centers = [CGFloat]()
    for i in 0..<count {
      centers.append(x)
      x += gaps[i + 1] + extra
    }
    self.centers = centers
    width = max(viewport.width, x - extra / 2)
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

  // Generate only visible dates, even for deadlines several years apart.
  func dayTicks(_ layout: GraphLayout, offset: CGFloat, width: CGFloat, now: Date = Date()) -> [GraphTimeAxis.Tick] {
    guard layout.hasDates, dayStep > 0, width > 0 else { return [] }
    var axis = GraphTimeAxis()
    var visible = [CGFloat]()
    let end = layout.days.last ?? 0
    func append(_ day: Int, _ date: Date, _ x: CGFloat) {
      guard x >= 0, x <= width else { return }
      let label = end < 4 || day.isMultiple(of: 2) || day == end
      axis.appendDay(date, column: visible.count, day: day, label: label)
      visible.append(x)
    }
    for i in layout.dates.indices {
      guard let date = layout.dates[i] else { continue }
      let x = centers[i] + offset
      if x > width { break }
      append(layout.days[i], date, x)
      guard i + 1 < centers.count else { break }
      let base = x + max(0, layout.halfWidths[i] - 40)
      let first = max(1, Int(ceil(-base / dayStep)))
      let last = min(layout.days[i + 1] - layout.days[i] - 1, Int(floor((width - base) / dayStep)))
      if first <= last {
        for delta in first...last {
          append(layout.days[i] + delta, Clock.add(date, delta), base + CGFloat(delta) * dayStep)
        }
      }
    }
    return axis.ticks(centers: visible, offset: 0, width: width, now: now)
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
    var label = true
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

  mutating func appendDay(_ date: Date, column: Int, day: Int, label: Bool) {
    stamps.append(Stamp(column: column, date: date, day: date, time: "", dayIndex: day, label: label))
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
        let showYear = newYear || (index == 0 && parts.year != year)
        let title = showYear ? "\(parts.year ?? year).\(month).\(day)" : "\(month).\(day)"
        result.append(Tick(id: index, x: x, date: stamp.date,
          day: fits && (stamp.label || isToday || newYear) ? title : nil, time: nil, today: isToday))
        continue
      }
      var title: String?
      if fits && startsDay {
        let stampYear = calendar.component(.year, from: stamp.day)
        let month = calendar.component(.month, from: stamp.day)
        let day = calendar.component(.day, from: stamp.day)
        if isToday {
          title = L("今天")
        } else if stampYear == year {
          title = L("%1$@月%2$@日", month, day)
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
