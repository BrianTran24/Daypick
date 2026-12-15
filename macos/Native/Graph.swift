import SwiftUI

extension Color {
  static func branch(_ slot: Int) -> Color {
    switch slot {
    case 0: return .orange
    case 1: return .blue
    case 2: return .teal
    case 3: return .indigo
    case 4: return .pink
    default:
      let degrees = 65 + (45 + Double(slot - 5) * 177.508).truncatingRemainder(dividingBy: 295)
      return Color(hue: degrees / 360, saturation: 0.73, brightness: 0.78)
    }
  }
}

extension Item {
  fileprivate func taskLabel(_ columns: [BoardColumn], origin: String? = nil) -> String {
    let tagNames = tags?.map(\.name).joined(separator: "、") ?? ""
    return [
      title, columns.column(status).name, origin ?? "", assignees.isEmpty ? "" : "负责人 " + assignees.labels,
      priorities[priority] + "优先级", stamp, tagNames, notes,
    ]
    .filter { !$0.isEmpty }.joined(separator: "，")
  }
}

struct BranchLine: Decodable, Identifiable {
  let id, name: String
  let merged, completed: Bool
  let forkKey: String?
  let index, colorSlot: Int
  let slots: [String: [Item]]
  var color: Color { completed ? .gray : .branch(colorSlot) }
  var rejoinsMain: Bool { completed || merged }
}
struct GraphData: Decodable {
  var dates = [String]()
  var rows = [BranchLine]()
}
private struct BranchDetail: Decodable {
  let timeline: GraphData
  let events: [LogEntry]
}
struct LogEntry: Decodable, Identifiable {
  let id, title, branch, kind: String
  let source: String?
  let task: Item?
  let author: ChangeAuthor?
}

// A completed lane has a final task snapshot even when the last event is missing.
struct TaskSnapshot: Identifiable {
  let id, branch: String
  let task: Item
}

private struct PlotBounds: PreferenceKey {
  static var defaultValue: Anchor<CGRect>? { nil }
  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
    value = nextValue() ?? value
  }
}

private struct GraphNode: Identifiable {
  let item: Item
  let line: String
  let column: Int
  var id: String { line + "/" + item.id }
  func x(_ cell: CGFloat, inset: CGFloat) -> CGFloat {
    inset + (CGFloat(column) + 0.5) * cell
  }
}

private struct GraphLayout {
  struct Band: Identifiable {
    let id: String
    let span: Int
  }
  let rows: [BranchLine]
  var count = 0
  var starts = [String: Int]()
  var bands = [Band]()
  var nodes = [String: [GraphNode]]()
  var statusCounts = [Int: Int]()
  var hasTimeLabels: Bool { bands.contains { Double($0.id) != nil } }
  var hasEarlyFork: Bool {
    rows.contains { row in
      row.index != 0 && (row.forkKey.flatMap { starts[$0] } == 0 ||
        (row.completed && row.forkKey == nil))
    }
  }

  var hasLateReturn: Bool {
    rows.contains { row in
      guard row.rejoinsMain else { return false }
      let fork = row.forkKey.flatMap { starts[$0] } ?? 0
      return max(fork, nodes[row.id]?.last?.column ?? 0) >= count - 1
    }
  }

  init(_ data: GraphData = GraphData()) {
    rows = data.rows
    // Simultaneous and undated tasks share a time label, never a position on their lane.
    // A deleted first task still reserves a column for its branch's fork.
    for key in data.dates {
      let span = max(1, data.rows.compactMap { $0.slots[key]?.count }.max() ?? 0)
      starts[key] = count
      bands.append(Band(id: key, span: span))
      for row in data.rows {
        guard let tasks = row.slots[key] else { continue }
        for (offset, item) in tasks.enumerated() {
          statusCounts[item.status, default: 0] += 1
          nodes[row.id, default: []].append(
            GraphNode(item: item, line: row.id, column: count + offset))
        }
      }
      count += span
    }
  }
}

