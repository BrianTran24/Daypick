import SwiftUI

extension InvitationInbox {
  var title: String {
    items.isEmpty ? L("收到的邀请") : L("收到的邀请 · %1$@", items.count)
  }
}

private extension ReceivedInvitation {
  var detail: String {
    let role = repositoryRole(permissions)
    return inviter.map { L("%1$@ 邀请你 · %2$@", $0.label, role) } ?? role
  }
}

struct InvitationMenu: View {
  @EnvironmentObject private var store: Store
  private var inbox: InvitationInbox { store.inbox }

  var body: some View {
    // Keep the usual avatar actions reachable even with a large inbox.
    ForEach(inbox.items.prefix(2)) { invite in
      Section(invite.path + " · " + invite.detail) {
        Button(L("接受邀请"), systemImage: "checkmark.circle") { handle(.accept, invite) }
        Button(L("拒绝邀请"), systemImage: "xmark.circle", role: .destructive) { handle(.decline, invite) }
      }
      .disabled(inbox.responding != nil)
    }
    Button(inbox.title + "…", systemImage: inbox.items.isEmpty ? "envelope" : "envelope.badge.fill") {
      store.panel = .receivedInvitations
      Task { await inbox.refresh() }
    }
    ForEach(store.awaitingConnection.prefix(2), id: \.self) { path in
      Button(L("连接 %1$@…", path), systemImage: "link") { store.panel = .sync(.join(path)) }
    }
    if !inbox.items.isEmpty { Divider() }
  }

  private func handle(_ decision: InvitationDecision, _ invite: ReceivedInvitation) {
    store.panel = .receivedInvitations
    Task { await store.respondToInvitation(decision, to: invite) }
  }
}

struct ReceivedInvitationsPanel: View {
  @EnvironmentObject private var store: Store
  @State private var token = ""
  @State private var editing = false
  @State private var verifying = false
  @State private var issue: String?
  private var inbox: InvitationInbox { store.inbox }
  private var writing: Bool { verifying || inbox.responding != nil }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 10) {
        Text(inbox.title).font(DaypickStyle.panelTitle)
        if let viewer = inbox.viewer {
          Text(viewer.label).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
        Spacer()
        if inbox.refreshing || writing {
          ProgressView().controlSize(.small)
        } else if inbox.viewer != nil {
          Button { Task { await inbox.refresh() } } label: {
            Image(systemName: "arrow.clockwise").frame(width: 24, height: 24)
          }.buttonStyle(MenuRow()).help(L("刷新")).accessibilityLabel(L("刷新"))
        }
        Button { store.panel = nil } label: { Image(systemName: "xmark.circle.fill") }
          .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel(L("关闭")).disabled(writing)
      }

      if inbox.viewer != nil {
        if !inbox.items.isEmpty {
          FadingScrollView {
            LazyVStack(spacing: 6) {
              ForEach(inbox.items) { invitationRow($0) }
            }
          }.frame(height: min(204, CGFloat(inbox.items.count) * 66))
        } else if inbox.error == nil && inbox.response == nil {
          Text(inbox.refreshing ? L("正在检查邀请…") : L("暂无收到的邀请")).foregroundStyle(.secondary)
        }
        if let response = inbox.response {
          let result = response.decision == .accept
            ? L("已接受 %1$@ 的邀请。", response.path) : L("已拒绝 %1$@ 的邀请。", response.path)
          Label(result, systemImage: "checkmark.circle.fill").foregroundStyle(.tint)
            .fixedSize(horizontal: false, vertical: true)
        }
        if let error = inbox.error {
          Text(error).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if inbox.response?.decision == .accept || (inbox.response == nil && !inbox.items.isEmpty) {
          Text(L("接受后，输入邀请人提供的加密口令并按回车，选择要加入的故事。"))
            .font(DaypickStyle.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if !store.awaitingConnection.isEmpty {
          ForEach(store.awaitingConnection, id: \.self) { path in
            Button(L("连接 %1$@…", path)) { store.panel = .sync(.join(path)) }
              .disabled(writing).lineLimit(1).truncationMode(.middle)
          }
        }
        Divider()
      }

      if store.profile.browserAccount != nil {
        Text(L("已通过 GitHub 浏览器授权登录。")).foregroundStyle(.secondary)
      } else if let account = store.profile.invitationAccount {
        Button(L("移除 %1$@ 的邀请令牌", account.label)) {
          do { try store.removeInvitationAccount(); issue = nil }
          catch { issue = error.localizedDescription }
        }.buttonStyle(.link).disabled(writing)
      } else if inbox.viewer != nil {
        Button(editing ? L("取消") : L("使用单独的邀请令牌…")) {
          editing.toggle()
          token = ""
          issue = nil
        }.buttonStyle(.link).disabled(writing)
      }
      if inbox.viewer == nil {
        Button(L("登录 GitHub")) { store.panel = .githubLogin }.buttonStyle(.borderedProminent)
        DisclosureGroup(L("使用单独的邀请令牌…")) { credentials.padding(.top, 8) }
      } else if editing && store.profile.browserAccount == nil {
        credentials
      }
      if let issue { Text(issue).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
    }
    .onDisappear { inbox.clearResult() }
  }

  private func invitationRow(_ invite: ReceivedInvitation) -> some View {
    HStack(spacing: 10) {
      Image(systemName: "envelope.open").foregroundStyle(.tint).font(.title3)
      VStack(alignment: .leading, spacing: 4) {
        Text(invite.path).font(DaypickStyle.heading).help(invite.path)
        Text(invite.detail).foregroundStyle(.secondary).help(invite.detail)
      }.lineLimit(1).truncationMode(.middle)
      Spacer(minLength: 0)
      Button(L("拒绝"), role: .destructive) { Task { await store.respondToInvitation(.decline, to: invite) } }
        .accessibilityLabel(L("拒绝 %1$@ 的邀请", invite.path))
      Button(L("接受")) { Task { await store.respondToInvitation(.accept, to: invite) } }
        .buttonStyle(.borderedProminent).accessibilityLabel(L("接受 %1$@ 的邀请", invite.path))
    }
    .padding(.horizontal, 12).frame(height: 60)
    .background(.primary.opacity(0.05), in: .rect(cornerRadius: 12))
    .disabled(writing)
  }

  private var credentials: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(L("使用受邀账号的 GitHub 令牌。经典令牌只需选择 repo:invite。令牌仅保存在本机钥匙串，用于检查和处理邀请。"))
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      SecureField(L("GitHub 个人访问令牌"), text: $token).textFieldStyle(.roundedBorder)
        .onSubmit { verify() }
      HStack {
        Link(L("在 GitHub 创建令牌"),
          destination: URL(string: "https://github.com/settings/tokens/new?scopes=repo%3Ainvite&description=Daypick%20Invitations")!)
        Spacer()
        Button(L("验证并保存")) { verify() }
          .disabled(token.clean.isEmpty).buttonStyle(.borderedProminent)
      }
    }.disabled(writing)
  }

  private func verify() {
    guard !writing, !token.clean.isEmpty else { return }
    let credential = token
    verifying = true
    issue = nil
    token = ""
    Task {
      defer { verifying = false }
      do {
        try await store.verifyInvitationAccount(token: credential)
        editing = false
      } catch { issue = error.localizedDescription }
    }
  }
}
