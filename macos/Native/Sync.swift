import SwiftUI
import UniformTypeIdentifiers

private struct BackupPreview {
  let content: String
  let summary: String
  let backup: Data
}

private struct RepositoryAuthorization {
  let path: String
  var renew = false
  var resumeJoin = false
  var resumeSelection: SyncInfo?
}

private enum CatalogState {
  case locked, ready(RepositoryCatalog, matching: StoryDirectory.Item?)
}

struct SyncPanel: View {
  @EnvironmentObject private var store: Store
  @State private var input = ""
  @State private var password = ""
  @State private var repeatPass = ""
  @State private var storyChoice: StoryAssociationChoice?
  @State private var choiceError: String?
  @State private var notice = ""
  @State private var preview: BackupPreview?
  @State private var candidate: SyncInfo?
  @State private var catalogState: CatalogState = .locked
  @State private var joining = Set<String>()
  private struct StoryJoin {
    let ids: Set<String>
    let verifyCollaboration: Bool
  }
  @State private var submission: StoryJoin?
  @Environment(\.scenePhase) private var scenePhase
  @State private var gitAvailable: Bool?
  @State private var checkID = 0
  @State private var activeGitCheck: Int?
  @State private var requestingInstall = false
  @State private var started = false
  @State private var checkingCatalog = false
  @State private var authorizing: RepositoryAuthorization?
  @State private var signingIn = false

  let local: Bool
  let action: SyncAction?

  init(local: Bool = false, action: SyncAction? = nil, prepared: PreparedSync? = nil) {
    if let prepared {
      _gitAvailable = State(initialValue: prepared.gitAvailable)
      _started = State(initialValue: prepared.gitAvailable)
      _candidate = State(initialValue: prepared.connection)
      if let catalog = prepared.catalog {
        _catalogState = State(initialValue: .ready(catalog, matching: nil))
      }
    }
    self.local = local
    self.action = action
  }

  private var invitation: String? { if case .join(let path) = action { return path }; return nil }
  private var association: RepositoryAssociation? {
    if case .association(let entry) = action { return entry }
    return nil
  }
  private var catalog: RepositoryCatalog? {
    if case .ready(let value, _) = catalogState { return value }
    return nil
  }
  private var connection: SyncInfo {
    if case .retry(let target, _) = action, let info = store.connection(target.address) { return info }
    return candidate ?? SyncInfo()
  }
  private var creating: Bool { candidate != nil && connection.head == nil && connection.needsPull != true }
  private var personalStories: [Story] {
    store.workspace?.stories.filter { store.workspace?.connection(for: $0.id) == nil } ?? []
  }
  private var showConnections: Bool {
    guard !store.connections.isEmpty else { return false }
    switch action {
    case nil: return true
    default: return false
    }
  }

  var body: some View {
    if signingIn {
      GitHubLoginPanel(cancel: { signingIn = false }) {
        signingIn = false
        store.monitorRepository()
      }
    } else if let authorization = authorizing {
      GitHubLoginPanel(repository: authorization.path, renew: authorization.renew, cancel: { authorizing = nil }) {
        authorizing = nil
        if let info = authorization.resumeSelection {
          run(loading: true) { try await choose(info) }
        } else if authorization.resumeJoin {
          connect(authorization.path)
        } else {
          notice = L("GitHub repository authorization is ready.")
        }
      }
    } else {
      content
    }
  }

