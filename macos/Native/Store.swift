import SwiftUI

extension TaskScope {
  func inspectorItem(
    _ id: String?, page: Page, filter: Int, day: Date = Date(), period: Int = 1,
    undated: Bool = false, heatmap: HeatmapTasks? = nil
  ) -> Item? {
    let days: ClosedRange<String>
    switch page {
    case .board: return boardItem(id, filter: filter)
    case .graph: return boardItem(id, filter: -1)
    case .calendar:
      days = ScheduleRange(day, period: period).days
    case .heat:
      let list = heatmap ?? HeatmapTasks(tasks, yearOf: day, filter: filter,
        selectedDay: undated ? "" : Clock.key(day))
      return list.items.first { $0.id == id } ?? list.items.first
    }
    // Keep the inspector on a visible task when navigating dates or changing filters.
    var first: Item?
    for task in tasks where days.contains(task.day) {
      if task.id == id { return task }
      if let current = first, (current.day, current.due) <= (task.day, task.due) { continue }
      first = task
    }
    return first
  }
}

enum Page: String, CaseIterable, Identifiable {
  case board = "看板"
  case graph = "主支线图"
  case heat = "热力图"
  case calendar = "日历"
  var id: Self { self }
  var supportsInspector: Bool {
    switch self {
    case .board, .graph, .heat, .calendar: true
    }
  }
  var symbol: String {
    switch self {
    case .board: "rectangle.split.3x1"
    case .graph: "point.3.connected.trianglepath.dotted"
    case .heat: "square.grid.3x3.fill"
    case .calendar: "calendar"
    }
  }
}
enum Naming {
  case story
  case editStory(Story)
  case line(String)
  case editLine(Space)
  case branch(Space)
}
enum SyncAction { case submit, update }
enum Panel: Identifiable {
  case create(Naming)
  case column(BoardColumn?)
  case deleteStory(Story)
  case leaveStory(Story)
  case archive(Archive)
  case close(repo: String, branch: Branch, deleting: Bool)
  case merge, backup, collaboration, collaborators, appUpdate
  case sync(SyncAction? = nil)
  var id: String {
    switch self {
    case .create: "create"
    case .column: "column"
    case .deleteStory: "deleteStory"
    case .leaveStory: "leaveStory"
    case .archive: "archive"
    case .close: "close"
    case .appUpdate: "appUpdate"
    case .merge: "merge"
    case .sync: "sync"
    case .backup: "backup"
    case .collaboration: "collaboration"
    case .collaborators: "collaborators"
    }
  }
}
let priorityTints: [Color] = [.red, .yellow, .green]

