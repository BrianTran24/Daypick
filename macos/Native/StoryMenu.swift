import SwiftUI

private func storyOwner(_ repo: GitHubRepository, directory: MemberDirectory?, label: String) -> some View {
  GitHubAvatar(source: AvatarSource(repository: repo, directory: directory), size: 17, displayName: label)
    .fixedSize()
    .help(L("Story owner %1$@", label))
    .accessibilityLabel(L("Story owner %1$@", label))
}

struct StoryMenu: View {
  @EnvironmentObject private var store: Store
  @State private var showing = false
  let workspace: Workspace

  var body: some View {
    let owner = store.sync.otherOwner(of: workspace.space.storyID, viewer: store.verifiedViewer)
    let ownerName = owner.map(store.profile.repositoryOwnerName)
    Button {
      showing.toggle()
    } label: {
      HStack(spacing: 6) {
        if workspace.sharingCurrentStory && owner == nil {
          Image(systemName: "person.2.fill").font(.caption).foregroundStyle(.secondary)
            .accessibilityLabel(L("Shared Stories"))
        }
        Text(workspace.space.name)
          .font(DaypickStyle.title.weight(.semibold))
          .lineLimit(1).truncationMode(.middle)
        if let owner, let ownerName { storyOwner(owner, directory: store.profile.directory, label: ownerName) }
        Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
          .accessibilityHidden(true)
      }.padding(.horizontal, 7).modifier(ToolbarTarget()).frame(maxWidth: 170)
    }.buttonStyle(.plain).fixedSize()
      .help(ownerName.map { L("Switch story · Owner %1$@", $0) } ?? L("Switch Story"))
      .popover(isPresented: $showing, arrowEdge: .bottom) {
        StoryOptions(stories: workspace.stories, current: workspace.space.storyID) { story, panel in
          showing = false
          if let panel {
            if case .sync(let action) = panel { store.openSync(action) }
            else { store.panel = panel }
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
  private var menuWidth: CGFloat { store.connections.count > 1 ? 310 : (sync.repository == nil ? 182 : 220) }
  private let rowHeight = DaypickStyle.menuRow
  private func showsDelete(_ id: String) -> Bool {
    let scope = store.scope(of: id)
    return scope.deletionBlock(for: id, viewer: store.viewer(for: scope)) == nil
  }
  private func showsLeave(_ id: String) -> Bool {
    let scope = store.scope(of: id)
    return scope.otherOwner(of: id, viewer: store.viewer(for: scope)) != nil
  }

  private enum Intent: Equatable {
    case open(Story.ID, diagonal: Bool)
    case close
  }

  var body: some View {
    VStack(spacing: 2) {
      FadingScrollView {
        VStack(spacing: 0) {
          ForEach(stories) { story in
            storyRow(story)
          }
        }
        .coordinateSpace(name: "storyRows")
      }
      .frame(height: CGFloat(min(9, stories.count)) * rowHeight)
      .scrollBounceBehavior(.basedOnSize)
      action(L("New Story"), "plus") { choose(nil, .create(.story)) }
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
      let rows: CGFloat = store.scope(of: actionID).address == nil ? 4 : showsDelete(actionID) ? 3 : showsLeave(actionID) ? 2 : 1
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
    let source = store.scope(of: story.id)
    let label = store.connections.count > 1 ? source.repository?.path ?? L("Shared") : L("Shared")
    let scope = source.needsScope ? L("Awaiting Confirmation") : source.shares(story.id) ? label : L("Local")
    let owner = source.otherOwner(of: story.id, viewer: store.viewer(for: source))
    let ownerName = owner.map(store.profile.repositoryOwnerName)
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
          if let owner, let ownerName { storyOwner(owner, directory: store.profile.members(for: source), label: ownerName) }
          Spacer(minLength: 0)
          if sync.repository != nil {
            Text(scope).font(DaypickStyle.detail).foregroundStyle(.secondary)
              .lineLimit(1).truncationMode(.middle).frame(maxWidth: store.connections.count > 1 ? 136 : nil, alignment: .trailing).help(scope)
          }
        }.padding(.leading, 9).frame(height: rowHeight).contentShape(Rectangle())
      }.accessibilityLabel(story.name + L(", ") + scope + (ownerName.map { L(", ") + L("Story owner %1$@", $0) } ?? ""))
      .accessibilityAddTraits(
        story.id == current ? .isSelected : []
      )
      .accessibilityAction(named: L("Show actions")) { showActions(story.id) }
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
      let source = store.scope(of: story.id)
      if source.canRename(story.id, viewer: store.viewer(for: source)) {
        action(L("Edit"), "pencil") { perform(.create(.editStory(story))) }
      }
      action(L("New Main Line"), "plus") { perform(.create(.line(story.id))) }
      if let association = store.repositoryAssociationPanel(for: story.id) {
        action(L("Link Repository…"), "link") { perform(association) }
      }
      if showsLeave(story.id) {
        action(L("Leave Story"), "rectangle.portrait.and.arrow.right") { perform(.leaveStory(story)) }
      } else if showsDelete(story.id) {
        action(L("Delete"), "trash") { perform(.deleteStory(story)) }.foregroundStyle(.red)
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
