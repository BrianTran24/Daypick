import SwiftUI

struct BoardInspector: View {
  let item: Item?
  let owner: Selection?
  let line: Space
  let snapshot: TaskSnapshot?
  @Binding var shown: Bool
  let move: (Item, Int) -> Void

  private struct Key: Hashable {
    let owner: Selection
    let task: String
  }

  var body: some View {
    Group {
      if let snapshot {
        SnapshotInspector(task: snapshot.task, branch: line.name(snapshot.branch), shown: $shown)
          .id(snapshot.id)
      } else if let item, let owner {
        let key = Key(owner: owner, task: item.id)
        InspectorContent(
          task: item, line: line.displayLineTitle, branch: owner.branchId == "main" ? nil : line.name(owner.branchId),
          owner: owner, shown: $shown,
          status: Binding(get: { item.status }, set: { move(item, $0) }))
          .id(key)
      } else {
        VStack(spacing: 10) {
          Image(systemName: "rectangle.stack").font(.title2)
          Text(L("No card selected")).font(DaypickStyle.heading)
        }.foregroundStyle(Color.primary.opacity(0.64))
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .overlay(alignment: .topTrailing) {
            InspectorCloseButton(shown: $shown).padding(.top, 14).padding(.trailing, 12)
          }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityElement(children: .contain).accessibilityLabel(L("Card details"))
  }
}

private struct InspectorCloseButton: View {
  @Binding var shown: Bool
  var body: some View {
    Button { shown = false } label: {
      Image(systemName: "xmark").frame(width: 26, height: 26)
    }.buttonStyle(MenuRow()).foregroundStyle(Color.primary.opacity(0.64))
      .help(L("Hide details")).accessibilityLabel(L("Hide details"))
  }
}

// Render historical values directly, without any bindings to the current task.
private struct SnapshotInspector: View {
  @EnvironmentObject private var store: Store
  @Environment(\.boardColumns) private var columns
  let task: Item
  let branch: String
  @Binding var shown: Bool

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Label(L("Task snapshot · Read-only"), systemImage: "clock.arrow.circlepath")
        Spacer()
        InspectorCloseButton(shown: $shown)
      }
      .foregroundStyle(.secondary).padding(.top, 14).padding(.bottom, 4)
      FadingScrollView {
        VStack(alignment: .leading, spacing: 16) {
          Text(task.title).font(.system(size: 17, weight: .semibold, design: .rounded))
          HStack {
            TaskStatusIcon(status: task.status)
            Text(columns.column(task.status).displayName)
          }
          Label(branch, systemImage: "arrow.triangle.branch")
          Label(task.assignees.isEmpty ? L("Unassigned") : store.assigneeLabels(task.assignees), systemImage: "person.2")
          Label(task.deadline.map(Clock.stamp) ?? L("No deadline"), systemImage: "calendar")
          Label { Text(L("%1$@ priority", L(priorities[task.priority]))) } icon: { PriorityFlag(priority: task.priority) }
          if !task.selectedTags.isEmpty {
            Label(task.selectedTags.map(\.name).joined(separator: L("List separator")), systemImage: "tag")
          }
          if !task.notes.isEmpty {
            Label(L("Notes"), systemImage: "text.alignleft").foregroundStyle(.secondary)
            Text(task.notes)
          }
        }
        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
      }
    }.padding(.horizontal, 16)
  }
}

private struct InspectorContent: View {
  @Environment(\.boardColumns) private var columns
  @EnvironmentObject private var store: Store
  let task: Item
  let line: String
  let branch: String?
  let owner: Selection
  @Binding var shown: Bool
  @Binding var status: Int
  @State private var deleting = false
  @State private var deadlineOpen = false
  @State private var tagsOpen = false
  private enum Field { case title, notes }
  @FocusState private var editing: Field?
  // Keep incomplete input (including spaces between words) in the field only.
  @State private var titleInput: String?

  private func field<Value>(_ path: WritableKeyPath<Item, Value>) -> Binding<Value> {
    Binding(
      get: { store.inspectorItem(task, owner: owner)[keyPath: path] },
      set: { store.editInspector(task.id, owner: owner, path, to: $0) })
  }

