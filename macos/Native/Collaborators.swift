import SwiftUI

struct RepositoryAccessPanel: View {
  @EnvironmentObject private var store: Store
  let address: String
  @State private var selectedTab: RepositoryAccessTab = .collaborators
  @State private var snapshot: RepositoryAccessSnapshot?
  @State private var accessRequiresRefresh = false
  @State private var username = ""
  @State private var candidate: GitHubMember?
  @State private var confirmation: InvitationAction?
  @State private var busy = false
  @State private var refreshing = false
  @State private var checkingAccess = false
  @State private var writing = false
  @State private var status: String?
  @State private var error: String?
  @State private var credentialRejected = false
  @State private var upgrading = false
  @State private var verifyAfterLogin = false

  init(address: String, prepared: RepositoryAccessSnapshot? = nil, rejected: Bool = false) {
    self.address = address
    _snapshot = State(initialValue: prepared)
    _credentialRejected = State(initialValue: rejected)
    _accessRequiresRefresh = State(initialValue: rejected)
  }

  private var info: SyncInfo? { store.connection(address) }
  private var currentDirectory: MemberDirectory? { info.flatMap(store.profile.members) }
  private var directory: MemberDirectory? { snapshot?.directory ?? currentDirectory }
  private var pending: [RepositoryInvitation]? { snapshot?.pending }
  private var credentialControlsDisabled: Bool { busy || store.loadingMembers }
  private var canManageInvitations: Bool {
    // Keep the last complete result visible while refreshing after an invitation.
    if writing && refreshing && !accessRequiresRefresh && snapshot?.pending != nil {
      return snapshot?.canWrite == true
    }
    return canWrite
  }
  private var loginNeedsRenewal: Bool {
    credentialRejected && store.browserAccountForCollaboration != nil
  }
  private var canWrite: Bool {
    !credentialRejected && !accessRequiresRefresh && store.hasCollaboratorAccess(for: address, snapshot: snapshot)
  }

  var body: some View {
    if upgrading {
      GitHubLoginPanel(renew: loginNeedsRenewal,
        collaborationRepository: store.profile.browserAccount != nil && !loginNeedsRenewal ? info?.repository?.path : nil,
        cancel: { upgrading = false }) {
        verifyAfterLogin = true
        upgrading = false
      }
    } else {
      settings.task(id: address) {
        guard info?.repository != nil else { return }
        guard verifyAfterLogin, !Task.isCancelled else { return }
        verifyAfterLogin = false
        checkingAccess = true
        defer { checkingAccess = false }
        await refresh(browser: directory == nil)
      }
    }
  }

