import SwiftUI

extension InvitationInbox {
  var title: String {
    items.isEmpty ? L("收到的邀请") : L("收到的邀请 · %1$@", items.count)
  }
}

private extension ReceivedInvitation {
  func detail(profile: CollaborationProfile) -> String {
    let role = repositoryRole(permissions)
    let repository = try? GitHubRepository(path)
    return inviter.map { L("%1$@ 邀请你 · %2$@", profile.displayName($0, for: repository), role) } ?? role
  }
}

struct InvitationMenu: View {
  @EnvironmentObject private var store: Store
  private var inbox: InvitationInbox { store.inbox }

  var body: some View {
    // Keep the usual avatar actions reachable even with a large inbox.
    ForEach(inbox.items.prefix(2)) { invite in
      Section(invite.path + " · " + invite.detail(profile: store.profile)) {
        Button(L("接受邀请"), systemImage: "checkmark.circle") { handle(.accept, invite) }
        Button(L("拒绝邀请"), systemImage: "xmark.circle", role: .destructive) { handle(.decline, invite) }
      }
      .disabled(inbox.responding != nil)
    }
    Button(inbox.title + "…", systemImage: inbox.items.isEmpty ? "envelope" : "envelope.badge.fill") {
      store.openInvitationInbox()
    }
    ForEach(store.awaitingConnection.prefix(2), id: \.self) { path in
      Button(L("连接 %1$@…", path), systemImage: "link") { store.openSync(.join(path)) }
    }
    if !inbox.items.isEmpty { Divider() }
  }

  private func handle(_ decision: InvitationDecision, _ invite: ReceivedInvitation) {
    let viewer = inbox.viewer
    store.loadBeforeOpening(L("正在处理…")) {
      await store.respondToInvitation(decision, to: invite)
      guard inbox.viewer == viewer else { throw CancellationError() }
      if let error = inbox.error { throw Issue(error) }
      guard inbox.response?.path == invite.path, inbox.response?.decision == decision else {
        throw Issue(L("邀请已变更或失效，请检查最新列表。"))
      }
    } present: {
      if decision == .accept, let path = store.awaitingConnection.first(where: {
        $0.caseInsensitiveCompare(invite.path) == .orderedSame
      }) {
        store.openSync(.join(path))
      } else {
        store.panel = .receivedInvitations
      }
    }
  }
}

struct ReceivedInvitationsPanel: View {
  @EnvironmentObject private var store: Store
  private var inbox: InvitationInbox { store.inbox }
  private var writing: Bool { inbox.responding != nil }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 10) {
        Text(inbox.title).font(DaypickStyle.panelTitle)
        if let viewer = inbox.viewer {
          Text(store.displayName(viewer)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
        Spacer()
        if writing {
          ProgressView().controlSize(.small).frame(width: 24, height: 24)
        } else if inbox.viewer != nil {
          RefreshIconButton(title: L("刷新"), active: inbox.refreshing) { Task { await inbox.refresh() } }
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
            Button(L("连接 %1$@…", path)) { store.openSync(.join(path)) }
              .disabled(writing).lineLimit(1).truncationMode(.middle)
          }
        }
      } else {
        Text(L("登录 GitHub 后可查看、接受或拒绝别人发给你的仓库邀请。"))
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }

      if store.profile.browserAccount != nil {
        if inbox.needsBrowserReauthorization {
          Button(L("重新验证 GitHub 登录")) { store.panel = .renewGitHubLogin }
            .buttonStyle(.borderedProminent).disabled(writing)
        }
      } else {
        Button(L("登录 GitHub")) { store.panel = .githubLogin }.buttonStyle(.borderedProminent)
      }
    }
    .onDisappear { inbox.clearResult() }
  }

  private func invitationRow(_ invite: ReceivedInvitation) -> some View {
    let detail = invite.detail(profile: store.profile)
    return HStack(spacing: 10) {
      Image(systemName: "envelope.open").foregroundStyle(.tint).font(.title3)
      VStack(alignment: .leading, spacing: 4) {
        Text(invite.path).font(DaypickStyle.heading).help(invite.path)
        Text(detail).foregroundStyle(.secondary).help(detail)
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
}
