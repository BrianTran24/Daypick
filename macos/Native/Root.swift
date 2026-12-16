import SwiftUI

enum DaypickStyle {
  static let detail = Font.system(size: 11, design: .rounded)
  static let body = Font.system(size: 12, design: .rounded)
  static let heading = body.weight(.semibold)
  static let title = Font.system(size: 13, design: .rounded)
  static let inputTitle = Font.system(size: 14, weight: .medium, design: .rounded)
  static let panelTitle = Font.system(size: 15, weight: .semibold, design: .rounded)

  static let menuRow: CGFloat = 26
  static let menuPadding: CGFloat = 6
}

struct Root: View {
  @EnvironmentObject var store: Store
  @Environment(\.colorScheme) var scheme
  @AppStorage("showSidebar") private var showSidebar = true
  @AppStorage("showBoardDetails") private var showDetails = false
  @State private var inspectedID: String?
  @State private var heatDayOnly = false
  @State private var snapshot: TaskSnapshot?
  @Environment(\.scenePhase) private var scenePhase
  @State private var disconnecting = false
  @State private var disconnectTarget: SyncInfo?
  @State private var pendingUpdate: StagedUpdate?
  var body: some View {
    Group {
      if let w = store.workspace {
        GeometryReader { geometry in
          workspace(w, width: geometry.size.width)
        }
        .padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 14)
        .background { (scheme == .dark ? Color.black : Color.white).ignoresSafeArea() }
        .disabled(pendingUpdate != nil)
        .sheet(item: $store.panel, onDismiss: finishUpdate) { panel in
          Group {
            switch panel {
            case .create(let naming): CreatePanel(naming: naming)
            case .column(let column): ColumnEditor(original: column)
            case .deleteStory(let story): DeleteStoryPanel(story: story, last: w.stories.count == 1)
            case .leaveStory(let story): LeaveStoryPanel(story: story)
            case .close(let repo, let branch, let deleting):
              ClosePanel(repo: repo, branch: branch, deleting: deleting)
            case .merge: MergePanel()
            case .archive(let a): ArchivePanel(archive: a)
            case .sync(let action): SyncPanel(action: action)
            case .associate(let story): SyncPanel(action: .link(story))
            case .backup: SyncPanel(local: true)
            case .collaboration: CollaborationPanel()
            case .collaborators: CollaboratorsPanel()
            case .receivedInvitations: ReceivedInvitationsPanel()
            case .githubLogin:
              GitHubLoginPanel(cancel: { store.panel = nil }, completed: { store.panel = .receivedInvitations })
            case .renewGitHubLogin:
              GitHubLoginPanel(renew: true, cancel: { store.panel = .receivedInvitations }) {
                store.panel = .receivedInvitations
                Task { await store.inbox.refresh() }
              }
            case .appUpdate:
              AppUpdatePanel { update in
                pendingUpdate = update
                store.panel = nil
              }
            }
          }.font(DaypickStyle.body).padding(24).frame(width: 480).interactiveDismissDisabled()
            .alert(L("未能完成"), isPresented: problem) {
              Button(L("好")) { store.error = nil }
            } message: {
              Text(store.error ?? "")
            }
        }
        .environment(\.boardColumns, w.space.boardColumns)
      } else {
        ContentUnavailableView(
          L("无法打开工作区"), systemImage: "exclamationmark.triangle",
          description: Text(store.error ?? L("原数据已保留")))
      }
    }
    .confirmationDialog(
      L("断开与 %1$@ 的连接？", disconnectTarget?.repository?.path ?? "GitHub"),
      isPresented: $disconnecting, titleVisibility: .visible
    ) {
      Button(L("断开连接"), role: .destructive) { Task { await store.disconnectRepository(disconnectTarget?.address) } }
      Button(L("取消"), role: .cancel) {}
    } message: {
      Text(L("断开后会移除本机的同步口令、GitHub 协作令牌和参与者列表。任务、变更记录和仓库里的加密快照都会保留。"))
    }
    .confirmationDialog(L("退出账号 %1$@？", store.pendingSignOut?.account.label ?? ""),
      isPresented: Binding(get: { store.pendingSignOut != nil }, set: { if !$0 { store.pendingSignOut = nil } }),
      titleVisibility: .visible, presenting: store.pendingSignOut
    ) { target in
      Button(L("退出账号"), role: .destructive) {
        do { try store.signOutAccount(target) } catch { store.error = error.localizedDescription }
      }
      Button(L("取消"), role: .cancel) {}
    } message: { target in
      Text(verbatim: signOutMessage(target))
    }
    .task(id: store.inbox.generation) { await store.inbox.monitor() }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active { Task { await store.inbox.refresh(allowingKeychainInteraction: false) } }
    }
    .background(WindowStyle())
    .overlay(alignment: .topTrailing) { ToastOverlay(message: store.toast) }
    .font(DaypickStyle.body)
    .fontDesign(.rounded)
    .tint(scheme == .dark ? Color(red: 0.93, green: 0.75, blue: 0.39) : Color.orange)
    .alert(
      L("未能完成"),
      isPresented: Binding(
        get: { store.panel == nil && store.workspace != nil && store.error != nil },
        set: { if !$0 { store.error = nil } })
    ) {
      Button(L("好")) { store.error = nil }
    } message: {
      Text(store.error ?? "")
    }
  }

  private func signOutMessage(_ target: AccountSignOut) -> String {
    var message = L("将清除这个账号在本机的登录凭据。")
    if !target.addresses.isEmpty {
      message += "\n" + L("将从本机移除 %1$@ 个共享故事和 %2$@ 个仓库连接。",
        target.storyNames.count, target.addresses.count)
      if !target.storyNames.isEmpty {
        message += "\n" + target.storyNames.prefix(3).joined(separator: " · ")
        if target.storyNames.count > 3 { message += "…" }
        message += "\n" + L("这些故事的草稿和未同步修改将丢失，无法撤销。")
      }
    }
    return message + "\n\n" + L("私人故事、其他账号及其草稿都会保留。GitHub 远端内容不变。是否继续？")
  }

  // Terminating from the install button while its sheet is attached is vetoed by AppKit.
  private func finishUpdate() {
    guard let update = pendingUpdate else { return }
    Task { @MainActor in
      do {
        try await update.restart {
          store.panel == nil && !store.busy && !store.hasAnyTaskDraft && store.flushInspector()
        }
      } catch {
        pendingUpdate = nil
        if store.error == nil { store.error = error.localizedDescription }
      }
    }
  }

  private var repositoryLabel: String {
    let viewer = store.inbox.viewer.map { $0.label + " · " } ?? ""
    let repository = store.sync.repository.map { L("GitHub 仓库 %1$@", $0.path) }
      ?? (store.inbox.viewer == nil ? L("登录 GitHub") : L("收到的邀请"))
    let filtered = store.filter >= 0 && (store.page == .board || store.page == .heat)
    return viewer + repository + L("与更多操作") + (store.sync.repository == nil ? "" : L("，") + store.syncTitle)
      + (store.inbox.items.isEmpty ? "" : L("，") + store.inbox.title)
      + (filtered ? L("，已筛选优先级") : "")
  }
  private func workspace(_ w: Workspace, width: CGFloat) -> some View {
    let scope = w.taskScope
    let heatmap = store.page == .heat ? HeatmapTasks(
      scope.tasks, yearOf: store.day, filter: store.filter,
      selectedDay: heatDayOnly ? Clock.key(store.day) : nil) : nil
    let item = scope.inspectorItem(
      inspectedID, page: store.page, filter: store.filter, day: store.day, period: store.period,
      heatmap: heatmap)
    let right = store.page.supportsInspector && showDetails
    // Keep two full lists visible without changing the saved left sidebar preference.
    let compact = right && width < 2 * WorkspacePanel.space + 560
    let left = showSidebar && !compact
    return HStack(spacing: 0) {
      Sidebar(workspace: w)
        .modifier(WorkspacePanel(shown: left, edge: .trailing))
      content(w, scope: scope, item: item, compact: compact, heatmap: heatmap)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(WorkspaceSurface())
      BoardInspector(
        item: item, owner: item.flatMap { scope.owners[$0.id] },
        line: w.space, snapshot: store.page == .graph ? snapshot : nil, shown: $showDetails
      ) { task, status in
        guard task.status != status else { return }
        if store.change("move", ["id": task.id, "status": status]) {
          // Keep an automatically displayed first card selected when it leaves its column.
          inspectedID = task.id
        }
      }
        .modifier(WorkspacePanel(shown: right, edge: .leading))
    }
    .onChange(of: w.selection) { snapshot = nil }
    .onChange(of: store.page) {
      snapshot = nil
      heatDayOnly = false
    }
  }

  private func inspect(_ id: String) {
    guard store.flushInspector() else { return }
    inspectedID = id
    showDetails = true
  }

  private func content(
    _ w: Workspace, scope: TaskScope, item: Item?, compact: Bool, heatmap: HeatmapTasks?
  ) -> some View {
    let left = showSidebar && !compact
    let selectedID = showDetails ? item?.id : nil
    return VStack(spacing: 16) {
      switch store.page {
      case .board:
        Board(scope: scope, selection: Binding(get: { item?.id }, set: { inspectedID = $0 }),
          showDetails: $showDetails, line: w.space.displayLineTitle, branch: w.branch.id == "main" ? nil : w.branch.name)
          .id(w.space.id)
      case .calendar:
        Schedule(scope: scope, selectedID: selectedID, inspect: inspect)
      case .graph:
        BranchGraph(
          space: w.space, selectedID: showDetails ? (snapshot?.task.id ?? item?.id) : nil,
          snapshot: $snapshot, inspect: inspect)
      case .heat:
        if let heatmap {
          Heatmap(scope: scope, data: heatmap, selectedID: selectedID, inspect: inspect,
            dayOnly: $heatDayOnly)
        }
      }
    }
    .onKeyPress("n") {
      guard store.panel == nil, !(NSApp.keyWindow?.firstResponder is NSTextView) else {
        return .ignored
      }
      store.focusID = UUID()
      return .handled
    }
    .padding(.horizontal, store.page == .board ? 16 : 26).padding(.top, 18).padding(.bottom, 16)
    .toolbarBackground(.hidden, for: .windowToolbar)
    .toolbar {
      FlatToolbarItem(placement: .navigation) {
        HStack(spacing: 4) {
          Button {
            if compact { showDetails = false }
            showSidebar = !left
          } label: {
            Image(systemName: "sidebar.left").font(.system(size: 15, weight: .medium))
              .modifier(ToolbarTarget())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(left ? L("隐藏边栏") : L("显示边栏"))
          .help(left ? L("隐藏边栏") : L("显示边栏"))
          .id(left)
          StoryMenu(workspace: w)
        }
      }
      FlatToolbarItem(placement: .principal) {
        Switcher(title: L("视图"), options: Page.allCases, selection: $store.page, symbol: \.symbol) {
          L($0.rawValue)
        }
      }
      if store.currentStoryTarget != nil || store.updatingStory != nil {
        let updating = store.updatingStory != nil
        let hasUpdate = store.currentStoryHasUpdate
        let label = updating ? L("更新中") : (hasUpdate ? L("当前故事有更新") : L("更新当前故事"))
        FlatToolbarItem(placement: .primaryAction) {
          Button {
            guard let target = store.currentStoryTarget else { return }
            Task { await store.updateStory(target) }
          } label: {
            UpdateIcon(active: updating).modifier(ToolbarTarget())
              .overlay(alignment: .topTrailing) {
                if hasUpdate {
                  Circle().fill(.red).frame(width: 8, height: 8)
                    .overlay { Circle().stroke(.background, lineWidth: 1.5) }
                    .padding(1).allowsHitTesting(false).accessibilityHidden(true)
                }
              }
          }
          .buttonStyle(.plain)
          .accessibilityLabel(label)
          .help(label)
          .allowsHitTesting(!store.busy)
        }
      }
      if store.page.supportsInspector {
        FlatToolbarItem(placement: .primaryAction) {
          Button { showDetails.toggle() } label: {
            Image(systemName: "sidebar.right").font(.system(size: 15, weight: .medium))
              .modifier(ToolbarTarget())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(showDetails ? L("隐藏卡片详情") : L("显示卡片详情"))
          .help(showDetails ? L("隐藏卡片详情") : L("显示卡片详情"))
          .id(showDetails)
        }
      }
      FlatToolbarItem(placement: .primaryAction) {
        Menu {
          if let account = store.inbox.viewer {
            Text(verbatim: account.label)
          }
          if store.profile.browserAccount == nil {
            Button(L("登录 GitHub"), systemImage: "person.crop.circle") { store.panel = .githubLogin }
          }
          InvitationMenu()
          if !w.sharingCurrentStory && !store.connections.isEmpty {
            Button(L("关联仓库…"), systemImage: "link") {
              store.panel = .associate(w.space.storyID)
            }.disabled(store.busy)
          }
          if let repo = store.sync.repository {
            Section(store.connections.count > 1 ? L("全部仓库 · %1$@", store.connections.count) : repo.path) {
              Button(L("选择故事…"), systemImage: "checklist") {
                if let address = store.sync.address, store.connections.count == 1 {
                  store.panel = .sync(.manage(address))
                } else { store.panel = .sync() }
              }.disabled(store.busy)
              Button(L("添加 GitHub 仓库…"), systemImage: "plus.circle") { store.panel = .sync(.add) }
                .disabled(store.busy)
              if store.connections.count > 1 {
                Menu(L("断开仓库连接…"), systemImage: "minus.circle") {
                  ForEach(store.connections, id: \.address) { info in
                    Button(info.repository?.path ?? "") { disconnectTarget = info; disconnecting = true }
                  }
                }.disabled(store.busy)
              } else {
                Button(L("断开仓库连接…"), systemImage: "minus.circle") {
                  disconnectTarget = store.sync
                  disconnecting = true
                }.disabled(store.busy)
              }
            }
          } else {
            Button(L("连接 GitHub 仓库…"), systemImage: "link") { store.panel = .sync() }
          }
          Button(L("协作者管理…"), systemImage: "person.2") { store.panel = .collaborators }
          Button(L("署名与仓库权限…"), systemImage: "person.text.rectangle") { store.panel = .collaboration }
          if store.inbox.viewer != nil {
            Button(L("退出账号"), systemImage: "rectangle.portrait.and.arrow.right") {
              store.requestSignOut()
            }.disabled(!store.canSignOut)
          }
          Button(L("本地备份…"), systemImage: "externaldrive") { store.panel = .backup }
          if Bundle.main.bundleIdentifier == "app.daypick.desktop" {
            Button(store.appUpdateTitle, systemImage: "arrow.down.app") { store.panel = .appUpdate }
              .disabled(store.busy)
          }
          Divider()
          if w.branch.id != "main" {
            Section(w.branch.name) {
              BranchActions(repo: w.space.id, branch: w.branch)
              if w.branch.parallel != true {
                Button(L("合并变更…"), systemImage: "arrow.triangle.merge") { store.panel = .merge }
              }
            }
          }
          if store.page == .board || store.page == .heat {
            Menu(L("优先级"), systemImage: "line.3.horizontal.decrease.circle") {
              Picker(L("优先级"), selection: $store.filter) {
                Text(L("全部优先级")).tag(-1)
                ForEach(priorityOrder, id: \.self) { i in
                  Text(L(priorities[i])).tag(i)
                }
              }.pickerStyle(.inline)
            }
          }
          LanguageMenu()
          Menu(L("外观"), systemImage: "circle.lefthalf.filled") {
            Picker(
              L("外观"),
              selection: Binding(
                get: { store.theme }, set: { store.change("theme", ["name": $0]) })
            ) {
              Text(L("跟随系统")).tag("system")
              Text(L("浅色")).tag("light")
              Text(L("深色")).tag("dark")
            }.pickerStyle(.inline)
          }
        } label: {
          GitHubAvatar(
            source: store.accountAvatar, size: 25,
            hasUpdate: store.hasAvatarNotification,
            filtered: store.filter >= 0 && (store.page == .board || store.page == .heat)
          ).modifier(ToolbarTarget())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(repositoryLabel)
        .help(repositoryLabel)
      }
    }
    .overlay(alignment: .bottom) {
      if let message = store.notice {
        HStack(spacing: 15) {
          Text(message)
          Button(L("撤销")) { store.undo() }.buttonStyle(.link)
        }
        .padding(.horizontal, 18).padding(.vertical, 10).nativeGlass().padding(.bottom, 20)
      }
    }

  }
  var problem: Binding<Bool> {
    Binding(
      get: { store.panel != nil && store.error != nil }, set: { if !$0 { store.error = nil } })
  }
}
extension View {
  @ViewBuilder func nativeGlass() -> some View {
    if #available(macOS 26, *) {
      self.glassEffect(.regular, in: .capsule)
    } else {
      self.background(.regularMaterial, in: Capsule())
    }
  }
}
struct BranchActions: View {
  @EnvironmentObject private var store: Store
  let repo: String
  let branch: Branch
  var dismissMenu: () -> Void = {}
  var body: some View {
    Button(L("完成支线"), systemImage: "checkmark.circle") {
      dismissMenu()
      if branch.tasks.allSatisfy({ $0.status == 2 }) {
        store.closeBranch(false, false, target: Selection(repoId: repo, branchId: branch.id))
      } else {
        store.panel = .close(repo: repo, branch: branch, deleting: false)
      }
    }
    Button(L("删除支线…"), systemImage: "trash", role: .destructive) {
      dismissMenu()
      store.panel = .close(repo: repo, branch: branch, deleting: true)
    }.foregroundStyle(.red)
  }
}

private struct WindowStyle: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    DispatchQueue.main.async { view.window?.titlebarSeparatorStyle = .none }
    return view
  }
  func updateNSView(_ view: NSView, context: Context) {}
}

