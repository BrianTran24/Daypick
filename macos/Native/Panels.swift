import SwiftUI

struct CreatePanel: View {
  @EnvironmentObject private var store: Store
  let naming: Naming
  @State private var name = ""
  @FocusState private var focused: Bool

  private var title: String {
    switch naming {
    case .story: L("新增故事")
    case .editStory: L("编辑故事")
    case .line: L("新建主线")
    case .editLine: L("编辑主线")
    case .branch: L("新建支线")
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
      if name.clean == line.displayLineTitle { store.panel = nil; return }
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
      TextField(L("名称"), text: $name).focused($focused)
      if case .story = naming, store.sync.repository != nil {
        Label(L("新故事仅保存在本机，不会上传到当前仓库。"), systemImage: "lock")
          .font(DaypickStyle.detail).foregroundStyle(.secondary)
      }
      if case .branch(let line) = naming {
        Text(L("与「%1$@」并行，从第一个任务创建时开始绘制支线。", line.displayLineTitle))
          .foregroundStyle(.secondary)
      }
      HStack {
        Spacer()
        Button(L("取消")) { store.panel = nil }.keyboardShortcut(.cancelAction)
        Button(editing ? L("保存") : L("创建"), action: save).keyboardShortcut(.defaultAction)
          .disabled(name.clean.isEmpty || name.clean.count > 28)
      }
    }.onAppear {
      if case .editStory(let story) = naming { name = story.name }
      if case .editLine(let line) = naming { name = line.displayLineTitle }
      focused = true
    }
  }
}

struct LeaveStoryPanel: View {
  @EnvironmentObject private var store: Store
  let story: Story
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(L("退出故事「%1$@」？", story.name)).font(DaypickStyle.panelTitle)
      Text(L("仅从这台 Mac 的故事列表移除，仓库和其他协作者的数据不变。"))
        .fixedSize(horizontal: false, vertical: true)
      if store.hasLocalChanges {
        Text(L("尚未同步的修改会先备份到本机，此故事的修改不会上传。"))
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        Spacer()
        Button(L("取消")) { store.panel = nil }.keyboardShortcut(.cancelAction)
        Button(L("退出故事")) {
          Task {
            do {
              try await store.leaveStory(story.id)
              store.panel = nil
            } catch { store.error = error.localizedDescription }
          }
        }
      }
    }.disabled(store.busy)
  }
}

struct DeleteStoryPanel: View {
  @EnvironmentObject private var store: Store
  let story: Story
  let last: Bool
  private var source: SyncInfo { store.scope(of: story.id) }
  private var onlyShared: Bool {
    source.shares(story.id) && store.workspace?.stories(in: source).count == 1
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      if let reason = source.deletionBlock(for: story.id, viewer: store.viewer(for: source)) {
        Text(L("无法删除「%1$@」", story.name)).font(DaypickStyle.panelTitle)
        Text(reason).fixedSize(horizontal: false, vertical: true)
        HStack {
          Spacer()
          Button(L("知道了")) { store.panel = nil }.keyboardShortcut(.defaultAction)
        }
      } else if onlyShared {
        Text(L("这是仓库中最后一个共享故事")).font(DaypickStyle.panelTitle)
        Text(L("如只想从本机移除「%1$@」，请先从头像菜单断开仓库连接，再删除本机副本。仓库数据会保留。", story.name))
          .fixedSize(horizontal: false, vertical: true)
        HStack {
          Spacer()
          Button(L("知道了")) { store.panel = nil }.keyboardShortcut(.defaultAction)
        }
      } else {
        confirmation
      }
    }
  }

  @ViewBuilder private var confirmation: some View {
    Text(L("删除故事「%1$@」？", story.name)).font(DaypickStyle.panelTitle)
    Text(
      L("将移除 %1$@ 条主线、%2$@ 条支线、%3$@ 项任务及全部历史记录。", story.lines.count, story.lines.reduce(0) { $0 + $1.branches.count - 1 }, story.taskCount)
    )
    if last { Text(L("删除后将创建一个空白故事。")).foregroundStyle(.secondary) }
    if source.shares(story.id) {
      Text(L("更新后，其他协作者也会在下次更新时移除这个故事。")).foregroundStyle(.secondary)
    }
    HStack {
      Spacer()
      Button(L("取消")) { store.panel = nil }.keyboardShortcut(.cancelAction)
      Button(L("删除故事"), role: .destructive) {
        if store.change("deleteSpace", ["space": story.id], undo: L("故事已删除")) { store.panel = nil }
      }
    }
  }
}