  private var content: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text(local ? L("Local Backup") : catalog != nil && association == nil ? L("Choose Stories") :
          showConnections && candidate == nil ? L("Choose Stories") : panelTitle).font(DaypickStyle.panelTitle)
        Spacer()
        Button { store.panel = nil } label: { Image(systemName: "xmark.circle.fill") }
          .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel(L("Close"))
      }
      if let preview {
        Text(preview.summary)
        Text(store.connections.isEmpty ? L("Your workspace will be backed up before importing.") :
          L("Daypick will back up your workspace and disconnect the repository first. Restored stories will stay on this Mac. Repository data won’t change."))
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        HStack {
          Button(L("Back")) { self.preview = nil }
          Spacer()
          Button(L("Replace Workspace"), role: .destructive) { restore(preview) }
        }
      } else if local {
        passwordFields
        HStack {
          Spacer()
          Button(L("Import Encrypted Backup…")) { importBackup() }
          Button(L("Export Encrypted Backup…")) { exportBackup() }.buttonStyle(.borderedProminent)
        }
      } else if gitAvailable == nil {
        ProgressView(L("Checking for Git…")).controlSize(.small)
      } else if gitAvailable == false {
        gitSetup
      } else if case .retry(let target, let conversion) = action {
        if let repo = store.connection(target.address)?.repository { repositoryDetails(repo) }
        if conversion {
          Text(LegacyConversion().localizedDescription).fixedSize(horizontal: false, vertical: true)
        } else {
          Text(L("Reenter the workspace passphrase."))
        }
        SecureField(L("Workspace passphrase, at least 12 characters"), text: $password)
        Button(conversion ? L("Convert and Update") : L("Unlock")) {
          let pass = password
          store.panel = nil
          Task { await store.updateStory(target, password: pass, allowConversion: conversion) }
        }
        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        .disabled((!conversion || !password.isEmpty) && password.clean.utf16.count < 12)
      } else if let repo = connection.repository {
        repositoryDetails(repo)
        switch catalogState {
        case .ready(let catalog, let match):
          if case .currentStory(let id) = association { storyAssociation(id, catalog: catalog, match: match) }
          else if association == .connections || (action == nil && catalog.head.isEmpty && connection.address.flatMap(store.connection) == nil) {
            confirmConnection(catalog)
          }
          else { storyPicker(catalog) }
        case .locked:
          if connection.address == repo.https &&
            (invitation != nil || store.connection(repo.https) != nil) { browserAccess(repo) }
          passwordFields
          HStack {
            Button(L("Back")) { reset() }
            Spacer()
            Button(association == nil ? L("Choose Stories") : L("Continue")) { run(loading: true) { try await choose(connection) } }
              .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
              .disabled(password.clean.utf16.count < 12 || (creating && repeatPass.isEmpty))
          }
        }
      } else if showConnections {
        updateList
      } else if case .manage(let address) = action {
        if let info = store.connection(address) {
          if store.needsLoginConsent(info), let repo = info.repository {
            repositoryDetails(repo)
            Button(store.profile.browserAccount == nil ? L("Sign In to GitHub") : L("Connect with GitHub")) {
              run(loading: true) { try await choose(info) }
            }.buttonStyle(.borderedProminent)
          } else {
            Button(L("Retry")) { run(loading: true) { try await choose(info) } }
          }
        } else {
          Text(L("The repository state changed.")).foregroundStyle(.secondary)
        }
      } else if let path = invitation {
        Label(path, systemImage: "lock.fill").font(DaypickStyle.heading)
        let repo = try? GitHubRepository(path)
        let useSavedAuthorization = repo.map { store.profile.browserAccount != nil &&
          store.profile.hasBrowserRepositoryAccess && !store.profile.usesBrowser(for: $0.https) } ?? false
        if useSavedAuthorization {
          Text(store.browserAccountForCollaboration != nil
            ? L("Daypick will reuse your GitHub authorization to connect and verify collaboration access after you join.")
            : L("Daypick will use your existing GitHub authorization to connect to this repository."))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if let repo { browserAccess(repo) }
        passwordFields
        HStack {
          Spacer()
          Button(L("Choose Stories")) {
            if useSavedAuthorization {
              authorizing = RepositoryAuthorization(path: path, resumeJoin: true)
            } else {
              connect(path)
            }
          }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
           .disabled(password.clean.utf16.count < 12)
        }
      } else {
        connectionForm
      }
      if store.busy && !store.preparingPanel && submission == nil {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text(checkingCatalog && !local ? L("Loading repository stories…") : L("Working…")).font(DaypickStyle.detail).foregroundStyle(.secondary)
        }
      }
      if !notice.isEmpty { Text(notice).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    }
    .disabled(store.busy || submission != nil)
    .onChange(of: scenePhase) { _, phase in
      if phase == .active && gitAvailable == false { checkID += 1 }
    }
    .task(id: checkID) {
      guard !local, gitAvailable != true, gitAvailable == nil || checkID > 0 else { return }
      let request = checkID
      activeGitCheck = request
      defer { if activeGitCheck == request { activeGitCheck = nil } }
      let available = await Task.detached(priority: .userInitiated) { GitTools.available() }.value
      guard !Task.isCancelled else { return }
      gitAvailable = available
      guard available, !started else { return }
      started = true
      notice = ""
      if case .manage(let address) = action, let info = store.connection(address) {
        run(loading: true) { try await choose(info) }
      }
    }
  }

  private var panelTitle: String {
    if case .retry = action { return L("Update current story") }
    if case .manage = action { return L("Choose Stories") }
    if invitation != nil { return L("Join Stories") }
    if case .currentStory(let id) = association,
      let story = store.workspace?.stories.first(where: { $0.id == id }) {
      return L("Link “%1$@” to a Repository", story.name)
    }
    return L("Repository")
  }

  @ViewBuilder private func browserAccess(_ repo: GitHubRepository) -> some View {
    if store.profile.browserAccount != nil {
      if store.profile.usesBrowser(for: repo.https) {
        Button(L("Verify GitHub Repository Access Again…")) {
          authorizing = RepositoryAuthorization(path: repo.path, renew: true)
        }.buttonStyle(.link)
      } else {
        VStack(alignment: .leading, spacing: 6) {
          Text(L("Sign in with GitHub to enable repository sync and collaboration."))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          Button(L("Authorize Repository Sync and Collaboration…")) { authorizing = RepositoryAuthorization(path: repo.path) }.buttonStyle(.link)
        }
      }
    }
  }

  private var updateList: some View {
    VStack(alignment: .leading, spacing: 12) {
      FadingScrollView {
        VStack(alignment: .leading, spacing: 12) {
          ForEach(store.connections, id: \.address) { info in
            let names = store.workspace?.stories(in: info).map(\.name).joined(separator: L("List separator")) ?? ""
            VStack(alignment: .leading, spacing: 6) {
              HStack {
                Label(info.repository?.path ?? "", systemImage: "book.closed")
                  .font(DaypickStyle.heading).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button(L("Choose Stories")) { run(loading: true) { try await choose(info) } }.buttonStyle(.link)
              }
              if !names.isEmpty { Text(names).foregroundStyle(.secondary).lineLimit(2).help(names) }
              if info.paused {
                Text(L("You’ve left all shared stories")).foregroundStyle(.secondary)
              }
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.05), in: .rect(cornerRadius: 10))
          }
        }
      }.frame(height: min(280, CGFloat(store.connections.count) * 108))
    }
  }

  private var connectionForm: some View {
    RepositoryConnectionForm(
      existing: association == nil ? [] : store.connections,
      input: $input,
      association: association,
      choose: { info in run(loading: true) { try await choose(info) } },
      connect: connect
    )
  }

  private func confirmConnection(_ catalog: RepositoryCatalog) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(L("After connecting, use Choose Stories in the account menu to join stories. Connecting does not share any stories."))
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        Button(L("Back")) { reset() }
        Spacer()
        Button(L("Confirm Connection")) {
          run {
            try await store.completeRepositoryAssociation(.connections, with: connection, catalog: catalog, password: password)
            store.panel = nil
          }
        }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
      }
    }
  }

  @ViewBuilder private func storyAssociation(_ id: String, catalog: RepositoryCatalog,
    match: StoryDirectory.Item?) -> some View {
    if let story = personalStories.first(where: { $0.id == id }) {
      VStack(alignment: .leading, spacing: 12) {
        associationOption(L("Publish “%1$@” as a new story", story.name), choice: .publishNew, story: id, catalog: catalog)
        if let match {
          Text(L("Link to an existing repository story")).font(DaypickStyle.heading)
          associationOption(match.name, choice: .existing(match.id), story: id, catalog: catalog)
        }
        if let choiceError {
          Text(choiceError).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if storyChoice == .publishNew {
          Text(L("Keep the name “%1$@” and share its main lines, branches, tasks, and history to this repository.", story.name))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          if catalog.isLegacy { legacyWarning }
        } else if case .existing = storyChoice {
          Text(L("The local and repository copies of “%1$@” have the same ID and content. Confirm to enable sync. No stories will be uploaded or replaced now.", story.name))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
          Button(L("Back")) { reset() }
          Spacer()
          Button(match == nil || storyChoice == .publishNew ? L("Confirm Publish and Share") : L("Confirm Link")) {
            guard let storyChoice else { return }
            run {
              try await store.completeRepositoryAssociation(.currentStory(id), with: connection, catalog: catalog,
                password: password, choice: storyChoice, verifyCollaboration: shouldVerifyCollaboration)
              store.panel = nil
            }
          }.buttonStyle(.borderedProminent)
            .disabled(choiceError != nil || storyChoice == nil)
        }
      }
    } else {
      Text(L("The story has changed. Select it again.")).foregroundStyle(.secondary)
    }
  }

  private func associationOption(_ label: String, choice: StoryAssociationChoice, story: String,
    catalog: RepositoryCatalog) -> some View {
    Button {
      storyChoice = choice
      choiceError = nil
      do { try catalog.validateAssociation(choice, story: story) }
      catch { choiceError = error.localizedDescription }
    } label: {
      HStack(spacing: 8) {
        Image(systemName: storyChoice == choice ? "largecircle.fill.circle" : "circle").accessibilityHidden(true)
        Text(verbatim: label).lineLimit(1).truncationMode(.middle)
        Spacer()
      }
      .padding(.horizontal, 8).frame(minHeight: 32)
    }.buttonStyle(MenuRow())
      .background(.primary.opacity(0.05), in: .rect(cornerRadius: 8))
      .accessibilityAddTraits(storyChoice == choice ? .isSelected : [])
  }

  private var legacyWarning: some View {
    Text(L("The first write converts the older snapshot to individually encrypted stories. All collaborators will need the updated app."))
      .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
  }

  private func storyPicker(_ repo: RepositoryCatalog) -> some View {
    let available = repo.joinableStories(for: connection)
    let title = invitation == nil ? L("Sync") : L("Join Stories")
    let choices = VStack(alignment: .leading, spacing: 8) {
      Text(L("Join Repository Stories")).font(DaypickStyle.heading)
      ForEach(available) { item in
        Toggle(item.name, isOn: checked(item.id, in: $joining))
      }
    }.toggleStyle(.checkbox).frame(maxWidth: .infinity, alignment: .leading)
    return VStack(alignment: .leading, spacing: 16) {
      if !available.isEmpty {
        ViewThatFits(in: .vertical) {
          choices.fixedSize(horizontal: false, vertical: true)
          FadingScrollView { choices }.frame(height: 235)
        }
        .frame(maxHeight: 235)
        .fixedSize(horizontal: false, vertical: true)
      }
      if submission?.verifyCollaboration ?? shouldVerifyCollaboration {
        Text(L("Daypick will use the same GitHub authorization to verify collaboration access for this repository."))
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        if available.isEmpty {
          Text(repo.directory.stories.isEmpty ? L("No stories in this repository") : L("All stories joined"))
        }
        Spacer()
        Button { applyChoices(repo) } label: {
          ZStack {
            Text(L("Syncing…")).hidden()
            Text(title).hidden()
            Text(submission == nil ? title : L("Syncing…"))
          }
        }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
          .disabled(!repo.canJoin(joining, in: connection))
      }
    }
  }

  private func checked(_ id: String, in ids: Binding<Set<String>>) -> Binding<Bool> {
    Binding(get: { ids.wrappedValue.contains(id) }, set: { on in
      if on { ids.wrappedValue.insert(id) } else { ids.wrappedValue.remove(id) }
    })
  }

  private func reset() {
    if case .manage = action {
      store.panel = nil
      return
    }
    candidate = nil
    catalogState = .locked
    storyChoice = nil
    choiceError = nil
    joining = []
    password = ""
    repeatPass = ""
    notice = ""
  }

  private func connect(_ input: String) {
    guard store.profile.browserAccount != nil else { signingIn = true; return }
    run(loading: true) {
      let repo = try GitHubRepository(input)
      let path = repo.path.lowercased()
      guard !store.connections.contains(where: { $0.repository?.path.lowercased() == path })
      else { throw Issue(L("This repository is already connected.")) }
      let result: (address: String, exists: Bool)
      if invitation != nil {
        result = try await store.probeInvitation(input)
      } else {
        result = try await store.probeWithLogin(repo)
      }
      if !result.exists {
        if invitation != nil { throw Issue(L("No workspace data found in this repository.")) }
      }
      let info = SyncInfo(address: result.address, needsPull: result.exists)
      if invitation != nil {
        try await choose(info)
      } else {
        catalogState = .locked
        candidate = info
      }
    }
  }

  private func choose(_ info: SyncInfo) async throws {
    guard let address = info.address else { return }
    if store.connection(address) != nil, store.needsLoginConsent(info), let repo = info.repository {
      guard store.profile.browserAccount != nil else { signingIn = true; return }
      authorizing = RepositoryAuthorization(path: repo.path, resumeSelection: info)
      return
    }
    let creating = info.head == nil && info.needsPull != true
    if creating && password != repeatPass { throw Issue(L("Passphrases don’t match.")) }
    let repo: RepositoryCatalog
    do {
      repo = try await store.storyCatalog(for: info, password: password, restore: association == nil)
    } catch is SyncService.NeedsPassword {
      candidate = info
      throw SyncService.NeedsPassword()
    }
    let selected = store.connection(address) ?? info
    let match: StoryDirectory.Item?
    if case .currentStory(let id) = association {
      match = try await store.matchingRepositoryStory(id, with: selected, catalog: repo, password: password)
    } else {
      match = nil
    }
    candidate = selected
    catalogState = .ready(repo, matching: match)
  }

  private var shouldVerifyCollaboration: Bool {
    guard let address = connection.address else { return false }
    return store.connection(address) == nil && store.browserAccountForCollaboration != nil &&
      store.profile.usesBrowser(for: address)
  }

  private func applyChoices(_ repo: RepositoryCatalog) {
    guard !store.busy, submission == nil, repo.canJoin(joining, in: connection) else { return }
    let request = StoryJoin(ids: joining, verifyCollaboration: shouldVerifyCollaboration)
    // Set the inline progress state before run publishes busy. Keep the same
    // rows and verification hint through the sheet dismissal animation.
    submission = request
    run {
      if let path = invitation, !store.awaitingConnection.contains(path) {
        throw Issue(L("The invitation changed or expired. Review the updated list."))
      }
      try await store.updateStories(connection, joining: request.ids, password: password, expected: repo.head,
        verifyCollaboration: request.verifyCollaboration)
      if let id = repo.directory.stories.first(where: { request.ids.contains($0.id) })?.id, let address = connection.address, let info = store.connection(address),
        let first = store.workspace?.repos.first(where: { $0.storyID == (info.localIDs?[id] ?? id) }) {
        store.select(first.id)
        store.page = .board
      }
      store.panel = nil
    }
  }

  func run(loading: Bool = false, _ work: @escaping @MainActor () async throws -> Void) {
    guard !store.busy else { return }
    notice = ""
    checkingCatalog = loading
    store.busy = true
    Task { @MainActor in
      defer { checkingCatalog = false; store.busy = false }
      do { try await work() } catch is SyncService.NeedsPassword {
        submission = nil
        catalogState = .locked
        storyChoice = nil
        choiceError = nil
        password = ""
        repeatPass = ""
        notice = L("Reenter the workspace passphrase.")
      } catch {
        submission = nil
        if loading { store.showToast(error.localizedDescription, kind: .warning) }
        else { store.error = error.localizedDescription }
      }
    }
  }

  private func readBackup(_ file: URL) {
    run(loading: true) {
      let typed = password, old = try store.query("repos")
      let data = try await Task.detached {
        let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
        return (try Vault.open(bytes, password: typed), try Vault.seal(old, password: typed))
      }.value
      let value = try store.query("preview", ["content": data.0])
      let spaces = try JSONDecoder().decode([Space].self, from: Data(value.utf8))
      let summary = L("Backup · ") + L("Stories (%1$@), main lines (%2$@), tasks (%3$@).", Set(spaces.map(\.storyID)).count,
        spaces.count, spaces.flatMap(\.branches).flatMap(\.tasks).count)
      preview = BackupPreview(content: value, summary: summary, backup: data.1)
    }
  }

  private func restore(_ next: BackupPreview) {
    run {
      let folder = store.root.appendingPathComponent("Backups")
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try next.backup.write(to: folder.appendingPathComponent("Daypick-" + UUID().uuidString + ".enc"), options: .atomic)
      guard await store.restoreBackup(next.content) else { return }
      store.page = .board
      done(L("Workspace loaded. The previous workspace was backed up."))
    }
  }

  private func done(_ message: String) {
    password = ""
    repeatPass = ""
    preview = nil
    notice = message
  }

  private var gitSetup: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label(L("Sync requires Git"), systemImage: "arrow.down.circle").font(DaypickStyle.heading)
      Text(L("macOS will prompt you to install Apple Command Line Tools. Installation requires internet access. Offline use and local backups remain available."))
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        Link(L("Apple Downloads"), destination: URL(string: "https://developer.apple.com/download/all/?q=Command%20Line%20Tools")!)
        Spacer()
        Button { checkID += 1 } label: {
          RefreshLabel(title: L("Detect Again"), active: activeGitCheck != nil)
        }.disabled(activeGitCheck != nil)
        Button(L("Install Command Line Tools…")) {
          requestingInstall = true
          Task {
            defer { requestingInstall = false }
            do {
              try await Task.detached { try GitTools.requestInstallation() }.value
              notice = L("Confirm installation in the system prompt. When it finishes, return here or choose Check Again.")
            } catch { notice = error.localizedDescription }
          }
        }.buttonStyle(.borderedProminent)
      }.disabled(requestingInstall)
    }
  }

  private func repositoryDetails(_ repo: GitHubRepository) -> some View {
    HStack(spacing: 12) {
      GitHubAvatar(repository: repo, directory: store.profile.members(for: connection), size: 36).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Link(destination: repo.webURL) {
          Text(verbatim: repo.path).font(DaypickStyle.heading).lineLimit(1).truncationMode(.middle)
        }.help(repo.path)
        if let time = connection.time {
          Text(
            L("Last synced ")
              + Date(timeIntervalSince1970: time / 1000).formatted(.dateTime.locale(Localization.shared.locale).year().month().day().hour().minute())
          )
          .font(DaypickStyle.detail).foregroundStyle(.secondary)
        } else if case .locked = catalogState {
          Text(connection.needsPull == true || connection.head != nil
            ? (association == nil ? L("Enter the existing passphrase to choose stories.") : L("Enter the repository’s workspace passphrase."))
            : L("Set a workspace passphrase for this first connection."))
            .font(DaypickStyle.detail).foregroundStyle(.secondary)
        }
      }
    }
  }

  private var passwordFields: some View {
    VStack(alignment: .leading, spacing: 10) {
      if local, let w = store.workspace {
        let count = w.repos.reduce(0) { total, line in
          total + line.branches.reduce(0) { $0 + $1.tasks.count }
        }
        Text(L("Stories (%1$@) · Main lines (%2$@) · Tasks (%3$@) and history", w.stories.count, w.repos.count, count))
          .font(DaypickStyle.detail).foregroundStyle(.secondary)
      }
      SecureField(L("Workspace passphrase, at least 12 characters"), text: $password)
      if local || creating {
        SecureField(local ? L("Backup passphrase (confirm)") : L("Passphrase (re-enter)"), text: $repeatPass)
      }
      Text(local ? L("Keep the backup passphrase separately. Lost passphrases can’t be recovered.") : L("The sync passphrase is saved in this Mac’s Keychain. Keep a separate copy for other devices."))
        .font(DaypickStyle.detail).foregroundStyle(.secondary).fixedSize(
          horizontal: false, vertical: true)
    }.textFieldStyle(.roundedBorder).controlSize(.regular)
  }

  func exportBackup() {
    guard password == repeatPass else {
      store.error = L("Passphrases don’t match.")
      return
    }
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "Daypick.enc"
    guard panel.runModal() == .OK, let file = panel.url else { return }
    run {
      let content = try store.query("repos")
      let pass = password
      let data = try await Task.detached { try Vault.seal(content, password: pass) }.value
      try data.write(to: file, options: .atomic)
      done(L("Encrypted backup exported."))
    }
  }
  func importBackup() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [UTType(filenameExtension: "enc") ?? .data]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    readBackup(url)
  }
}