struct BranchGraph: View {
  @Environment(\.boardColumns) private var columns
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovered: GraphNode?
  @State private var layout = GraphLayout()
  @Environment(\.colorScheme) private var scheme
  @EnvironmentObject var store: Store
  let space: Space
  let selectedID: String?
  @Binding var snapshot: TaskSnapshot?
  let inspect: (String) -> Void
  @State private var log = false
  @State private var events = [LogEntry]()
  var body: some View {
    VStack(spacing: 16) {
      TaskActionBar {
        Switcher(title: "主支线图", options: [false, true], selection: $log) {
          $0 ? "变更记录" : "创建时间"
        }
        Spacer(minLength: 0)
      }
      Group {
        if log {
          history
        } else {
          VStack(spacing: 12) {
            timeline
            legend
          }
        }
      }.id(store.workspace?.selection)
    }
    .onChange(of: log) { snapshot = nil }
    .onReceive(store.$workspace) { workspace in
      if let workspace { load(overview: workspace.selection.branchId == "main") }
    }
  }
  private var legend: some View {
    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
      GridRow {
        Text("任务状态").fontWeight(.medium).foregroundStyle(.secondary)
        ScrollView(.horizontal) {
          HStack(spacing: 18) {
            ForEach(columns) { list in
              HStack(spacing: 5) {
                TaskStatusIcon(status: list.id, size: 14)
                Text(list.name)
                Text("\(layout.statusCounts[list.id, default: 0])").monospacedDigit()
                  .foregroundStyle(.secondary)
              }
              .fixedSize().accessibilityElement(children: .combine)
            }
          }.padding(.horizontal, 8)
        }.frame(height: 22)
      }
      GridRow {
        Text("分支颜色").fontWeight(.medium).foregroundStyle(.secondary)
        ScrollView(.horizontal) {
          HStack(spacing: 4) {
            ForEach(layout.rows.sorted { $0.index < $1.index }) { row in
              branchKey(row)
            }
          }
        }
        .frame(height: 30)
      }
    }
    .font(DaypickStyle.body)
    .padding(.horizontal, 6)
  }

  private func branchKey(_ row: BranchLine) -> some View {
    HStack(spacing: 6) {
      Capsule().frame(width: 21, height: 2.5)
        .overlay(alignment: .trailing) { Circle().frame(width: 6, height: 6) }
        .foregroundStyle(row.color)
      Text(row.name)
      Text("\(layout.nodes[row.id]?.count ?? 0)").monospacedDigit().foregroundStyle(.secondary)
      if row.rejoinsMain {
        Text(row.merged ? "已合并" : "已完成").foregroundStyle(.secondary)
      }
    }
    .foregroundStyle(row.completed ? Color.secondary : Color.primary)
    .fixedSize().padding(.horizontal, 8).frame(height: 26)
    .accessibilityElement(children: .combine)
    .help(!row.completed && row.index != 0 && row.forkKey == nil ? "\(row.name) · 等待首个任务" : row.name)
  }

  func load(overview: Bool) {
    do {
      let detail = try store.read(overview ? "lineDetail" : "branchDetail", as: BranchDetail.self)
      layout = GraphLayout(detail.timeline)
      hovered = nil
      events = detail.events
    } catch { store.error = error.localizedDescription }
  }
  var history: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(events) { e in
          let branch = e.source ?? e.branch
          let color = layout.rows.first { $0.id == branch }?.color ?? .branch(space.colorSlot(branch))
          HStack(spacing: 16) {
            Image(systemName: e.kind == "merge" ? "arrow.triangle.merge" : "circle.fill").font(
              .caption
            ).foregroundStyle(color)
            Text(space.name(branch)).foregroundStyle(.secondary).lineLimit(1).frame(
              width: 120, alignment: .leading)
            if let t = e.task {
              Text(e.kind).foregroundStyle(.secondary).fixedSize()
              VStack(alignment: .leading, spacing: 3) {
                Button(t.title) {
                  guard store.flushInspector() else { return }
                  snapshot = TaskSnapshot(id: e.id, branch: e.branch, task: t)
                  inspect(t.id)
                }
                .buttonStyle(.plain).lineLimit(1)
                .foregroundStyle(snapshot?.id == e.id && selectedID != nil ? Color.accentColor : .primary)
                Text("更新人 " + (e.author?.label ?? "未记录"))
                  .font(DaypickStyle.detail).foregroundStyle(.secondary)
                  .lineLimit(1).truncationMode(.middle)
                  .help(e.author?.label ?? "此历史记录没有署名")
              }
              TagDots(tags: t.tags ?? [], limit: 2)
              Spacer()
              Text(columns.column(t.status).name).lineLimit(1).foregroundStyle(statusTint(t.status))
              Text(t.stamp).frame(width: 120, alignment: .trailing)
            } else {
              Text(e.title).fontWeight(.medium)
              if let author = e.author {
                Text(author.label).font(DaypickStyle.detail).foregroundStyle(.secondary)
              }
            }
          }.padding(.horizontal, 10).frame(height: e.task == nil ? 44 : 54)
        }
      }
    }
  }
  private var timeline: some View {
    GeometryReader { proxy in
      let header: CGFloat = layout.hasTimeLabels ? 50 : 0
      let viewport = CGSize(width: proxy.size.width, height: max(0, proxy.size.height - header))
      // Only reserve turning space when a fork or merge would touch the edge.
      let inset: CGFloat = layout.hasEarlyFork ? 58 : 8
      let tail: CGFloat = layout.hasLateReturn ? 84 : 8
      let cell = min(148, max(76, (viewport.width - inset - tail) / CGFloat(max(1, layout.count))))
      let lane = min(150, max(96, viewport.height / CGFloat(max(1, layout.rows.count))))
      let width = max(viewport.width, inset + CGFloat(layout.count) * cell + tail)
      let height = CGFloat(layout.rows.count) * lane
      ScrollView([.horizontal, .vertical]) {
        ZStack(alignment: .topLeading) {
          lines(cell: cell, lane: lane, inset: inset)
          ForEach(Array(layout.rows.enumerated()), id: \.element.id) { i, row in
            ForEach(layout.nodes[row.id] ?? []) { node in
              marker(node, on: row, cell: cell)
                .position(x: node.x(cell, inset: inset), y: (CGFloat(i) + 0.5) * lane + 10)
            }
          }
        }
        .frame(width: width, height: height)
        .anchorPreference(key: PlotBounds.self, value: .bounds) { $0 }
        .frame(minHeight: viewport.height)
      }
      .padding(.top, header)
      .overlayPreferenceValue(PlotBounds.self) { bounds in
        GeometryReader { geo in
          if let bounds {
            let plot = geo[bounds]
            if header > 0 {
              timeAxis(cell: cell)
                .offset(x: plot.minX + inset)
                .frame(width: viewport.width, height: header, alignment: .leading)
                .clipped()
            }
            if let hovered, hovered.item.id != selectedID, store.panel == nil,
              let i = layout.rows.firstIndex(where: { $0.id == hovered.line })
            {
              let x = plot.minX + hovered.x(cell, inset: inset)
              let y = plot.minY + (CGFloat(i) + 0.5) * lane
              if x >= 0 && x <= geo.size.width && y >= header && y <= geo.size.height {
                preview(hovered.item, origin: layout.rows[i].name, x: x, y: y, size: geo.size)
              }
            }
          }
        }
      }
    }
    .onDisappear { hovered = nil }
  }

  private func timeAxis(cell: CGFloat) -> some View {
    HStack(spacing: 0) {
      ForEach(layout.bands) { band in
        VStack(spacing: 6) {
          // Undated legacy tasks keep their positions without a fabricated date.
          Color.clear.frame(height: 28).overlay {
            if let ms = Double(band.id) {
              timeLabel(Date(timeIntervalSince1970: ms / 1000))
            }
          }
          HStack(spacing: 0) {
            ForEach(0..<band.span, id: \.self) { _ in
              Capsule().fill(.tertiary).frame(width: 2, height: 6).frame(width: cell)
            }
          }.background {
            Capsule().fill(Color.primary.opacity(0.08)).frame(height: 1).padding(.horizontal, 8)
          }
        }.frame(width: CGFloat(band.span) * cell)
      }
    }.fixedSize()
  }

  private func timeLabel(_ date: Date) -> some View {
    VStack(spacing: 2) {
      Text(
        Clock.key(date) == Clock.today
          ? "今天" : date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).month().day())
      )
      .fontWeight(.medium)
      Text(date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).hour().minute().second()))
        .monospacedDigit().font(.caption2)
    }
    .font(.caption).foregroundStyle(Color.primary.opacity(0.65)).lineLimit(1)
    .help(date.formatted(date: .complete, time: .standard))
  }

  private func marker(_ node: GraphNode, on row: BranchLine, cell: CGFloat) -> some View {
    let owner = Selection(repoId: space.id, branchId: row.id)
    let item = store.inspectorItem(node.item, owner: owner)
    let selected = selectedID == item.id && (snapshot == nil || snapshot?.branch == row.id)
    let active = selected || hovered?.id == node.id
    let tint = row.completed ? Color.gray : statusTint(item.status)
    return Button {
      guard store.flushInspector() else { return }
      hovered = nil
      if row.rejoinsMain || store.workspace?.taskScope.owners[item.id] != owner {
        snapshot = TaskSnapshot(id: node.id, branch: row.id, task: item)
      } else {
        snapshot = nil
      }
      inspect(item.id)
    } label: {
      VStack(spacing: 5) {
        ZStack {
          RoundedRectangle(cornerRadius: 7)
            .fill(scheme == .dark ? Color(white: 0.15) : Color.white)
            .frame(width: 22, height: 22)
          Circle().fill(tint.opacity(active ? 0.23 : 0)).frame(width: 30, height: 30)
          TaskStatusIcon(status: item.status, size: 18)
            .grayscale(row.completed ? 1 : 0)
            .scaleEffect(active ? 1.14 : 1)
        }
        Text(item.title).font(DaypickStyle.detail.weight(.medium))
          .foregroundStyle(Color.primary.opacity(active ? 1 : (row.completed ? 0.58 : 0.78)))
          .lineLimit(1).frame(height: 15)
      }
      .frame(width: cell - 12, height: 54)
      .background(tint.opacity(selected ? 0.12 : 0), in: .rect(cornerRadius: 12))
      .contentShape(Rectangle())
      .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: active)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(item.taskLabel(columns, origin: row.name) + (row.completed ? "，支线已完成，只读" : ""))
    .accessibilityAddTraits(selected ? .isSelected : [])
    .onHover { inside in
      if inside {
        if hovered?.id != node.id { hovered = node }
      } else if hovered?.id == node.id {
        hovered = nil
      }
    }
  }

  private func preview(_ item: Item, origin: String, x: CGFloat, y: CGFloat, size: CGSize)
    -> some View
  {
    return Color.clear.overlay(alignment: .topLeading) {
      Card(item: item, origin: origin)
        .frame(width: max(0, min(260, size.width - 16)))
        .fixedSize(horizontal: false, vertical: true)
        .shadow(color: .black.opacity(0.18), radius: 12, y: 5)
        .alignmentGuide(.leading) { d in
          -max(8, min(x - d.width / 2, size.width - d.width - 8))
        }
        .alignmentGuide(.top) { d in
          let above = y - d.height - 21
          let top = above >= 8 ? above : min(y + 42, size.height - d.height - 8)
          return -max(8, top)
        }
    }.allowsHitTesting(false).accessibilityHidden(true)
  }

  private func lines(cell: CGFloat, lane: CGFloat, inset: CGFloat) -> some View {
    Canvas { ctx, size in
      let base = (CGFloat(layout.rows.firstIndex { $0.index == 0 } ?? 0) + 0.5) * lane
      let end = size.width - 6
      let shoulder = cell / 2 - 15
      for (i, row) in layout.rows.enumerated() {
        let y = (CGFloat(i) + 0.5) * lane
        var path = Path()
        var endpoint = CGPoint(x: end, y: y)
        // Track zero is the spine, including a branch viewed on its own.
        if row.index == 0 {
          path.move(to: CGPoint(x: 6, y: y))
        } else {
          let fork = row.forkKey.flatMap { layout.starts[$0] }
          // An empty completed branch still has a lifecycle, but no creation date.
          guard fork != nil || row.completed else { continue }
          let col = fork ?? 0
          let x = inset + CGFloat(col) * cell
          path.move(to: CGPoint(x: col == 0 ? 6 : x - shoulder, y: base))
          path.connectLane(to: CGPoint(x: x + shoulder, y: y))
          if row.rejoinsMain {
            // Anchor the return to the last task, so newer work on the main
            // line doesn't extend a completed branch to the edge of the plot.
            let last = max(col, layout.nodes[row.id]?.last?.column ?? col)
            let after = inset + CGFloat(last + 1) * cell
            path.addLine(to: CGPoint(x: after - 6, y: y))
            endpoint = CGPoint(x: min(after + cell, end - 16), y: base)
            path.connectLane(to: endpoint)
          }
        }
        if !row.rejoinsMain { path.addLine(to: endpoint) }
        ctx.stroke(
          path, with: .color(row.color.opacity(0.75)),
          style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
        ctx.fill(
          Path(ellipseIn: CGRect(x: endpoint.x - 3, y: endpoint.y - 3, width: 6, height: 6)),
          with: .color(row.color))
      }
    }.allowsHitTesting(false)
  }
}

