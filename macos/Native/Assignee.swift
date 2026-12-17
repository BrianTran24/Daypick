import SwiftUI

extension Array where Element == GitHubMember {
  var labels: String { map(\.label).joined(separator: L("、")) }
}

struct AssigneeAvatars: View {
  let members: [GitHubMember]
  var size: CGFloat = 21
  var displayNames: String?

  var body: some View {
    let visible = members.prefix(members.count > 3 ? 2 : 3)
    let hidden = members.count - visible.count
    HStack(spacing: -size * 0.28) {
      ForEach(visible) { member in GitHubAvatar(member: member, size: size) }
      if hidden > 0 {
        Text("+\(hidden)").font(.system(size: 10, weight: .semibold, design: .rounded))
          .lineLimit(1).minimumScaleFactor(0.65)
          .padding(.horizontal, 2).frame(minWidth: size, maxWidth: size + 8, minHeight: size)
          .background(.background, in: Capsule())
      }
    }.fixedSize()
      .help(displayNames ?? members.labels)
      .accessibilityElement(children: .ignore).accessibilityLabel(L("负责人 ") + (displayNames ?? members.labels))
  }
}

extension Store {
  func assigneeLabels(_ members: [GitHubMember]) -> String {
    let names = profile.assigneeNames(in: assigneeDirectory)
    return members.map { AssigneeChoice.display($0, names: names) }.joined(separator: L("、"))
  }

  func prepareAssignees(_ present: @escaping @MainActor () -> Void) -> Task<Void, Never>? {
    guard !busy else { return nil }
    guard let target = currentStoryTarget else { present(); return nil }
    let reuse = canReuseLoginForMembers(at: target.address)
    guard assigneeDirectory != nil || reuse else { present(); return nil }
    return loadBeforeOpening(L("正在读取 GitHub 参与者…")) { [self] in
      try await refreshMembers(usingBrowserAuthorization: reuse, for: target.address)
    } present: { [self] in
      if currentStoryTarget == target { present() }
    }
  }
}

struct AssigneeRow: View {
  @EnvironmentObject private var store: Store
  @State private var request: Task<Void, Never>?
  @Binding var members: [GitHubMember]
  @State private var open = false

  var body: some View {
    let labels = store.assigneeLabels(members)
    Button {
      request = store.prepareAssignees { open = true }
    } label: {
      HStack(spacing: 6) {
        Label(L("负责人"), systemImage: "person.2").foregroundStyle(Color.primary.opacity(0.64))
          .fixedSize()
        Spacer(minLength: 4)
        if request != nil && store.preparingPanel {
          ProgressView().controlSize(.small)
        } else if members.isEmpty {
          Text(L("未指派")).foregroundStyle(Color.primary.opacity(0.48))
        } else {
          AssigneeAvatars(members: members, size: 20, displayNames: labels)
          if members.count == 1 {
            Text(labels).lineLimit(1).truncationMode(.middle)
          }
        }
      }.frame(minHeight: 32)
    }.buttonStyle(MenuRow())
      .accessibilityLabel(L("负责人，") + (members.isEmpty ? L("未指派") : labels))
      .help(members.isEmpty ? L("选择 GitHub 仓库协作者") : labels)
      .disabled(store.busy)
      .onDisappear { request?.cancel() }
      .onChange(of: store.preparingPanel) { _, loading in if !loading { request = nil } }
      .popover(isPresented: $open) {
        MemberPicker(selection: $members) { open = false }
      }
  }
}

struct MemberPicker: View {
  @EnvironmentObject private var store: Store
  @Binding var selection: [GitHubMember]
  let finish: () -> Void
  @State private var search = ""
  @State private var cursor: Int64?
  @State private var error: String?
  @FocusState private var focused: Bool

  private var directory: MemberDirectory? { store.assigneeDirectory }

  var body: some View {
    let rows = AssigneeChoice.rows(directory: directory, names: store.profile.assigneeNames(in: directory),
      selection: selection, search: search)
    let current = rows.first { $0.id == cursor } ?? rows.first
    VStack(alignment: .leading, spacing: 9) {
      HStack(spacing: 8) {
        Text(selection.isEmpty ? L("指派给") : L("已选 %1$@ 人", selection.count)).font(DaypickStyle.heading)
        if directory != nil, let target = store.currentStoryTarget {
          RefreshIconButton(title: L("刷新仓库协作者"), size: 22,
            active: store.loadingMembersAddress == target.address, unavailable: store.loadingMembers) {
            Task {
              error = nil
              do { try await store.refreshMembers() } catch { self.error = error.localizedDescription }
            }
          }
        }
        Spacer()
        if !selection.isEmpty {
          Button(L("清空")) { selection = [] }.buttonStyle(.plain).foregroundStyle(.secondary)
        }
        Button(L("完成"), action: finish).buttonStyle(.borderedProminent)
      }
      if directory != nil {
        TextField(L("搜索署名或 GitHub 账号"), text: $search).textFieldStyle(.roundedBorder)
          .focused($focused).onChange(of: search) { cursor = nil }
          .onSubmit {
            if search.clean.isEmpty { finish() }
            else if let current { current.toggle(in: &selection); search = "" }
          }
          .onKeyPress(keys: [.upArrow, .downArrow, .space]) { key in
            guard let current, let index = rows.firstIndex(where: { $0.id == current.id }) else { return .handled }
            if key.key == .space {
              current.toggle(in: &selection)
            } else {
              let delta = key.key == .upArrow ? -1 : 1
              cursor = rows[(index + delta + rows.count) % rows.count].id
            }
            return .handled
          }
          .help(L("上下键选择，空格勾选，回车完成。搜索时可按回车勾选匹配项。"))
      }
      if !rows.isEmpty {
        ScrollViewReader { reader in
          FadingScrollView {
            LazyVStack(spacing: 0) {
              ForEach(rows) { choice in
                row(choice, highlighted: focused && current?.id == choice.id)
              }
            }
          }
          .frame(height: CGFloat(min(rows.count, 6)) * 30)
          .onChange(of: current?.id, initial: true) { if let current { reader.scrollTo(current.id) } }
        }
      } else if directory != nil {
        Text(search.clean.isEmpty ? L("没有可选的仓库协作者") : L("没有匹配的协作者"))
          .foregroundStyle(.secondary)
      }
      if let error {
        Text(error).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      } else if let setup = store.assigneeSetupPanel {
        switch setup {
        case .sync(.association(.currentStory)):
          Text(store.connections.isEmpty
            ? L("为当前故事连接 GitHub 仓库后可选择协作者。")
            : L("当前故事尚未关联仓库。可选择已连接的仓库，或添加新仓库。"))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          setupButton(store.connections.isEmpty ? L("连接 GitHub 仓库…") : L("关联仓库…"), panel: setup)
        case .repositoryAccess:
          Text(L("验证当前仓库的协作权限后即可指派任务。"))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          setupButton(L("仓库权限与协作者…"), panel: setup)
        default:
          EmptyView()
        }
      }
    }
    .padding(12).frame(width: 288).font(DaypickStyle.body)
    .onAppear { focused = true }
  }

