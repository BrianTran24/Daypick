import SwiftUI

struct StoryMenu: View {
  @EnvironmentObject private var store: Store
  @State private var showing = false
  let workspace: Workspace

  var body: some View {
    Button {
      showing.toggle()
    } label: {
      HStack(spacing: 6) {
        Text(workspace.space.name)
          .font(DaypickStyle.title.weight(.semibold))
          .lineLimit(1).truncationMode(.middle)
        Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
          .accessibilityHidden(true)
      }.padding(.horizontal, 7).modifier(ToolbarTarget()).frame(maxWidth: 170)
    }.buttonStyle(.plain).fixedSize().help("切换故事")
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
  let stories: [Story]
  let current: String
  let choose: (Story?, Panel?) -> Void
  @State private var actionID: Story.ID?
  @State private var pending: Intent?
  @State private var anchor: CGPoint?
  @State private var lastPoint: CGPoint?
  private let menuWidth: CGFloat = 182
  private let rowHeight = DaypickStyle.menuRow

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
      action("新增故事", "plus") { choose(nil, .create(.story)) }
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
    if let anchor, let index = stories.firstIndex(where: { $0.id == actionID }) {
      let height = 3 * rowHeight + 2 * DaypickStyle.menuPadding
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
          Spacer(minLength: 0)
        }.padding(.leading, 9).frame(height: rowHeight).contentShape(Rectangle())
      }.accessibilityLabel(story.name).accessibilityAddTraits(
        story.id == current ? .isSelected : []
      )
      .accessibilityAction(named: "显示操作") { showActions(story.id) }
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
      action("编辑", "pencil") { perform(.create(.editStory(story))) }
      action("新建主线", "plus") { perform(.create(.line(story.id))) }
      action("删除", "trash") { perform(.deleteStory(story)) }.foregroundStyle(.red)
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
