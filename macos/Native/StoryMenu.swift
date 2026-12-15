import SwiftUI

private struct OwnerAvatar: View {
  let repo: GitHubRepository
  var body: some View {
    RepositoryAvatar(repository: repo, size: 17)
      .fixedSize()
      .help(L("故事所有者 @%1$@", repo.owner))
      .accessibilityLabel(L("故事所有者 @%1$@", repo.owner))
  }
}

struct StoryMenu: View {
  @EnvironmentObject private var store: Store
  @State private var showing = false
  let workspace: Workspace

  var body: some View {
    let owner = store.sync.otherOwner(of: workspace.space.storyID, viewer: store.verifiedViewer)
    Button {
      showing.toggle()
    } label: {
      HStack(spacing: 6) {
        if workspace.sharingCurrentStory && owner == nil {
          Image(systemName: "person.2.fill").font(.caption).foregroundStyle(.secondary)
            .accessibilityLabel(L("共享故事"))
        }
        Text(workspace.space.name)
          .font(DaypickStyle.title.weight(.semibold))
          .lineLimit(1).truncationMode(.middle)
        if let owner { OwnerAvatar(repo: owner) }
        Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
          .accessibilityHidden(true)
      }.padding(.horizontal, 7).modifier(ToolbarTarget()).frame(maxWidth: 170)
    }.buttonStyle(.plain).fixedSize()
      .help(owner.map { L("切换故事 · 所有者 @%1$@", $0.owner) } ?? L("切换故事"))
      .popover(isPresented: $showing, arrowEdge: .bottom) {
        StoryOptions(stories: workspace.stories, current: workspace.space.storyID) { story, panel in
          showing = false
          if let panel {
            store.panel = panel
          } else if let story, story.id != workspace.space.storyID, let first = story.lines.first {
            store.select(first.id)
          }
        }
      }
  }
}

private struct StoryOptions: View {
  @EnvironmentObject private var store: Store
  let stories: [Story]
  let current: String
  private var sync: SyncInfo { store.sync }
  let choose: (Story?, Panel?) -> Void
  @State private var actionID: Story.ID?
  @State private var pending: Intent?
  @State private var anchor: CGPoint?
  @State private var lastPoint: CGPoint?
  private var menuWidth: CGFloat { sync.repository == nil ? 182 : 220 }
  private let rowHeight = DaypickStyle.menuRow
  private func showsDelete(_ id: String) -> Bool {
    sync.deletionBlock(for: id, viewer: store.verifiedViewer) == nil
  }
  private func showsLeave(_ id: String) -> Bool {
    sync.otherOwner(of: id, viewer: store.verifiedViewer) != nil
  }

  private enum Intent: Equatable {
    case open(Story.ID, diagonal: Bool)
    case close
  }

  var body: some View {
    VStack(spacing: 2) {
      ScrollView {
        VStack(spacing: 0) {
          ForEach(stories) { story in
            storyRow(story)
          }
        }
        .coordinateSpace(name: "storyRows")
      }
      .frame(height: CGFloat(min(9, stories.count)) * rowHeight)
      .scrollBounceBehavior(.basedOnSize)
      action(L("新增故事"), "plus") { choose(nil, .create(.story)) }
        .onHover { inside in
          if inside { pending = .close } else if pending == .close { pending = nil }
        }
    }
    .frame(width: menuWidth)
    .buttonStyle(.plain).font(DaypickStyle.body).padding(DaypickStyle.menuPadding)
    .task(id: pending) { [pending] in
      guard let pending else { return }
      let delay: Duration
      switch pending {
      case .open(_, false): delay = .milliseconds(110)
      case .open(_, true), .close: delay = .milliseconds(320)
      }
      do { try await Task.sleep(for: delay) } catch { return }
      guard pending == self.pending else { return }
      switch pending {
      case .open(let id, _):
        actionID = id
        anchor = lastPoint
        self.pending = nil
      case .close: showActions(nil)
      }
    }
  }

