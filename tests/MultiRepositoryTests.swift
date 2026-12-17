import Foundation

final class RepositoryKeys: SyncSecrets, @unchecked Sendable {
  private let lock = NSLock()
  private var credentials = [String: String]()
  func read(_ address: String) -> String? { lock.withLock { credentials[address] } }
  func write(_ password: String, for address: String) { lock.withLock { credentials[address] = password } }
  func remove(_ address: String) { lock.withLock { credentials[address] = nil } }
}

private actor RepositoryMenuServer {
  private var invitationPending = false
  private var delayedMemberRoster: AsyncStream<Bool>?
  private var delayedInvitations: AsyncStream<Bool>?
  private(set) var writes: [String] = []
  private(set) var adminChecks: [String] = []

  func delayNextMemberRoster() -> AsyncStream<Bool>.Continuation {
    let (stream, response) = AsyncStream<Bool>.makeStream()
    delayedMemberRoster = stream
    return response
  }

  func delayNextInvitations() -> AsyncStream<Bool>.Continuation {
    let (stream, response) = AsyncStream<Bool>.makeStream()
    delayedInvitations = stream
    return response
  }

  func respond(_ request: URLRequest) async -> (Data, URLResponse) {
    let url = request.url!, method = request.httpMethod!
    precondition(url.host == "api.github.com")
    let token = request.value(forHTTPHeaderField: "Authorization") ?? ""
    let identity = #"{"id":302,"login":"fixture-editor"}"#
    let invitee = #"{"id":303,"login":"fixture-collaborator"}"#
    let path = url.path
    let org = "/repos/Demo/Existing"
    var body: String, status = 200
    switch (method, path) {
    case ("GET", "/user"): body = identity
    case ("GET", org + "/collaborators"):
      precondition(["Bearer gho_menu_admin", "Bearer gho_menu_read"].contains(token))
      body = #"[{"id":302,"login":"fixture-editor","role_name":"workspace administrators","permissions":{"admin":true}}]"#
    case ("GET", "/repos/Demo/Empty/collaborators"):
      precondition(token == "Bearer gho_menu_admin")
      body = #"[{"id":302,"login":"fixture-editor","role_name":"write","permissions":{"admin":false}}]"#
      if let delayedMemberRoster {
        self.delayedMemberRoster = nil
        var response = delayedMemberRoster.makeAsyncIterator()
        if await response.next() == false { status = 403 }
      }
    case ("GET", "/repos/Demo/NewStory/collaborators"):
      precondition(token == "Bearer gho_menu_admin")
      body = #"[{"id":302,"login":"fixture-editor","role_name":"custom role"}]"#
    case ("GET", org + "/interaction-limits/pulls/creation-cap"):
      adminChecks.append(path)
      precondition(["Bearer gho_menu_admin", "Bearer gho_menu_read"].contains(token))
      body = #"{"enabled":false}"#
      if token == "Bearer gho_menu_read" { status = 403 }
    case ("GET", org + "/invitations"):
      precondition(["Bearer gho_menu_admin", "Bearer gho_menu_read"].contains(token))
      body = invitationPending ? #"[{"id":42,"permissions":"write","invitee":"# + invitee + "}]" : "[]"
      if let delayedInvitations {
        self.delayedInvitations = nil
        var response = delayedInvitations.makeAsyncIterator()
        if await response.next() == false { status = 503 }
      }
    case ("GET", "/users/fixture-collaborator"):
      precondition(token == "Bearer gho_menu_admin")
      body = invitee
    case ("PUT", org + "/collaborators/fixture-collaborator"):
      precondition(token == "Bearer gho_menu_admin" && !invitationPending)
      invitationPending = true
      writes.append(path)
      body = "{}"; status = 201
    case ("DELETE", org + "/invitations/42"):
      precondition(token == "Bearer gho_menu_admin" && invitationPending)
      invitationPending = false
      writes.append(path)
      body = ""; status = 204
    default: fatalError("Unexpected repository menu transport: \(method) \(path)")
    }
    return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
  }
}