func statusTint(_ id: Int) -> Color {
  switch id {
  case 0: return .orange
  case 1: return .blue
  case 2: return .green
  default: return [.purple, .teal, .pink, .indigo, .cyan][(id - 3) % 5]
  }
}
@MainActor final class Store: ObservableObject {
  @Published var workspace: Workspace?
  @Published var page: Page = .board {
    didSet { if page != oldValue { flushInspector() } }
  }
  @Published var panel: Panel? {
    didSet { if panel != nil { flushInspector() } }
  }
  @Published var error: String?
  @Published var notice: String?
  @Published var focusID = UUID()
  @Published var filter = -1
  @Published var day = Date()
  @Published var period = 1
  @Published var draft = "" {
    didSet {
      hint = draft.contains(where: \.isWhitespace) ? EntryHint.parse(draft, today: Clock.today) : nil
    }
  }
  private var hint: EntryHint?
  var entryError: String? { hint?.error }
  @Published var taskTarget: Selection?
  @Published var draftAssignees = [GitHubMember]()
  var draftAssignee: GitHubMember? {
    get { draftAssignees.first }
    set { draftAssignees = newValue.map { [$0] } ?? [] }
  }
  @Published var profile = CollaborationProfile()
  @Published var loadingMembers = false
  let memberService: MemberService
  @Published var tags = [TaskTag]()
  @Published var deadline: Date?
  var hasTaskDraft: Bool {
    !draft.isEmpty || !tags.isEmpty || deadline != nil || draftPriority != nil || !draftAssignees.isEmpty
  }
  @Published private var clearedDeadline = false
  var composerDeadline: Date? {
    get {
      let fallback =
        deadline ?? (page == .calendar && !clearedDeadline ? Clock.date(Clock.key(day), 1439) : nil)
      guard let hint, hint.day != nil || hint.due != nil else { return fallback }
      return Clock.date(
        hint.day ?? fallback.map(Clock.key) ?? Clock.today,
        hint.due ?? fallback.map(Clock.minutes) ?? 1439)
    }
    set {
      if hint?.day != nil || hint?.due != nil { extractShortcuts() }
      clearedDeadline = newValue == nil
      deadline = newValue
    }
  }
  @Published private var chosenPriority: Int?
  // A partially typed personal task must not follow the user into a team story.
  private struct StoryDraft {
    let title: String
    let priority: Int?
    let deadline: Date?
    let cleared: Bool
    let tags: [TaskTag]
    let assignees: [GitHubMember]
  }
  private var storyDrafts = [String: StoryDraft]()
  private func switchDraft(from old: String, to id: String) {
    if hasTaskDraft {
      storyDrafts[old] = StoryDraft(title: draft, priority: chosenPriority, deadline: deadline,
        cleared: clearedDeadline, tags: tags, assignees: draftAssignees)
    }
    let saved = storyDrafts.removeValue(forKey: id)
    draft = saved?.title ?? ""
    chosenPriority = saved?.priority
    deadline = saved?.deadline
    clearedDeadline = saved?.cleared ?? false
    tags = saved?.tags ?? []
    draftAssignees = saved?.assignees ?? []
  }
  var draftPriority: Int? {
    get { hint?.priority ?? chosenPriority }
    set {
      if hint?.priority != nil { extractShortcuts() }
      chosenPriority = newValue
    }
  }
  // Once the user edits a parsed value, its old token must no longer override the picker.
  private func extractShortcuts() {
    guard let hint, let title = hint.title, let notes = hint.notes else { return }
    if hint.day != nil || hint.due != nil { deadline = composerDeadline }
    if let priority = hint.priority { chosenPriority = priority }
    draft = title + (notes.isEmpty ? "" : " // " + notes)
  }
  var priority: Int {
    get { draftPriority ?? 1 }
    set { draftPriority = newValue }
  }
  @Published var availableAppTag: String?
  var appUpdateTitle: String { availableAppTag.map { L("更新 Daypick 至 %1$@…", $0) } ?? L("检查应用更新…") }
  @Published var busy = false
  @Published var checkError: String?
  let syncService: SyncService
  private let poll: Duration
  private var monitor: Task<Void, Never>?
  private(set) var hasLocalChanges = false
  private(set) var mergeReview: MergeReview?
  func cancelReview() { mergeReview = nil }
  var hasSyncUpdate: Bool {
    !sync.paused && sync.address != nil && sync.incomingHead != nil && sync.incomingHead != sync.head
  }
  var syncTitle: String {
    if sync.paused { return L("已退出全部共享故事") }
    if sync.needsScope { return L("待确认共享范围") }
    if hasSyncUpdate { return hasLocalChanges ? L("本机和仓库都有改动") : L("仓库有更新") }
    if hasLocalChanges { return L("共享故事有未提交的修改") }
    if checkError != nil { return L("暂时无法检查仓库") }
    return L("已同步")
  }
  private var undoJSON: String?
  private var timer: Task<Void, Never>?
  @Published private var inspectorEdit: (owner: Selection, draft: TaskDraft)?
  private var inspectorTimer: Task<Void, Never>?
  private let storage = WorkspaceStorage()
  private var json = ""
  private var initialSampleHash: String?
  let root: URL
  var file: URL { root.appendingPathComponent("workspace.json") }
  var sync: SyncInfo { workspace?.sync ?? SyncInfo() }
  // A local display name, a task's author and a collaborator role are not proof of ownership.
  var verifiedViewer: GitHubMember? {
    guard let repo = sync.repository, let directory = profile.directory,
      directory.path.caseInsensitiveCompare(repo.path) == .orderedSame,
      directory.viewer.valid else { return nil }
    return directory.viewer
  }
  var theme: String { workspace?.theme ?? "system" }
  var editable: Bool { panel == nil && workspace != nil }
  init(
    root: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Daypick"),
    syncService: SyncService = SyncService(), poll: Duration = .seconds(60),
    memberService: MemberService = MemberService()
  ) {
    self.memberService = memberService
    self.syncService = syncService
    self.poll = poll
    self.root = root
    do {
      try FileManager.default.createDirectory(
        at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let exists = FileManager.default.fileExists(atPath: file.path)
      let raw = exists ? try String(contentsOf: file, encoding: .utf8) : ""
      if exists && raw.clean.isEmpty { throw Issue(L("文件内容为空，原文件已保留")) }
      try apply(storage.run(raw, "load"), save: !exists)
      if !exists { initialSampleHash = Vault.hash(try query("repos")) }
      profile = CollaborationProfile.load(from: root, repository: sync.repository)
    } catch { self.error = error.localizedDescription }
  }
  private func apply(_ value: String, save: Bool = true, snapshot: Workspace? = nil,
    draftCopies: [String: String] = [:]) throws {
    let data = Data(value.utf8)
    let next = try snapshot ?? JSONDecoder().decode(Workspace.self, from: data)
    guard !next.repos.isEmpty, next.repos.allSatisfy({ !$0.branches.isEmpty }) else {
      throw Issue(L("故事数据无效"))
    }
    let changed: Bool
    if let info = next.sync, info.address != nil, info.storyIDs != nil {
      changed = (info.visibleHash ?? info.hash) != Vault.hash(try storage.run(value, "shared"))
    } else {
      changed = false
    }
    if save { try data.write(to: file, options: .atomic) }
    hasLocalChanges = changed
    json = value
    for (id, copy) in draftCopies where next.repos.contains(where: { $0.storyID == copy }) {
      storyDrafts[copy] = storyDrafts.removeValue(forKey: id)
    }
    if workspace?.selection != next.selection {
      let newStory = workspace?.space.storyID != next.space.storyID
      if newStory, let previous = workspace?.space.storyID {
        if draftCopies[previous] != next.space.storyID {
          switchDraft(from: previous, to: next.space.storyID)
        }
      }
      taskTarget =
        newStory && next.lines.count > 1 && next.branch.id == "main"
        ? nil : next.selection
    }
    if sync.repository != next.sync?.repository {
      draftAssignee = nil
      if profile.directory != nil {
        do { try clearMembers() } catch {
          profile.directory = nil
          try? profile.save(to: root)
          self.error = L("无法完整移除旧仓库的协作信息，请检查本机钥匙串和数据文件夹。")
        }
      }
    }
    workspace = next
  }
  func query(_ action: String, _ fields: [String: Any] = [:]) throws -> String {
    func encode<T: Encodable>(_ value: T) throws -> String {
      String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }
    if let workspace {
      let line = workspace.space
      switch action {
      case "lineDetail", "branchDetail": return try encode(workspace.detail(overview: action == "lineDetail"))
      case "timeline": return try encode(line.timeline(active: line.branches, archived: line.history, events: line.events))
      case "history": return try encode(line.events.reversed().map(\.displayed))
      case "changes": return try encode(line.changes(workspace.branch))
      default: break
      }
    }
    return try storage.run(json, action, fields)
  }
  func read<T: Decodable>(_ action: String, as type: T.Type) throws -> T {
    try JSONDecoder().decode(type, from: Data(query(action).utf8))
  }
  @discardableResult func change(
    _ action: String, _ fields: [String: Any] = [:], undo: String? = nil
  ) -> Bool {
    // Commit text against its original scope before a move, deletion or selection change.
    guard flushInspector() else { return false }
    do {
      let previous = json
      let selection = workspace?.selection
      var request = fields
      if (action == "new" || action == "edit"),
        fields["assignees"] != nil || fields["assignee"] != nil
      {
        // Pass only the requested accounts found in this repository's local directory.
        let selected = fields["assignees"] as? [[String: Any]]
          ?? (fields["assignee"] as? [String: Any]).map { [$0] } ?? []
        let ids = Set(selected.compactMap { $0["id"] as? Int64 })
        var allowed = [[String: Any]]()
        if !ids.isEmpty, workspace?.sharingCurrentStory == true, let directory = profile.directory,
          directory.path.lowercased() == sync.repository?.path.lowercased()
        {
          allowed = directory.members.filter { ids.contains($0.id) }.map(\.fields)
        }
        request["collaborators"] = allowed
      }
      if let command = LocalAction(rawValue: action) {
        guard let workspace else { throw Issue(L("无法载入工作区")) }
        let author = workspace.sharingCurrentStory ? profile.author
          : ChangeAuthor(github: nil, localName: profile.localName)
        var commands = LocalCommands(workspace, author: author, verifiedViewer: verifiedViewer)
        try commands.run(command, request)
        let value = try storage.commit(json, previous: workspace, commands: commands)
        try apply(value, snapshot: commands.state)
      } else {
        try apply(query(action, request))
      }
      if action == "replace" {
        taskTarget = workspace?.lines.count == 1 ? workspace?.selection : nil
      }
      notice = nil
      undoJSON = nil
      if let undo {
        notice = undo
        undoJSON = previous
        timer?.cancel()
        timer = Task {
          try? await Task.sleep(for: .seconds(6))
          if !Task.isCancelled {
            self.notice = nil
            self.undoJSON = nil
          }
        }
      }
      if ["moveBranch", "completed", "deleted"].contains(action) {
        if selection != workspace?.selection {
          filter = -1
        } else if let target = taskTarget, target.repoId == fields["repo"] as? String,
          target.branchId == fields["id"] as? String
        {
          taskTarget = (fields["target"] as? String).map {
            Selection(repoId: $0, branchId: target.branchId)
          }
        }
      } else if [
        "project", "branch", "linkBranch", "deleteSpace", "newLine", "select", "replace", "new", "merge",
      ].contains(action) {
        filter = -1
      }
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }
  @discardableResult func setRepository(_ connection: (address: String, needsPull: Bool)?) -> Bool {
    var next = SyncInfo(address: connection?.address, needsPull: connection?.needsPull)
    if connection?.needsPull == false, let story = workspace?.space.storyID { next.storyIDs = [story] }
    return change("sync", ["sync": next.dictionary])
  }
  // Poll only the ref. No background path opens a snapshot, reads a passphrase or pushes.
  func monitorRepository() {
    monitor?.cancel()
    guard sync.address != nil, !sync.paused else { return }
    let interval = poll
    monitor = Task { [weak self] in
      while self != nil && !Task.isCancelled {
        await self?.checkForUpdates()
        do { try await Task.sleep(for: interval) } catch { return }
      }
    }
  }

  func checkForUpdates() async {
    let info = sync
    guard let address = info.address, !info.paused, !busy else { return }
    let root = root, service = syncService
    do {
      let head = try await Task.detached(priority: .utility) {
        try service.open(root, address).remoteHead()
      }.value
      // Discard a response that started before a manual operation or a repository switch.
      guard !Task.isCancelled, !busy, sync.address == address, sync.head == info.head,
        sync.incomingHead == info.incomingHead, sync.leftStoryIDs == info.leftStoryIDs
      else { return }
      try noteRemoteHead(head)
      if head == nil && info.head != nil {
        checkError = L("仓库中的同步分支已移除，请检查仓库。")
      }
    } catch {
      guard !Task.isCancelled, !busy, sync.address == address, sync.head == info.head,
        sync.incomingHead == info.incomingHead, sync.leftStoryIDs == info.leftStoryIDs
      else { return }
      checkError = error.localizedDescription
    }
  }

  private func noteRemoteHead(_ head: String?) throws {
    checkError = nil
    var next = sync
    let incoming = head == next.head ? nil : head
    guard next.incomingHead != incoming else { return }
    next.incomingHead = incoming
    try apply(query("sync", ["sync": next.dictionary]))
  }

  private func visibleHash(_ content: String, excluding ids: [String]?) throws -> String? {
    guard let ids, !ids.isEmpty else { return nil }
    return Vault.hash(try query("visible", ["content": content, "leftStoryIDs": ids]))
  }

  // Leave is a local list operation. Persist the new selection and scope together
  // without creating a remote deletion or acknowledging an incoming Git head.
  func leaveStory(_ id: String) async throws {
    guard !busy, flushInspector(), let workspace, let address = sync.address else {
      throw Issue(L("故事已变更，请重新选择"))
    }
    var commands = LocalCommands(workspace, author: profile.author, verifiedViewer: verifiedViewer)
    try commands.leaveStory(id)
    busy = true
    defer { busy = false }
    let previous = json, info = sync
    let local = try query("shared")
    let base: String
    if hasLocalChanges {
      let service = syncService, root = root
      base = try await Task.detached {
        let password = try service.password(address)
        let base = try service.commonBase(root: root, info: info, password: password)
        try Self.backup(local, root: root, password: password)
        return base
      }.value
    } else {
      base = local
    }
    guard json == previous, sync.otherOwner(of: id, viewer: verifiedViewer) != nil else {
      throw Issue(L("故事已变更，请重新选择"))
    }
    var next = info
    next.leftStoryIDs = (info.leftStoryIDs ?? []) + [id]
    next.storyIDs = info.storyIDs?.filter { $0 != id }
    next.visibleHash = try visibleHash(base, excluding: next.leftStoryIDs)
    if next.paused { next.incomingHead = nil }
    let value = try storage.commit(previous, previous: workspace, commands: commands)
    try apply(storage.run(value, "sync", ["sync": next.dictionary]))
    cancelReview()
    undoJSON = nil
    notice = nil
    if workspace.space.storyID == id { filter = -1 }
    if next.paused { monitor?.cancel(); checkError = nil }
  }

  private nonisolated static func backup(_ content: String, root: URL, password: String) throws {
    let folder = root.appendingPathComponent("Backups")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Vault.seal(content, password: password).write(
      to: folder.appendingPathComponent("Daypick-" + UUID().uuidString + ".enc"), options: .atomic)
  }

  func disconnectRepository() async {
    guard !busy, let address = sync.address, setRepository(nil) else { return }
    busy = true
    defer { busy = false }
    await forgetConnection(address)
  }

  // Full backups have no repository binding. Never reuse a previous allowlist
  // for imported data, even when a restored story has the same identifier.
  func restoreBackup(_ content: String) async -> Bool {
    let address = sync.address
    guard change("replace", ["content": content, "sync": SyncInfo().dictionary]) else { return false }
    if let address { await forgetConnection(address) }
    return true
  }

  private func forgetConnection(_ address: String) async {
    monitor?.cancel()
    cancelReview()
    checkError = nil
    let secrets = syncService.secrets
    do { try await Task.detached { try secrets.remove(address) }.value } catch {
      self.error = error.localizedDescription
    }
  }

  // Legacy connections stored only a commit and a hash. Derive membership from
  // that exact encrypted version, never from the current list of local stories.
  func restoreScope(password: String = "") async throws {
    let info = sync
    guard info.needsScope, let address = info.address, info.head != nil else { return }
    let root = root, service = syncService
    let base = try await Task.detached {
      try service.commonBase(root: root, info: info, password: password)
    }.value
    let verified = try query("preview", ["content": base])
    let lines = try JSONDecoder().decode([Space].self, from: Data(verified.utf8))
    let ids = Set(lines.map(\.storyID))
    guard sync.address == address, sync.head == info.head, sync.needsScope,
      let workspace, workspace.repos.contains(where: { ids.contains($0.storyID) })
    else { throw Issue(L("无法匹配上次同步的故事，请断开连接后重新加入。")) }
    var next = sync
    next.storyIDs = ids.sorted()
    if !password.isEmpty { try service.secrets.write(password, for: address) }
    try apply(query("sync", ["sync": next.dictionary]))
  }

  func enableSync(_ info: SyncInfo, password: String, accepting remote: RemoteVersion? = nil)
    async throws
  {
    guard let address = info.address else { throw Issue(L("请先连接仓库。")) }
    if info.needsScope, info.head != nil {
      guard remote == nil, sync.address == address else { throw Issue(L("请先确认共享范围。")) }
      try await restoreScope(password: password)
      return
    }
    let root = root, service = syncService
    let old = try query("repos")
    let samplesOnly = initialSampleHash == Vault.hash(old)
    var setup = info
    if remote == nil, info.needsPull != true, info.head == nil, let workspace {
      // A new repository starts with an explicit choice in the connection sheet.
      let ids = info.storyIDs ?? (samplesOnly ? workspace.stories.map(\.id) : [workspace.space.storyID])
      guard !ids.isEmpty, Set(ids).isSubset(of: Set(workspace.stories.map(\.id))) else {
        throw Issue(L("请选择要共享的故事。"))
      }
      setup.storyIDs = ids
      setup.publishedHere = ids
    }
    var replacement = remote?.content
    if let remote, sync.address == address, info.needsPull != true,
      hasLocalChanges || mergeReview != nil
    {
      guard let review = mergeReview, review.address == address, review.baseHead == sync.head,
        review.localHash == Vault.hash(try query("shared")), review.remote.head == remote.head,
        review.remote.content == remote.content
      else { throw Issue(L("本机或仓库已变化，请重新预览合并。")) }
      if !sync.isOwner(verifiedViewer) {
        try SyncService.requireUnchangedStories(from: remote.content, in: review.result.content)
      }
      replacement = review.result.content
    }
    let previousAddress = sync.address, previousHead = sync.head
    let publishedHere = previousAddress == address ? sync.publishedHere : nil
    let leftIDs = previousAddress == address ? sync.leftStoryIDs : nil
    let remoteVisibleHash = try remote.flatMap { try visibleHash($0.content, excluding: leftIDs) }
    let next = try await Task.detached { [setup] () -> SyncInfo in
      let pass = try service.password(address, typed: password)
      guard pass.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count >= 12 else {
        throw Issue(L("请输入至少 12 个字符的加密口令。"))
      }
      var next = setup
      if let remote {
        let latest = try service.load(root: root, address: address, password: pass)
        guard latest.head == remote.head, latest.content == remote.content else {
          throw Issue(L("仓库已更新，请返回后重新预览。"))
        }
        try Self.backup(old, root: root, password: pass)
        next = SyncInfo(
          address: address, head: remote.head, hash: Vault.hash(remote.content),
          time: Date.now.timeIntervalSince1970 * 1000, publishedHere: publishedHere,
          leftStoryIDs: leftIDs, visibleHash: remoteVisibleHash)
      } else if info.head != nil || info.needsPull == true {
        _ = try service.load(root: root, address: address, password: pass)
      }
      if !password.isEmpty { try service.secrets.write(pass, for: address) }
      return next
    }.value
    guard sync.address == previousAddress, sync.head == previousHead,
      try query("repos") == old else { throw Issue(L("本机数据已变更，请重新预览。")) }
    if let replacement {
      // A private draft counts as a local edit even if the persisted story
      // still matches the incoming copy byte for byte.
      var pending = Set(storyDrafts.keys)
      if hasTaskDraft, let current = workspace?.space.storyID { pending.insert(current) }
      let copies = Dictionary(uniqueKeysWithValues: pending.filter { !sync.shares($0) }
        .map { ($0, UUID().uuidString.lowercased()) })
      try apply(
        query("acceptShared", ["content": replacement, "sync": next.dictionary,
          "dropSamples": samplesOnly && pending.isEmpty, "draftCopies": copies.map { [$0.key, $0.value] }]),
        draftCopies: copies)
      cancelReview()
      undoJSON = nil
      notice = nil
      filter = -1
      if let target = taskTarget,
        workspace?.lines.contains(where: {
          $0.id == target.repoId && $0.branches.contains { $0.id == target.branchId }
        }) != true
      {
        taskTarget = workspace?.selection
      }
    } else {
      try apply(query("sync", ["sync": next.dictionary]))
    }
    initialSampleHash = nil
    checkError = nil
    monitorRepository()
  }

  func previewUpdate(_ info: SyncInfo, password: String = "") async throws -> RemoteVersion? {
    guard let address = info.address else { throw Issue(L("请先连接仓库。")) }
    if info.paused { return nil }
    if info.needsScope && sync.address == address {
      try await restoreScope(password: password)
      guard !sync.needsScope else { throw Issue(L("请先选择要共享的故事。")) }
    }
    let root = root, service = syncService
    cancelReview()
    let update = try await Task.detached {
      try service.update(root: root, address: address, after: info.head, password: password)
    }.value
    if sync.address == address { try noteRemoteHead(update?.head ?? info.head) }
    // Updating from our own head must never discard unsubmitted edits.
    guard let remote = update, remote.head != sync.head else { return nil }
    let content = try query("preview", ["content": remote.content])
    let version = RemoteVersion(head: remote.head, content: content)
    if sync.address == address, info.needsPull != true, hasLocalChanges {
      let base = try await Task.detached {
        try service.commonBase(root: root, info: info, password: password)
      }.value
      guard let head = info.head, sync.head == head, sync.address == address else {
        throw Issue(L("同步版本已变化，请重新预览。"))
      }
      let json = try query("reconcile", ["base": base, "remote": content])
      let result = try JSONDecoder().decode(MergeResult.self, from: Data(json.utf8))
      if !sync.isOwner(verifiedViewer) {
        try SyncService.requireUnchangedStories(from: content, in: result.content)
      }
      mergeReview = MergeReview(
        address: address, baseHead: head, localHash: Vault.hash(try query("shared")),
        remote: version, result: result)
    }
    return version
  }

  @discardableResult func submitChanges(replacing reviewedHead: String? = nil) async throws -> Bool {
    guard flushInspector() else { throw Issue(error ?? L("未能保存卡片修改。")) }
    // Never force a local snapshot over a newer head. Apply the reviewed merge
    // first, so even a failed push leaves both sets of changes on this device.
    if let reviewedHead {
      guard let review = mergeReview, review.remote.head == reviewedHead,
        sync.address == review.address, sync.head == review.baseHead
      else { throw Issue(L("请重新预览仓库更新。")) }
      try await enableSync(sync, password: "", accepting: review.remote)
    }
    let info = sync
    guard let address = info.address, info.needsPull != true else {
      throw Issue(L("请先载入仓库数据。"))
    }
    guard !info.needsScope else { throw Issue(L("请先确认共享范围，尚未提交任何数据。")) }
    guard !info.paused, hasLocalChanges else { return false }
    let root = root, service = syncService
    let content: String
    if info.leftStoryIDs?.isEmpty == false {
      let base = try await Task.detached {
        try service.commonBase(root: root, info: info, password: "")
      }.value
      guard sync.address == address, sync.head == info.head, sync.leftStoryIDs == info.leftStoryIDs
      else { throw Issue(L("仓库状态已变更。")) }
      content = try query("withParent", ["base": base])
    } else {
      content = try query("shared")
    }
    let submittedHash = try visibleHash(content, excluding: info.leftStoryIDs)
    let canManage = info.isOwner(verifiedViewer)
    let result = try await Task.detached {
      try service.submit(root: root, address: address, content: content, base: info.head,
        canManageStories: canManage)
    }.value
    guard sync.address == address, sync.head == info.head, sync.storyIDs == info.storyIDs
    else { throw Issue(L("仓库状态已变更。")) }
    switch result {
    case .advanced(let head):
      try noteRemoteHead(head)
      throw Issue(L("仓库有新版本，未提交本机修改。请先点「从仓库更新」预览。"))
    case .saved(let head):
      let next = SyncInfo(address: address, head: head, hash: Vault.hash(content),
        time: Date.now.timeIntervalSince1970 * 1000, storyIDs: info.storyIDs,
        publishedHere: info.publishedHere, leftStoryIDs: info.leftStoryIDs, visibleHash: submittedHash)
      try apply(query("sync", ["sync": next.dictionary]))
      checkError = nil
      return true
    }
  }

  func undo() {
    guard flushInspector() else { return }
    guard let undoJSON else { return }
    do {
      // A manual submission may have advanced the Git head since the undo snapshot.
      try apply(storage.run(undoJSON, "sync", ["sync": sync.dictionary]))
      self.undoJSON = nil
      notice = nil
    } catch { self.error = error.localizedDescription }
  }
  func select(_ space: String, _ branch: String = "main") {
    change("select", ["repo": space, "branch": branch])
  }
  func inspectorItem(_ item: Item, owner: Selection?) -> Item {
    guard let edit = inspectorEdit, edit.owner == owner, edit.draft.item.id == item.id else {
      return item
    }
    return edit.draft.item
  }

  // The inspector edits one field at a time. Re-read the task so a popover
  // cannot overwrite another field saved since it opened.
  func editInspector<Value>(
    _ id: String, owner: Selection, _ field: WritableKeyPath<Item, Value>, to value: Value
  ) {
    let typing = field == \Item.title || field == \Item.notes
    if let edit = inspectorEdit, !typing || edit.owner != owner || edit.draft.item.id != id {
      guard flushInspector() else { return }
    }
    guard let scope = workspace?.taskScope, scope.owners[id] == owner,
      let current = scope.tasks.first(where: { $0.id == id }) else { return }
    var item = inspectorItem(current, owner: owner)
    item[keyPath: field] = value
    if field == \Item.title {
      item.title = item.title.clean.isEmpty ? current.title : item.title.clean
    }
    inspectorTimer?.cancel()
    guard item != current else {
      inspectorEdit = nil
      return
    }
    guard typing else {
      saveTask(item)
      return
    }
    inspectorEdit = (owner, TaskDraft(original: current, item: item))
    inspectorTimer = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
      guard !Task.isCancelled else { return }
      self?.flushInspector()
    }
  }

  @discardableResult func flushInspector() -> Bool {
    guard let edit = inspectorEdit else { return true }
    inspectorTimer?.cancel()
    inspectorTimer = nil
    inspectorEdit = nil
    let id = edit.draft.item.id
    guard let scope = workspace?.taskScope, scope.owners[id] == edit.owner,
      let current = scope.tasks.first(where: { $0.id == id }), edit.draft.matches(current)
    else {
      error = L("卡片已发生变化，请检查最新内容。")
      return false
    }
    guard saveTask(edit.draft.item) else {
      inspectorEdit = edit
      return false
    }
    return true
  }

  @discardableResult func saveTask(_ item: Item) -> Bool {
    guard !item.title.clean.isEmpty else { return false }
    return change(
      "edit",
      [
        "id": item.id, "name": item.title.clean, "notes": item.notes, "day": item.day,
        "due": item.due, "priority": item.priority, "tags": item.selectedTags.map(\.fields),
        "assignees": item.assignees.map(\.fields),
      ])
  }
  func add(in column: Int = 0) {
    guard let target = taskTarget else {
      error = L("请选择主线")
      return
    }
    guard let end = composerDeadline else {
      error = entryError ?? L("请设置截止时间")
      return
    }
    if change(
      "new",
      [
        "name": draft, "day": Clock.key(end), "column": column,
        "due": Clock.minutes(end), "priority": priority,
        "destination": ["repoId": target.repoId, "branchId": target.branchId],
        "assignees": draftAssignees.map(\.fields),
        "tags": tags.map(\.fields),
      ])
    {
      draft = ""
      draftAssignee = nil
      deadline = nil
      clearedDeadline = false
      draftPriority = nil
      tags = []
      if let item = workspace?.branch.tasks.first,
        !item.day.isEmpty && (page == .calendar || page == .heat)
      {
        day = item.date
      }
      focusID = UUID()
    }
  }
  func closeBranch(_ delete: Bool, _ all: Bool, target: Selection? = nil) {
    guard let target = target ?? workspace?.selection else { return }
    if change(
      delete ? "deleted" : "completed",
      ["repo": target.repoId, "id": target.branchId, "all": all],
      undo: delete ? L("支线已删除") : L("支线已归档"))
    {
      panel = nil
    }
  }
}

enum MenuAim {
  static func contains(_ point: CGPoint, from anchor: CGPoint, right: CGFloat, height: CGFloat)
    -> Bool
  {
    guard point.x > anchor.x, point.x <= right, anchor.x < right else { return false }
    let fraction = (point.x - anchor.x) / (right - anchor.x)
    return point.y >= anchor.y * (1 - fraction)
      && point.y <= anchor.y + (height - anchor.y) * fraction
  }
}
