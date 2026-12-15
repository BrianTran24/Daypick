import SwiftUI

struct TaskControl: ViewModifier {
  let active: Bool
  @State private var hovered = false
  func body(content: Content) -> some View {
    content.font(.callout.weight(.medium)).lineLimit(1)
      .foregroundStyle(active ? Color.primary : Color.primary.opacity(0.68))
      .padding(.horizontal, 9).frame(height: 28)
      .background(.primary.opacity(hovered ? 0.095 : 0.045), in: Capsule())
      .contentShape(Capsule()).onHover { hovered = $0 }
  }
}

struct PriorityFlag: View {
  let priority: Int
  var body: some View {
    Image(systemName: "flag.fill").foregroundStyle(priorityTints[priority])
      .accessibilityHidden(true)
  }
}

struct PriorityLabel: View {
  let priority: Int
  var body: some View {
    HStack(spacing: 4) {
      PriorityFlag(priority: priority)
      Text(priorities[priority])
    }.accessibilityElement(children: .ignore)
      .accessibilityLabel(priorities[priority] + "优先级")
  }
}

/// Non-board pages share a single entry point for new pending tasks.
struct TaskActionBar<Content: View>: View {
  @EnvironmentObject private var store: Store
  @State private var showing = false
  @ViewBuilder let content: Content

  var body: some View {
    HStack(spacing: 12) {
      content
      Button {
        showing.toggle()
      } label: {
        let plus = Image(systemName: "plus")
          .font(.system(size: 16, weight: .semibold))
          .foregroundStyle(.tint).frame(width: 32, height: 32)
          .contentShape(Circle())
        if #available(macOS 26, *) {
          plus.glassEffect(.regular.interactive(), in: .circle)
        } else {
          plus.background(.regularMaterial, in: Circle())
        }
      }
      .buttonStyle(.plain).fixedSize()
      .accessibilityLabel("添加卡片").accessibilityValue(store.hasTaskDraft ? "有未完成的草稿" : "")
      .help(store.hasTaskDraft ? "继续编辑草稿  ⌘N" : "添加卡片  ⌘N")
      .popover(isPresented: $showing, arrowEdge: .bottom) {
        if let workspace = store.workspace {
          Composer(workspace: workspace)
        }
      }
    }
    .padding(.leading, 12).padding(.trailing, 7).frame(height: 45)
    .background(.primary.opacity(0.04), in: .rect(cornerRadius: 16))
    .onChange(of: store.focusID) { showing = true }
    .onChange(of: store.panel?.id) { if store.panel != nil { showing = false } }
  }
}

struct BoardAddCard: View {
  @Environment(\.boardColumns) private var columns
  @EnvironmentObject private var store: Store
  let status: Int
  @Binding var activeColumn: Int?
  @State private var hovered = false

  private var presented: Binding<Bool> {
    Binding(
      get: { activeColumn == status },
      set: { if !$0 && activeColumn == status { activeColumn = nil } })
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    let active = hovered || activeColumn == status
    Button {
      activeColumn = status
    } label: {
      let plus = Image(systemName: "plus")
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(active ? statusTint(status) : Color.primary.opacity(0.66))
        .frame(maxWidth: .infinity).frame(height: 32)
        .contentShape(shape)
      if #available(macOS 26, *) {
        plus.glassEffect(.regular.interactive(), in: shape)
      } else {
        plus.background(.regularMaterial, in: shape)
      }
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .accessibilityLabel("添加卡片，" + columns.column(status).name)
    .accessibilityValue(store.hasTaskDraft ? "有未完成的草稿" : "")
    .help((store.hasTaskDraft ? "继续编辑草稿" : "添加卡片") + " · " + columns.column(status).name)
    .popover(isPresented: presented, arrowEdge: .bottom) {
      if let workspace = store.workspace {
        Composer(workspace: workspace, column: status)
      }
    }
  }
}

private enum Field: Hashable { case main, branch, assignee, deadline, priority, tags }

private struct Composer: View {
  @EnvironmentObject private var store: Store
  @Environment(\.dismiss) private var dismiss
  @FocusState private var focus: Bool
  @State private var field: Field?
  private enum Flow { case manual, guided, quickAdd }
  @State private var flow: Flow = .manual
  let workspace: Workspace
  var column: Int?

