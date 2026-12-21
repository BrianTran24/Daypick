import SwiftUI

private struct BoardColumnsKey: EnvironmentKey {
  static let defaultValue = BoardColumn.defaults
}

extension EnvironmentValues {
  var boardColumns: [BoardColumn] {
    get { self[BoardColumnsKey.self] }
    set { self[BoardColumnsKey.self] = newValue }
  }
}

struct TaskStatusIcon: View {
  @Environment(\.boardColumns) private var columns
  let status: Int
  var size: CGFloat = 16

  var body: some View {
    let color = statusTint(status)
    Image(systemName: columns.column(status).icon)
      .font(.system(size: size * 0.6, weight: status == 0 ? .semibold : .bold, design: .rounded))
      .foregroundStyle(color)
      .frame(width: size, height: size)
      .background(color.opacity(0.14), in: .rect(cornerRadius: size * 0.32))
      .accessibilityHidden(true)
  }
}

struct ColumnHeading: View {
  @EnvironmentObject private var store: Store
  let column: BoardColumn
  let count: Int
  @State private var hovered = false

  var body: some View {
    Button { store.panel = .column(column) } label: {
      HStack(spacing: 7) {
        TaskStatusIcon(status: column.id, size: 18)
        Text(column.displayName).font(DaypickStyle.title.weight(.semibold)).lineLimit(1)
        Text("\(count)").foregroundStyle(.secondary).font(DaypickStyle.detail).monospacedDigit()
        Spacer(minLength: 0)
        Image(systemName: "line.3.horizontal").foregroundStyle(.secondary).opacity(hovered ? 1 : 0)
      }
      .padding(.horizontal, 8).frame(height: 30).contentShape(Rectangle())
    }
    .buttonStyle(MenuRow()).onHover { hovered = $0 }
    .help(L("Click to edit “%1$@”. Drag left or right to reorder.", column.displayName))
    .accessibilityHint(L("Drag left or right to reorder lists"))
    .accessibilityLabel(L("Edit list, %1$@", column.displayName)).accessibilityValue(L("Tasks · %1$@", count))
  }
}

struct AddColumn: View {
  @EnvironmentObject private var store: Store
  @Environment(\.colorScheme) private var scheme
  @State private var hovered = false

  var body: some View {
    Button { store.panel = .column(nil) } label: {
      VStack(spacing: 6) {
        Image(systemName: "plus").font(.system(size: 16, weight: .medium))
          .frame(width: 32, height: 32)
          .background(.primary.opacity(0.055), in: Circle())
        Text(L("Add List")).font(DaypickStyle.heading)
      }
      .foregroundStyle(hovered ? Color.accentColor : Color.secondary)
      .padding(.top, 32)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .background(.black.opacity(scheme == .dark ? 0.15 : 0.023), in: .rect(cornerRadius: 22))
      .background(.tint.opacity(hovered ? 0.06 : 0), in: .rect(cornerRadius: 22))
      .contentShape(.rect(cornerRadius: 22))
    }
    .buttonStyle(.plain).onHover { hovered = $0 }
    .accessibilityLabel(L("Add List")).help(L("Add List"))
  }
}

struct ColumnEditor: View {
  @EnvironmentObject private var store: Store
  @Environment(\.boardColumns) private var columns
  let original: BoardColumn?
  @State private var name: String
  @State private var icon: String
  @State private var confirm = false
  @FocusState private var focused: Bool

  init(original: BoardColumn?) {
    self.original = original
    _name = State(initialValue: original?.displayName ?? "")
    _icon = State(initialValue: original?.icon ?? "list.bullet")
  }

  private var duplicate: Bool {
    let value = name.clean.lowercased()
    return columns.contains {
      $0.id != original?.id && ($0.name.lowercased() == value || $0.displayName.lowercased() == value)
    }
  }
  private var changed: Bool {
    name.clean != (original?.displayName ?? "") || icon != (original?.icon ?? "list.bullet")
  }
  private var valid: Bool { !name.clean.isEmpty && !duplicate }

  private func save() {
    guard valid else { return }
    var fields: [String: Any] = ["name": original?.savedName(name.clean) ?? name.clean, "icon": icon]
    if let original { fields["id"] = original.id }
    if store.change("saveColumn", fields) { store.panel = nil }
  }

  var body: some View {
    let color = statusTint(original?.id ?? columns.count)
    VStack(alignment: .leading, spacing: 16) {
      Text(original == nil ? L("Add List") : L("Edit List")).font(DaypickStyle.panelTitle)
      HStack(spacing: 10) {
        Image(systemName: icon).font(.system(size: 16, weight: .medium))
          .foregroundStyle(color).frame(width: 32, height: 32)
          .background(color.opacity(0.14), in: .rect(cornerRadius: 10))
        TextField(L("List name"), text: $name).textFieldStyle(.plain)
          .font(DaypickStyle.inputTitle).focused($focused).onSubmit(save)
          .accessibilityLabel(L("List name"))
      }.padding(8).background(.primary.opacity(0.045), in: .rect(cornerRadius: 14))
      if duplicate { Text(L("A list with this name already exists.")).foregroundStyle(.red) }
      Text(L("List icon")).font(DaypickStyle.heading).foregroundStyle(.secondary)
      LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 8), spacing: 8) {
        ForEach(BoardColumn.icons, id: \.0) { symbol, label in
          Button { icon = symbol } label: {
            Image(systemName: symbol).font(.system(size: 16, weight: .medium))
              .accessibilityHidden(true)
              .foregroundStyle(icon == symbol ? color : .primary.opacity(0.75))
              .frame(maxWidth: .infinity, minHeight: 36)
          }
          .buttonStyle(MenuRow(selected: icon == symbol)).tint(color)
          .accessibilityLabel(L(label)).help(L(label))
          .accessibilityRemoveTraits(icon == symbol ? [] : .isSelected)
        }
      }
      HStack {
        if original?.id == 2 {
          Text(L("Tasks here still count as completed")).foregroundStyle(.secondary)
        }
        Spacer()
        Button(L("Cancel")) {
          if changed { confirm = true } else { store.panel = nil }
        }.keyboardShortcut(.cancelAction)
        Button(original == nil ? L("Add") : L("Save"), action: save)
          .keyboardShortcut(.defaultAction).disabled(!valid)
      }
    }
    .onAppear { focused = true }
    .onChange(of: original?.displayName) { previous, next in
      if name == previous, let next { name = next }
    }
    .alert(L("Save changes to this list?"), isPresented: $confirm) {
      Button(L("Save"), action: save).disabled(!valid)
      Button(L("Don’t Save"), role: .destructive) { store.panel = nil }
      Button(L("Keep Editing"), role: .cancel) {}
    }
  }
}