private struct FlatToolbarItem<Content: View>: ToolbarContent {
  let placement: ToolbarItemPlacement
  @ViewBuilder let content: () -> Content

  var body: some ToolbarContent {
    if #available(macOS 26, *) {
      ToolbarItem(placement: placement) { content() }.sharedBackgroundVisibility(.hidden)
    } else {
      ToolbarItem(placement: placement) { content() }
    }
  }
}

private struct UpdateIcon: View {
  let active: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let icon = Image(systemName: "arrow.triangle.2.circlepath")
      .font(.system(size: 15, weight: .medium))
    if active && !reduceMotion {
      TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
        icon.foregroundStyle(.yellow)
          .rotationEffect(.degrees(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360))
      }
    } else {
      icon.foregroundStyle(active ? Color.yellow : Color.primary)
    }
  }
}

struct ToastOverlay: View {
  let message: AppToast?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack(alignment: .topTrailing) {
      if let message {
        HStack(spacing: 8) {
          switch message.kind {
          case .progress: ProgressView().controlSize(.small)
          case .success: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
          case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
          }
          Text(message.text).font(DaypickStyle.heading).lineLimit(3).truncationMode(.middle)
        }
        .padding(.vertical, 10).padding(.horizontal, 14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        .accessibilityElement(children: .combine)
        .id(message.id)
        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
      }
    }
    .frame(maxWidth: 300, alignment: .trailing).padding(16)
    .allowsHitTesting(false)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: message?.id)
  }
}