  private var settings: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text((checkingAccess ? store.canManageCollaborators(for: address) : canManageInvitations)
          ? L("Manage Collaborators") : L("Repository Access & Collaborators"))
          .font(DaypickStyle.panelTitle).fixedSize()
        if let repo = info?.repository {
          Text(verbatim: repo.path).foregroundStyle(.secondary)
            .lineLimit(1).truncationMode(.middle).help(repo.path)
        }
        Spacer(minLength: 0)
        if checkingAccess || busy { ProgressView().controlSize(.small) }
        Button { store.panel = nil } label: { Image(systemName: "xmark.circle.fill") }
          .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel(L("Close")).disabled(writing)
      }
      .frame(height: 24)
      repositorySettings
    }
  }

  private var repositorySettings: some View {
    VStack(alignment: .leading, spacing: RosterLayout.sectionGap) {
      if let repo = info?.repository {
        AttributionEditor(address: address, viewer: directory?.viewer).disabled(writing)
        if let error {
          Text(error).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if !checkingAccess {
          loginRecovery(repo)
        }
        if let directory {
          management(repo, directory)
            .disabled(busy && !refreshing)
            .alert(item: $confirmation) { action in alert(for: action, repo: repo, viewer: directory.viewer) }
        } else if checkingAccess {
          // Reserve the compact tab and list area during the initial lookup.
          Color.clear.frame(height: 32 + RosterLayout.sectionGap + RosterLayout.rows(2))
        }
      } else {
        Text(L("The repository state changed.")).foregroundStyle(.secondary)
      }
    }
  }

  @ViewBuilder private func loginRecovery(_ repo: GitHubRepository) -> some View {
    Group {
      if credentialRejected {
        Button(L("Verify GitHub Sign-In Again")) { upgrading = true }
      } else if store.profile.browserAccount == nil {
        Button(L("Sign In to GitHub")) { upgrading = true }
      } else if store.browserAccountForCollaboration == nil {
        Button(L("Authorize Repository Sync and Collaboration…")) { upgrading = true }
      } else if directory == nil {
        Button(error == nil ? L("Authorize with GitHub") : L("Retry")) { verify(repo, browser: true) }
      } else if accessRequiresRefresh {
        Button(L("Retry")) { Task { await refresh() } }
      }
    }
    .disabled(credentialControlsDisabled)
  }

  @ViewBuilder private func management(_ repo: GitHubRepository, _ directory: MemberDirectory) -> some View {
    let tab = selectedTab.visible(in: snapshot)
    let showingPending = tab == .invitations
    let showSearch = showingPending && canManageInvitations
    if let pending {
      Switcher(title: L("Repository Access & Collaborators"), options: RepositoryAccessTab.allCases,
        selection: $selectedTab, expand: true) { tab in
        tab == .invitations ? L("Sent Invitations · %1$@", pending.count) : L("Collaborators · %1$@", directory.members.count)
      }
    } else {
      Text(L("Collaborators · %1$@", directory.members.count)).font(DaypickStyle.heading)
    }
    if showSearch {
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField(L("Full GitHub username"), text: $username)
          .textFieldStyle(.plain).onSubmit { search(repo) }
          .onChange(of: username) { candidate = nil; status = nil; error = nil }
        Button(L("Find")) { search(repo) }.disabled(username.clean.isEmpty || accessRequiresRefresh)
      }
      .padding(.horizontal, 10).frame(height: RosterLayout.searchHeight)
      .background(.primary.opacity(0.05), in: .rect(cornerRadius: 12))
      if let candidate {
        HStack(spacing: 8) {
          account(candidate)
          Spacer()
          if candidate.id == directory.viewer.id || directory.members.contains(where: { $0.id == candidate.id }) {
            Text(L("Already a collaborator")).foregroundStyle(.secondary)
          } else if pending?.contains(where: { $0.invitee?.id == candidate.id }) == true {
            Text(L("Pending")).foregroundStyle(.secondary)
          } else {
            Button(L("Invite…")) {
              if !busy && canWrite { confirmation = .send(candidate) }
            }.buttonStyle(.borderedProminent).disabled(accessRequiresRefresh)
          }
        }.padding(.horizontal, 6)
      }
    }
    if let outgoingError = snapshot?.outgoingError, showingPending || pending == nil {
      Text(outgoingError).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    FadingScrollView {
      LazyVStack(spacing: RosterLayout.rowGap) {
        if showingPending, let pending {
          if pending.isEmpty { empty(L("No pending invitations")) }
          ForEach(pending) { invite in
            HStack(spacing: 8) {
              if let member = invite.invitee { account(member) }
              else { Text(invite.label) }
              Spacer()
              role(invite.permissions)
              if canManageInvitations {
                Button(L("Revoke…")) {
                  if !busy && canWrite { confirmation = .cancel(invite) }
                }
                  .disabled(accessRequiresRefresh)
                  .accessibilityLabel(L("Revoke invitation to %1$@", invite.invitee.map { store.profile.displayName($0, for: repo) } ?? invite.label))
              }
            }.frame(height: RosterLayout.rowHeight)
          }
        } else {
          if directory.members.isEmpty { empty(L("No collaborators")) }
          ForEach(directory.members) { member in
            HStack(spacing: 8) {
              account(member)
              if member.id == directory.viewer.id { Text(L("Me")).foregroundStyle(.secondary) }
              Spacer()
              role(directory.roles?[String(member.id)])
            }.frame(height: RosterLayout.rowHeight)
          }
        }
      }.padding(.horizontal, 6)
    }
    .frame(height: RosterLayout.viewport(members: directory.members.count, pending: pending?.count,
      canInvite: canManageInvitations, showingSearch: showSearch))
    .scrollBounceBehavior(.basedOnSize)
    .id(tab)
    if let status { Text(status).fixedSize(horizontal: false, vertical: true) }
  }

  private func account(_ user: GitHubMember) -> some View {
    let name = store.profile.displayName(user, for: info?.repository)
    return HStack(spacing: 8) {
      GitHubAvatar(member: user, size: 24, displayName: name)
      Text(name).font(DaypickStyle.heading).lineLimit(1).truncationMode(.middle).help(name)
    }
  }

  private func role(_ value: String?) -> some View {
    let name = repositoryRole(value)
    return Text(name).lineLimit(1).foregroundStyle(.secondary).help(name)
  }

  private func empty(_ title: String) -> some View {
    Text(title).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: RosterLayout.rowHeight)
  }

  private func alert(for action: InvitationAction, repo: GitHubRepository, viewer: GitHubMember) -> Alert {
    let perform: () -> Void = { Task { await update(action, repo: repo, viewer: viewer) } }
    switch action {
    case .send(let user):
      return Alert(
        title: Text(L("Invite %1$@?", store.accountLabel(user, for: repo))),
        message: Text(L("Invite this user as %1$@ with read and write access to the entire %2$@ repository. Share the workspace passphrase separately.", store.accountLabel(viewer, for: repo), repo.path)),
        primaryButton: .default(Text(L("Send Invitation"))) { perform() }, secondaryButton: .cancel(Text(L("Cancel"))))
    case .cancel(let invite):
      return Alert(
        title: Text(L("Revoke the invitation to %1$@?", invite.invitee.map { store.accountLabel($0, for: repo) } ?? invite.label)),
        message: Text(L("Revoke the invitation to %2$@ as %1$@.", store.accountLabel(viewer, for: repo), repo.path)),
        primaryButton: .destructive(Text(L("Revoke Invitation"))) { perform() }, secondaryButton: .cancel(Text(L("Cancel"))))
    }
  }

  private func search(_ repo: GitHubRepository) {
    guard !busy, canWrite, !username.clean.isEmpty else { return }
    busy = true
    candidate = nil
    error = nil
    status = nil
    Task {
      defer { busy = false }
      do {
        let token = try await store.memberToken(for: repo)
        candidate = try await store.memberService.lookup(username, token: token)
      } catch { reportCredentialError(error) }
    }
  }

  private func reportCredentialError(_ failure: Error) {
    if failure is MemberService.InvalidCredential {
      credentialRejected = true
      accessRequiresRefresh = true
      store.confirmedRepositoryManagers[address] = nil
      error = nil
    } else {
      error = failure.localizedDescription
    }
  }

  private func verify(_ repo: GitHubRepository, browser: Bool = false) {
    guard !busy, !store.loadingMembers, info?.repository == repo else { return }
    Task { await refresh(browser: browser) }
  }

  private func refresh(browser: Bool = false) async {
    guard !busy else { return }
    refreshing = true
    busy = true
    defer { busy = false; refreshing = false }
    await reload(browser: browser)
  }

  private func reload(browser: Bool = false) async {
    if snapshot == nil, let currentDirectory {
      snapshot = RepositoryAccessSnapshot(directory: currentDirectory)
    }
    var rosterVerified = false
    do {
      try await store.refreshMembers(usingBrowserAuthorization: browser, for: address)
      rosterVerified = true
      credentialRejected = false
      if browser {
        candidate = nil
        status = nil
      }
      guard let currentDirectory else { throw Issue(L("The repository state changed.")) }
      let updated = try await store.repositoryAccessSnapshot(for: address, directory: currentDirectory)
      try Task.checkCancellation()
      snapshot = updated
      accessRequiresRefresh = false
      error = nil
    } catch is CancellationError {
      return
    } catch {
      if rosterVerified && browser, let currentDirectory {
        snapshot = RepositoryAccessSnapshot(directory: currentDirectory)
      }
      accessRequiresRefresh = true
      reportCredentialError(error)
    }
  }

  private func update(_ action: InvitationAction, repo: GitHubRepository, viewer: GitHubMember) async {
    guard !busy, canWrite else { return }
    busy = true
    writing = true
    defer { busy = false; writing = false; refreshing = false }
    error = nil
    status = nil
    do {
      status = try await store.manageInvitation(action, for: repo, confirmedViewerID: viewer.id)
      candidate = nil
      refreshing = true
      await reload()
    } catch {
      accessRequiresRefresh = true
      store.confirmedRepositoryManagers[address] = nil
      reportCredentialError(error)
    }
  }
}

