import SwiftUI

struct DateButtons: View {
  @EnvironmentObject var store: Store
  let unit: Calendar.Component
  let label: String
  var onNavigate: () -> Void = {}
  var onToday: () -> Void = {}
  var body: some View {
    HStack(spacing: 12) {
      DateSwitcher(unit: unit, label: label) { delta in
        store.day = Clock.add(store.day, delta, unit)
        onNavigate()
      }
      Button(L("Today")) {
        store.day = Date()
        onNavigate()
        onToday()
      }.foregroundStyle(.tint)
    }.buttonStyle(.plain)
  }
}

struct Schedule: View {
  @EnvironmentObject var store: Store
  @Environment(\.boardColumns) private var columns
  @Environment(\.colorScheme) private var scheme
  let scope: TaskScope
  let selectedID: String?
  let inspect: (String) -> Void
  @FocusState private var focusedCard: String?
  private let timeLabelWidth: CGFloat = 46
  private let timeSpacing: CGFloat = 3
  private let monthSpacing: CGFloat = 5

  private func cellFill(today: Bool, inMonth: Bool = true) -> Color {
    let base = scheme == .dark ? Color.white : Color.black
      return base.opacity(scheme == .dark ? (today ? 0.22 : inMonth ? 0.17 : 0.11) : (today ? 0.17 : inMonth ? 0.12 : 0.07))
  }

  private var todayLabel: Color {
    scheme == .dark ? Color(red: 0.93, green: 0.75, blue: 0.39) : Color.orange
  }

  private func periodTitle(_ range: ScheduleRange) -> String {
    let start = range.start
    let locale = Localization.shared.locale
    switch range.unit {
    case .day:
      return start.formatted(.dateTime.locale(locale).year().month().day())
    case .weekOfYear:
      let end = Clock.add(start, 6)
      if !Clock.calendar.isDate(start, equalTo: end, toGranularity: .year) {
        return "\(Clock.key(start)) – \(Clock.key(end))".replacingOccurrences(of: "-", with: "/")
      }
      return (start..<end).formatted(.interval.locale(locale).year().month().day())
    default:
      return start.formatted(.dateTime.locale(locale).year().month())
    }
  }
  var body: some View {
    let range = ScheduleRange(store.day, period: store.period)
    let groups = Dictionary(grouping: scope.tasks, by: { $0.day })
    VStack(spacing: 14) {
      TaskActionBar {
        DateButtons(unit: range.unit, label: periodTitle(range), onToday: { store.period = 0 })
        Spacer(minLength: 0)
        Switcher(title: L("Calendar view"), options: [0, 1, 2], selection: $store.period) {
          [L("Day"), L("Week"), L("Month")][$0]
        }
      }
      VStack(spacing: 8) {
        dateHeader(range)
        if range.unit == .month {
          month(range, groups)
        } else {
          hours(range, groups)
        }
      }
    }
  }

  private func dateHeader(_ range: ScheduleRange) -> some View {
    let monthly = range.unit == .month
    return HStack(spacing: monthly ? monthSpacing : timeSpacing) {
      if !monthly { Color.clear.frame(width: timeLabelWidth) }
      ForEach(0..<(monthly ? 7 : range.count), id: \.self) { offset in
        let date = Clock.add(range.first, offset)
        if monthly {
          Text(date, format: .dateTime.weekday(.abbreviated))
            .fontWeight(.semibold).foregroundStyle(.primary).frame(maxWidth: .infinity)
        } else {
          Button {
            store.day = date
            store.period = 0
          } label: {
            Text(date, format: .dateTime.weekday().day()).fontWeight(.semibold)
              .foregroundStyle(Clock.calendar.isDateInToday(date) ? todayLabel : Color.primary)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
              .contentShape(Rectangle())
          }.buttonStyle(.plain)
        }
      }
    }
    .lineLimit(1).minimumScaleFactor(0.8)
    .frame(height: 32)
    // The period switcher sits on the action bar. Match both translucent layers.
    .background { SwitcherTrack().background(DaypickStyle.actionBarFill, in: Capsule()) }
  }

