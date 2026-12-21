import SwiftUI

struct DeadlinePanel: View {
  @Environment(\.dismiss) private var dismiss
  @State private var selection: Date
  @State private var month: Date
  private let canClear: Bool
  enum Mode { case edit, create, quickAdd }
  private let mode: Mode
  private let cancel: (() -> Void)?
  @FocusState private var gridFocused: Bool
  private let commit: (Date?) -> Void
  private let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)

  init(
    value: Date?, mode: Mode = .edit, cancel: (() -> Void)? = nil,
    commit: @escaping (Date?) -> Void
  ) {
    // Only confirmation or an explicit clear commits this copy.
    let initial = value ?? Clock.date(Clock.today, 1439)
    _selection = State(initialValue: initial)
    _month = State(initialValue: Clock.first(initial, .month))
    canClear = mode == .edit && value != nil
    self.mode = mode
    self.cancel = cancel
    self.commit = commit
  }

  private func choose(_ day: Date) {
    selection = Clock.date(Clock.key(day), Clock.minutes(selection))
    month = Clock.first(day, .month)
  }

  var body: some View {
    VStack(spacing: 14) {
      HStack {
        Text(mode == .edit ? L("Due date") : L("Deadline (required)")).font(DaypickStyle.heading)
        Spacer()
        Text(selection, format: .dateTime.month().day().weekday(.wide))
          .foregroundStyle(.secondary).font(DaypickStyle.detail)
      }
      let today = Clock.calendar.startOfDay(for: Date())
      Switcher(
        title: L("Quick dates"), options: [0, 1, 2],
        selection: Binding(
          get: {
            Clock.calendar.dateComponents(
              [.day], from: today, to: Clock.calendar.startOfDay(for: selection)
            ).day ?? -1
          },
          set: { choose(Clock.add(today, $0)) }
        ),
        expand: true
      ) { [L("Today"), L("Tomorrow"), L("In 2 days")][$0] }
      VStack(spacing: 7) {
        DateSwitcher(
          unit: .month,
          label: month.formatted(.dateTime.locale(Localization.shared.locale).year().month(.wide))
        ) { month = Clock.add(month, $0, .month) }
        let first = Clock.first(month, .weekOfYear)
        LazyVGrid(columns: columns, spacing: 3) {
          ForEach(0..<7, id: \.self) { index in
            Text(Clock.add(first, index), format: .dateTime.weekday(.narrow)).font(.caption).foregroundStyle(.secondary).frame(height: 22)
          }
          ForEach(0..<42, id: \.self) { offset in
            dayButton(Clock.add(first, offset))
          }
        }
        .focusable().focusEffectDisabled().focused($gridFocused)
        .onAppear { gridFocused = true }
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { key in
          let delta: Int
          switch key.key {
          case .leftArrow: delta = -1
          case .rightArrow: delta = 1
          case .upArrow: delta = -7
          default: delta = 7
          }
          choose(Clock.add(selection, delta))
          return .handled
        }
      }
      HStack(spacing: 7) {
        Image(systemName: "clock").foregroundStyle(.secondary)
        Text(L("Time"))
        Spacer()
        Button(L("End of day")) {
          selection = Clock.date(Clock.key(selection), 1439)
        }
        .font(.caption).buttonStyle(.plain).foregroundStyle(.secondary)
        DatePicker(L("Deadline"), selection: $selection, displayedComponents: .hourAndMinute)
          .datePickerStyle(.field).labelsHidden().fixedSize()
      }.padding(.horizontal, 10).frame(height: 38)
        .background(.primary.opacity(0.045), in: .rect(cornerRadius: 10))
      HStack(spacing: 10) {
        if canClear {
          Button(L("Clear")) { commit(nil) }.buttonStyle(.plain).foregroundStyle(.secondary)
        }
        Spacer()
        Button(L("Cancel")) {
          if let cancel { cancel() } else { dismiss() }
        }.keyboardShortcut(.cancelAction)
        Button(mode == .quickAdd ? L("Add Task") : L("Confirm")) { commit(selection) }
          .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
      }.controlSize(.regular)
    }
    .buttonStyle(.automatic).padding(18).frame(width: 318)
    .font(DaypickStyle.body).fontDesign(.rounded)
  }

  private func dayButton(_ date: Date) -> some View {
    let active = Clock.calendar.isDate(date, inSameDayAs: selection)
    let today = Clock.calendar.isDateInToday(date)
    let current = Clock.calendar.isDate(date, equalTo: month, toGranularity: .month)
    return Button {
      choose(date)
    } label: {
      Text(String(Clock.calendar.component(.day, from: date)))
        .font(DaypickStyle.body.weight(active || today ? .bold : .regular)).monospacedDigit()
        .foregroundStyle(active ? Color.black : Color.primary.opacity(current ? 1 : 0.36))
        .frame(width: 29, height: 29)
        .background {
          if active {
            Circle().fill(.tint)
          } else if today {
            Circle().strokeBorder(.tint, lineWidth: 1)
          }
        }.frame(maxWidth: .infinity).contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityLabel(Text(date, format: .dateTime.year().month().day().weekday()))
      .accessibilityAddTraits(active ? .isSelected : [])
  }
}
