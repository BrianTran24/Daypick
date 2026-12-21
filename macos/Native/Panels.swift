import SwiftUI

struct CreatePanel: View {
  @EnvironmentObject private var store: Store
  let naming: Naming
  @State private var name = ""
  @FocusState private var focused: Bool

  private var title: String {
    switch naming {
    case .story: L("New Story")
    case .editStory: L("Edit Story")
    case .line: L("New Main Line")
    case .editLine: L("Edit Main Line")
    case .branch: L("New Branch")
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
      TextField(L("Name"), text: $name).focused($focused)
      if case .story = naming, store.sync.repository != nil {
        Label(L("New stories stay on this Mac and won’t be uploaded to the current repository."), systemImage: "lock")
          .font(DaypickStyle.detail).foregroundStyle(.secondary)
      }
      if case .branch(let line) = naming {
        Text(L("This branch will run alongside “%1$@” and appear on the timeline when you create its first task.", line.displayLineTitle))
          .foregroundStyle(.secondary)
      }
      HStack {
        Spacer()
        Button(L("Cancel")) { store.panel = nil }.keyboardShortcut(.cancelAction)
        Button(editing ? L("Save") : L("Create"), action: save).keyboardShortcut(.defaultAction)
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
      Text(L("Leave the story “%1$@”?", story.name)).font(DaypickStyle.panelTitle)
      Text(L("This removes the story from the list on this Mac only. The repository and other collaborators’ data stay unchanged."))
        .fixedSize(horizontal: false, vertical: true)
      if store.hasLocalChanges {
        Text(L("Unsynced changes will be backed up on this Mac. Edits to this story won’t be uploaded."))
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        Spacer()
        Button(L("Cancel")) { store.panel = nil }.keyboardShortcut(.cancelAction)
        Button(L("Leave Story")) {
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
        Text(L("Can’t delete “%1$@”", story.name)).font(DaypickStyle.panelTitle)
        Text(reason).fixedSize(horizontal: false, vertical: true)
        HStack {
          Spacer()
          Button(L("Got It")) { store.panel = nil }.keyboardShortcut(.defaultAction)
        }
      } else if onlyShared {
        Text(L("This is the last shared story in the repository")).font(DaypickStyle.panelTitle)
        Text(L("To remove “%1$@” from this Mac only, disconnect the repository in the avatar menu, then delete the local copy. The repository data will be kept.", story.name))
          .fixedSize(horizontal: false, vertical: true)
        HStack {
          Spacer()
          Button(L("Got It")) { store.panel = nil }.keyboardShortcut(.defaultAction)
        }
      } else {
        confirmation
      }
    }
  }

  @ViewBuilder private var confirmation: some View {
    Text(L("Delete the story “%1$@”?", story.name)).font(DaypickStyle.panelTitle)
    Text(
      L("This removes all history, main lines (%1$@), branches (%2$@), and tasks (%3$@).", story.lines.count, story.lines.reduce(0) { $0 + $1.branches.count - 1 }, story.taskCount)
    )
    if last { Text(L("A new empty story will be created.")).foregroundStyle(.secondary) }
    if source.shares(story.id) {
      Text(L("Once you update, this story will be removed for collaborators when they next update.")).foregroundStyle(.secondary)
    }
    HStack {
      Spacer()
      Button(L("Cancel")) { store.panel = nil }.keyboardShortcut(.cancelAction)
      Button(L("Delete Story"), role: .destructive) {
        if store.change("deleteSpace", ["space": story.id], undo: L("Story deleted")) { store.panel = nil }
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
      Text(deleting ? L("Delete the branch “%1$@”?", branch.name) : L("Complete the branch “%1$@”?", branch.name)).font(DaypickStyle.panelTitle)
      if !pending.isEmpty {
        Text(L("Mark all remaining tasks (%1$@) as done?", pending.count))
        TaskSummary(items: pending)
          .environment(\.boardColumns,
            store.workspace?.repos.first { $0.id == repo }?.boardColumns ?? BoardColumn.defaults)
      }
      Text(deleting ? L("Only the history will remain. Original tasks will stay unchanged.") : L("The branch will be archived. Original tasks will stay unchanged.")).foregroundStyle(.secondary)
      HStack {
        Button(L("Cancel")) { store.panel = nil }.keyboardShortcut(.cancelAction)
        Spacer()
        if deleting {
          Button(pending.isEmpty ? L("Delete Branch") : L("Delete Now"), role: .destructive) {
            store.closeBranch(true, false, target: target)
          }
        }
        if !pending.isEmpty {
          Button(deleting ? L("Finish All and Delete") : L("Finish All and Archive")) {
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
      if let items = archive.tasks { TaskSummary(items: items) } else { Text(L("Merged. See History in Branches for details.")) }
      HStack {
        Spacer()
        Button(L("Close")) { store.panel = nil }.keyboardShortcut(.cancelAction)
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
    guard let t else { return L("Deleted") }
    let tags = (t.tags ?? []).map(\.name).joined(separator: L("List separator"))
    return [t.title, columns.column(t.status).displayName, t.stamp, L("%1$@ priority", L(priorities[t.priority])), tags, t.notes].filter {
      !$0.isEmpty
    }.joined(separator: " · ")
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(L("Merge Changes")).font(DaypickStyle.panelTitle)
      Text(L("Merge changes (%1$@) into the main line and close this branch.", changes.count))
      FadingScrollView {
        VStack(alignment: .leading, spacing: 18) {
          ForEach(changes) { c in
            VStack(alignment: .leading, spacing: 6) {
              Text(L(c.kind) + " · " + (c.local?.title ?? c.base?.title ?? "")).bold()
              if c.conflict {
                Text(L("Both versions changed. Choose which to keep."))
                ForEach(["main", "branch"], id: \.self) { side in
                  Button {
                    choices[c.id] = side
                  } label: {
                    HStack {
                      Image(systemName: choices[c.id] == side ? "checkmark.circle.fill" : "circle")
                      Text(
                        (side == "main" ? L("Main line · ") : L("Branch · "))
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
        Button(L("Cancel")) { store.panel = nil }.keyboardShortcut(.cancelAction)
        Button(L("Confirm Merge")) {
          if store.change("merge", ["choices": choices], undo: L("Branch merged")) { store.panel = nil }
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