  private var title: Binding<String> {
    Binding(
      get: { titleInput ?? task.title },
      set: { titleInput = $0; store.editInspector(task.id, owner: owner, \.title, to: $0) })
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      FadingScrollView {
        VStack(alignment: .leading, spacing: 18) {
          VStack(alignment: .leading, spacing: 14) {
            TextField(L("Task name"), text: title, axis: .vertical)
              .textFieldStyle(.plain).font(.system(size: 17, weight: .semibold, design: .rounded))
              .accessibilityLabel(L("Task name")).focused($editing, equals: .title)
              .onSubmit { editing = nil }
            if columns.count == 3 && columns.allSatisfy({ $0.displayName.count <= 3 }) {
              Switcher(
                title: L("Status"), options: columns.map(\.id), selection: $status, expand: true,
                leading: { TaskStatusIcon(status: $0) }
              ) { columns.column($0).displayName }
            } else {
              Menu {
                ForEach(columns) { list in
                  Button(list.displayName, systemImage: list.icon) { status = list.id }
                }
              } label: {
                HStack {
                  TaskStatusIcon(status: status)
                  Text(columns.column(status).displayName).lineLimit(1)
                  Spacer()
                  Image(systemName: "chevron.up.chevron.down").foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10).frame(height: 32)
                .background(.primary.opacity(0.06), in: Capsule())
              }
              .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
              .accessibilityLabel(L("Status, ") + columns.column(status).displayName)
            }
          }
          VStack(spacing: 2) {
            AssigneeRow(members: field(\.assignees))
            deadlineRow
            tagRow
          }
          VStack(alignment: .leading, spacing: 8) {
            let priority = field(\.priority)
            Label {
              Text(L("Priority")).foregroundStyle(Color.primary.opacity(0.64))
            } icon: {
              PriorityFlag(priority: priority.wrappedValue)
            }
            Switcher(
              title: L("Priority"), options: priorityOrder, selection: priority,
              expand: true
            ) { L(priorities[$0]) }
          }
          VStack(alignment: .leading, spacing: 10) {
            Label(L("Notes"), systemImage: "text.alignleft").foregroundStyle(Color.primary.opacity(0.64))
            TextField(L("Add notes"), text: field(\.notes), axis: .vertical)
              .textFieldStyle(.plain).lineLimit(4...).focused($editing, equals: .notes)
              .padding(12)
              .background(Color.primary.opacity(editing == .notes ? 0.13 : 0.09), in: .rect(cornerRadius: 12))
              .accessibilityLabel(L("Notes"))
          }
        }.padding(.horizontal, 16).padding(.vertical, 12)
      }
    }
    .onChange(of: editing) { old, _ in
      if old == .title { titleInput = nil }
      if old != nil { store.flushInspector() }
    }
    .onChange(of: shown && store.page.supportsInspector) { _, visible in
      if !visible {
        editing = nil
        titleInput = nil
        store.flushInspector()
      }
    }
    .onDisappear { store.flushInspector() }
    .alert(L("Delete “%1$@”?", task.title), isPresented: $deleting) {
      Button(L("Delete"), role: .destructive) {
        store.change("remove", ["id": task.id], undo: L("Task deleted"))
      }
      Button(L("Cancel"), role: .cancel) {}
    }
  }

  private var header: some View {
    HStack(spacing: 6) {
      HStack(spacing: 5) {
        Image(systemName: "square.stack")
        Text(line)
        if let branch {
          Image(systemName: "chevron.right").font(.caption2)
          Image(systemName: "arrow.triangle.branch")
          Text(branch)
        }
      }.font(DaypickStyle.detail).lineLimit(1).truncationMode(.middle)
        .help([line, branch].compactMap { $0 }.joined(separator: " / "))
      Spacer(minLength: 0)
      Button { deleting = true } label: {
        Image(systemName: "trash").frame(width: 26, height: 26)
      }.help(L("Delete task")).accessibilityLabel(L("Delete task"))
      InspectorCloseButton(shown: $shown)
    }
    .buttonStyle(MenuRow()).foregroundStyle(Color.primary.opacity(0.64))
    .padding(.leading, 16).padding(.trailing, 12).padding(.top, 14).padding(.bottom, 4)
  }

  private var deadlineRow: some View {
    Button { deadlineOpen = true } label: {
      HStack {
        Label(L("Due date"), systemImage: "calendar").foregroundStyle(Color.primary.opacity(0.64))
        Spacer()
        if let deadline = task.deadline {
          Text(Clock.stamp(deadline)).monospacedDigit()
            .foregroundStyle(task.status != 2 && deadline < Date() ? Color.red : Color.primary)
        } else {
          Text(L("Not set")).foregroundStyle(Color.primary.opacity(0.48))
        }
      }.frame(minHeight: 32)
    }.buttonStyle(MenuRow())
      .popover(isPresented: $deadlineOpen) {
        DeadlinePanel(value: task.deadline) { date in
          field(\.deadline).wrappedValue = date
          deadlineOpen = false
        }
      }
  }

  private var tagRow: some View {
    let tags = task.selectedTags
    return Button { tagsOpen = true } label: {
      HStack(alignment: .top) {
        Label(L("Tags"), systemImage: "tag").foregroundStyle(Color.primary.opacity(0.64)).fixedSize()
        Spacer()
        if tags.isEmpty {
          Text(L("Not set")).foregroundStyle(Color.primary.opacity(0.48))
        } else {
          TagRows {
            ForEach(tags) { tag in
              HStack(spacing: 6) {
                Circle().fill(tag.tint).frame(width: 8, height: 8)
                Text(tag.name).lineLimit(1).help(tag.name)
              }
            }
          }
        }
      }.padding(.vertical, 8).frame(minHeight: 32)
    }.buttonStyle(MenuRow())
      .accessibilityLabel(L("Tags, ") + (tags.isEmpty ? L("Not set") : tags.map(\.name).joined(separator: L("List separator"))))
      .popover(isPresented: $tagsOpen) {
        TagPanel(tags: field(\.selectedTags))
      }
  }
}

/// Wrap whole tags, keeping each colored dot with its name.
private struct TagRows: Layout {
  private func rows(width: CGFloat, subviews: Subviews) -> [CGRect] {
    var x: CGFloat = 0, y: CGFloat = 0, bottom: CGFloat = 0
    return subviews.map { view in
      let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
      if x > 0 && x + size.width > width {
        x = 0
        y = bottom + 6
      }
      let rect = CGRect(origin: CGPoint(x: x, y: y), size: size)
      x = rect.maxX + 10
      bottom = max(bottom, rect.maxY)
      return rect
    }
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let frames = rows(width: proposal.width ?? .infinity, subviews: subviews)
    return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    for (view, frame) in zip(subviews, rows(width: bounds.width, subviews: subviews)) {
      view.place(
        at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
        proposal: ProposedViewSize(frame.size))
    }
  }
}