struct RepositoryConnectionForm: View {
  @EnvironmentObject private var store: Store
  let existing: [SyncInfo]
  @Binding var input: String
  let association: RepositoryAssociation?
  let choose: (SyncInfo) -> Void
  let connect: (String) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if !existing.isEmpty {
        Text(L("Connected repositories")).font(DaypickStyle.heading)
        if existing.count > 4 {
          FadingScrollView { repositoryRows }.frame(maxHeight: 144)
        } else {
          repositoryRows
        }
        Divider()
        Text(L("Connect another repository")).font(DaypickStyle.heading)
      }
      TextField(L("Owner/repository or GitHub repository URL"), text: $input)
        .accessibilityLabel(L("GitHub repository URL")).textFieldStyle(.roundedBorder).controlSize(.regular)
      Text(repositoryHint)
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        Link(L("New Repository"), destination: URL(string: "https://github.com/new")!)
        Spacer()
        Button(store.profile.browserAccount == nil ? L("Sign In to GitHub") : L("Connect with GitHub")) { connect(input) }
          .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
          .disabled(store.profile.browserAccount != nil && input.clean.isEmpty)
      }
    }
  }

  private var repositoryHint: String {
    switch association {
    case .connections: return L("After connecting, use Choose Stories in the account menu to join stories.")
    case .currentStory: return L("Choose a repository to link an existing story or publish this one.")
    case nil: return L("Choose the repository stories to join.")
    }
  }

  private var repositoryRows: some View {
    VStack(spacing: 4) {
      ForEach(existing, id: \.address) { info in
        if let repo = info.repository {
          Group {
            if association?.canSelectConnected == true {
              Button { choose(info) } label: { repositoryRow(repo, selectable: true) }.buttonStyle(MenuRow())
            } else {
              repositoryRow(repo, selectable: false)
            }
          }
            .background(.primary.opacity(0.05), in: .rect(cornerRadius: 8))
        }
      }
    }
  }

  private func repositoryRow(_ repo: GitHubRepository, selectable: Bool) -> some View {
    HStack(spacing: 8) {
      Label(repo.path, systemImage: "book.closed").lineLimit(1).truncationMode(.middle)
      Spacer()
      if selectable {
        Text(L("Use this repository")).foregroundStyle(.secondary).fixedSize()
        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
      }
    }
    .padding(.horizontal, 8).frame(minHeight: 32)
  }
}
