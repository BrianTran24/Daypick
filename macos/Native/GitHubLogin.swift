import SwiftUI

struct GitHubLoginPanel: View {
  @EnvironmentObject private var store: Store
  @Environment(\.openURL) private var openURL
  var repository: String?
  var renew = false
  var collaborationRepository: String?
  private var upgradeCollaboration: Bool { collaborationRepository != nil }
  let cancel: () -> Void
  let completed: () -> Void
  @State private var clientID = ""
  @State private var code: String?
  @State private var issue: String?
  @State private var request: Task<Void, Never>?

  private var canReuseAuthorization: Bool {
    repository != nil && !renew && store.profile.hasBrowserRepositoryAccess
  }
  private var access: GitHubOAuth.Access {
    if canReuseAuthorization || (renew && repository == nil) { return store.profile.browserAccess }
    return GitHubOAuth.signInAccess
  }
  private var title: String {
    if renew && repository == nil { return L("Verify GitHub Sign-In Again") }
    if access == .repository { return L("Authorize Repository Sync") }
    if repository != nil || upgradeCollaboration { return L("Authorize Repository Sync and Collaboration") }
    return L("Sign In to GitHub")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Label(title, systemImage: "person.crop.circle")
          .font(DaypickStyle.panelTitle)
        Spacer()
        Button {
          request?.cancel()
          cancel()
        } label: { Image(systemName: "xmark.circle.fill") }
          .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel(L("Close"))
      }
      if store.profile.pendingLoginUpgrade == true {
        Text(L("Manual tokens are no longer supported. Sign in to GitHub again. Your stories and encryption passphrases are safe."))
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      if repository != nil || upgradeCollaboration {
        Text(verbatim: repository ?? collaborationRepository ?? "")
          .font(DaypickStyle.heading).lineLimit(1).truncationMode(.middle)
        if let account = store.profile.browserAccount {
          let repo = (repository ?? collaborationRepository).flatMap { try? GitHubRepository($0) }
          Text(verbatim: store.accountLabel(account, for: repo)).foregroundStyle(.secondary)
        }
      } else if renew {
        Text(L("Verify your existing access again using %1$@.", store.profile.browserAccount.map { store.accountLabel($0, for: store.storyRepository) } ?? ""))
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      } else {
        Text(L("Sign in to view and accept story invitations and authorize repository sync and collaboration in one step. Daypick connects only to repositories you confirm."))
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      if access == .collaboration {
        Text(L("The repo scope grants read and write access to public and private repositories your account can access. The read:org scope allows reading organization and team memberships and organization projects to verify collaborators."))
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      } else if access == .repository && code != nil {
        Text(L("Authorize as %1$@. The GitHub repo scope allows reading and writing all public and private repositories available to this account. Daypick only uses it for repositories you approve.", store.profile.browserAccount.map { store.accountLabel($0, for: store.storyRepository) } ?? ""))
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      if let code {
        Text(L("Enter this code on GitHub and confirm. Do not share the code."))
          .fixedSize(horizontal: false, vertical: true)
        Text(verbatim: code).font(.system(size: 24, weight: .semibold, design: .monospaced))
          .textSelection(.enabled).frame(maxWidth: .infinity).padding(.vertical, 12)
          .background(.primary.opacity(0.055), in: .rect(cornerRadius: 12))
        HStack {
          Link("github.com/login/device", destination: GitHubOAuth.verificationURL)
          Spacer()
          Button(L("Copy Code and Open GitHub")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
            openURL(GitHubOAuth.verificationURL)
          }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        }
      }
      if request != nil {
        HStack {
          ProgressView().controlSize(.small)
          Text(code == nil ? L("Checking GitHub authorization…") : L("Waiting for browser authorization…")).foregroundStyle(.secondary)
        }
      } else {
        if GitHubOAuth.bundledID.isEmpty && (repository == nil || !GitHubOAuth.validID(clientID)) {
          Text(L("Enter Daypick’s public OAuth Client ID for this build. Never enter a client secret or token."))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          TextField(String("Client ID"), text: $clientID).textFieldStyle(.roundedBorder)
          Link(L("Register an OAuth App and enable Device Flow"),
            destination: URL(string: "https://github.com/settings/applications/new")!)
        }
        if let issue { Text(issue).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        HStack {
          Button(repository == nil && !renew && !upgradeCollaboration ? L("Continue Offline") : L("Back"), action: cancel)
          Spacer()
          Button(canReuseAuthorization ? L("Continue") : L("Get GitHub Code"), action: start)
            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            .disabled(!GitHubOAuth.validID(clientID.clean))
        }
      }
    }
    .onAppear {
      clientID = store.profile.loginClientID
      if canReuseAuthorization && GitHubOAuth.validID(clientID) { start() }
    }
    .onDisappear { request?.cancel() }
  }

  private func start() {
    guard request == nil else { return }
    issue = nil
    let oauth = GitHubOAuth(clientID: clientID.clean, access: access, fetch: store.memberService.fetch)
    request = Task { @MainActor in
      defer { code = nil; request = nil }
      do {
        if store.requiresCredentialCleanup {
          try await store.upgradeGitHubLogin(using: .shared)
          try Task.checkCancellation()
        }
        try await store.authorizeGitHub(oauth, repository: repository, renew: renew) {
          if !Task.isCancelled { code = $0 }
        }
        if !Task.isCancelled { completed() }
      } catch {
        if !Task.isCancelled { issue = error.localizedDescription }
      }
    }
  }
}

struct GitHubJoinButton: View {
  @EnvironmentObject private var store: Store

  var body: some View {
    HStack {
      if let viewer = store.inbox.viewer {
        let name = store.displayName(viewer)
        GitHubAvatar(member: viewer, size: 22, displayName: name)
        Text(name).lineLimit(1)
        Button(store.inbox.title) { store.openInvitationInbox() }
      } else {
        Button(L("Sign In to GitHub")) { store.panel = .githubLogin }.buttonStyle(.borderedProminent)
      }
      Spacer()
      Button(L("Connect GitHub Repository…")) { store.openSync() }
    }
  }
}
