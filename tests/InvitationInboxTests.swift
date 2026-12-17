import Foundation

private actor InboxServer {
  var ids = [Int64]()
  var offline = false
  var forbidden = false
  var writes = [String]()
  private var pauseNext = false
  private var held: CheckedContinuation<Void, Never>?

  func set(_ ids: [Int64]) { self.ids = ids }
  func fail(offline: Bool = false, forbidden: Bool = false) {
    self.offline = offline
    self.forbidden = forbidden
  }
  func hold() { pauseNext = true }
  func waitForRequest() async throws {
    let end = ContinuousClock.now.advanced(by: .seconds(10))
    while held == nil {
      guard ContinuousClock.now < end else { throw Issue("Timed out waiting for inbox request") }
      try await Task.sleep(for: .milliseconds(5))
    }
  }
  func resume() { held?.resume(); held = nil }

  func serve(_ request: URLRequest) async throws -> (Data, URLResponse) {
    let url = request.url!
    let method = request.httpMethod!
    let auth = request.value(forHTTPHeaderField: "Authorization")
    precondition(url.host == "api.github.com" && url.scheme == "https")
    precondition(!url.absoluteString.contains("ghp_") && request.httpBody == nil)
    precondition(auth == "Bearer gho_inbox" || auth == "Bearer gho_switched")
    if offline { throw URLError(.notConnectedToInternet) }
    let viewer = #"{"id":11,"login":"reader"}"#
    var headers = [String: String]()
    var code = 200
    var body = ""
    switch (method, url.path) {
    case ("GET", "/user"):
      body = auth == "Bearer gho_inbox" ? viewer : #"{"id":23,"login":"other"}"#
    case ("GET", "/repos/Example/Work/collaborators"):
      body = "[\(viewer)]"
    case ("GET", "/user/repository_invitations"):
      let rows = ids.map { id in
        #"{"id":\#(id),"repository":{"full_name":"Team/Story\#(id)"},"inviter":{"id":99,"login":"owner"},"permissions":"write","invitee":\#(viewer)}"#
      }
      if url.query == "per_page=100&page=1" {
        let wrong = #"{"id":88,"repository":{"full_name":"Team/Other"},"invitee":{"id":33,"login":"elsewhere"}}"#
        body = "[" + ([wrong] + rows.prefix(1)).joined(separator: ",") + "]"
        if rows.count > 1 {
          headers["Link"] = #"<https://api.github.com/user/repository_invitations?page=2>; rel="next""#
        }
      } else {
        precondition(url.query == "per_page=100&page=2")
        body = "[" + rows.joined(separator: ",") + "]"
      }
      if pauseNext {
        pauseNext = false
        await withCheckedContinuation { held = $0 }
      }
    case ("PATCH", "/user/repository_invitations/41"), ("DELETE", "/user/repository_invitations/42"):
      if forbidden { code = 403; break }
      let id = Int64(url.lastPathComponent)!
      precondition(ids.contains(id) && auth == "Bearer gho_inbox")
      ids.removeAll { $0 == id }
      writes.append("\(method) \(id)")
      code = 204
    default: fatalError("Unexpected inbox request \(method) \(url.path)")
    }
    return (Data(body.utf8), HTTPURLResponse(
      url: url, statusCode: code, httpVersion: nil, headerFields: headers)!)
  }
}