  private var line: Space? {
    workspace.lines.first { $0.id == store.taskTarget?.repoId }
  }
  private var branch: Branch? {
    line?.branches.dropFirst().first { $0.id == store.taskTarget?.branchId }
  }
  private func start() {
    guard !store.draft.clean.isEmpty else { return }
    flow = .guided
    field = .main
  }

  private func submit() {
    guard !store.draft.clean.isEmpty else {
      focus = true
      return
    }
    guard line != nil else {
      start()
      return
    }
    if store.entryError != nil {
      field = nil
      focus = true
      return
    }
    guard store.composerDeadline != nil else {
      flow = .quickAdd
      field = .deadline
      return
    }
    field = nil
    store.add(in: column ?? 0)
  }

  private func advance(_ next: Field) {
    field = flow == .guided ? next : nil
  }
  private var afterBranch: Field {
    store.profile.directory?.members.isEmpty == false ? .assignee : .deadline
  }

  var body: some View {
    VStack(spacing: 0) {
      VStack(spacing: 10) {
        HStack(spacing: 8) {
          if let column {
            TaskStatusIcon(status: column, size: 18).help(workspace.space.boardColumns.column(column).name)
          }
          TextField("任务名称", text: $store.draft)
            .textFieldStyle(.plain).font(DaypickStyle.inputTitle).focused($focus)
            .onSubmit(start)
            .help("回车选择主线和任务选项，⌘↩ 快速添加。可输入 明天 15:00 高 // 备注")
          Button {
            dismiss()
          } label: {
            Image(systemName: "xmark").font(.callout.weight(.semibold))
              .foregroundStyle(.secondary).frame(width: 24, height: 24)
          }.buttonStyle(MenuRow()).help("收起并保留草稿").accessibilityLabel("收起添加卡片")
        }.padding(.leading, 6)
        if let error = store.entryError {
          Text(error).font(.caption).foregroundStyle(.red)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        HStack(spacing: 3) {
          controls
          Spacer()
          Button(action: submit) {
            Image(systemName: "arrow.up.circle.fill").font(.system(size: 24))
              .foregroundStyle(.tint).frame(width: 31, height: 31)
          }
          .buttonStyle(.plain).keyboardShortcut(.return, modifiers: .command)
          .disabled(store.draft.clean.isEmpty || field == .deadline)
          .help(store.composerDeadline == nil ? "请设置截止时间  ⌘↩" : "添加任务  ⌘↩").accessibilityLabel("确认添加任务")
        }
      }
      .padding(12)
      if let field {
        panel(field).id(field)
          .frame(maxWidth: .infinity)
          .background(.primary.opacity(0.035), in: .rect(cornerRadius: 14))
          .padding([.horizontal, .bottom], 8)
      }
    }
    .frame(width: 336).fixedSize(horizontal: false, vertical: true)
    .font(DaypickStyle.body).fontDesign(.rounded)
    .onAppear { focus = true }
    .onExitCommand {
      if field == nil { dismiss() } else { field = nil }
    }
    .onChange(of: store.focusID) {
      field = nil
      focus = true
    }
    .onChange(of: field) { if field == nil { focus = true } }
  }

  @ViewBuilder private var controls: some View {
    icon(.main, "square.stack", "square.stack.fill", "主线", line?.lineTitle)
    if let line, line.branches.count > 1 {
      icon(.branch, "arrow.triangle.branch", nil, "支线", branch?.name)
    }
    icon(.assignee, "person.2", "person.2.fill", "负责人",
      store.draftAssignees.isEmpty ? nil : store.draftAssignees.labels)
    icon(
      .deadline, "calendar", "calendar.circle.fill", "截止时间（必填）",
      store.composerDeadline.map(Clock.stamp))
    icon(.priority, "flag", "flag.fill", "优先级", priorities[store.priority])
      .tint(priorityTints[store.priority])
    icon(
      .tags, "tag", "tag.fill", "标签",
      store.tags.isEmpty ? nil : store.tags.map(\.name).joined(separator: "、"))
  }

  private func icon(
    _ option: Field, _ outline: String, _ filled: String?, _ name: String, _ value: String?
  ) -> some View {
    Button {
      flow = .manual
      field = field == option ? nil : option
    } label: {
      ZStack {
        if value == nil {
          Image(systemName: outline).foregroundStyle(.secondary)
        } else if let filled {
          Image(systemName: filled).foregroundStyle(.tint)
            .font(.system(size: option == .deadline ? 19 : 15, weight: .medium))
        } else {
          Circle().fill(.tint).frame(width: 18, height: 18)
            .overlay {
              Image(systemName: outline).font(.system(size: 11, weight: .bold)).foregroundStyle(
                .black)
            }
        }
      }.font(.system(size: 15, weight: .medium)).frame(width: 31, height: 31)
    }
    .buttonStyle(MenuRow(selected: field == option))
    .accessibilityLabel(name).accessibilityValue(value ?? "未设置")
    .help(value.map { name + " · " + $0 } ?? "选择" + name)
  }

  @ViewBuilder private func panel(_ field: Field) -> some View {
    switch field {
    case .main:
      let options = workspace.lines.map { line in
        Choice(
          id: line.id, text: line.lineTitle,
          detail: line.branches.count > 1 ? "\(line.branches.count - 1) 条支线" : "")
      }
      ChoicePanel(title: "选择主线", options: options, selected: line?.id) { id in
        guard let chosen = workspace.lines.first(where: { $0.id == id }) else { return }
        let keep = line?.id == id ? branch?.id : nil
        store.taskTarget = Selection(repoId: id, branchId: keep ?? "main")
        advance(chosen.branches.count > 1 ? .branch : afterBranch)
      }
    case .branch:
      if let line {
        let options =
          [Choice(id: "main", text: "不选支线", detail: "留在主线")]
          + line.branches.dropFirst().map { Choice(id: $0.id, text: $0.name) }
        ChoicePanel(title: "选择支线", options: options, selected: branch?.id ?? "main") { id in
          store.taskTarget = Selection(repoId: line.id, branchId: id)
          advance(afterBranch)
        }
      }
    case .assignee:
      MemberPicker(selection: $store.draftAssignees) { advance(.deadline) }
    case .deadline:
      DeadlinePanel(
        value: store.composerDeadline, mode: flow == .quickAdd ? .quickAdd : .create,
        cancel: { self.field = nil }
      ) { date in
        store.composerDeadline = date
        if flow == .quickAdd { submit() } else { advance(.priority) }
      }
    case .priority:
      let options = priorityOrder.map {
        Choice(id: String($0), text: priorities[$0], flag: $0)
      }
      ChoicePanel(title: "优先级", options: options, selected: String(store.priority)) { id in
        store.draftPriority = Int(id)
        advance(.tags)
      }
    case .tags:
      TagPanel(
        tags: $store.tags, saved: workspace.tagOptions, finish: flow == .guided ? submit : nil,
        close: { self.field = nil })
    }
  }
}

private struct Choice: Identifiable {
  let id, text: String
  var detail = ""
  var flag: Int? = nil
}

private struct ChoicePanel: View {
  let title: String
  let options: [Choice]
  let selected: String?
  let choose: (String) -> Void
  @State private var cursor: String?
  @FocusState private var focused: Bool

