import SwiftUI

private func heatIntensity(_ level: Int) -> Double {
  min(1, Double(level) * 0.24 + 0.12)
}

struct Heatmap: View {
  @Environment(\.boardColumns) private var columns
  @EnvironmentObject private var store: Store
  @AppStorage("heatmapDimension") private var dimension = HeatmapDimension.assignee
  let scope: TaskScope
  let data: HeatmapTasks
  let selectedID: String?
  let inspect: (String) -> Void
  @Binding var dayOnly: Bool

  var body: some View {
    VStack(spacing: 12) {
      TaskActionBar {
        DateButtons(unit: .year, label: L("%1$@", data.year),
          onNavigate: { dayOnly = false }, onToday: { dayOnly = true })
        Spacer(minLength: 0)
        Text(L("Due this year · %1$@", data.deadlineCount))
          .font(DaypickStyle.detail).foregroundStyle(.secondary).lineLimit(1)
      }
      GeometryReader { geo in
        FadingScrollView {
          VStack(alignment: .leading, spacing: 10) {
            HeatmapGrid(date: store.day, width: geo.size.width, data: data) { date in
              dayOnly = data.selectedDay != Clock.key(date)
              store.day = date
            }
            controls
            if data.items.isEmpty {
              Text(L("No tasks")).foregroundStyle(.secondary).padding(.top, 8)
            } else {
              LazyVStack(alignment: .leading, spacing: 16) {
                ForEach(data.sections(by: dimension, columns: columns)) { group in
                  HeatmapSection(group: group, scope: scope, dayOnly: dayOnly,
                    selectedID: selectedID, inspect: inspect)
                }
              }
              .padding(.top, 2)
            }
          }
        }
      }
    }
  }

  private var controls: some View {
    HStack(spacing: 10) {
      Switcher(title: L("Group by"), options: HeatmapDimension.allCases,
        selection: $dimension, expand: true) { $0.title }
        .frame(width: Localization.shared.language == .simplified ? 212 : 248)
      if let day = data.selectedDay {
        HStack(spacing: 4) {
          Button {
            store.period = 0
            store.page = .calendar
          } label: {
            Label(day, systemImage: "calendar").font(DaypickStyle.detail).monospacedDigit()
          }.help(L("Show in Calendar"))
          Button { dayOnly = false } label: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
              .frame(width: 20, height: 24)
          }.accessibilityLabel(L("Clear date filter")).help(L("Clear date filter"))
        }
        .buttonStyle(.plain)
      }
      Spacer(minLength: 0)
      HStack(spacing: 5) {
        Text(L("Less"))
        ForEach(1...4, id: \.self) { i in
          RoundedRectangle(cornerRadius: 2).fill(.tint.opacity(heatIntensity(i)))
            .frame(width: 10, height: 10)
        }
        Text(L("More"))
      }.font(DaypickStyle.detail).foregroundStyle(.secondary)
    }
  }
}

/// Use the actual eight rows to size the grid as the sidebars open and close.
private struct HeatmapGrid: View {
  let date: Date
  let width: CGFloat
  let data: HeatmapTasks
  let select: (Date) -> Void

