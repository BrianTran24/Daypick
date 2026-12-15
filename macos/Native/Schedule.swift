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
      Button(L("今天")) {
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
  let scope: TaskScope
  let selectedID: String?
  let inspect: (String) -> Void
  @FocusState private var focusedCard: String?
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
        Switcher(title: L("日历视图"), options: [0, 1, 2], selection: $store.period) {
          [L("日"), L("周"), L("月")][$0]
        }
      }
      if store.period == 2 {
        ScrollView {
          LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 5, alignment: .top), count: 7),
            spacing: 5
          ) {
            ForEach(0..<7, id: \.self) { index in
              Text(Clock.add(range.first, index), format: .dateTime.weekday(.abbreviated)).foregroundStyle(.secondary)
            }
            ForEach(0..<range.count, id: \.self) { i in
              let date = Clock.add(range.first, i)
              let key = Clock.key(date)
              VStack(alignment: .leading, spacing: 3) {
                Button {
                  store.day = date
                  store.period = 0
                } label: {
                  Text(String(Clock.calendar.component(.day, from: date))).fontWeight(.medium)
                    .foregroundStyle(key == Clock.today ? Color.accentColor : Color.primary)
                }.buttonStyle(.plain)
                ForEach((groups[key] ?? []).sorted { $0.due < $1.due }) { item in
                  event(item)
                }
              }.padding(6).frame(maxWidth: .infinity, minHeight: 78, alignment: .topLeading)
                .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                .opacity(
                  Clock.calendar.isDate(date, equalTo: range.start, toGranularity: .month) ? 1 : 0.45
                )
                .contentShape(Rectangle())
                .dropDestination(for: String.self) { ids, _ in reschedule(ids, key, nil) }
            }
          }
        }
      } else {
        hours(range, groups)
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
    return ViewThatFits(in: .horizontal) {
      HStack(spacing: 4) {
        Text(item.time).font(.caption2)
        TagDots(tags: item.tags ?? [], limit: 1)
        Text(item.title).strikethrough(item.status == 2).lineLimit(1)
      }.frame(minWidth: store.period == 0 ? 0 : 110, alignment: .leading)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 3) {
          Text(item.time).font(.caption2).foregroundStyle(.secondary)
          TagDots(tags: Array((item.tags ?? []).prefix(1)))
        }
        Text(item.title).strikethrough(item.status == 2).lineLimit(2)
      }
    }
      .font(.caption).padding(4).frame(maxWidth: .infinity, alignment: .leading)
      .modifier(TaskCardSurface(
        status: item.status, radius: 6, baseOpacity: 0.15,
        focused: selected || (selectedID == nil && focusedCard == item.id)))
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
      .accessibilityLabel(item.taskLabel(columns, origin: scope.origins[item.id]))
      .accessibilityAddTraits(selected ? .isSelected : [])
      .help([scope.origins[item.id], item.title, item.stamp].compactMap { $0 }.joined(separator: " · "))
  }
  func hours(_ range: ScheduleRange, _ groups: [String: [Item]]) -> some View {
    let first = range.first
    let count = range.count
    return ScrollViewReader { scroll in
      ScrollView {
        LazyVStack(spacing: 3, pinnedViews: [.sectionHeaders]) {
          Section {
            ForEach(0..<24, id: \.self) { h in
              HStack(alignment: .top, spacing: 3) {
                Text(String(format: "%02d:00", h)).font(.caption).monospacedDigit().foregroundStyle(
                  .secondary
                ).frame(width: 46)
                ForEach(0..<count, id: \.self) { n in
                  let d = Clock.add(first, n)
                  let key = Clock.key(d)
                  let items = (groups[key] ?? []).filter { $0.due / 60 == h }.sorted {
                    $0.due < $1.due
                  }
                  VStack(spacing: 2) {
                    ForEach(items) { item in event(item) }
                  }.padding(2).frame(maxWidth: .infinity, minHeight: 52, alignment: .top)
                    .background(
                      .primary.opacity(key == Clock.today ? 0.043 : 0.022),
                      in: RoundedRectangle(cornerRadius: 5)
                    )
                    .background {
                      Rectangle().fill(.clear).contentShape(Rectangle()).onTapGesture { pt in
                        store.composerDeadline = Clock.date(key, h * 60 + (pt.y > 26 ? 30 : 0))
                        store.focusID = UUID()
                      }
                    }
                    .contentShape(Rectangle())
                    .dropDestination(for: String.self) { ids, pt in
                      reschedule(ids, key, h * 60 + (pt.y > 26 ? 30 : 0))
                    }
                }
              }.id(h)
            }
          } header: {
            HStack(spacing: 3) {
              Color.clear.frame(width: 46)
              ForEach(0..<count, id: \.self) { n in
                let d = Clock.add(first, n)
                Button {
                  store.day = d
                  store.period = 0
                } label: {
                  Text(d, format: .dateTime.weekday().day()).fontWeight(.medium).foregroundStyle(
                    Clock.key(d) == Clock.today ? Color.accentColor : Color.primary
                  ).frame(maxWidth: .infinity)
                }.buttonStyle(.plain)
              }
            }.frame(height: 34).background(.background)
          }
        }
      }.onAppear { scroll.scrollTo(8, anchor: .top) }
    }
  }
}