  private func month(_ range: ScheduleRange, _ groups: [String: [Item]]) -> some View {
    FadingScrollView {
      LazyVStack(spacing: monthSpacing) {
        ForEach(0..<(range.count / 7), id: \.self) { week in
          HStack(alignment: .top, spacing: monthSpacing) {
            ForEach(0..<7, id: \.self) { weekday in
              let i = week * 7 + weekday
              let date = Clock.add(range.first, i)
              let key = Clock.key(date)
              let today = key == Clock.today
              let inMonth = Clock.calendar.isDate(date, equalTo: range.start, toGranularity: .month)
              VStack(alignment: .leading, spacing: 3) {
                Button {
                  store.day = date
                  store.period = 0
                } label: {
                  Text(String(Clock.calendar.component(.day, from: date))).fontWeight(.semibold)
                    .foregroundStyle(today ? todayLabel : Color.primary.opacity(inMonth ? 1 : 0.78))
                }.buttonStyle(.plain)
                ForEach((groups[key] ?? []).sorted { $0.due < $1.due }) { item in
                  event(item)
                }
              }
                .padding(6)
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 78, maxHeight: .infinity, alignment: .topLeading)
                .background(cellFill(today: today, inMonth: inMonth), in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
                .dropDestination(for: String.self) { ids, _ in reschedule(ids, key, nil) }
            }
          }
          .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }

  func reschedule(_ ids: [String], _ day: String, _ time: Int?) -> Bool {
    guard let id = ids.first, let t = scope.tasks.first(where: { $0.id == id }) else {
      return false
    }
    return store.change("schedule", ["id": id, "day": day, "due": time ?? t.due])
  }
  func event(_ task: Item) -> some View {
    let item = store.inspectorItem(task, owner: scope.owners[task.id])
    let selected = selectedID == item.id
    let time = Text(item.time).font(.caption2.weight(.medium)).monospacedDigit()
      .foregroundStyle(scheme == .dark ? Color.white : Color.black)
    return ViewThatFits(in: .horizontal) {
      HStack(spacing: 4) {
        time
        TagDots(tags: item.tags ?? [], limit: 1)
        Text(item.title).strikethrough(item.status == 2).lineLimit(1)
      }.frame(minWidth: store.period == 0 ? 0 : 110, alignment: .leading)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 3) {
          time
          TagDots(tags: Array((item.tags ?? []).prefix(1)))
        }
        Text(item.title).strikethrough(item.status == 2).lineLimit(2)
      }
    }
      .font(.caption).padding(4).frame(maxWidth: .infinity, alignment: .leading)
      .modifier(TaskCardSurface(
        status: item.status, radius: 6, baseOpacity: 0.15,
        focused: selected || (selectedID == nil && focusedCard == item.id)))
      // Keep the status tint legible against the stronger grid, especially in today's column.
      .background((scheme == .dark ? Color.black : Color.white).opacity(0.42), in: .rect(cornerRadius: 6))
      .draggable(item.id)
      .onTapGesture { inspect(item.id) }
      .focusable().focused($focusedCard, equals: item.id).focusEffectDisabled()
      .onKeyPress(keys: [.return, .space]) { _ in
        inspect(item.id)
        return .handled
      }
      .accessibilityElement(children: .ignore)
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { inspect(item.id) }
      .accessibilityLabel(item.taskLabel(columns, origin: scope.origins[item.id], assigneeLabels: store.assigneeLabels(item.assignees)))
      .accessibilityAddTraits(selected ? .isSelected : [])
      .help([scope.origins[item.id], item.title, item.stamp].compactMap { $0 }.joined(separator: " · "))
  }
  func hours(_ range: ScheduleRange, _ groups: [String: [Item]]) -> some View {
    let first = range.first
    let count = range.count
    return ScrollViewReader { scroll in
      FadingScrollView {
        LazyVStack(spacing: timeSpacing) {
          ForEach(0..<24, id: \.self) { h in
            HourRow(spacing: timeSpacing) { midpoint in
              Text(String(format: "%02d:00", h)).font(.caption.weight(.medium)).monospacedDigit()
                .foregroundStyle(.primary.opacity(0.88)).frame(width: timeLabelWidth)
              ForEach(0..<count, id: \.self) { n in
                let d = Clock.add(first, n)
                let key = Clock.key(d)
                let items = (groups[key] ?? []).filter { $0.due / 60 == h }.sorted {
                  $0.due < $1.due
                }
                VStack(spacing: 2) {
                  ForEach(items) { item in event(item) }
                }
                  .padding(2)
                  .frame(minWidth: 0, maxWidth: .infinity, minHeight: 52, maxHeight: .infinity, alignment: .top)
                  .background(
                    cellFill(today: key == Clock.today),
                    in: RoundedRectangle(cornerRadius: 5)
                  )
                  .background {
                    Rectangle().fill(.clear).contentShape(Rectangle()).onTapGesture { pt in
                      store.composerDeadline = Clock.date(key, h * 60 + (pt.y > midpoint ? 30 : 0))
                      store.focusID = UUID()
                    }
                  }
                  .contentShape(Rectangle())
                  .dropDestination(for: String.self) { ids, pt in
                    reschedule(ids, key, h * 60 + (pt.y > midpoint ? 30 : 0))
                  }
              }
            }.id(h)
          }
        }
      }.onAppear { scroll.scrollTo(8, anchor: .top) }
    }
  }
}

// Keep the half-hour target aligned with the row when stacked tasks increase its height.
private struct HourRow<Content: View>: View {
  let spacing: CGFloat
  @ViewBuilder let content: (CGFloat) -> Content
  @State private var midpoint: CGFloat = 26

  var body: some View {
    HStack(alignment: .top, spacing: spacing) { content(midpoint) }
      .fixedSize(horizontal: false, vertical: true)
      .onGeometryChange(for: CGFloat.self) { $0.size.height / 2 } action: { midpoint = $0 }
  }
}
