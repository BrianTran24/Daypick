import SwiftUI

/// Only the avatar menu presents this sheet. The assignee picker reads the roster separately.
struct CollaboratorsPanel: View {
  @EnvironmentObject private var store: Store
  @State private var showingPending = false
  @State private var pending: [RepositoryInvitation]?
  @State private var username = ""
  @State private var candidate: GitHubMember?
  @State private var confirmation: InvitationAction?
  @State private var busy = false
  @State private var writing = false
  @State private var status: String?
  @State private var error: String?
  @State private var outgoingError: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text(L("协作者管理")).font(DaypickStyle.panelTitle)
        Spacer()
        if busy { ProgressView().controlSize(.small) }
        Button { store.panel = nil } label: { Image(systemName: "xmark.circle.fill") }
          .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel(L("关闭")).disabled(writing)
      }
      if let repo = store.sync.repository {
        HStack {
          Label(repo.path, systemImage: "book.closed").font(DaypickStyle.heading)
            .lineLimit(1).truncationMode(.middle).help(repo.path)
          Spacer()
          if let viewer = store.profile.directory?.viewer {
            Text(viewer.label).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Button { Task { await refresh(repo) } } label: {
              Image(systemName: "arrow.clockwise").frame(width: 24, height: 24)
            }.disabled(busy).buttonStyle(MenuRow()).help(L("刷新协作者和邀请")).accessibilityLabel(L("刷新协作者和邀请"))
          }
        }
        if let directory = store.profile.directory {
          management(repo, directory)
            .disabled(busy)
            .task(id: repo.path) { await refresh(repo) }
            .alert(item: $confirmation) { action in alert(for: action, repo: repo, viewer: directory.viewer) }
        } else {
          Text(L("查看此仓库的成员需要协作权限。发送或撤销邀请还需要仓库管理权限。"))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          HStack {
            if let account = store.browserAccountForCollaboration {
              Button(L("使用 %1$@ 的 GitHub 授权", account.label)) {
                Task { await refresh(repo, usingBrowserAuthorization: true) }
              }.buttonStyle(.borderedProminent)
            }
            Button(L("署名与仓库权限…")) { store.panel = .collaboration }
          }.disabled(busy || store.loadingMembers)
        }
        if let error {
          Text(error).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          if store.profile.directory != nil {
            Button(L("署名与仓库权限…")) { store.panel = .collaboration }.buttonStyle(.link)
          }
        }
      } else {
        Text(L("加入别人的故事可先登录 GitHub 查看邀请。管理协作者时再连接仓库。"))
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        GitHubJoinButton()
      }
    }
  }

  @ViewBuilder private func management(_ repo: GitHubRepository, _ directory: MemberDirectory) -> some View {
    Switcher(title: L("协作者管理"), options: [false, true], selection: $showingPending, expand: true) { waiting in
      if waiting { return pending.map { L("已发出的邀请 · %1$@", $0.count) } ?? L("已发出的邀请") }
      return L("协作者 · %1$@", directory.members.count)
    }
    if showingPending && pending != nil {
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField(L("输入完整的 GitHub 用户名"), text: $username)
          .textFieldStyle(.plain).onSubmit { search(repo) }
          .onChange(of: username) { candidate = nil; status = nil; error = nil }
        Button(L("查找")) { search(repo) }.disabled(username.clean.isEmpty)
      }
      .padding(.horizontal, 10).frame(height: 36)
      .background(.primary.opacity(0.05), in: .rect(cornerRadius: 12))
      if let candidate {
        HStack(spacing: 8) {
          account(candidate)
          Spacer()
          if candidate.id == directory.viewer.id || directory.members.contains(where: { $0.id == candidate.id }) {
            Text(L("已是协作者")).foregroundStyle(.secondary)
          } else if pending?.contains(where: { $0.invitee?.id == candidate.id }) == true {
            Text(L("待接受")).foregroundStyle(.secondary)
          } else {
            Button(L("邀请…")) { confirmation = .send(candidate) }.buttonStyle(.borderedProminent)
          }
        }.padding(.horizontal, 6)
      }
    }
    if showingPending, let outgoingError {
      Text(outgoingError).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    } else {
      FadingScrollView {
        LazyVStack(spacing: 4) {
          if showingPending, let pending {
            if pending.isEmpty { empty(L("暂无待接受的邀请")) }
            ForEach(pending) { invite in
              HStack(spacing: 8) {
                if let member = invite.invitee { account(member) }
                else { Text(invite.label) }
                Spacer()
                role(invite.permissions)
                Button(L("撤销…")) { confirmation = .cancel(invite) }
                  .accessibilityLabel(L("撤销给 %1$@ 的邀请", invite.label))
              }.frame(height: 32)
            }
          } else if !showingPending {
            if directory.members.isEmpty { empty(L("暂无协作者")) }
            ForEach(directory.members) { member in
              HStack(spacing: 8) {
                account(member)
                if member.id == directory.viewer.id { Text(L("我")).foregroundStyle(.secondary) }
                Spacer()
                role(directory.roles?[String(member.id)])
              }.frame(height: 32)
            }
          }
        }.padding(.horizontal, 6)
      }.frame(height: 176)
    }
    if let status { Text(status).fixedSize(horizontal: false, vertical: true) }
  }

  private func account(_ user: GitHubMember) -> some View {
    HStack(spacing: 8) {
      GitHubAvatar(member: user, size: 24)
      Text(user.label).font(DaypickStyle.heading).lineLimit(1).truncationMode(.middle).help(user.label)
    }
  }

  private func role(_ value: String?) -> some View {
    let name = repositoryRole(value)
    return Text(name).lineLimit(1).foregroundStyle(.secondary).help(name)
  }

  private func empty(_ title: String) -> some View {
    Text(title).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 144)
  }

  private func alert(for action: InvitationAction, repo: GitHubRepository, viewer: GitHubMember) -> Alert {
    let perform: () -> Void = { Task { await update(action, repo: repo, viewer: viewer) } }
    switch action {
    case .send(let user):
      return Alert(
        title: Text(L("邀请 %1$@？", user.label)),
        message: Text(L("将以 %1$@ 的身份邀请对方读写整个 %2$@ 仓库。请另行提供工作区加密口令。", viewer.label, repo.path)),
        primaryButton: .default(Text(L("发送邀请"))) { perform() }, secondaryButton: .cancel(Text(L("取消"))))
    case .cancel(let invite):
      return Alert(
        title: Text(L("撤销给 %1$@ 的邀请？", invite.label)),
        message: Text(L("将以 %1$@ 的身份撤销 %2$@ 的仓库邀请。", viewer.label, repo.path)),
        primaryButton: .destructive(Text(L("撤销邀请"))) { perform() }, secondaryButton: .cancel(Text(L("取消"))))
    }
  }

  private func search(_ repo: GitHubRepository) {
    guard !busy, !username.clean.isEmpty else { return }
    busy = true
    candidate = nil
    error = nil
    status = nil
    Task {
      defer { busy = false }
      do {
        let token = try await store.memberToken(for: repo)
        candidate = try await store.memberService.lookup(username, token: token)
      } catch { self.error = error.localizedDescription }
    }
  }

  private func refresh(_ repo: GitHubRepository, usingBrowserAuthorization: Bool = false) async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    status = nil
    candidate = nil
    await reload(repo, usingBrowserAuthorization: usingBrowserAuthorization)
  }

  private func reload(_ repo: GitHubRepository, usingBrowserAuthorization: Bool = false) async {
    error = nil
    outgoingError = nil
    pending = nil
    do {
      try await store.refreshMembers(usingBrowserAuthorization: usingBrowserAuthorization)
      let token = try await store.memberToken(for: repo)
      do {
        pending = try await store.memberService.pending(repo, token: token)
      } catch let access as MemberService.OutgoingInvitationsUnavailable {
        outgoingError = access.localizedDescription
      }
    } catch {
      self.error = error.localizedDescription
    }
  }

  private func update(_ action: InvitationAction, repo: GitHubRepository, viewer: GitHubMember) async {
    guard !busy else { return }
    busy = true
    writing = true
    defer { busy = false; writing = false }
    error = nil
    status = nil
    do {
      status = try await store.manageInvitation(action, for: repo, confirmedViewerID: viewer.id)
      candidate = nil
      await reload(repo)
      if case .send(let user) = action {
        showingPending = pending?.contains(where: { $0.invitee?.id == user.id }) == true
      }
    } catch { self.error = error.localizedDescription }
  }
}

func repositoryRole(_ value: String?) -> String {
  switch value {
  case "admin": L("管理")
  case "maintain": L("维护")
  case "write", "push": L("写入")
  case "triage": L("分类")
  case "read", "pull": L("只读")
  case nil, "": L("权限未知")
  default: value ?? ""
  }
}