  private func track(_ id: Story.ID, _ phase: HoverPhase) {
    guard case .active(let point) = phase else {
      if case .open(let target, _) = pending, target == id { pending = nil }
      return
    }
    if actionID == id {
      anchor = point
      pending = nil
      return
    }
    // The child popover is centered on its row, even when the list is scrolled.
    var diagonal = false
    if let anchor, let actionID, let index = stories.firstIndex(where: { $0.id == actionID }) {
      let rows: CGFloat = showsDelete(actionID) ? 3 : showsLeave(actionID) ? 2 : 1
      let height = rows * rowHeight + 2 * DaypickStyle.menuPadding
      let offset = height / 2 - (CGFloat(index) + 0.5) * rowHeight
      diagonal = MenuAim.contains(
        CGPoint(x: point.x, y: point.y + offset),
        from: CGPoint(x: anchor.x, y: anchor.y + offset), right: menuWidth, height: height)
    }
    let next = Intent.open(id, diagonal: diagonal)
    if pending != next { pending = next }
    lastPoint = point
  }

  private func showActions(_ id: Story.ID?) {
    pending = nil
    anchor = nil
    actionID = id
  }

  private func storyRow(_ story: Story) -> some View {
    let scope = sync.needsScope ? L("待确认") : sync.shares(story.id) ? L("共享") : L("本机")
    let owner = sync.otherOwner(of: story.id, viewer: store.verifiedViewer)
    let active = actionID == story.id
    let showingActions = Binding(
      get: { actionID == story.id },
      set: { if !$0 && actionID == story.id { showActions(nil) } })
    return HStack(spacing: 0) {
      Button {
        showActions(nil)
        choose(story, nil)
      } label: {
        HStack(spacing: 7) {
          Image(systemName: story.id == current ? "checkmark" : "book.closed")
            .frame(width: 16).foregroundStyle(.tint)
          Text(story.name).lineLimit(1)
          if let owner { OwnerAvatar(repo: owner) }
          Spacer(minLength: 0)
          if sync.repository != nil {
            Text(scope).font(DaypickStyle.detail).foregroundStyle(.secondary).fixedSize()
          }
        }.padding(.leading, 9).frame(height: rowHeight).contentShape(Rectangle())
      }.accessibilityLabel(story.name + L("，") + scope + (owner.map { L("，") + L("故事所有者 @%1$@", $0.owner) } ?? ""))
      .accessibilityAddTraits(
        story.id == current ? .isSelected : []
      )
      .accessibilityAction(named: L("显示操作")) { showActions(story.id) }
      .onKeyPress(.rightArrow) {
        showActions(story.id)
        return .handled
      }

      Image(systemName: "chevron.right").font(.caption).frame(width: 30, height: rowHeight)
        .accessibilityHidden(true)
        .popover(isPresented: showingActions, arrowEdge: .trailing) {
          actions(for: story)
        }
    }
    .contentShape(Rectangle())
    .background(
      .tint.opacity(active ? 0.15 : pending == .open(story.id, diagonal: false) ? 0.08 : 0),
      in: .rect(cornerRadius: 10)
    )
    .onContinuousHover(coordinateSpace: .named("storyRows")) { phase in
      track(story.id, phase)
    }
  }

  private func actions(for story: Story) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if sync.canRename(story.id, viewer: store.verifiedViewer) {
        action(L("编辑"), "pencil") { perform(.create(.editStory(story))) }
      }
      action(L("新建主线"), "plus") { perform(.create(.line(story.id))) }
      if showsLeave(story.id) {
        action(L("退出故事"), "rectangle.portrait.and.arrow.right") { perform(.leaveStory(story)) }
      } else if showsDelete(story.id) {
        action(L("删除"), "trash") { perform(.deleteStory(story)) }.foregroundStyle(.red)
      }
    }
    .frame(width: 128).padding(DaypickStyle.menuPadding).font(DaypickStyle.body)
    .contentShape(Rectangle())
    .onHover { if $0 { pending = nil } }
    .onExitCommand { showActions(nil) }
  }

  private func perform(_ panel: Panel) {
    showActions(nil)
    choose(nil, panel)
  }

  private func action(_ name: String, _ icon: String, run: @escaping () -> Void) -> some View {
    Button(action: run) {
      HStack(spacing: 8) {
        Image(systemName: icon).frame(width: 16)
        Text(name)
        Spacer(minLength: 0)
      }.padding(.horizontal, 9).frame(height: rowHeight)
    }.buttonStyle(MenuRow())
  }
}
