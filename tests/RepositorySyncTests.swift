import Foundation

private final class TestSecrets: SyncSecrets, @unchecked Sendable {
  private let lock = NSLock()
  private var value: String?
  private var reads = 0
  var readCount: Int { lock.withLock { reads } }
  func read(_ address: String) -> String? {
    lock.withLock {
      reads += 1
      return value
    }
  }
  func write(_ password: String, for address: String) { lock.withLock { value = password } }
  func remove(_ address: String) { lock.withLock { value = nil } }
}

private actor InvitationServer {
  var sent = false
  var accepted = false
  var writes = [String]()
  func accept() { sent = false; accepted = true }

  func serve(_ request: URLRequest) -> (Data, URLResponse) {
    let url = request.url!
    precondition(url.scheme == "https" && url.host == "api.github.com")
    precondition(request.httpBody == nil && !url.absoluteString.contains("github_pat"))
    let auth = request.value(forHTTPHeaderField: "Authorization")
    precondition(auth == "Bearer github_pat_admin" || auth == "Bearer github_pat_read")
    let method = request.httpMethod!
    let user = #"{"id":583231,"login":"octocat"}"#
    let team = #"{"id":10137,"login":"editor","role_name":"admin"},{"id":9919,"login":"designer","permissions":{"push":true,"pull":true}}"#
    let invitation = #"{"id":47,"permissions":"write","invitee":"# + user + "}"
    var body = ""
    var code = 200
    var headers = [String: String]()
    switch (method, url.path) {
    case ("GET", "/user"):
      body = #"{"id":10137,"login":"editor"}"#
    case ("GET", "/users/octocat"):
      body = user
    case ("GET", "/users/missing"):
      code = 404
    case ("GET", "/repos/Example/Work/collaborators"):
      body = "[" + team + (accepted ? "," + user : "") + "]"
    case ("GET", "/repos/Example/Work/invitations"):
      if auth == "Bearer github_pat_read" {
        code = 403
      } else if url.query == "per_page=100&page=1" {
        body = #"[{"id":31,"permissions":"read","invitee":{"id":345,"login":"reviewer"}}]"#
        if sent { headers["Link"] = #"<https://api.github.com/repos/Example/Work/invitations?page=2>; rel="next""# }
      } else {
        precondition(sent && url.query == "per_page=100&page=2")
        body = "[" + invitation + "]"
      }
    case ("PUT", "/repos/Example/Work/collaborators/octocat"):
      precondition(!sent && !accepted && request.value(forHTTPHeaderField: "Content-Length") == "0")
      writes.append(method)
      sent = true
      body = invitation
      code = 201
    case ("DELETE", "/repos/Example/Work/invitations/47"):
      precondition(sent && !accepted)
      writes.append(method)
      sent = false
      code = 204
    default: fatalError("Unexpected collaborator request")
    }
    return (Data(body.utf8), HTTPURLResponse(
      url: url, statusCode: code, httpVersion: nil, headerFields: headers)!)
  }
}

@main @MainActor struct RepositorySyncTests {
  static func checkInvitations(_ root: URL, script: URL, address: String) async throws {
    let keys = TestSecrets()
    let server = InvitationServer()
    let service = MemberService(secrets: keys) { await server.serve($0) }
    let store = Store(root: root.appendingPathComponent("invites"), script: script, memberService: service)
    precondition(store.setRepository((address, false)))
    let repo = try GitHubRepository(address)
    let token = "github_pat_admin"
    let original = try store.query("repos")
    try await store.refreshMembers(token: token)
    precondition(store.profile.directory?.roles == ["10137": "admin", "9919": "push"])
    func fails(_ text: String, _ work: () async throws -> Void) async {
      do { try await work(); fatalError("Expected invitation failure") }
      catch { precondition(error.localizedDescription.contains(text)) }
    }
    for invalid in ["@../user", "name?value", "a b", "github_pat_secret", ""] {
      await fails("用户名") { _ = try await service.lookup(invalid, token: token) }
    }
    await fails("找不到") { _ = try await service.lookup("missing", token: token) }
    await fails("Administration") { _ = try await service.pending(repo, token: "github_pat_read") }
    let user = try await service.lookup(" @octocat ", token: token)
    precondition(user.id == 583231 && user.label == "@octocat")
    await fails("账号已变更") {
      _ = try await store.manageInvitation(.send(GitHubMember(id: 4, login: user.login)), for: repo)
    }
    let sent = try await store.manageInvitation(.send(user), for: repo)
    precondition(sent.contains("等待"))
    let pending = try await service.pending(repo, token: token)
    precondition(pending.map(\.id) == [31, 47] && pending[1].invitee == user)
    await fails("待接受") { _ = try await store.manageInvitation(.send(user), for: repo) }
    try await store.refreshMembers()
    precondition(store.profile.directory?.members.contains(user) == false)
    let cached = try String(contentsOf: store.root.appendingPathComponent("collaboration.json"), encoding: .utf8)
    precondition(!cached.contains("octocat") && !cached.contains(token))
    _ = try await store.manageInvitation(.cancel(pending[1]), for: repo)
    let left = try await service.pending(repo, token: token)
    precondition(left.map(\.id) == [31])
    await fails("失效") { _ = try await store.manageInvitation(.cancel(pending[1]), for: repo) }
    _ = try await store.manageInvitation(.send(user), for: repo)
    await server.accept()
    await fails("已经是") { _ = try await store.manageInvitation(.send(user), for: repo) }
    await fails("失效") { _ = try await store.manageInvitation(.cancel(pending[1]), for: repo) }
    try await store.refreshMembers()
    precondition(store.profile.directory?.members.contains(user) == true)
    let after = try store.query("repos")
    precondition(after == original)
    store.draft = "确认交付 明天"
    store.draftAssignees = [user]
    store.add()
    precondition(store.workspace!.branch.tasks.first?.assignees == [user])
    let tasks = try store.query("repos")
    precondition(!tasks.contains(token) && !tasks.contains("reviewer") && !tasks.contains("role_name"))
    precondition(store.setRepository(("Example/Another", false)))
    await fails("验证") { _ = try await store.manageInvitation(.send(user), for: repo) }
    let writes = await server.writes
    precondition(writes == ["PUT", "DELETE", "PUT"])
    print("Invitation lookup, role mapping, paging, stale actions, cancellation and accepted assignees passed")
  }

  static func checkPeople(_ root: URL, script: URL, address: String) async throws {
    struct Event: Decodable {
      let author: ChangeAuthor?
      let task: Item?
    }
    let keys = TestSecrets(), passwords = TestSecrets()
    let viewer = GitHubMember(id: 10, login: "editor")
    let recipient = GitHubMember(id: 20, login: "assignee")
    let folder = root.appendingPathComponent("collaborators")
    let service = MemberService(secrets: keys) { request in
      let url = request.url!
      precondition(url.host == "api.github.com" && url.scheme == "https")
      precondition(request.httpMethod == "GET" && request.httpBody == nil)
      let auth = request.value(forHTTPHeaderField: "Authorization")
      var headers = [String: String]()
      var status = 200
      let body: String
      if auth == "Bearer github_pat_invalid" {
        status = 401
        body = "{}"
      } else if url.path == "/user" {
        body = #"{"login":"editor","id":10,"ignored":"hidden"}"#
      } else {
        precondition(url.path == "/repos/Example/Work/collaborators")
        switch auth {
        case "Bearer github_pat_denied":
          status = 403
          body = "{}"
        case "Bearer github_pat_changed":
          body = #"[{"id":10,"login":"editor"}]"#
        default:
          precondition(auth == "Bearer github_pat_example")
          if url.query == "per_page=100&page=1" {
            headers["Link"] = #"<https://api.github.com/repos/Example/Work/collaborators?per_page=100&page=2>; rel="next""#
            body = #"[{"id":10,"login":"editor"},{"id":30,"login":"other-user"}]"#
          } else {
            precondition(url.query == "per_page=100&page=2")
            body = #"[{"id":10,"login":"editor"},{"id":20,"login":"assignee"}]"#
          }
        }
      }
      return (Data(body.utf8), HTTPURLResponse(
        url: url, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }
    func device() -> Store {
      Store(root: folder, script: script, syncService: SyncService(secrets: passwords), memberService: service)
    }
    let store = device()
    precondition(store.setRepository((address, false)))
    try store.setLocalName("本地编辑")
    let token = "github_pat_example"
    try await store.refreshMembers(token: token)
    precondition(store.profile.directory?.viewer == viewer)
    precondition(store.profile.directory?.members.map(\.id) == [20, 10, 30])
    for bad in ["github_pat_invalid", "github_pat_denied", "workspace-password"] {
      do {
        try await store.refreshMembers(token: bad)
        fatalError("Invalid credentials were accepted")
      } catch {
        precondition(!error.localizedDescription.contains(bad))
      }
      precondition(keys.read(address) == token && store.profile.directory?.viewer == viewer)
    }
    try await store.refreshMembers()
    precondition(passwords.readCount == 0)
    store.draft = "指派任务"
    store.draftAssignee = recipient
    store.add(in: 1)
    precondition(store.draftAssignee == recipient && store.error != nil)
    store.error = nil
    store.deadline = Date()
    store.add(in: 1)
    precondition(!store.hasTaskDraft && store.error == nil)
    var task = store.workspace!.branch.tasks[0]
    precondition(task.title == "指派任务" && task.assignee == recipient && task.status == 1)
    let first = try store.read("history", as: [Event].self)
    precondition(first[0].author?.github == viewer && first[0].task?.assignee == recipient)
    precondition(store.saveTask(task))
    let unchanged = try store.read("history", as: [Event].self)
    precondition(unchanged.count == first.count)
    let raw = try store.query("repos")
    precondition(!raw.contains("other-user") && !raw.contains("hidden") && !raw.contains("本地编辑"))
    for file in ["workspace.json", "collaboration.json"] {
      let text = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
      precondition(!text.contains("github_pat_"))
    }
    let reads = keys.readCount
    let reopened = device()
    precondition(reopened.profile.directory?.viewer == viewer && keys.readCount == reads)
    precondition(reopened.workspace?.branch.tasks.first?.assignee == recipient)
    reopened.draft = "失效的指派"
    reopened.deadline = Date()
    reopened.draftAssignee = recipient
    try await reopened.refreshMembers(token: "github_pat_changed")
    reopened.add()
    precondition(reopened.error != nil && reopened.draftAssignee == recipient)
    let after = try reopened.query("repos")
    precondition(after == raw)
    reopened.error = nil
    task.title = "保留历史负责人"
    precondition(reopened.saveTask(task))
    task.assignee = viewer
    precondition(reopened.saveTask(task))
    task.assignee = recipient
    precondition(!reopened.saveTask(task))
    try reopened.clearMembers()
    precondition(keys.read(address) == nil && reopened.profile.directory == nil)
    task.assignee = nil
    precondition(reopened.saveTask(task))
    let events = try reopened.read("history", as: [Event].self)
    precondition(events.count == first.count + 3 && events[0].author?.localName == "本地编辑")
    precondition(events[0].task?.assignee == nil && events[1].task?.assignee == viewer)
    precondition(events[3].task?.assignee == recipient && events[3].author?.github == viewer)
    precondition(device().profile.directory == nil)
    try await reopened.refreshMembers(token: token)
    let selection = reopened.workspace!.selection
    reopened.editInspector(task.id, owner: selection, \.assignees, to: [viewer])
    precondition(reopened.workspace!.branch.tasks[0].assignees == [viewer])
    reopened.editInspector(task.id, owner: selection, \.assignees, to: [recipient, viewer])
    precondition(reopened.workspace!.branch.tasks[0].assignees == [recipient, viewer])
    let reassigned = try reopened.read("history", as: [Event].self)
    precondition(reassigned.count == events.count + 2)
    precondition(reassigned[0].author?.github == viewer && reassigned[0].task?.assignees == [recipient, viewer])
    reopened.editInspector(task.id, owner: selection, \.notes, to: "保留全部负责人")
    precondition(reopened.flushInspector())
    precondition(device().workspace!.branch.tasks[0].assignees == [recipient, viewer])
    reopened.editInspector(task.id, owner: selection, \.assignees, to: [])
    precondition(device().workspace!.branch.tasks[0].assignees == [])
    precondition(reopened.setRepository(("git@github.com:Example/Other.git", false)))
    precondition(reopened.profile.directory == nil && keys.read(address) == nil)
    precondition(device().profile.directory == nil && passwords.readCount == 0)
    let group = Store(root: folder.appendingPathComponent("team"), script: script,
      memberService: service)
    precondition(group.setRepository((address, false)))
    try await group.refreshMembers(token: token)
    let outsider = GitHubMember(id: 100, login: "not-on-roster")
    group.draft = "协作交付 明天 10:30"
    group.draftAssignees = [recipient, outsider]
    let original = try group.query("repos")
    group.add()
    let rejected = try group.query("repos")
    precondition(group.error != nil && rejected == original && group.draftAssignees.count == 2)
    group.error = nil
    group.draftAssignees = [viewer, recipient]
    group.add(in: 2)
    precondition(!group.hasTaskDraft && group.draftAssignees.isEmpty)
    let assigned = group.workspace!.branch.tasks[0]
    precondition(assigned.status == 2 && assigned.assignees == [viewer, recipient])
    let loaded = Store(root: group.root, script: script, memberService: service)
    var copied = loaded.workspace!.branch.tasks[0]
    precondition(copied.assignees == [viewer, recipient])
    try await loaded.refreshMembers(token: "github_pat_changed")
    copied.notes = "仅修改备注"
    precondition(loaded.saveTask(copied))
    copied.assignees = [viewer]
    precondition(loaded.saveTask(copied))
    copied.assignees = [viewer, recipient]
    precondition(!loaded.saveTask(copied))
    copied.assignees = []
    precondition(loaded.saveTask(copied))
    let history = try loaded.read("history", as: [Event].self)
    precondition(history[0].task?.assignees == [] && history[1].task?.assignees == [viewer])
    precondition(history[2].task?.assignees == [viewer, recipient])
    precondition(history[3].task?.assignees == [viewer, recipient])
    precondition(history[3].author?.github == viewer)
    print("Multiple assignees, membership checks, history, clearing and reopening passed")
    print("Participant paging, identity, key isolation, offline assignment and attribution passed")
  }

  static func wait(_ label: String, until condition: () -> Bool) async throws {
    let end = ContinuousClock.now.advanced(by: .seconds(18))
    while !condition() {
      guard ContinuousClock.now < end else { throw Issue("Timeout: \(label)") }
      try await Task.sleep(for: .milliseconds(15))
    }
  }

  static func main() async throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1])
    let script = root.appendingPathComponent("Domain.js")
    let remote = root.appendingPathComponent("sync.git")
    let address = "git@github.com:Example/Work.git"
    try await checkPeople(root, script: script, address: address)
    try await checkInvitations(root, script: script, address: address)
    let password = "test-only-\(UUID().uuidString)"
    let keysA = TestSecrets()
    let keysB = TestSecrets()
    func device(_ name: String, keys: TestSecrets, poll: Duration = .seconds(90)) -> Store {
      let service = SyncService(secrets: keys) { folder, input in
        precondition(input == address)
        return try GitStore(folder: folder.appendingPathComponent("cache"), remote: remote.path)
      }
      let store = Store(
        root: root.appendingPathComponent(name), script: script,
        syncService: service, poll: poll)
      precondition(store.workspace != nil)
      store.monitorRepository()
      return store
    }
    func add(_ store: Store, _ name: String) {
      let wasIncoming = store.hasSyncUpdate
      precondition(store.change("new", ["name": name, "day": "2026-12-15", "due": 1439, "priority": 1]))
      precondition(store.hasLocalChanges && store.hasSyncUpdate == wasIncoming)
    }
    func saved(_ store: Store) throws -> RemoteVersion {
      try store.syncService.load(root: store.root, address: address, password: password)
    }
    let a = device("one", keys: keysA)
    precondition(!a.hasSyncUpdate)
    let fresh = SyncInfo(address: address, needsPull: false)
    try await a.enableSync(fresh, password: password)
    await a.checkForUpdates()
    let git = try a.syncService.open(a.root, address)
    let empty = try git.remoteHead()
    precondition(empty == nil && a.sync.head == nil && a.hasLocalChanges && !a.hasSyncUpdate)
    try await a.submitChanges()
    precondition(a.sync.head != nil && !a.hasSyncUpdate && !a.hasLocalChanges)
    let persisted = try String(contentsOf: a.file, encoding: .utf8)
    precondition(!persisted.contains(password))
    let first = a.sync.head
    precondition(a.change("theme", ["name": "dark"]))
    a.select(a.workspace!.repos[1].id)
    await a.checkForUpdates()
    let duplicate = try await a.submitChanges()
    precondition(!duplicate && !a.hasLocalChanges && !a.hasSyncUpdate && a.sync.head == first)
    for i in 1...4 { add(a, "burst-\(i)") }
    await a.checkForUpdates()
    let beforeNoOp = keysA.readCount
    let noUpdate = try await a.previewUpdate(a.sync)
    precondition(keysA.readCount == beforeNoOp)
    let unsubmitted = try saved(a)
    precondition(
      noUpdate == nil && unsubmitted.head == first && !unsubmitted.content.contains("burst-"))
    precondition(!a.hasSyncUpdate && a.hasLocalChanges)
    let reads = keysA.readCount
    let upload = Task { try await a.submitChanges() }
    try await wait("explicit submission started") { keysA.readCount > reads }
    add(a, "during upload")
    let sent = try await upload.value
    let during = try saved(a)
    precondition(sent && during.head != first && during.head == a.sync.head)
    precondition(!during.content.contains("during upload") && a.hasLocalChanges && !a.hasSyncUpdate)
    try await a.submitChanges()
    let version = try saved(a)
    let snapshot = try a.query("repos")
    precondition(first != a.sync.head && version.head == a.sync.head && version.content == snapshot)
    precondition(snapshot.contains("during upload") && !a.hasSyncUpdate)
    print(
      "Manual initial submission, no-op, edit burst, concurrent edit and own-head suppression passed"
    )

    let b = device("two", keys: keysB)
    let joining = SyncInfo(address: address, needsPull: true)
    do {
      try await b.enableSync(joining, password: "wrong-password-test", accepting: version)
      fatalError("Accepted wrong password")
    } catch {}
    precondition(keysB.read(address) == nil && b.sync.address == nil)
    try await b.enableSync(joining, password: password, accepting: version)
    let selected = b.workspace!.selection
    let task = a.workspace!.branch.tasks[0]
    precondition(a.change("remove", ["id": task.id], undo: "undo"))
    try await a.submitChanges()
    let deletedHead = a.sync.head
    a.undo()
    precondition(a.sync.head == deletedHead && a.hasLocalChanges && !a.hasSyncUpdate)
    try await a.submitChanges()
    precondition(a.sync.hash == Vault.hash(snapshot))
    add(a, "incoming")
    try await a.submitChanges()
    b.draft = "do not replace"
    let beforeCheck = keysB.readCount
    let fetched = b.root.appendingPathComponent("cache/FETCH_HEAD")
    let oldFetch = try Data(contentsOf: fetched)
    await b.checkForUpdates()
    let afterCheck = try Data(contentsOf: fetched)
    precondition(keysB.readCount == beforeCheck && oldFetch == afterCheck)
    precondition(b.hasSyncUpdate && b.draft == "do not replace" && b.sync.head == version.head)
    b.draft = ""
    let incoming = try await b.previewUpdate(b.sync)!
    let beforeApply = try b.query("repos")
    precondition(b.hasSyncUpdate && beforeApply == snapshot && b.sync.head == version.head)
    let backups = b.root.appendingPathComponent("Backups")
    let existing = try FileManager.default.contentsOfDirectory(atPath: backups.path)
    try await b.enableSync(b.sync, password: "", accepting: incoming)
    let files = try FileManager.default.contentsOfDirectory(atPath: backups.path)
    let added = files.filter { !existing.contains($0) }
    precondition(added.count == 1)
    let backup = try Data(contentsOf: backups.appendingPathComponent(added[0]))
    let restored = try Vault.open(backup, password: password)
    precondition(restored == snapshot && b.workspace!.selection == selected)
    precondition(!b.hasSyncUpdate && b.sync.incomingHead == nil && b.sync.head == a.sync.head)
    print(
      "Wrong password, undo, metadata-only checks, retained preview badge and encrypted backup passed"
    )

    let away = root.appendingPathComponent("offline.git")
    try FileManager.default.moveItem(at: remote, to: away)
    add(b, "offline update")
    await b.checkForUpdates()
    precondition(b.checkError != nil && !b.hasSyncUpdate)
    do {
      try await b.submitChanges()
      fatalError("Submission succeeded offline")
    } catch {}
    precondition(b.hasLocalChanges && !b.hasSyncUpdate)
    try FileManager.default.moveItem(at: away, to: remote)
    await b.checkForUpdates()
    let afterReconnect = try saved(b)
    precondition(b.checkError == nil && !b.hasSyncUpdate && afterReconnect.head == a.sync.head)
    try await b.submitChanges()
    precondition(!b.hasSyncUpdate)
    add(a, "other device")
    do {
      try await a.submitChanges()
      fatalError("Overwrote a new remote commit")
    } catch {}
    let untouched = try saved(a)
    let local = try a.query("repos")
    precondition(untouched.head == b.sync.head && !untouched.content.contains("other device"))
    precondition(
      local.contains("other device") && !local.contains("offline update") && a.hasSyncUpdate)
    add(b, "newer than preview")
    try await b.submitChanges()
    do {
      try await a.enableSync(a.sync, password: "", accepting: untouched)
      fatalError("Accepted a stale preview")
    } catch {}
    do {
      try await a.submitChanges(replacing: untouched.head)
      fatalError("Overwrote an unreviewed remote version")
    } catch {}
    let newVersion = try await a.previewUpdate(a.sync)!
    precondition(a.hasSyncUpdate && newVersion.head == b.sync.head)
    try await a.enableSync(a.sync, password: "", accepting: newVersion)
    precondition(a.sync.head == b.sync.head && !a.hasSyncUpdate)
    add(a, "cancelled on disconnect")
    await a.disconnectRepository()
    try await Task.sleep(for: .milliseconds(250))
    let after = try saved(a)
    precondition(after.head == b.sync.head && keysA.read(address) == nil && a.sync.address == nil)
    precondition(!a.hasLocalChanges && !a.hasSyncUpdate)
    print(
      "Offline manual retry, conflict protection, stale preview, accepting remote and disconnect passed"
    )

    let cold = Store(root: b.root, script: script)
    precondition(cold.change("new", ["name": "pending at exit", "day": "2026-12-15", "due": 1439]))
    let restarted = device("two", keys: keysB)
    await restarted.checkForUpdates()
    let unchanged = try saved(restarted)
    precondition(!unchanged.content.contains("pending at exit") && restarted.hasLocalChanges)
    precondition(!restarted.hasSyncUpdate)
    keysB.remove(address)
    await restarted.checkForUpdates()
    precondition(!restarted.hasSyncUpdate)
    do {
      try await restarted.submitChanges()
      fatalError("Submitted without a keychain secret")
    } catch is SyncService.NeedsPassword {}
    precondition(!restarted.hasSyncUpdate && restarted.hasLocalChanges)
    try await restarted.enableSync(restarted.sync, password: password)
    precondition(!restarted.hasSyncUpdate && restarted.hasLocalChanges)
    try await restarted.submitChanges()
    let final = try saved(restarted)
    precondition(final.content.contains("pending at exit"))
    print("No submission on restart or unlock, manual keychain recovery passed")

    let listener = device("listener", keys: TestSecrets(), poll: .milliseconds(200))
    try await listener.enableSync(joining, password: password, accepting: final)
    add(restarted, "background only")
    try await restarted.submitChanges()
    try await wait("periodic notification without user input") { listener.hasSyncUpdate }
    let latest = try listener.query("repos")
    precondition(!latest.contains("background only") && listener.sync.head == final.head)
    let persistedBadge = Store(root: listener.root, script: script)
    precondition(persistedBadge.hasSyncUpdate)
    let pending = try await listener.previewUpdate(listener.sync)!
    precondition(pending.content.contains("background only") && listener.hasSyncUpdate)
    try await listener.enableSync(listener.sync, password: "", accepting: pending)
    let updated = try listener.query("repos")
    precondition(updated.contains("background only") && !listener.hasSyncUpdate)
    add(listener, "manual conflict choice")
    add(restarted, "reviewed")
    try await restarted.submitChanges()
    let review = try await listener.previewUpdate(listener.sync)!
    try await listener.submitChanges(replacing: review.head)
    await listener.checkForUpdates()
    let chosen = try saved(listener)
    precondition(
      chosen.content.contains("manual conflict choice") && chosen.head == listener.sync.head)
    precondition(!listener.hasSyncUpdate && !listener.hasLocalChanges)
    let reopened = Store(root: listener.root, script: script)
    precondition(!reopened.hasSyncUpdate && !reopened.hasLocalChanges)
    var legacy = reopened.sync.dictionary
    legacy["unread"] = true
    precondition(reopened.change("sync", ["sync": legacy]))
    precondition(!reopened.hasSyncUpdate)
    print(
      "Periodic notification without auto-pull, persistent badge, manual update and reviewed submission passed"
    )

    // Publish the later edit first. An earlier status edit must not win even
    // when that device subsequently edits the deadline and submits last.
    let early = device("early", keys: TestSecrets())
    let late = device("late", keys: TestSecrets())
    try await early.enableSync(joining, password: password, accepting: chosen)
    try await late.enableSync(joining, password: password, accepting: chosen)
    let shared = early.workspace!.branch.tasks.first { $0.status == 0 }!
    func move(_ store: Store, _ status: Int) {
      precondition(store.change("move", ["id": shared.id, "status": status]))
    }
    func current(_ store: Store) -> Item {
      store.workspace!.branch.tasks.first { $0.id == shared.id }!
    }
    move(early, 1)
    try await Task.sleep(for: .milliseconds(15))
    move(late, 2)
    add(late, "late-only")
    try await late.submitChanges()
    precondition(early.change("schedule", ["id": shared.id, "day": "2027-03-08", "due": 715]))
    add(early, "early-only")
    let earlySnapshot = try early.query("repos")
    // Exercise recovery of the exact base after cache eviction.
    try FileManager.default.moveItem(
      at: early.root.appendingPathComponent("cache"), to: root.appendingPathComponent("evicted"))
    let firstReview = try await early.previewUpdate(early.sync)!
    let noWrite = try early.query("repos")
    precondition(noWrite == earlySnapshot && early.hasSyncUpdate && early.hasLocalChanges)
    precondition(early.mergeReview?.result.remoteWins == 1)
    add(early, "after review")
    do {
      try await early.submitChanges(replacing: firstReview.head)
      fatalError("Submitted a merge after the local version changed")
    } catch {}
    let refreshed = try await early.previewUpdate(early.sync)!
    add(late, "remote after review")
    try await late.submitChanges()
    do {
      try await early.submitChanges(replacing: refreshed.head)
      fatalError("Submitted a merge after the remote version changed")
    } catch {}
    let ready = try await early.previewUpdate(early.sync)!
    try await early.submitChanges(replacing: ready.head)
    let published = try saved(early)
    let combined = try early.query("repos")
    precondition(combined == published.content && !early.hasLocalChanges && !early.hasSyncUpdate)
    for title in ["early-only", "late-only", "after review", "remote after review"] {
      precondition(combined.contains(title))
    }
    precondition(current(early).status == 2 && current(early).day == "2027-03-08")
    precondition(current(early).due == 715 && current(early).createdAt == shared.createdAt)
    let pull = try await late.previewUpdate(late.sync)!
    try await late.enableSync(late.sync, password: "", accepting: pull)
    precondition(current(early) == current(late))

    // Now the last edit is local. Accept without pushing, then restart and
    // explicitly submit the merged workspace.
    move(late, 1)
    try await Task.sleep(for: .milliseconds(15))
    move(early, 0)
    try await late.submitChanges()
    let localReview = try await early.previewUpdate(early.sync)!
    precondition(early.mergeReview?.result.localWins == 1)
    try await early.enableSync(early.sync, password: "", accepting: localReview)
    let savedBeforeSubmit = try saved(early)
    precondition(current(early).status == 0 && early.hasLocalChanges && !early.hasSyncUpdate)
    precondition(savedBeforeSubmit.content == localReview.content)
    let resumed = Store(root: early.root, script: script, syncService: early.syncService)
    precondition(resumed.hasLocalChanges && current(resumed).status == 0)
    try await resumed.submitChanges()
    let sentAgain = try saved(resumed)
    let afterRestart = try resumed.query("repos")
    precondition(sentAgain.content == afterRestart && !resumed.hasLocalChanges)
    print("Field timestamps, both submission orders, stale previews, base recovery and manual merge passed")
  }
}