extension RepositorySyncTests {
  static func checkInbox(_ root: URL, address: String) async throws {
    let server = InboxServer()
    let keys = TestSecrets()
    let memberKeys = TestSecrets()
    let service = MemberService(browserSecrets: keys, secrets: memberKeys, invitationSecrets: RepositoryKeys()) {
      try await server.serve($0)
    }
    let folder = root.appendingPathComponent("inbox")
    func open() -> Store {
      Store(root: folder, poll: .milliseconds(25), memberService: service)
    }
    let first = open()
    await first.inbox.refresh()
    precondition(!first.hasAvatarNotification && keys.readCount == 0 && memberKeys.readCount == 0)
    let initial = try Data(contentsOf: first.file)
    try setLogin(first, user: GitHubMember(id: 11, login: "reader"), token: "gho_inbox")
    let store = open()
    let inbox = store.inbox
    precondition(inbox.viewer?.id == 11 && store.verifiedViewer == nil && store.sync.address == nil)
    let monitor = Task { await inbox.monitor() }
    await server.set([41, 42])
    try await wait("incoming invitations without connected repository") { inbox.items.count == 2 }
    monitor.cancel()
    await monitor.value
    precondition(inbox.items.map(\.id) == [41, 42] && store.hasAvatarNotification && !store.hasSyncUpdate)
    let a = inbox.items[0], b = inbox.items[1]
    precondition(a.path == "Team/Story41" && a.inviter?.login == "owner" && a.permissions == "write")
    await server.hold()
    let opening = store.openInvitationInbox()
    try await server.waitForRequest()
    precondition(store.panel == nil && store.preparingPanel && store.toast?.kind == .progress)
    precondition(store.openInvitationInbox() == nil)
    await server.resume()
    await opening?.value
    precondition(store.panel?.id == "receivedInvitations" && !store.busy && store.toast == nil)
    store.panel = nil
    await server.fail(offline: true)
    await store.openInvitationInbox()?.value
    precondition(store.panel == nil && !store.preparingPanel && store.toast?.kind == .warning)
    precondition(store.toast?.text == inbox.error && store.error == nil)
    await inbox.refresh()
    precondition(inbox.error != nil && inbox.items.count == 2 && store.hasAvatarNotification)
    await server.fail(forbidden: true)
    await inbox.respond(.accept, to: a)
    precondition(inbox.error?.contains("权限") == true && inbox.items.count == 2)
    await server.fail()
    keys.write("gho_switched", for: "11")
    await inbox.respond(.accept, to: a)
    precondition(inbox.error?.contains("账号") == true)
    keys.write("gho_inbox", for: "11")
    await server.set([42])
    await inbox.respond(.accept, to: a)
    precondition(inbox.error != nil && inbox.items == [b])
    await server.set([41, 42])
    await inbox.refresh()
    // A late, successful GET must never resurrect a handled invitation.
    await server.set([41])
    await server.hold()
    let stale = Task { await inbox.refresh() }
    try await server.waitForRequest()
    await server.set([41, 42])
    await inbox.respond(.accept, to: a)
    await server.resume()
    await stale.value
    precondition(inbox.items == [b] && store.hasAvatarNotification && inbox.error == nil)
    precondition(inbox.response?.decision == .accept && inbox.response?.path == a.path)
    inbox.clearResult()
    await inbox.respond(.accept, to: a)
    precondition(inbox.response == nil && inbox.error != nil)
    let current = try Data(contentsOf: store.file)
    let saved = try String(contentsOf: folder.appendingPathComponent("collaboration.json"), encoding: .utf8)
    precondition(initial == current && !saved.contains("ghp_") && !saved.contains("gho_") && !saved.contains("Team/"))
    precondition(store.setRepository((address, false)))
    try await store.refreshMembers(usingBrowserAuthorization: true)
    var sync = store.sync
    sync.incomingHead = String(repeating: "1", count: 40)
    precondition(store.change("sync", ["sync": sync.dictionary]))
    precondition(store.hasSyncUpdate && store.currentStoryHasUpdate && store.hasAvatarNotification)
    var checked = sync
    checked.incomingHead = nil
    precondition(store.change("sync", ["sync": checked.dictionary]))
    precondition(store.hasAvatarNotification && !store.hasSyncUpdate && !store.currentStoryHasUpdate)
    precondition(store.change("sync", ["sync": sync.dictionary]))
    await inbox.respond(.decline, to: b)
    precondition(inbox.items.isEmpty && !store.hasAvatarNotification && store.hasSyncUpdate && store.currentStoryHasUpdate)
    precondition(store.sync.address == address && inbox.error == nil)
    precondition(inbox.response?.decision == .decline && inbox.response?.path == b.path)
    let sent = await server.writes
    precondition(sent == ["PATCH 41", "DELETE 42"])
    try store.clearMembers()
    precondition(keys.read("11") == "gho_inbox" && inbox.viewer?.id == 11 && store.verifiedViewer == nil)
    await server.set([41])
    await inbox.refresh()
    precondition(inbox.items == [a] && memberKeys.readCount == 0 && keys.readCount > 0)
    await server.hold()
    let pending = Task { await inbox.respond(.accept, to: a) }
    try await server.waitForRequest()
    try store.signOutGitHub()
    precondition(keys.read("11") == nil)
    await server.resume()
    await pending.value
    let final = await server.writes
    precondition(final == sent && inbox.viewer == nil && inbox.items.isEmpty)
    precondition(store.setRepository(nil) && !store.hasAvatarNotification)
    print("Incoming invitations: polling, paging, accept/decline, offline, identity, late responses and independent badges passed")
  }
}