  @ViewBuilder private func setupButton(_ title: String, panel: Panel) -> some View {
    if store.panel == nil {
      Button(title) {
        switch panel {
        case .repositoryAccess(let address): store.openRepositoryAccess(address)
        case .sync(let action): store.openSync(action)
        default: store.panel = panel
        }
      }.buttonStyle(.link).disabled(store.busy)
    }
  }

  private func row(_ choice: AssigneeChoice, highlighted: Bool) -> some View {
    let selected = selection.contains { $0.id == choice.id }
    return Button { choice.toggle(in: &selection) } label: {
      HStack(spacing: 7) {
        GitHubAvatar(member: choice.member, size: 20)
        Text(choice.label).lineLimit(1).truncationMode(.middle).help(choice.label)
        if !choice.available {
          Text(L("仅可移除")).foregroundStyle(.secondary).fixedSize()
        } else if choice.id == directory?.viewer.id {
          Text(L("我")).foregroundStyle(.secondary)
        }
        Spacer(minLength: 4)
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.45))
      }.padding(.horizontal, 8).frame(height: 30)
    }
    .buttonStyle(MenuRow())
    .background(.tint.opacity(highlighted ? 0.15 : 0), in: .rect(cornerRadius: 11))
    .accessibilityLabel(choice.label + (choice.available ? "" : L("，仅可移除")))
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

struct AttributionPanel: View {
  @EnvironmentObject private var store: Store

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text(L("本机署名")).font(DaypickStyle.panelTitle)
        Spacer()
        Button { store.panel = nil } label: { Image(systemName: "xmark.circle.fill") }
          .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel(L("关闭"))
      }
      AttributionEditor(address: nil, viewer: nil)
    }
  }
}

struct AttributionEditor: View {
  @EnvironmentObject private var store: Store
  let address: String?
  let viewer: GitHubMember?
  @State private var name = ""
  @State private var message: String?

  private var info: SyncInfo? { address.flatMap(store.connection) }
  private var sharingViewer: GitHubMember? {
    guard let address, let viewer, store.signatureViewer(for: address)?.id == viewer.id else { return nil }
    return viewer
  }
  private var savedName: String {
    if let info, let viewer = sharingViewer,
      let saved = store.profile.assigneeNames(in: store.profile.members(for: info))[String(viewer.id)] { return saved }
    return store.profile.localName(for: info?.repository)
  }
  private var unchanged: Bool {
    guard let path = info?.repository?.path.lowercased(), let viewer = sharingViewer else { return name.clean == savedName }
    if let pending = store.profile.pendingSignatures?[path], pending.id == viewer.id { return pending.name == name.clean }
    return store.profile.sharedSignatures?[path]?[String(viewer.id)] == name.clean
  }
  private var title: String { address == nil ? L("本地署名") : L("我的署名") }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if address != nil && info == nil {
        Text(L("仓库状态已变更。")).foregroundStyle(.secondary)
      } else {
        if address == nil {
          Text(L("此署名用于本机故事的新记录，也是仓库未单独设置署名时的默认值。"))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
          if address != nil {
            let hint = sharingViewer == nil ? L("此署名用于该仓库未验证身份时的新记录。历史记录保留原有署名。")
              : L("下次同步时加密共享给此仓库成员。")
            Text(title).font(DaypickStyle.heading).fixedSize().help(hint).accessibilityHint(hint)
          }
          TextField(title, text: $name).textFieldStyle(.roundedBorder).accessibilityLabel(title)
          Button(address == nil ? L("保存署名") : sharingViewer == nil ? L("保存") : L("保存并共享")) {
            do { try store.setLocalName(name, for: address, sharingAs: sharingViewer); store.panel = nil }
            catch { message = error.localizedDescription }
          }.keyboardShortcut(sharingViewer == nil ? .defaultAction : nil).buttonStyle(.borderedProminent)
            .disabled(name.clean.isEmpty || unchanged)
        }
        if sharingViewer != nil {
          Text(L("下次同步时加密共享给此仓库成员。")).font(DaypickStyle.detail).foregroundStyle(.secondary)
        }
      }
      if let message { Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    }.onChange(of: sharingViewer?.id, initial: true) { _, _ in name = savedName }
  }
}