extension RepositorySyncTests {
  static func checkRepositoryAssociationFlows(_ root: URL) async throws {
    let password = "isolated-repository-flow-pass"
    let existing = "git@github.com:Demo/Existing.git", empty = "git@github.com:Demo/Empty.git"
    let personal = "git@github.com:Demo/Personal.git", newStoryRepo = "git@github.com:Demo/NewStory.git"
    let remotes = Dictionary(uniqueKeysWithValues: [existing, empty, personal, newStoryRepo].enumerated().map {
      ($0.element, root.appendingPathComponent("association-\($0.offset).git"))
    })
    let service = SyncService(secrets: RepositoryKeys()) { dir, address in
      guard let repo = remotes[address] else { fatalError("Attempted non-fixture transport") }
      return try GitStore(folder: dir.appendingPathComponent(repo.lastPathComponent), remote: repo.path)
    }
    let host = Store(root: root.appendingPathComponent("association-host"), syncService: service)
    let permissions = RepositoryMenuServer(), memberKeys = RepositoryKeys()
    let members = MemberService(browserSecrets: memberKeys, secrets: RepositoryKeys(), invitationSecrets: RepositoryKeys()) { await permissions.respond($0) }
    let guest = Store(root: root.appendingPathComponent("association-guest"), syncService: service, memberService: members)
    func catalog(_ address: String) throws -> RepositoryCatalog {
      try service.catalog(root: guest.root, address: address, password: password)
    }
    func task(_ store: Store, _ title: String) {
      precondition(store.change("new", ["name": title, "day": "2026-12-18", "due": 720]))
    }
    let hostedID = host.workspace!.space.storyID
    task(host, "Remote fixture")
    try await host.updateStories(SyncInfo(address: existing), adding: [hostedID], password: password)
    precondition(host.change("project", ["name": "Reconnect fixture"]))
    let mirrorID = host.workspace!.space.storyID
    task(host, "Original shared task")
    try await host.updateStories(host.connection(existing)!, adding: [mirrorID], password: "", only: mirrorID)
    let existingCatalog = try service.catalog(root: guest.root, address: existing, password: "")
    let hosted = existingCatalog.directory.stories.first { $0.id == hostedID }!
    precondition(hosted.id == hostedID && !existingCatalog.isLegacy)
    let hostRows = try OrderedJSON(host.query("repos")).rows
    let mirrorRows = hostRows.filter { $0.storyID == mirrorID }
    let passwordFixture = RepositoryKeys()
    var lockedService = service
    lockedService.secrets = passwordFixture
    do {
      _ = try lockedService.catalog(root: guest.root, address: existing, password: "")
      fatalError("Unlocked a connected repository without a passphrase")
    } catch is SyncService.NeedsPassword {}
    passwordFixture.write("wrong-fixture-password", for: existing)
    do {
      _ = try lockedService.catalog(root: guest.root, address: existing, password: "")
      fatalError("Unlocked a connected repository with a stale saved passphrase")
    } catch is SyncService.NeedsPassword {}
    let unlocked = try lockedService.catalog(root: guest.root, address: existing, password: password)
    precondition(unlocked.head == existingCatalog.head && passwordFixture.read(existing) == "wrong-fixture-password")
    let original = guest.workspace!.space.storyID
    task(guest, "Private fixture")
    precondition(guest.change("renameSpace", ["space": original, "name": "Private fixture story"]))
    precondition(guest.change("project", ["name": hosted.name]))
    let assigned = guest.workspace!.space.storyID
    task(guest, "Only this task may be shared")
    let guestRows = try OrderedJSON(guest.query("repos")).rows
    let recovered = await guest.restoreBackup(OrderedJSON.array(guestRows + mirrorRows).json)
    precondition(recovered)
    guest.select(assigned)
    let originalRows = try guest.query("repos")

    await guest.openRepositoryStoryPicker(for: existing)?.value
    precondition(guest.panel == nil && guest.connections.isEmpty)
    let originalAuthor = guest.profile.localAuthor
    do {
      try guest.setRepositoryName("Missing repository", for: existing)
      fatalError("A stale repository rename changed the default attribution")
    } catch is Issue {
      precondition(guest.profile.localAuthor == originalAuthor && guest.profile.repositoryNames == nil)
    }
    await guest.openRepositoryAssociation()?.value
    guard case .sync(.association(let menu)) = guest.panel else { fatalError("Missing avatar association entry") }
    precondition(menu == .connections && !menu.canSelectConnected)
    do {
      try await guest.completeRepositoryAssociation(menu, with: SyncInfo(address: existing, needsPull: true),
        catalog: existingCatalog, password: "wrong-fixture-password")
      fatalError("Connected with an incorrect passphrase")
    } catch is Vault.AuthenticationFailure {
      precondition(guest.connections.isEmpty)
    }
    try await guest.completeRepositoryAssociation(menu, with: SyncInfo(address: existing, needsPull: true),
      catalog: existingCatalog, password: password)
    let afterConnect = try guest.query("repos"), afterConnectCatalog = try catalog(existing)
    precondition(afterConnect == originalRows && afterConnectCatalog.head == existingCatalog.head)
    precondition(guest.connection(existing)?.paused == true && guest.workspace!.sharedStories.isEmpty)
    guest.panel = nil
    await guest.openRepositoryStoryPicker()?.value
    guard case .sync(.manage(let address)) = guest.panel else { fatalError("Manual picker was removed") }
    precondition(address == existing)
    precondition(guest.preparedSync?.catalog?.head == existingCatalog.head && !guest.preparingPanel)
    try await guest.updateStories(guest.connection(existing)!, joining: [hosted.id], expected: existingCatalog.head)
    precondition(guest.workspace!.connection(for: hosted.id)?.address == existing)
    precondition(guest.workspace!.connection(for: assigned) == nil && guest.workspace!.connection(for: original) == nil)
    guest.panel = nil

    guest.select(hosted.id)
    task(guest, "Pending sibling edit")
    guest.select(assigned)
    guard case .sync(.association(let assignee)) = guest.assigneeSetupPanel else { fatalError("Missing assignee association") }
    precondition(assignee == .currentStory(assigned) && assignee.canSelectConnected)
    guard case .sync(.association(let switcher)) = guest.repositoryAssociationPanel(for: assigned) else {
      fatalError("Missing story switcher association")
    }
    precondition(assignee == switcher && guest.workspace!.space.name == hosted.name)
    let sameNameMatch = try await guest.matchingRepositoryStory(assigned, with: guest.connection(existing)!,
      catalog: existingCatalog, password: "")
    precondition(sameNameMatch == nil)
    let beforeUnconfirmed = try Data(contentsOf: guest.file)
    do {
      try await guest.completeRepositoryAssociation(assignee, with: guest.connection(existing)!,
        catalog: existingCatalog, password: "")
      fatalError("Shared a story without an explicit choice")
    } catch is Issue {
      precondition(guest.workspace!.connection(for: assigned) == nil && guest.workspace!.connection(for: original) == nil)
    }
    do {
      try await guest.completeRepositoryAssociation(assignee, with: guest.connection(existing)!,
        catalog: existingCatalog, password: "", choice: .existing(hosted.id))
      fatalError("Treated two same-named stories as interchangeable")
    } catch is Issue {}
    let afterUnconfirmed = try Data(contentsOf: guest.file)
    let afterUnconfirmedCatalog = try catalog(existing)
    precondition(beforeUnconfirmed == afterUnconfirmed && afterUnconfirmedCatalog.head == existingCatalog.head)
    try await guest.completeRepositoryAssociation(assignee, with: guest.connection(existing)!,
      catalog: existingCatalog, password: "", choice: .publishNew)
    let afterAssignee = try catalog(existing)
    precondition(guest.workspace!.space.storyID == assigned && guest.workspace!.connection(for: original) == nil)
    precondition(Set(afterAssignee.directory.stories.map(\.id)) == [hosted.id, assigned, mirrorID])
    precondition(Set(afterAssignee.directory.stories.filter { $0.name == hosted.name }.map(\.id)) == [hosted.id, assigned])
    precondition(afterAssignee.directory.stories.first(where: { $0.id == hosted.id })?.revision == hosted.revision)
    precondition(guest.hasLocalChanges)
    guard case .sync(.association(let privateStory)) = guest.repositoryAssociationPanel(for: original) else {
      fatalError("Missing association for a story other than the selection")
    }
    let emptyCatalog = try catalog(empty)
    precondition(emptyCatalog.directory.stories.isEmpty)
    let emptyMatch = try await guest.matchingRepositoryStory(original, with: SyncInfo(address: empty),
      catalog: emptyCatalog, password: password)
    precondition(emptyMatch == nil)
    try await guest.completeRepositoryAssociation(privateStory, with: SyncInfo(address: empty),
      catalog: emptyCatalog, password: password, choice: .publishNew)
    precondition(guest.workspace!.connection(for: original)?.address == empty && guest.workspace!.space.storyID == assigned)
    let connectedEmpty = try catalog(empty)
    precondition(connectedEmpty.directory.stories.map(\.id) == [original])

    try await guest.completeRepositoryAssociation(menu, with: SyncInfo(address: personal),
      catalog: catalog(personal), password: password)
    let untouched = try catalog(personal)
    precondition(untouched.head.isEmpty && guest.connection(personal)?.paused == true)
    await guest.openRepositoryStoryPicker()?.value
    guard case .sync(nil) = guest.panel else { fatalError("Missing multi-repository manual picker") }
    guest.panel = nil

    guest.select(mirrorID)
    guest.draft = "Preserve reconnect draft"
    guest.select(assigned)
    guard case .sync(.association(let mirrorEntry)) = guest.repositoryAssociationPanel(for: mirrorID) else {
      fatalError("Missing existing story association")
    }
    guest.panel = mirrorEntry.panel
    let mirrorInfo = guest.connection(existing)!
    let beforeCancel = try Data(contentsOf: guest.file)
    let exactMatch = try await guest.matchingRepositoryStory(mirrorID, with: mirrorInfo, catalog: afterAssignee, password: "")
    precondition(exactMatch?.id == mirrorID && exactMatch?.name == "Reconnect fixture")
    guest.panel = nil
    let afterCancel = try Data(contentsOf: guest.file), afterCancelCatalog = try catalog(existing)
    precondition(beforeCancel == afterCancel && afterCancelCatalog.head == afterAssignee.head)
    precondition(guest.workspace!.connection(for: mirrorID) == nil)

    let divergent = Store(root: root.appendingPathComponent("association-divergent"), syncService: service)
    let restored = await divergent.restoreBackup(OrderedJSON.array(mirrorRows).json)
    precondition(restored && divergent.workspace!.space.storyID == mirrorID)
    let claim = SyncInfo(address: existing, needsPull: true)
    let beforeDivergence = try await divergent.matchingRepositoryStory(mirrorID, with: claim, catalog: afterAssignee, password: password)
    precondition(beforeDivergence?.id == mirrorID)
    task(divergent, "Diverged local edits")
    let beforeConflict = try Data(contentsOf: divergent.file)
    let afterDivergence = try await divergent.matchingRepositoryStory(mirrorID, with: claim, catalog: afterAssignee, password: password)
    precondition(afterDivergence == nil)
    for choice in [StoryAssociationChoice.existing(mirrorID), .publishNew] {
      do {
        try await divergent.completeRepositoryAssociation(mirrorEntry, with: claim, catalog: afterAssignee,
          password: password, choice: choice)
        fatalError("Replaced a conflicting story")
      } catch is Issue {}
    }
    let afterConflict = try Data(contentsOf: divergent.file), afterConflictCatalog = try catalog(existing)
    precondition(beforeConflict == afterConflict && afterConflictCatalog.head == afterAssignee.head)
    precondition(divergent.connections.isEmpty)
    let beforeAttach = try guest.query("repos")
    try await guest.completeRepositoryAssociation(mirrorEntry, with: mirrorInfo, catalog: afterAssignee,
      password: "", choice: .existing(mirrorID))
    let afterAttach = try guest.query("repos"), afterAttachCatalog = try catalog(existing)
    precondition(beforeAttach == afterAttach && afterAttachCatalog.head == afterAssignee.head)
    precondition(guest.workspace!.connection(for: mirrorID)?.address == existing && guest.workspace!.space.storyID == assigned)
    guest.select(mirrorID)
    precondition(guest.draft == "Preserve reconnect draft")
    precondition(guest.hasLocalChanges)

    precondition(guest.change("project", ["name": "Fresh repository story"]))
    let fresh = guest.workspace!.space.storyID
    task(guest, "Existing card to be published")
    let beforeFailure = try Data(contentsOf: guest.file)
    do {
      try await guest.completeRepositoryAssociation(.currentStory(fresh), with: guest.connection(existing)!,
        catalog: afterAssignee, password: "wrong-fixture-password", choice: .publishNew)
      fatalError("Published a story without authenticated access")
    } catch is Vault.AuthenticationFailure {
      let afterFailure = try Data(contentsOf: guest.file)
      precondition(beforeFailure == afterFailure && guest.workspace!.space.storyID == fresh)
    }
    let beforePublish = try guest.query("repos")
    try await guest.completeRepositoryAssociation(.currentStory(fresh), with: SyncInfo(address: newStoryRepo),
      catalog: catalog(newStoryRepo), password: password, choice: .publishNew)
    let freshCatalog = try catalog(newStoryRepo)
    let afterPublish = try guest.query("repos")
    precondition(freshCatalog.directory.stories.map(\.id) == [fresh] && afterPublish == beforePublish)
    precondition(guest.workspace!.space.name == "Fresh repository story")
    precondition(guest.workspace!.space.branches.flatMap(\.tasks).map(\.title) == ["Existing card to be published"])
    precondition(guest.workspace!.connection(for: assigned)?.address == existing)
    print("Repository association flows passed: both entries, authenticated filtering, same-name and divergent stories hidden, cancellation and publication")

    // Keep the current story in a different repository from the selected menu row.
    await guest.openRepositoryStoryPicker(for: existing)?.value
    guard case .sync(.manage(let chosenAddress)) = guest.panel else { fatalError("Missing targeted story picker") }
    precondition(chosenAddress == existing && guest.currentStoryTarget?.address == newStoryRepo)
    guest.panel = nil
    let privateAuthor = guest.profile.localAuthor
    try guest.setRepositoryName("First repository name", for: existing)
    try guest.setRepositoryName("Empty repository name", for: empty)
    let reloaded = Store(root: guest.root, syncService: service, memberService: members)
    let firstRepo = try GitHubRepository(existing), secondRepo = try GitHubRepository(empty)
    let unknownRepo = try GitHubRepository(newStoryRepo)
    precondition(reloaded.profile.localAuthor == privateAuthor)
    precondition(reloaded.profile.repositoryName(for: firstRepo) == "First repository name")
    precondition(reloaded.profile.repositoryName(for: secondRepo) == "Empty repository name")
    precondition(reloaded.profile.repositoryName(for: unknownRepo) == nil && reloaded.profile.repositoryAuthor(for: guest.sync) == nil)
    guest.select(original)
    task(guest, "Local attribution for second repository")
    precondition(guest.workspace!.space.events.last?.author?.localName == "Empty repository name")
    guest.select(fresh)
    guest.openRepositoryAccess(existing)
    guard case .repositoryAccess(let unverifiedAddress) = guest.panel, unverifiedAddress == existing else {
      fatalError("Missing access sheet before authorization")
    }
    precondition(guest.preparedAccess == nil && !guest.hasCollaboratorAccess(for: existing, snapshot: nil))
    guest.panel = nil
    try setLogin(guest, user: GitHubMember(id: 302, login: "fixture-editor"), token: "gho_menu_admin")
    for address in [existing, empty, newStoryRepo] {
      try await guest.refreshMembers(usingBrowserAuthorization: true, for: address)
    }
    let target = guest.connection(existing)!, nonAdmin = guest.connection(empty)!, unknown = guest.connection(newStoryRepo)!
    precondition(guest.profile.members(for: target)?.administersRepository == true)
    precondition(guest.profile.members(for: nonAdmin)?.administersRepository == false)
    precondition(guest.profile.members(for: unknown)?.administersRepository == nil)
    precondition(guest.connections.allSatisfy { !guest.canManageCollaborators(for: $0.address!) })
    for allowed in [true, false] {
      let previous = guest.profile.members(for: nonAdmin)?.fetched
      let response = await permissions.delayNextMemberRoster()
      let request = Task { try await guest.refreshMembers(for: empty) }
      defer { response.finish(); request.cancel() }
      try await wait("repository roster refresh loading") { guest.loadingMembersAddress == empty }
      precondition(guest.loadingMembers && guest.currentStoryTarget?.address == newStoryRepo)
      precondition(guest.profile.members(for: nonAdmin)?.fetched == previous)
      response.yield(allowed)
      do {
        try await request.value
        precondition(allowed && guest.profile.members(for: nonAdmin)?.fetched != previous)
      } catch is Issue {
        precondition(!allowed && guest.profile.members(for: nonAdmin)?.fetched == previous)
      }
      precondition(guest.loadingMembersAddress == nil && !guest.loadingMembers)
    }
    let response = await permissions.delayNextMemberRoster()
    let cancelled = Task { try await guest.refreshMembers(for: empty) }
    defer { response.finish(); cancelled.cancel() }
    try await wait("cancelled roster refresh loading") { guest.loadingMembersAddress == empty }
    cancelled.cancel()
    response.yield(true)
    do {
      try await cancelled.value
      fatalError("A cancelled refresh completed")
    } catch is CancellationError {}
    precondition(!guest.loadingMembers && guest.loadingMembersAddress == nil)
    print("Repository roster loading passed: scoped activity, success, failure and cancellation")
    for finish in ["failure", "dismiss", "success"] {
      guest.panel = .sync(.manage(empty))
      let gate = await permissions.delayNextMemberRoster()
      defer { gate.finish() }
      let loading = guest.openRepositoryAccess(empty)
      precondition(guest.preparingPanel && guest.busy && guest.toast?.kind == .progress)
      try await wait("preload before presenting access sheet") { guest.loadingMembersAddress == empty }
      guard case .sync(.manage(let current)) = guest.panel, current == empty else {
        fatalError("Replaced the source before loading the requested repository")
      }
      precondition(guest.openRepositoryAccess(empty) == nil)
      if finish == "dismiss" { guest.panel = nil }
      gate.yield(finish != "failure")
      await loading?.value
      precondition(!guest.preparingPanel && !guest.busy && guest.error == nil)
      switch finish {
      case "failure":
        guard case .sync(.manage(let current)) = guest.panel, current == empty else {
          fatalError("A failed load replaced the current sheet")
        }
        precondition(guest.toast?.kind == .warning && guest.preparedAccess == nil)
      case "dismiss":
        precondition(guest.panel == nil && guest.toast == nil)
      default:
        guard case .repositoryAccess(let opened) = guest.panel, opened == empty else {
          fatalError("Missing prepared access sheet")
        }
        precondition(guest.preparedAccess?.directory.path == secondRepo.path)
        precondition(!guest.hasCollaboratorAccess(for: empty, snapshot: guest.preparedAccess))
        precondition(guest.toast == nil)
      }
      guest.panel = nil
      precondition(guest.preparedAccess == nil)
    }
    print("Load before opening, duplicate clicks, dismissal and failure toast passed")
    let candidate = GitHubMember(id: 303, login: "fixture-collaborator")
    for repo in [secondRepo, unknownRepo] {
      do {
        _ = try await guest.manageInvitation(.send(candidate), for: repo, confirmedViewerID: 302)
        fatalError("Offered invitation writes without a confirmed administrator role")
      } catch is Issue {}
    }
    let noChecks = await permissions.adminChecks
    precondition(noChecks.isEmpty)
    await guest.openRepositoryAccess(existing)?.value
    guard case .repositoryAccess(let adminAddress) = guest.panel, adminAddress == existing else {
      fatalError("Missing access sheet for an authorized administrator")
    }
    precondition(guest.hasCollaboratorAccess(for: existing, snapshot: guest.preparedAccess))
    guest.panel = nil
    precondition(guest.canManageCollaborators(for: existing))
    precondition(!guest.canManageCollaborators(for: empty) && !guest.canManageCollaborators(for: newStoryRepo))
    precondition(!guest.canManageCollaborators(for: personal))
    for (address, name) in [(empty, "Verified member name"), (newStoryRepo, "Uncertain role name"), (personal, "Unverified name")] {
      await guest.openRepositoryStoryPicker(for: address)?.value
      guard case .sync(.manage(let shown)) = guest.panel, shown == address else {
        fatalError("A missing management permission must leave access through the story picker")
      }
      guest.panel = nil
      try guest.setRepositoryName(name, for: address)
      let repo = try GitHubRepository(address)
      precondition(guest.profile.repositoryName(for: repo) == name && !guest.canManageCollaborators(for: address))
    }
    precondition(guest.profile.repositoryName(for: firstRepo) == "First repository name")
    memberKeys.write("gho_menu_read", for: "302")
    try await guest.refreshMembers(for: existing)
    precondition(!guest.canManageCollaborators(for: existing))
    await guest.openRepositoryAccess(existing)?.value
    guard case .repositoryAccess(let readAddress) = guest.panel, readAddress == existing else {
      fatalError("Missing access sheet when only invitation reads are allowed")
    }
    precondition(guest.preparedAccess?.pending != nil)
    precondition(!guest.hasCollaboratorAccess(for: existing, snapshot: guest.preparedAccess))
    guest.panel = nil
    precondition(!guest.canManageCollaborators(for: existing))
    let readToken = try await guest.memberToken(for: firstRepo)
    let outgoing = try await members.pending(firstRepo, token: readToken)
    precondition(outgoing.isEmpty)
    let readAccess = try await guest.repositoryAccessSnapshot(for: existing, directory: guest.profile.members(for: target)!)
    precondition(readAccess.pending != nil && !guest.hasCollaboratorAccess(for: existing, snapshot: readAccess))
    for info in [nonAdmin, unknown] {
      let access = try await guest.repositoryAccessSnapshot(for: info.address!, directory: guest.profile.members(for: info)!)
      precondition(!guest.hasCollaboratorAccess(for: info.address!, snapshot: access))
    }
    do {
      _ = try await guest.manageInvitation(.send(candidate), for: firstRepo, confirmedViewerID: 302)
      fatalError("Treated invitation list access as proof of write permission")
    } catch is Issue {}
    let noWrites = await permissions.writes
    precondition(noWrites.isEmpty)
    memberKeys.remove("302")
    await guest.openRepositoryAccess(existing)?.value
    guard case .repositoryAccess(let renewalAddress) = guest.panel, renewalAddress == existing else {
      fatalError("Missing access sheet for credential recovery on the first click")
    }
    precondition(guest.rejectedCredentials.contains(existing) && guest.preparedAccess == nil)
    precondition(!guest.canManageCollaborators(for: existing))
    guest.panel = nil
    memberKeys.write("gho_menu_admin", for: "302")
    try await guest.refreshMembers(for: existing)
    await guest.openRepositoryAccess(existing)?.value
    precondition(guest.hasCollaboratorAccess(for: existing, snapshot: guest.preparedAccess))
    guest.panel = nil
    precondition(guest.canManageCollaborators(for: existing))
    precondition(guest.profile.directories.count == 3)
    _ = try await guest.manageInvitation(.send(candidate), for: firstRepo, confirmedViewerID: 302)
    let writeToken = try await guest.memberToken(for: firstRepo)
    let invitations = try await members.pending(firstRepo, token: writeToken)
    precondition(invitations.count == 1 && invitations[0].invitee == candidate)
    var shown = try await guest.repositoryAccessSnapshot(for: existing, directory: guest.profile.members(for: target)!)
    precondition(guest.hasCollaboratorAccess(for: existing, snapshot: shown))
    precondition(!guest.hasCollaboratorAccess(for: empty, snapshot: shown))
    precondition(!guest.hasCollaboratorAccess(for: existing, snapshot: nil))
    let incomplete = RepositoryAccessSnapshot(directory: shown.directory, canWrite: true)
    precondition(!guest.hasCollaboratorAccess(for: existing, snapshot: incomplete))
    var selectedTab = RepositoryAccessTab.collaborators
    for succeeds in [true, false] {
      let original = shown.directory.fetched
      let response = await permissions.delayNextInvitations()
      let request = Task { @MainActor in
        try await guest.refreshMembers(for: existing)
        shown = try await guest.repositoryAccessSnapshot(for: existing, directory: guest.profile.members(for: target)!)
      }
      defer { response.finish(); request.cancel() }
      try await wait("roster updated before invitations finish") {
        guest.profile.members(for: target)?.fetched != original
      }
      precondition(shown.directory.fetched == original && shown.canWrite && shown.pending?.map(\.id) == [42])
      precondition(!guest.hasCollaboratorAccess(for: existing, snapshot: shown))
      for _ in 0..<8 {
        selectedTab = .invitations
        precondition(selectedTab.visible(in: shown) == .invitations)
        selectedTab = .collaborators
        precondition(selectedTab.visible(in: shown) == .collaborators)
      }
      // Exercise both possible last clicks while the earlier refresh is awaiting invitations.
      let lastClick: RepositoryAccessTab = succeeds ? .collaborators : .invitations
      selectedTab = lastClick
      response.yield(succeeds)
      do {
        try await request.value
        precondition(succeeds && shown.directory.fetched != original && shown.canWrite && shown.pending?.map(\.id) == [42])
      } catch is Issue {
        precondition(!succeeds && shown.directory.fetched == original && shown.canWrite && shown.pending?.map(\.id) == [42])
      }
      precondition(selectedTab.visible(in: shown) == lastClick)
      precondition(guest.hasCollaboratorAccess(for: existing, snapshot: shown) == succeeds)
    }
    let inaccessible = RepositoryAccessSnapshot(directory: shown.directory)
    let emptyInvitations = RepositoryAccessSnapshot(directory: shown.directory, pending: [])
    precondition(selectedTab == .invitations && selectedTab.visible(in: inaccessible) == .collaborators)
    precondition(selectedTab.visible(in: emptyInvitations) == .invitations)
    precondition(RepositoryAccessTab.allCases == [.collaborators, .invitations])
    print("Collaborator tabs honor the latest selection across delayed refresh, failure and permission changes")
    print("Collaborator snapshot stays complete while invitations load and survives a refresh failure")
    _ = try await guest.manageInvitation(.cancel(invitations[0]), for: firstRepo, confirmedViewerID: 302)
    let writes = await permissions.writes
    precondition(writes == ["/repos/Demo/Existing/collaborators/fixture-collaborator", "/repos/Demo/Existing/invitations/42"])
    precondition(guest.currentStoryTarget?.address == newStoryRepo)
    try guest.clearMembers(for: empty)
    precondition(guest.profile.members(for: nonAdmin) == nil && memberKeys.read(secondRepo.path) == nil)
    precondition(guest.profile.members(for: target)?.administersRepository == true && memberKeys.read(firstRepo.path) == nil && memberKeys.read("302") == "gho_menu_admin")
    let allStories = guest.workspace!.stories.map(\.id)
    await guest.disconnectRepository(empty)
    precondition(guest.connection(empty) == nil && guest.connection(existing) != nil && guest.connection(newStoryRepo) != nil)
    precondition(guest.workspace!.stories.map(\.id) == allStories && guest.currentStoryTarget?.address == newStoryRepo)
    precondition(guest.workspace!.connection(for: original) == nil)
    print("Repository menu scopes passed: verified write gate, credential replacements, repository attribution without management access, targeted invitations and disconnect")
  }

