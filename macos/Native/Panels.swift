import SwiftUI

struct CreatePanel: View {
  @EnvironmentObject private var store: Store
  let naming: Naming
  @State private var name = ""
  @FocusState private var focused: Bool

  private var title: String {
    switch naming {
    case .story: "新增故事"
    case .editStory: "编辑故事"
    case .line: "新建主线"
    case .editLine: "编辑主线"
    case .branch: "新建支线"
    }
  }
  private var editing: Bool {
    switch naming {
    case .editStory, .editLine: true
    default: false
    }
  }
  private func save() {
    var fields = ["name": name.clean]
    let action: String
    switch naming {
    case .story: action = "project"
    case .editStory(let story):
      action = "renameSpace"
      fields["space"] = story.id
    case .line(let id):
      action = "newLine"
      fields["space"] = id
    case .editLine(let line):
      action = "renameLine"
      fields["space"] = line.storyID
      fields["repo"] = line.id
    case .branch(let line):
      action = "branch"
      fields["repo"] = line.id
    }
    if store.change(action, fields) { store.panel = nil }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(title).font(DaypickStyle.panelTitle)
      TextField("名称", text: $name).focused($focused)
      if case .branch(let line) = naming {
        Text("与「" + line.lineTitle + "」并行，从第一个任务创建时开始绘制支线。")
          .foregroundStyle(.secondary)
      }
      HStack {
        Spacer()
        Button("取消") { store.panel = nil }.keyboardShortcut(.cancelAction)
        Button(editing ? "保存" : "创建", action: save).keyboardShortcut(.defaultAction)
          .disabled(name.clean.isEmpty || name.clean.count > 28)
      }
    }.onAppear {
      if case .editStory(let story) = naming { name = story.name }
      if case .editLine(let line) = naming { name = line.lineTitle }
      focused = true
    }
  }
}

struct DeleteStoryPanel: View {
  @EnvironmentObject private var store: Store
  let story: Story
  let last: Bool
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("删除故事「\(story.name)」？").font(DaypickStyle.panelTitle)
      Text(
        "将移除 \(story.lines.count) 条主线、\(story.lines.reduce(0) { $0 + $1.branches.count - 1 }) 条支线、\(story.taskCount) 项任务及全部历史记录。"
      )
      if last { Text("删除后将创建一个空白故事。").foregroundStyle(.secondary) }
      HStack {
        Spacer()
        Button("取消") { store.panel = nil }.keyboardShortcut(.cancelAction)
        Button("删除故事", role: .destructive) {
          if store.change("deleteSpace", ["space": story.id], undo: "故事已删除") { store.panel = nil }
        }
      }
    }
  }
}