  private var current: String? { cursor ?? selected ?? options.first?.id }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(title).font(DaypickStyle.heading)
        Spacer()
        Image(systemName: "arrow.up.arrow.down")
        Image(systemName: "return")
      }.foregroundStyle(.secondary).font(.caption).padding(.horizontal, 8)
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(options) { choice in
              Button {
                choose(choice.id)
              } label: {
                HStack(spacing: 8) {
                  if let level = choice.flag { PriorityFlag(priority: level) }
                  Text(choice.text).lineLimit(1)
                  Spacer()
                  if !choice.detail.isEmpty {
                    Text(choice.detail).font(.caption).foregroundStyle(.secondary)
                  }
                  if selected == choice.id { Image(systemName: "checkmark").foregroundStyle(.tint) }
                }.padding(.horizontal, 10).frame(height: DaypickStyle.menuRow)
              }.buttonStyle(MenuRow(selected: current == choice.id)).help(choice.text)
            }
          }
        }
        .frame(height: CGFloat(min(7, options.count)) * DaypickStyle.menuRow)
        .onChange(of: current, initial: true) { if let current { proxy.scrollTo(current) } }
      }
    }
    .font(DaypickStyle.body).padding(10).frame(width: 270)
    .focusable().focusEffectDisabled().focused($focused)
    .onAppear { focused = true }
    .onKeyPress(keys: [.upArrow, .downArrow, .return]) { key in
      guard let index = options.firstIndex(where: { $0.id == current }) else { return .ignored }
      if key.key == .return {
        choose(options[index].id)
      } else {
        let delta = key.key == .upArrow ? -1 : 1
        cursor = options[(index + options.count + delta) % options.count].id
      }
      return .handled
    }
  }
}