  var body: some View {
    let start = Clock.first(date, .year)
    let first = Clock.first(start, .weekOfYear)
    let count =
      Clock.calendar.dateComponents([.day], from: first, to: Clock.add(start, 1, .year)).day ?? 365
    let cols = (count + 6) / 7
    let step = min(22, max(0, width - 38) / CGFloat(cols))
    HStack(spacing: 0) {
      VStack(spacing: 0) {
        ForEach(0..<8, id: \.self) { i in
          Group {
            if i.isMultiple(of: 2) { Text("") }
            else { Text(Clock.add(first, i - 1), format: .dateTime.weekday(.narrow)) }
          }.font(.caption).frame(height: step)
        }
      }.frame(width: 32).foregroundStyle(.secondary)
      ForEach(0..<cols, id: \.self) { col in
        let monday = Clock.add(first, col * 7)
        VStack(spacing: 0) {
          let month = Clock.calendar.component(.month, from: monday)
          let newMonth = month > 1 && monday >= start && Clock.calendar.component(.day, from: monday) <= 7
          Text(col == 0 ? "1" : newMonth ? String(month) : "")
            .font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.65)
            .frame(width: step, height: step)
          ForEach(0..<7, id: \.self) { row in
            cell(Clock.add(monday, row)).frame(width: step, height: step)
          }
        }
      }
    }
  }

  @ViewBuilder private func cell(_ day: Date) -> some View {
    let key = Clock.key(day)
    if key.hasPrefix(data.year) {
      let count = data.counts[key, default: 0]
      let selected = key == data.selectedDay
      let label = L("%1$@ · Tasks · %2$@", key, count)
      Button { select(day) } label: {
        RoundedRectangle(cornerRadius: 3)
          .fill(count == 0 ? AnyShapeStyle(.primary.opacity(0.06))
            : AnyShapeStyle(.tint.opacity(heatIntensity(data.heatLevel(for: count)))))
          .overlay {
            if selected { RoundedRectangle(cornerRadius: 3).stroke(.primary, lineWidth: 1.5) }
          }
          .padding(1.5).contentShape(Rectangle())
      }
      .buttonStyle(.plain).help(label).accessibilityLabel(label)
      .accessibilityAddTraits(selected ? .isSelected : [])
    } else {
      Color.clear
    }
  }
}

private struct HeatmapSection: View {
  @Environment(\.boardColumns) private var columns
  @EnvironmentObject private var store: Store
  @FocusState private var focusedCard: String?
  let group: HeatmapGroup
  let scope: TaskScope
  let dayOnly: Bool
  let selectedID: String?
  let inspect: (String) -> Void

  var body: some View {
    LazyVStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 7) {
        switch group.id {
        case .assignee(let id):
          if let member = group.tasks.first?.assignees.first(where: { $0.id == id }) {
            let name = store.displayName(member)
            GitHubAvatar(member: member, size: 20, displayName: name)
            Text(name)
          } else {
            Image(systemName: "person.crop.circle").font(.system(size: 17)).foregroundStyle(.secondary)
            Text(L("Unassigned"))
          }
        case .priority(let level):
          PriorityFlag(priority: level)
          Text(L("%1$@ priority", L(priorities[level])))
        case .status(let status):
          TaskStatusIcon(status: status, size: 18)
          Text(columns.column(status).displayName)
        }
        Text("\(group.tasks.count)").font(DaypickStyle.detail)
          .monospacedDigit().foregroundStyle(.secondary)
      }
      .font(DaypickStyle.heading).lineLimit(1).frame(height: 22).padding(.leading, 3)
      .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
      ForEach(group.tasks) { task in
        row(store.inspectorItem(task, owner: scope.owners[task.id]))
      }
    }
  }

  private func row(_ item: Item) -> some View {
    let isSelected = selectedID == item.id
    return Button { inspect(item.id) } label: {
      HStack(spacing: 8) {
        TaskStatusIcon(status: item.status)
        Text(item.title).lineLimit(2)
        if let origin = scope.origins[item.id] {
          Label(origin, systemImage: "arrow.triangle.branch")
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer(minLength: 0)
        TagDots(tags: item.tags ?? [])
        if case .assignee = group.id {
          if item.assignees.count > 1 { AssigneeAvatars(members: item.assignees, size: 17) }
        } else if !item.assignees.isEmpty {
          AssigneeAvatars(members: item.assignees, size: 17)
        }
        if !item.day.isEmpty {
          Text(dayOnly ? item.time : item.stamp).font(DaypickStyle.detail)
            .monospacedDigit().foregroundStyle(.secondary).fixedSize()
        }
        PriorityLabel(priority: item.priority).foregroundStyle(.secondary).fixedSize()
      }
      .padding(.horizontal, 12).padding(.vertical, 10)
      .modifier(TaskCardSurface(
        status: item.status, radius: 12, baseOpacity: 0.10,
        focused: isSelected || (selectedID == nil && focusedCard == item.id)))
    }
    .buttonStyle(.plain).focused($focusedCard, equals: item.id).focusEffectDisabled()
    .accessibilityLabel(item.taskLabel(columns, origin: scope.origins[item.id], assigneeLabels: store.assigneeLabels(item.assignees)))
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .help([scope.origins[item.id], item.title, item.stamp].compactMap { $0 }
      .filter { !$0.isEmpty }.joined(separator: " · "))
  }
}