private extension Path {
  // Horizontal tangents at both ends keep forks and merges smooth at every zoom.
  mutating func connectLane(to point: CGPoint) {
    guard let start = currentPoint else { return }
    let dx = (point.x - start.x) * 0.60
    addCurve(
      to: point, control1: CGPoint(x: start.x + dx, y: start.y),
      control2: CGPoint(x: point.x - dx, y: point.y))
  }
}

struct Heatmap: View {
  @Environment(\.boardColumns) private var columns
  @EnvironmentObject var store: Store
  let scope: TaskScope
  @FocusState private var focusedCard: String?
  @State var undated = false
  var body: some View {
    let start = Clock.first(store.day, .year)
    let first = Clock.first(start, .weekOfYear)
    let count =
      Clock.calendar.dateComponents([.day], from: first, to: Clock.add(start, 1, .year)).day ?? 365
    let items = scope.tasks.filter { store.filter == -1 || store.filter == $0.priority }
    let groups = Dictionary(grouping: items, by: { $0.day })
    let year = String(Clock.key(start).prefix(4))
    let selected = undated ? "" : Clock.key(store.day)
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        GeometryReader { geo in
          let cols = (count + 6) / 7
          let step = min(22, (geo.size.width - 38) / CGFloat(cols))
          HStack(spacing: 0) {
            VStack(spacing: 0) {
              ForEach(0..<8, id: \.self) { i in
                Text(["", "一", "", "三", "", "五", "", "日"][i]).font(.caption).frame(height: step)
              }
            }
            .frame(width: 32).foregroundStyle(.secondary)
            ForEach(0..<cols, id: \.self) { col in
              VStack(spacing: 0) {
                let monday = Clock.add(first, col * 7)
                let firstMonth =
                  col == 0
                  || (Clock.calendar.component(.month, from: monday) > 1
                    && Clock.calendar.component(.day, from: monday) <= 7
                    && Clock.key(monday) >= Clock.key(start))
                Text(
                  firstMonth
                    ? (col == 0 ? "1" : String(Clock.calendar.component(.month, from: monday))) : ""
                ).font(.caption2).foregroundStyle(.secondary).frame(height: step)
                ForEach(0..<7, id: \.self) { row in
                  let date = Clock.add(monday, row)
                  let key = Clock.key(date)
                  let n = groups[key]?.count ?? 0
                  if !key.hasPrefix(year) {
                    Color.clear.frame(width: step, height: step)
                  } else {
                    Button {
                      store.day = date
                      undated = false
                    } label: {
                      RoundedRectangle(cornerRadius: 3).fill(
                        n == 0
                          ? Color.primary.opacity(0.06)
                          : Color.accentColor.opacity(min(1, Double(n) * 0.24 + 0.12))
                      )
                      .overlay {
                        if key == selected {
                          RoundedRectangle(cornerRadius: 3).stroke(.primary, lineWidth: 1.5)
                        }
                      }.padding(1.5).frame(width: step, height: step)
                    }.buttonStyle(.plain).help("\(key) · \(n) 项任务").accessibilityLabel(
                      "\(key) · \(n) 项任务")
                  }
                }
              }
            }
          }
        }.frame(height: 180)
        HStack {
          Button("无截止时间 · \(groups[""]?.count ?? 0)") { undated.toggle() }.buttonStyle(.link)
          Spacer()
          Text("少").foregroundStyle(.secondary)
          ForEach(1...4, id: \.self) { i in
            RoundedRectangle(cornerRadius: 3).fill(.tint.opacity(Double(i) * 0.24)).frame(
              width: 12, height: 12)
          }
          Text("多").foregroundStyle(.secondary)
        }
        HStack {
          Text(undated ? "无截止时间" : selected).font(DaypickStyle.heading)
          Spacer()
          if !undated {
            Button {
              store.period = 0
              store.page = .calendar
            } label: {
              Image(systemName: "calendar")
            }.help("在日历查看")
          }
        }
        let list = groups[selected] ?? []
        if list.isEmpty { Text("没有任务").foregroundStyle(.secondary) }
        ForEach(list.sorted { $0.due < $1.due }) { item in
          Button {
            store.panel = .edit(item)
          } label: {
            HStack {
              TaskStatusIcon(status: item.status)
              Text(item.title)
              if let origin = scope.origins[item.id] {
                Label(origin, systemImage: "arrow.triangle.branch")
                  .font(.caption).foregroundStyle(.secondary).lineLimit(1)
              }
              Spacer()
              TagDots(tags: item.tags ?? [])
              if !undated { Text(item.time) }
              PriorityLabel(priority: item.priority).foregroundStyle(.secondary)
            }
            .padding(13)
            .modifier(TaskCardSurface(
              status: item.status, radius: 12, baseOpacity: 0.10, focused: focusedCard == item.id))
          }.buttonStyle(.plain).focused($focusedCard, equals: item.id).focusEffectDisabled()
            .accessibilityLabel(item.taskLabel(columns, origin: scope.origins[item.id]))
        }
      }
    }
    .safeAreaInset(edge: .top, spacing: 16) {
      TaskActionBar {
        DateButtons(unit: .year, label: year + " 年", onNavigate: { undated = false })
        Spacer(minLength: 0)
        Text("全年 \(items.filter{$0.day.hasPrefix(year)}.count) 项到期")
          .font(DaypickStyle.detail).foregroundStyle(.secondary).lineLimit(1)
      }
    }
  }
}
