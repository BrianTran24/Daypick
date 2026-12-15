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

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("协作者管理").font(DaypickStyle.panelTitle)
        Spacer()
        if busy { ProgressView().controlSize(.small) }
        Button { store.panel = nil } label: { Image(systemName: "xmark.circle.fill") }
          .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("关闭").disabled(writing)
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
            }.disabled(busy).buttonStyle(MenuRow()).help("刷新协作者和邀请").accessibilityLabel("刷新协作者和邀请")
          }
        }
        if let directory = store.profile.directory {
          management(repo, directory)
            .disabled(busy)
            .task(id: repo.path) { await refresh(repo) }
            .alert(item: $confirmation) { action in alert(for: action, repo: repo) }
        } else {
          Text("先验证 GitHub 身份，即可查看此仓库的协作者。管理邀请还需要仓库管理权限。")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          Button("验证 GitHub 身份…") { store.panel = .collaboration }
        }
      } else {
        Text("连接 GitHub 仓库后，即可管理仓库协作者。").foregroundStyle(.secondary)
        Button("连接 GitHub 仓库…") { store.panel = .sync() }
      }
    }
  }

  @ViewBuilder private func management(_ repo: GitHubRepository, _ directory: MemberDirectory) -> some View {
    if pending != nil {
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("输入完整的 GitHub 用户名", text: $username)
          .textFieldStyle(.plain).onSubmit { search(repo) }
          .onChange(of: username) { candidate = nil; status = nil; error = nil }
        Button("查找") { search(repo) }.disabled(username.clean.isEmpty)
      }
      .padding(.horizontal, 10).frame(height: 36)
      .background(.primary.opacity(0.05), in: .rect(cornerRadius: 12))
      if let candidate {
        HStack(spacing: 8) {
          account(candidate)
          Spacer()
          if candidate.id == directory.viewer.id || directory.members.contains(where: { $0.id == candidate.id }) {
            Text("已是协作者").foregroundStyle(.secondary)
          } else if pending?.contains(where: { $0.invitee?.id == candidate.id }) == true {
            Text("待接受").foregroundStyle(.secondary)
          } else {
            Button("邀请…") { confirmation = .send(candidate) }.buttonStyle(.borderedProminent)
          }
        }.padding(.horizontal, 6)
      }
    }
    Switcher(title: "仓库成员", options: [false, true], selection: $showingPending, expand: true) { waiting in
      if waiting { return pending.map { "待接受 · \($0.count)" } ?? "待接受" }
      return "协作者 · \(directory.members.count)"
    }
    ScrollView {
      LazyVStack(spacing: 4) {
        if showingPending {
          if let pending {
            if pending.isEmpty { empty("暂无待接受的邀请") }
            ForEach(pending) { invite in
              HStack(spacing: 8) {
                if let member = invite.invitee { account(member) }
                else { Text(invite.label) }
                Spacer()
                role(invite.permissions)
                Button("撤销…") { confirmation = .cancel(invite) }
                  .accessibilityLabel("撤销给 \(invite.label) 的邀请")
              }.frame(height: 32)
            }
          } else if !busy { empty("暂时无法查看邀请") }
        } else {
          if directory.members.isEmpty { empty("暂无协作者") }
          ForEach(directory.members) { member in
            HStack(spacing: 8) {
              account(member)
              if member.id == directory.viewer.id { Text("我").foregroundStyle(.secondary) }
              Spacer()
              role(directory.roles?[String(member.id)])
            }.frame(height: 32)
          }
        }
      }.padding(.horizontal, 6)
    }.frame(height: 176)
    if let status { Text(status).fixedSize(horizontal: false, vertical: true) }
    if let error {
      Text(error).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Button("协作与署名…") { store.panel = .collaboration }.buttonStyle(.link)
    }
  }

  private func account(_ user: GitHubMember) -> some View {
    HStack(spacing: 8) {
      MemberAvatar(member: user, size: 24)
      Text(user.label).font(DaypickStyle.heading).lineLimit(1).truncationMode(.middle).help(user.label)
    }
  }

  private func role(_ value: String?) -> some View {
    let name = switch value {
    case "admin": "管理"
    case "maintain": "维护"
    case "write", "push": "写入"
    case "triage": "分类"
    case "read", "pull": "只读"
    case nil, "": "权限未知"
    default: value ?? ""
    }
    return Text(name).lineLimit(1).foregroundStyle(.secondary).help(name)
  }

  private func empty(_ title: String) -> some View {
    Text(title).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 144)
  }

  private func alert(for action: InvitationAction, repo: GitHubRepository) -> Alert {
    let perform: () -> Void = { Task { await update(action, repo: repo) } }
    switch action {
    case .send(let user):
      return Alert(
        title: Text("邀请 \(user.label)？"),
        message: Text("将授予 \(repo.path) 整个仓库的读写权限。GitHub 可能通知对方。工作区加密口令不会随邀请发送。"),
        primaryButton: .default(Text("发送邀请")) { perform() }, secondaryButton: .cancel(Text("取消")))
    case .cancel(let invite):
      return Alert(
        title: Text("撤销给 \(invite.label) 的邀请？"),
        message: Text("对方将无法再通过这条邀请加入 \(repo.path)。"),
        primaryButton: .destructive(Text("撤销邀请")) { perform() }, secondaryButton: .cancel(Text("取消")))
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

  private func refresh(_ repo: GitHubRepository) async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    status = nil
    candidate = nil
    await reload(repo)
  }

  private func reload(_ repo: GitHubRepository) async {
    error = nil
    do {
      try await store.refreshMembers()
      let token = try await store.memberToken(for: repo)
      pending = try await store.memberService.pending(repo, token: token)
    } catch {
      pending = nil
      self.error = error.localizedDescription
    }
  }

  private func update(_ action: InvitationAction, repo: GitHubRepository) async {
    guard !busy else { return }
    busy = true
    writing = true
    defer { busy = false; writing = false }
    error = nil
    status = nil
    do {
      status = try await store.manageInvitation(action, for: repo)
      candidate = nil
      await reload(repo)
      if case .send(let user) = action {
        showingPending = pending?.contains(where: { $0.invitee?.id == user.id }) == true
      }
    } catch { self.error = error.localizedDescription }
  }
}