extension RepositorySyncTests {
  static func checkInvitationJoin(_ root: URL, address: String) async throws {
    let server = InboxServer(), token = TestSecrets(), passwords = TestSecrets()
    let members = MemberService(browserSecrets: token, secrets: TestSecrets(), invitationSecrets: RepositoryKeys()) {
      try await server.serve($0)
    }
    let folder = root.appendingPathComponent("join")
    let remote = root.appendingPathComponent("invited.git")
    let invited = "https://github.com/Team/Story41.git"
    let service = SyncService(secrets: passwords) { folder, input in
      precondition(input == invited || input == address)
      let name = input == invited ? "team" : "mine"
      return try GitStore(folder: folder.appendingPathComponent(name),
        remote: input == invited ? remote.path : root.appendingPathComponent("sync.git").path)
    }
    func open() -> Store { Store(root: folder, syncService: service, memberService: members) }
    let store = open()
    try setLogin(store, user: GitHubMember(id: 11, login: "reader"), token: "gho_inbox")
    precondition(store.setRepository((address, false)))
    let personal = store.workspace!.space.id
    let before = try store.query("repos")
    let password = UUID().uuidString
    await server.set([41, 42])
    await store.inbox.refresh()
    store.panel = .receivedInvitations
    let a = store.inbox.items[0], b = store.inbox.items[1]
    await store.respondToInvitation(.decline, to: b)
    precondition(store.panel?.id == "receivedInvitations" && store.awaitingConnection.isEmpty)
    await server.fail(forbidden: true)
    await store.respondToInvitation(.accept, to: a)
    precondition(store.panel?.id == "receivedInvitations" && store.awaitingConnection.isEmpty)
    await server.fail()
    await store.respondToInvitation(.accept, to: a)
    guard case .sync(.join(let path)) = store.panel else { fatalError("Missing unlock sheet") }
    precondition(path == a.path && store.awaitingConnection == [path])
    store.panel = nil
    let retry = open()
    precondition(retry.awaitingConnection == [path] && retry.connections.count == 1)
    do {
      _ = try await retry.probeInvitation(path)
      fatalError("The invite must not fall back to system Git credentials")
    } catch is MemberService.InvalidCredential {}
    retry.profile.allowBrowser(for: try GitHubRepository(path))
    try retry.profile.save(to: folder)
    do {
      try await retry.loadInvitation(path, password: password)
      fatalError("Empty invitation must never initialize a new workspace")
    } catch { precondition(error.localizedDescription.contains("没有可载入")) }
    let git = try service.open(root, invited)
    let data = try OrderedJSON(encoding: [SampleWorkspace.blank("Invited story")]).json
    let head = try git.push(Vault.seal(data, password: password), base: "")
    do {
      try await retry.loadInvitation(path, password: UUID().uuidString)
      fatalError("Wrong passphrase loaded the invitation")
    } catch is Vault.AuthenticationFailure {}
    let afterFailure = try retry.query("repos")
    precondition(before == afterFailure && retry.awaitingConnection == [path] && passwords.read(invited) == nil)
    retry.draft = "private draft"
    try await retry.loadInvitation(path, password: password)
    precondition(retry.connections.count == 2 && retry.sync.address == invited)
    precondition(retry.workspace?.space.name == "Invited story" && retry.draft.isEmpty)
    precondition(retry.connection(address) != nil && retry.awaitingConnection.isEmpty)
    precondition(passwords.read(invited) == password && retry.sync.head == head)
    retry.select(personal)
    precondition(retry.draft == "private draft" && retry.sync.address == address)
    let restored = open()
    precondition(restored.awaitingConnection.isEmpty && restored.connection(invited)?.head == head)
    precondition(restored.accountSignOut?.addresses == [invited])
    let final = try git.remoteHead()
    let writes = await server.writes
    precondition(final == head && writes == ["DELETE 42", "PATCH 41"])
    print("Invitation prompt, decline, refusal, cancel, empty remote, retry, automatic load and draft preservation passed")
  }
}