struct TaskSummary: View {
  @Environment(\.boardColumns) private var columns
  let items: [Item]
  var body: some View {
    FadingScrollView {
      VStack(spacing: 10) {
        ForEach(items) { t in
          HStack {
            TaskStatusIcon(status: t.status)
            Text(t.title)
            TagDots(tags: t.tags ?? [])
            Spacer()
            Text(columns.column(t.status).displayName).foregroundStyle(.secondary)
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
      Text(deleting ? L("删除支线「%1$@」？", branch.name) : L("完成支线「%1$@」？", branch.name)).font(DaypickStyle.panelTitle)
      if !pending.isEmpty {
        Text(L("还有 %1$@ 项任务未完成，是否全部标为已完成？", pending.count))
        TaskSummary(items: pending)
          .environment(\.boardColumns,
            store.workspace?.repos.first { $0.id == repo }?.boardColumns ?? BoardColumn.defaults)
      }
      Text(deleting ? L("删除后只保留变更记录，原任务不变。") : L("完成后支线将归档，原任务不变。")).foregroundStyle(.secondary)
      HStack {
        Button(L("取消")) { store.panel = nil }.keyboardShortcut(.cancelAction)
        Spacer()
        if deleting {
          Button(pending.isEmpty ? L("删除支线") : L("直接删除"), role: .destructive) {
            store.closeBranch(true, false, target: target)
          }
        }
        if !pending.isEmpty {
          Button(deleting ? L("全部完成后删除") : L("全部完成并归档")) {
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
      if let items = archive.tasks { TaskSummary(items: items) } else { Text(L("已合并，可在主支线图中查看变更记录。")) }
      HStack {
        Spacer()
        Button(L("关闭")) { store.panel = nil }.keyboardShortcut(.cancelAction)
      }
    }
  }
}
struct MergePanel: View {
  @Environment(\.boardColumns) private var columns
  @EnvironmentObject var store: Store
  @State var changes = [Change]()
  @State var choices = [String: String]()
  @State var loaded = false
  func description(_ t: Item?) -> String {
    guard let t else { return L("已删除") }
    let tags = (t.tags ?? []).map(\.name).joined(separator: L("、"))
    return [t.title, columns.column(t.status).displayName, t.stamp, L("%1$@优先级", L(priorities[t.priority])), tags, t.notes].filter {
      !$0.isEmpty
    }.joined(separator: " · ")
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(L("合并变更")).font(DaypickStyle.panelTitle)
      Text(L("将 %1$@ 项变更合入主线任务并关闭此支线。", changes.count))
      FadingScrollView {
        VStack(alignment: .leading, spacing: 18) {
          ForEach(changes) { c in
            VStack(alignment: .leading, spacing: 6) {
              Text(L(c.kind) + " · " + (c.local?.title ?? c.base?.title ?? "")).bold()
              if c.conflict {
                Text(L("两边均有修改，请选择保留的版本。"))
                ForEach(["main", "branch"], id: \.self) { side in
                  Button {
                    choices[c.id] = side
                  } label: {
                    HStack {
                      Image(systemName: choices[c.id] == side ? "checkmark.circle.fill" : "circle")
                      Text(
                        (side == "main" ? L("主线任务 · ") : L("支线 · "))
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
        Button(L("取消")) { store.panel = nil }.keyboardShortcut(.cancelAction)
        Button(L("确认合并")) {
          if store.change("merge", ["choices": choices], undo: L("支线已合并")) { store.panel = nil }
        }
        .disabled(!loaded || changes.contains { $0.conflict && choices[$0.id] == nil })
      }
    }.onAppear {
      if let workspace = store.workspace {
        changes = workspace.space.changes(workspace.branch)
        loaded = true
      }
    }
  }
}
