import SwiftUI

extension InvitationInbox {
  var title: String {
    items.isEmpty ? L("Received Invitations") : L("Received Invitations · %1$@", items.count)
  }
}

private extension ReceivedInvitation {
  func detail(profile: CollaborationProfile) -> String {
    let role = repositoryRole(permissions)
    let repository = try? GitHubRepository(path)
    return inviter.map { L("Invited by %1$@ · %2$@", profile.displayName($0, for: repository), role) } ?? role
  }
}

struct InvitationMenu: View {
  @EnvironmentObject private var store: Store
  private var inbox: InvitationInbox { store.inbox }

  var body: some View {
    // Keep the usual avatar actions reachable even with a large inbox.
    ForEach(inbox.items.prefix(2)) { invite in
      Section(invite.path + " · " + invite.detail(profile: store.profile)) {
        Button(L("Accept Invitation"), systemImage: "checkmark.circle") { handle(.accept, invite) }
        Button(L("Decline Invitation"), systemImage: "xmark.circle", role: .destructive) { handle(.decline, invite) }
      }
      .disabled(inbox.responding != nil)
    }
    Button(inbox.title + "…", systemImage: inbox.items.isEmpty ? "envelope" : "envelope.badge.fill") {
      store.openInvitationInbox()
    }
    ForEach(store.awaitingConnection.prefix(2), id: \.self) { path in
      Button(L("Connect to %1$@…", path), systemImage: "link") { store.openSync(.join(path)) }
    }
    if !inbox.items.isEmpty { Divider() }
  }

  private func handle(_ decision: InvitationDecision, _ invite: ReceivedInvitation) {
    let viewer = inbox.viewer
    store.loadBeforeOpening(L("Working…")) {
      await store.respondToInvitation(decision, to: invite)
      guard inbox.viewer == viewer else { throw CancellationError() }
      if let error = inbox.error { throw Issue(error) }
      guard inbox.response?.path == invite.path, inbox.response?.decision == decision else {
        throw Issue(L("The invitation changed or expired. Review the updated list."))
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
          RefreshIconButton(title: L("Refresh"), active: inbox.refreshing) { Task { await inbox.refresh() } }
        }
        Button { store.panel = nil } label: { Image(systemName: "xmark.circle.fill") }
          .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel(L("Close")).disabled(writing)
      }

      if inbox.viewer != nil {
        if !inbox.items.isEmpty {
          FadingScrollView {
            LazyVStack(spacing: 6) {
              ForEach(inbox.items) { invitationRow($0) }
            }
          }.frame(height: min(204, CGFloat(inbox.items.count) * 66))
        } else if inbox.error == nil && inbox.response == nil {
          Text(inbox.refreshing ? L("Checking for invitations…") : L("No received invitations")).foregroundStyle(.secondary)
        }
        if let response = inbox.response {
          let result = response.decision == .accept
            ? L("Accepted the invitation to %1$@.", response.path) : L("Declined the invitation to %1$@.", response.path)
          Label(result, systemImage: "checkmark.circle.fill").foregroundStyle(.tint)
            .fixedSize(horizontal: false, vertical: true)
        }
        if let error = inbox.error {
          Text(error).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if inbox.response?.decision == .accept || (inbox.response == nil && !inbox.items.isEmpty) {
          Text(L("After accepting, enter the passphrase from the person who invited you and press Return to choose stories to join."))
            .font(DaypickStyle.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if !store.awaitingConnection.isEmpty {
          ForEach(store.awaitingConnection, id: \.self) { path in
            Button(L("Connect to %1$@…", path)) { store.openSync(.join(path)) }
              .disabled(writing).lineLimit(1).truncationMode(.middle)
          }
        }
      } else {
        Text(L("Sign in to GitHub to view, accept, or decline repository invitations sent to you."))
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }

      if store.profile.browserAccount != nil {
        if inbox.needsBrowserReauthorization {
          Button(L("Verify GitHub Sign-In Again")) { store.panel = .renewGitHubLogin }
            .buttonStyle(.borderedProminent).disabled(writing)
        }
      } else {
        Button(L("Sign In to GitHub")) { store.panel = .githubLogin }.buttonStyle(.borderedProminent)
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
      Button(L("Decline"), role: .destructive) { Task { await store.respondToInvitation(.decline, to: invite) } }
        .accessibilityLabel(L("Decline the invitation to %1$@", invite.path))
      Button(L("Accept")) { Task { await store.respondToInvitation(.accept, to: invite) } }
        .buttonStyle(.borderedProminent).accessibilityLabel(L("Accept the invitation to %1$@", invite.path))
    }
    .padding(.horizontal, 12).frame(height: 60)
    .background(.primary.opacity(0.05), in: .rect(cornerRadius: 12))
    .disabled(writing)
  }
}