  static func checkMultipleRepositories(_ root: URL) async throws {
    let first = "git@github.com:Me/Plan.git", second = "git@github.com:Partner/Plan.git"
    let keys = RepositoryKeys()
    let one = "only-first-\(UUID())", two = "only-second-\(UUID())"
    let gitA = root.appendingPathComponent("multi-A.git"), gitB = root.appendingPathComponent("multi-B.git")
    func device(_ name: String, _ secrets: RepositoryKeys = RepositoryKeys()) -> Store {
      let service = SyncService(secrets: secrets) { dir, address in
        precondition(address == first || address == second)
        let path = address == first ? gitA : gitB
        return try GitStore(folder: dir.appendingPathComponent(path.lastPathComponent), remote: path.path)
      }
      return Store(root: root.appendingPathComponent("multi-" + name), syncService: service)
    }
    func task(_ store: Store, _ title: String) {
      precondition(store.change("new", ["name": title, "day": "2026-12-18", "due": 720]))
    }
    func snapshot(_ store: Store, _ address: String) throws -> RemoteVersion {
      try store.syncService.load(root: store.root, address: address, password: address == first ? one : two)
    }
    func checkAssociationEntry(_ store: Store, addresses: [String]) async throws {
      let before = try Data(contentsOf: store.file)
      let story = store.workspace!.space.storyID
      await store.openRepositoryAssociation()?.value
      guard case .sync(.association(.connections)) = store.panel else {
        fatalError("The repository entry must be available for any selected story")
      }
      let after = try Data(contentsOf: store.file)
      precondition(!RepositoryAssociation.connections.canSelectConnected && store.workspace?.space.storyID == story
        && before == after && store.connections.compactMap(\.address) == addresses)
      store.panel = nil
    }
    let a = device("host-A"), b = device("host-B")
    try await checkAssociationEntry(a, addresses: [])
    // Simulate a fork: even identical source IDs in both repositories must remain independent.
    let id = a.workspace!.space.storyID
    let restored = await b.restoreBackup(try a.query("repos"))
    precondition(restored && b.workspace!.space.storyID == id)
    task(a, "OnlyA")
    task(b, "OnlyB")
    try await a.enableSync(SyncInfo(address: first, needsPull: false, storyIDs: [id]), password: one)
    try await b.enableSync(SyncInfo(address: second, needsPull: false, storyIDs: [id]), password: two)
    try await a.submitChanges()
    try await b.submitChanges()
    let guest = device("guest", keys)
    try await guest.enableSync(SyncInfo(address: first, needsPull: true), password: one, accepting: snapshot(a, first))
    let current = guest.workspace!.selection
    try await checkAssociationEntry(guest, addresses: [first])
    task(guest, "local-A")
    guest.draft = "unsaved-A"
    try await guest.enableSync(SyncInfo(address: second, needsPull: true), password: two, accepting: snapshot(b, second))
    precondition(guest.connections.count == 2 && guest.workspace!.sharedStories.count == 2)
    precondition(guest.draft == "unsaved-A" && guest.workspace!.selection == current)
    precondition(guest.hasChanges(in: guest.connection(first)!) && !guest.hasChanges(in: guest.connection(second)!))
    let secondID = guest.connection(second)!.storyIDs!.first!
    precondition(secondID != id && guest.connection(second)!.remoteID(secondID) == id)
    guest.select(secondID)
    precondition(guest.sync.address == second && guest.draft.isEmpty)
    try await checkAssociationEntry(guest, addresses: [first, second])
    task(guest, "local-B")
    precondition(!guest.change("renameSpace", ["space": id, "name": "forbidden"]))
    guest.error = nil
    guest.select(id)
    precondition(guest.draft == "unsaved-A")
    precondition(guest.change("project", ["name": "Strictly local"]))
    task(guest, "personal task")
    let privateSelection = guest.workspace!.selection
    try await checkAssociationEntry(guest, addresses: [first, second])
    let reports = await guest.synchronizeAll(.submit)
    precondition(reports.count == 2 && reports.allSatisfy { !$0.failed } && !guest.hasLocalChanges)
    let updatedA = try snapshot(a, first), updatedB = try snapshot(b, second)
    precondition(updatedA.content.contains("local-A") && !updatedA.content.contains("OnlyB"))
    precondition(updatedB.content.contains("local-B") && !updatedB.content.contains("OnlyA"))
    for version in [updatedA, updatedB] {
      precondition(!version.content.contains("personal task") && !version.content.contains("Strictly local"))
      precondition(!version.content.contains(secondID) && version.content.contains(id))
      precondition(!version.content.contains("otherSyncs") && !version.content.contains("localIDs"))
    }
    try await a.enableSync(a.sync, password: "", accepting: updatedA)
    try await b.enableSync(b.sync, password: "", accepting: updatedB)
    task(a, "remote-A")
    task(b, "remote-B")
    try await a.submitChanges()
    try await b.submitChanges()
    let local = device("guest", keys)
    precondition(local.connections.count == 2 && !local.hasLocalChanges && local.workspace!.selection == privateSelection)
    local.select(secondID)
    task(local, "concurrent-B")
    local.select(privateSelection.repoId)
    await local.checkForUpdates()
    precondition(local.connections.allSatisfy { $0.hasUpdate } && !local.hasAvatarNotification)
    precondition(!local.currentStoryHasUpdate)
    local.select(id)
    precondition(local.currentStoryHasUpdate)
    local.select(secondID)
    precondition(local.currentStoryHasUpdate)
    local.select(privateSelection.repoId, privateSelection.branchId)
    precondition(!local.currentStoryHasUpdate)
    let previews = await local.synchronizeAll(.preview)
    precondition(previews.count == 2 && previews.allSatisfy { $0.update != nil })
    precondition(previews[0].review == nil && previews[1].review?.result.content.contains("concurrent-B") == true)
    let results = await local.applyUpdates(previews)
    precondition(results.allSatisfy { !$0.failed } && !local.hasSyncUpdate)
    precondition(local.workspace!.selection == privateSelection && local.workspace!.sharedStories.count == 2)
    let sharedA = try local.query("shared", ["target": first])
    let sharedB = try local.query("shared", ["target": second])
    precondition(sharedA.contains("remote-A") && !sharedA.contains("remote-B"))
    precondition(sharedB.contains("remote-B") && !sharedB.contains("remote-A") && sharedB.contains("concurrent-B"))
    precondition(!local.hasChanges(in: local.connection(first)!) && local.hasChanges(in: local.connection(second)!))
    let before = try snapshot(a, first)
    let out = await local.synchronizeAll(.submit)
    let after = try snapshot(a, first)
    precondition(out.allSatisfy { !$0.failed } && before.head == after.head && !local.hasLocalChanges)
    // Publication of a private story requires an explicit target. Only a successful push binds it.
    let privateID = local.workspace!.space.storyID
    guard case .sync(.association(.currentStory(let target))) = local.assigneeSetupPanel else {
      fatalError("A private story needs the existing-or-new repository picker")
    }
    precondition(target == privateID && local.connections.count == 2 && local.assigneeDirectory == nil)
    let offlineStory = root.appendingPathComponent("multi-B.offline")
    try FileManager.default.moveItem(at: gitB, to: offlineStory)
    do {
      try await local.submitChanges(for: second, associating: privateID)
      fatalError("Published a private story to an unavailable remote")
    } catch { precondition(local.workspace!.connection(for: privateID) == nil) }
    try FileManager.default.moveItem(at: offlineStory, to: gitB)
    let published = try await local.submitChanges(for: second, associating: privateID)
    let aAfterBinding = try snapshot(a, first), bAfterBinding = try snapshot(b, second)
    precondition(published && !local.hasLocalChanges && local.sync.address == second)
    guard case .repositoryAccess(let accessTarget) = local.assigneeSetupPanel, accessTarget == second else {
      fatalError("A linked story needs only collaborator verification")
    }
    precondition(local.workspace!.sharingCurrentStory && local.assigneeDirectory == nil)
    precondition(!aAfterBinding.content.contains("personal task") && bAfterBinding.content.contains("personal task"))
    do {
      try await local.submitChanges(for: first, associating: privateID)
      fatalError("Reassigned an already shared story")
    } catch { precondition(local.workspace!.connection(for: privateID)?.address == second) }
    let reloaded = device("guest", keys)
    precondition(reloaded.workspace!.connection(for: privateID)?.address == second)
    task(local, "second submission")
    let subsequent = await local.synchronizeAll(.submit)
    let nextA = try snapshot(a, first), nextB = try snapshot(b, second)
    precondition(subsequent.allSatisfy { !$0.failed })
    precondition(nextA.head == aAfterBinding.head && nextB.content.contains("second submission"))
    print("First publication, failure rollback, duplicate binding and automatic routing passed")
    local.select(id)
    task(local, "offline A only")
    local.select(secondID)
    task(local, "online B only")
    let offline = root.appendingPathComponent("multi-A.offline")
    try FileManager.default.moveItem(at: gitA, to: offline)
    let partial = await local.synchronizeAll(.submit)
    try FileManager.default.moveItem(at: offline, to: gitA)
    let savedB = try snapshot(b, second)
    precondition(partial[0].failed && !partial[1].failed && savedB.content.contains("online B only"))
    precondition(!savedB.content.contains("offline A only") && local.hasLocalChanges)
    do {
      try await local.enableSync(SyncInfo(address: "https://github.com/me/PLAN.git", needsPull: true),
        password: two, accepting: updatedA)
      fatalError("Duplicate SSH / HTTPS repository accepted")
    } catch { precondition(error.localizedDescription.contains("已连接")) }
    await local.disconnectRepository(second)
    precondition(local.connections.count == 1 && local.sync.address == first && local.hasLocalChanges)
    precondition(keys.read(first) == one && keys.read(second) == nil && local.workspace!.stories.count == 3)
    precondition(local.workspace!.space.storyID == secondID && !local.workspace!.sharingCurrentStory)
    let push = await local.synchronizeAll(.submit)
    let finalA = try snapshot(a, first)
    precondition(!push[0].failed && finalA.content.contains("offline A only") && !finalA.content.contains("online B only"))
    print("Multi-repository restore, aliases, private stories, fan-out, merge, partial failure and disconnect passed")

    // Two legacy repositories with identical story IDs, only one story selected in each.
    let scoped = device("scoped")
    try await scoped.updateStories(SyncInfo(address: first), joining: [id], password: one)
    try await scoped.updateStories(SyncInfo(address: second), joining: [id], password: two)
    let alias = scoped.connection(second)!.storyIDs!.first!
    precondition(alias != id && scoped.workspace!.stories.count == 2)
    scoped.select(alias)
    task(scoped, "B via alias")
    scoped.select(id)
    task(scoped, "A via original")
    let both = await scoped.synchronizeAll(.update, converting: [first, second])
    precondition(both.count == 2 && both.allSatisfy { !$0.failed } && !scoped.hasLocalChanges)
    let scopedA = try snapshot(a, first), scopedB = try snapshot(b, second)
    precondition(scopedA.content.contains("A via original") && !scopedA.content.contains("B via alias"))
    precondition(scopedB.content.contains("B via alias") && !scopedB.content.contains("A via original"))
    precondition(scopedB.content.contains("personal task") && !scopedB.content.contains(alias))
    precondition(!scoped.workspace!.stories.contains { $0.id == privateID })
    task(scoped, "Keep A local")
    scoped.select(alias)
    task(scoped, "Only B from toolbar")
    let selected = scoped.currentStoryTarget!
    precondition(selected.address == second && selected.id == alias)
    await scoped.updateStory(selected)
    let untouchedA = try snapshot(a, first), toolbarB = try snapshot(b, second)
    precondition(untouchedA.head == scopedA.head && scoped.hasChanges(in: scoped.connection(first)!))
    precondition(!scoped.hasChanges(in: scoped.connection(second)!) && toolbarB.content.contains("Only B from toolbar"))
    precondition(!toolbarB.content.contains("Keep A local") && !toolbarB.content.contains(alias))
    print("Selective update with overlapping story IDs across repositories passed")
  }
}