private enum RosterLayout {
  static let rowHeight: CGFloat = 32
  static let rowGap: CGFloat = 4
  static let sectionGap: CGFloat = 8
  static let searchHeight: CGFloat = 36

  static func rows(_ count: Int) -> CGFloat {
    CGFloat(max(1, count)) * (rowHeight + rowGap) - rowGap
  }

  // Share one height across tabs. The fixed search field takes space from the invitation list.
  static func viewport(members: Int, pending: Int?, canInvite: Bool, showingSearch: Bool) -> CGFloat {
    let search = searchHeight + sectionGap
    let invitations = pending.map { rows($0) + (canInvite ? search : 0) } ?? 0
    let height = min(rows(5), max(rows(members), invitations))
    return height - (showingSearch ? search : 0)
  }
}

func repositoryRole(_ value: String?) -> String {
  switch value {
  case "admin": L("Admin")
  case "maintain": L("Maintain")
  case "write", "push": L("Write")
  case "triage": L("Triage")
  case "read", "pull": L("Read only")
  case nil, "": L("Unknown permission")
  default: value ?? ""
  }
}
#if DEBUG
@MainActor private func collaborationPreviewStore() -> Store {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaypickPreview-\(UUID().uuidString)", isDirectory: true)
    let store = Store(root: root)
    store.workspace?.otherSyncs = [SyncInfo(address: "https://github.com/preview/example.git")]
    store.profile.directory = MemberDirectory(path: "preview/example", viewer: GitHubMember(id: 1, login: "demo"), members: [], fetched: Date(), usesBrowserAuthorization: true)
    return store
}
#Preview("Collaborators") {
    RepositoryAccessPanel(address: "https://github.com/preview/example.git")
        .environmentObject(collaborationPreviewStore())
        .frame(width: 600, height: 600)
        .allowsHitTesting(false)
}
#endif