struct TaskEditor: View {
  @EnvironmentObject var store: Store
  let original: Item
  @State private var item: Item
  @State private var confirm = false
  @State private var remove = false
  init(item: Item) {
    original = item
    _item = State(initialValue: item)
  }
  func close() { if item != original { confirm = true } else { store.panel = nil } }
  func save() {
    if store.saveTask(item) { store.panel = nil }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("编辑任务").font(DaypickStyle.panelTitle)
        if let origin = store.workspace?.taskScope.origins[item.id] {
          Label(origin, systemImage: "arrow.triangle.branch")
            .font(DaypickStyle.detail).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer()
        Button(action: close) { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
          .foregroundStyle(.secondary).keyboardShortcut(.cancelAction)
      }
      VStack(alignment: .leading, spacing: 14) {
        TextField("任务名称", text: $item.title).font(DaypickStyle.inputTitle)
        TextField("备注", text: $item.notes, axis: .vertical).lineLimit(3...8)
        AssigneeRow(members: $item.assignees)
        HStack(spacing: 12) {
          DeadlineButton(value: $item.deadline).fixedSize()
          TagButton(tags: $item.selectedTags)
        }
        HStack(spacing: 12) {
          Label { Text("优先级") } icon: { PriorityFlag(priority: item.priority) }
          Switcher(
            title: "优先级", options: priorityOrder, selection: $item.priority,
            expand: true
          ) { priorities[$0] }
        }
      }
      HStack {
        Button("删除", role: .destructive) { remove = true }
        Spacer()
        Button("取消") { close() }
        Button("保存") { save() }.keyboardShortcut(.defaultAction).disabled(
          item.title.clean.isEmpty)
      }
    }
    .alert("保存任务修改？", isPresented: $confirm) {
      Button("保存") { save() }.disabled(item.title.clean.isEmpty)
      Button("不保存", role: .destructive) { store.panel = nil }
      Button("继续编辑", role: .cancel) {}
    }
    .alert("删除此任务？", isPresented: $remove) {
      Button("删除", role: .destructive) {
        if store.change("remove", ["id": item.id], undo: "任务已删除") { store.panel = nil }
      }
      Button("取消", role: .cancel) {}
    }
  }
}
struct TaskSummary: View {
  @Environment(\.boardColumns) private var columns
  let items: [Item]
  var body: some View {
    ScrollView {
      VStack(spacing: 10) {
        ForEach(items) { t in
          HStack {
            TaskStatusIcon(status: t.status)
            Text(t.title)
            TagDots(tags: t.tags ?? [])
            Spacer()
            Text(columns.column(t.status).name).foregroundStyle(.secondary)
          }
        }
      }
    }.frame(height: min(CGFloat(items.count) * 32, 210))
  }
}
struct ClosePanel: View {
  @EnvironmentObject var store: Store
  let repo: String, branch: Branch, deleting: Bool
  var body: some View {
    let target = Selection(repoId: repo, branchId: branch.id)
    let pending = branch.tasks.filter { $0.status != 2 }
    VStack(alignment: .leading, spacing: 16) {
      Text((deleting ? "删除" : "完成") + "支线「" + branch.name + "」？").font(DaypickStyle.panelTitle)
      if !pending.isEmpty {
        Text("还有 \(pending.count) 项任务未完成，是否全部标为已完成？")
        TaskSummary(items: pending)
          .environment(\.boardColumns,
            store.workspace?.repos.first { $0.id == repo }?.boardColumns ?? BoardColumn.defaults)
      }
      Text(deleting ? "删除后只保留变更记录，原任务不变。" : "完成后支线将归档，原任务不变。").foregroundStyle(.secondary)
      HStack {
        Button("取消") { store.panel = nil }.keyboardShortcut(.cancelAction)
        Spacer()
        if deleting {
          Button(pending.isEmpty ? "删除支线" : "直接删除", role: .destructive) {
            store.closeBranch(true, false, target: target)
          }
        }
        if !pending.isEmpty {
          Button(deleting ? "全部完成后删除" : "全部完成并归档") {
            store.closeBranch(deleting, true, target: target)
          }
        }
      }
    }
  }
}
struct ArchivePanel: View {
  @EnvironmentObject var store: Store
  let archive: Archive
  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text(archive.name).font(DaypickStyle.panelTitle)
      if let items = archive.tasks { TaskSummary(items: items) } else { Text("已合并，可在主支线图中查看变更记录。") }
      HStack {
        Spacer()
        Button("关闭") { store.panel = nil }.keyboardShortcut(.cancelAction)
      }
    }
  }
}
struct Change: Decodable, Identifiable {
  let id, kind: String
  let conflict: Bool
  let base, local, target: Item?
}
struct MergePanel: View {
  @Environment(\.boardColumns) private var columns
  @EnvironmentObject var store: Store
  @State var changes = [Change]()
  @State var choices = [String: String]()
  @State var loaded = false
  func description(_ t: Item?) -> String {
    guard let t else { return "已删除" }
    let tags = (t.tags ?? []).map(\.name).joined(separator: "、")
    return [t.title, columns.column(t.status).name, t.stamp, priorities[t.priority] + "优先级", tags, t.notes].filter {
      !$0.isEmpty
    }.joined(separator: " · ")
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("合并变更").font(DaypickStyle.panelTitle)
      Text("将 \(changes.count) 项变更合入主线任务并关闭此支线。")
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          ForEach(changes) { c in
            VStack(alignment: .leading, spacing: 6) {
              Text(c.kind + " · " + (c.local?.title ?? c.base?.title ?? "")).bold()
              if c.conflict {
                Text("两边均有修改，请选择保留的版本。")
                ForEach(["main", "branch"], id: \.self) { side in
                  Button {
                    choices[c.id] = side
                  } label: {
                    HStack {
                      Image(systemName: choices[c.id] == side ? "checkmark.circle.fill" : "circle")
                      Text(
                        (side == "main" ? "主线任务 · " : "支线 · ")
                          + description(side == "main" ? c.target : c.local))
                    }
                  }.buttonStyle(.plain)
                }
              } else {
                if c.base != nil { Text(description(c.base)).foregroundStyle(.secondary) }
                Text(description(c.local))
              }
            }.frame(maxWidth: .infinity, alignment: .leading)
          }
        }
      }.frame(maxHeight: 300)
      HStack {
        Spacer()
        Button("取消") { store.panel = nil }.keyboardShortcut(.cancelAction)
        Button("确认合并") {
          if store.change("merge", ["choices": choices], undo: "支线已合并") { store.panel = nil }
        }
        .disabled(!loaded || changes.contains { $0.conflict && choices[$0.id] == nil })
      }
    }.onAppear {
      do {
        changes = try store.read("changes", as: [Change].self)
        loaded = true
      } catch { store.error = error.localizedDescription }
    }
  }
}
