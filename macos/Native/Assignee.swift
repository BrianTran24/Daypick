import SwiftUI

extension Array where Element == GitHubMember {
  var labels: String { map(\.label).joined(separator: L("、")) }
}

struct AssigneeAvatars: View {
  let members: [GitHubMember]
  var size: CGFloat = 21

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
      .help(members.labels)
      .accessibilityElement(children: .ignore).accessibilityLabel(L("负责人 ") + members.labels)
  }
}

struct AssigneeRow: View {
  @Binding var members: [GitHubMember]
  @State private var open = false

  var body: some View {
    Button { open = true } label: {
      HStack(spacing: 6) {
        Label(L("负责人"), systemImage: "person.2").foregroundStyle(Color.primary.opacity(0.64))
          .fixedSize()
        Spacer(minLength: 4)
        if members.isEmpty {
          Text(L("未指派")).foregroundStyle(Color.primary.opacity(0.48))
        } else {
          AssigneeAvatars(members: members, size: 20)
          if members.count == 1 {
            Text(members.labels).lineLimit(1).truncationMode(.middle)
          }
        }
      }.frame(minHeight: 32)
    }.buttonStyle(MenuRow())
      .accessibilityLabel(L("负责人，") + (members.isEmpty ? L("未指派") : members.labels))
      .help(members.isEmpty ? L("选择 GitHub 仓库协作者") : members.labels)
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

  private var directory: MemberDirectory? {
    store.workspace?.sharingCurrentStory == true ? store.profile.directory : nil
  }

  var body: some View {
    let rows = AssigneeChoice.rows(directory: directory, localName: store.profile.localName,
      selection: selection, search: search)
    let current = rows.first { $0.id == cursor } ?? rows.first
    VStack(alignment: .leading, spacing: 9) {
      HStack(spacing: 8) {
        Text(selection.isEmpty ? L("指派给") : L("已选 %1$@ 人", selection.count)).font(DaypickStyle.heading)
        if directory != nil {
          Button {
            Task {
              error = nil
              do { try await store.refreshMembers() } catch { self.error = error.localizedDescription }
            }
          } label: {
            Image(systemName: "arrow.clockwise").frame(width: 22, height: 22)
          }.buttonStyle(MenuRow()).disabled(store.loadingMembers)
            .help(L("刷新仓库协作者")).accessibilityLabel(L("刷新仓库协作者"))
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
      } else if store.sync.repository != nil && store.workspace?.sharingCurrentStory != true {
        Text(L("只有共享故事可以指派给仓库协作者。")).foregroundStyle(.secondary)
      } else if directory == nil {
        let connected = store.sync.repository != nil
        Text(connected ? L("验证当前仓库的协作权限后即可指派任务。") : L("连接 GitHub 仓库后可选择协作者。"))
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if store.panel == nil {
          Button(connected ? L("署名与仓库权限…") : L("连接 GitHub 仓库…")) {
            store.panel = connected ? .collaboration : .sync()
          }.buttonStyle(.link)
        }
      }
    }
    .padding(12).frame(width: 288).font(DaypickStyle.body)
    .onAppear { focused = true }
    .task {
      // Only refresh verified members here. Invitations belong to the avatar menu.
      if directory != nil { try? await store.refreshMembers() }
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

private struct CollaborationTokenGuide: View {
  let repo: GitHubRepository
  @State private var kind = CollaborationTokenKind.fineGrained

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      Text(L("仓库令牌用于验证此仓库的协作权限。查看成员和指派任务只需名单读取权限。"))
      Text(L("请登录自己的 GitHub 账号。读取名单需仓库写入或更高权限。组织仓库还要求组织成员身份，外部协作者即使用 classic 也无法读取名单。"))
        .foregroundStyle(.secondary)
      Switcher(title: L("GitHub 个人访问令牌"), options: CollaborationTokenKind.allCases,
        selection: $kind, expand: true) {
        $0 == .fineGrained ? L("细粒度令牌") : L("经典令牌 (classic)")
      }
      FadingScrollView {
        VStack(alignment: .leading, spacing: 7) {
          switch kind {
          case .fineGrained:
            Text(L("1. 仓库所有者或符合条件的组织成员优先用细粒度令牌。受邀加入他人个人仓库时，请先接受邀请，再切换到 classic。"))
            Text(L("2. 链接预填名称、说明、30 天有效期、资源所有者 %1$@ 和 Metadata 只读。请核对后手动选 Only select repositories，仅勾选 %2$@。", repo.owner, repo.path))
            Text(L("指派任务无需 Contents 或管理权限。仅管理员要发送或撤销邀请时，才需另选 Administration 读写。"))
          case .classic:
            Text(L("1. 受邀加入他人个人仓库后，细粒度令牌无法授权该仓库。请用接受邀请的账号创建 classic。"))
            Text(L("2. 手动选较短有效期。链接预选 repo 和 read:org，若未勾选请手动补齐。读取协作者名单需要这两项。"))
            Text(L("repo 无法限定单个仓库，泄露后他人可能读写你有权访问的公开和私有代码。read:org 可读取组织和团队成员关系及组织项目。"))
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.frame(height: 148).id(kind)
      Link(L("在 GitHub 创建令牌"), destination: kind.creationURL(for: repo))
      Text(L("3. 在 GitHub 核对权限并自行生成令牌，在下方输入后点「验证并保存」。令牌仅保存在本机钥匙串，请勿分享。"))
        .foregroundStyle(.secondary)
    }.fixedSize(horizontal: false, vertical: true)
  }
}

struct CollaborationPanel: View {
  @EnvironmentObject private var store: Store
  @State private var token = ""
  @State private var name = ""
  @State private var message: String?
  @State private var showToken = false
  @State private var upgrading: GitHubRepository?
  private var directory: MemberDirectory? { store.profile.directory }

  var body: some View {
    if let repo = upgrading {
      GitHubLoginPanel(upgradeCollaboration: true, cancel: { upgrading = nil }) {
        upgrading = nil
        if store.sync.repository == repo { verify(usingBrowserAuthorization: true) }
      }
    } else {
      settings
    }
  }

  private var settings: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text(L("署名与仓库权限")).font(DaypickStyle.panelTitle)
        Spacer()
        Button { store.panel = nil } label: { Image(systemName: "xmark.circle.fill") }
          .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel(L("关闭"))
      }
      if let repo = store.sync.repository {
        Label(repo.path, systemImage: "person.2").font(DaypickStyle.heading)
          .lineLimit(1).truncationMode(.middle).help(repo.path)
        if let directory {
          HStack {
            Text(directory.viewer.label).fontWeight(.medium).lineLimit(1)
              .truncationMode(.middle).help(directory.viewer.label)
            Text(L("· %1$@ 位参与者", directory.members.count)).foregroundStyle(.secondary).fixedSize()
            Spacer()
            Button(L("刷新")) { verify() }
          }
          Text(L("新记录使用此账号署名。上次更新 %1$@", directory.fetched.formatted(.dateTime.locale(Localization.shared.locale).year().month().day().hour().minute())))
            .foregroundStyle(.secondary)
          Text(directory.usesBrowserAuthorization == true ? L("凭据来源：GitHub 登录") : L("凭据来源：仓库令牌"))
            .foregroundStyle(.secondary)
          Button(L("移除此仓库的协作授权")) {
            do { try store.clearMembers(); message = nil; token = ""; showToken = false }
            catch { message = error.localizedDescription }
          }.buttonStyle(.link)
        } else {
          Text(L("验证后可查看此仓库的协作者、指派任务，并用验证的账号记录更新人。"))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          if let account = store.browserAccountForCollaboration {
            Button(L("使用 %1$@ 的 GitHub 授权", account.label)) { verify(usingBrowserAuthorization: true) }
              .buttonStyle(.borderedProminent)
          } else if store.profile.browserAccount != nil {
            Button(L("授权仓库同步与协作…")) { upgrading = repo }.buttonStyle(.borderedProminent)
          }
        }
        DisclosureGroup(directory == nil ? L("使用仓库令牌") : L("更换仓库令牌"), isExpanded: $showToken) {
          CollaborationTokenGuide(repo: repo)
            .padding(.top, 8)
          HStack {
            SecureField(L("仓库协作令牌"), text: $token).textFieldStyle(.roundedBorder)
            Button(L("验证并保存")) { verify(token) }.disabled(token.clean.isEmpty)
              .buttonStyle(.borderedProminent)
          }
        }
      } else {
        Text(L("加入别人的故事可先登录 GitHub 查看邀请。管理协作者时再连接仓库。"))
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        GitHubJoinButton()
      }
      if directory == nil {
        Divider()
        Text(L("本地署名")).font(DaypickStyle.heading)
        Text(L("未验证时，新记录标明「本地」，署名随记录同步。验证后，本机选人列表会在你的账号旁显示署名。修改署名不影响历史记录。"))
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        HStack {
          TextField(L("本地署名"), text: $name).textFieldStyle(.roundedBorder)
          Button(L("保存署名")) {
            do { try store.setLocalName(name); store.panel = nil }
            catch { message = error.localizedDescription }
          }.disabled(name.clean.isEmpty || name.clean == store.profile.localName)
        }
      }
      if store.loadingMembers { ProgressView(L("正在读取 GitHub 参与者…")).controlSize(.small) }
      if let message { Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    }.disabled(store.loadingMembers)
      .onAppear { name = store.profile.localName }
  }

  private func verify(_ credential: String = "", usingBrowserAuthorization: Bool = false) {
    token = ""
    message = nil
    Task {
      do {
        try await store.refreshMembers(token: credential, usingBrowserAuthorization: usingBrowserAuthorization)
        showToken = false
      }
      catch { message = error.localizedDescription }
    }
  }
}