struct ToolbarTarget: ViewModifier {
  @State private var hovered = false

  func body(content: Content) -> some View {
    content.frame(minWidth: 30, minHeight: 30)
      .contentShape(Rectangle())
      .background(.primary.opacity(hovered ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 7))
      .onHover { hovered = $0 }
  }
}

// Animate the space occupied by each pane. The centre gets the remaining
// width on every frame, even when the inspector swaps in a new task view.
private struct WorkspacePanel: ViewModifier {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  static let width: CGFloat = 244
  static let gap: CGFloat = 12
  static let space = width + gap
  let shown: Bool
  let edge: HorizontalEdge

  func body(content: Content) -> some View {
    let motion = reduceMotion ? nil : Animation.smooth(duration: 0.32)
    content
      .frame(width: Self.width)
      .animation(nil, value: shown)
      .modifier(Reveal(progress: shown ? 1 : 0, edge: edge))
      .animation(motion, value: shown)
      .disabled(!shown).allowsHitTesting(shown).accessibilityHidden(!shown)
  }

  private struct Reveal: ViewModifier, Animatable {
    var progress: CGFloat
    let edge: HorizontalEdge
    var animatableData: CGFloat {
      get { progress }
      set { progress = newValue }
    }

    func body(content: Content) -> some View {
      // Size the visible surface before drawing it so the reveal never crops its shadow.
      let amount = min(1, max(0, progress))
      content.frame(width: WorkspacePanel.width * amount,
        alignment: edge == .leading ? .leading : .trailing)
        .modifier(WorkspaceSurface())
        .padding(edge == .leading ? .leading : .trailing, WorkspacePanel.gap * amount)
        .opacity(amount)
    }
  }
}

private struct WorkspaceSurface: ViewModifier {
  @Environment(\.colorScheme) private var scheme
  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
    Group {
      if #available(macOS 26, *) {
        content.glassEffect(.regular, in: shape)
          .background {
            shape.fill(
              RadialGradient(
                colors: [(scheme == .dark ? Color.yellow : Color.orange).opacity(0.10), .clear],
                center: .topLeading, startRadius: 0, endRadius: 340))
          }
      } else {
        content.background(.regularMaterial, in: shape)
      }
    }
    .clipShape(shape)
    .background {
      // Cast from the rounded backing alone, outside the glass and content clip.
      let canvas = scheme == .dark ? Color.black : Color.white
      shape.fill(canvas.shadow(.drop(color: .black.opacity(0.10), radius: 4, y: 2)))
    }
  }
}
