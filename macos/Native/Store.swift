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
  case archive(Archive)
  case close(repo: String, branch: Branch, deleting: Bool)
  case merge, backup, collaboration, collaborators, appUpdate
  case sync(SyncAction? = nil)
  var id: String {
    switch self {
    case .create: "create"
    case .column: "column"
    case .deleteStory: "deleteStory"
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
  var appUpdateTitle: String { availableAppTag.map { "更新 Daypick 至 \($0)…" } ?? "检查应用更新…" }
  @Published var busy = false
  @Published var checkError: String?
  let syncService: SyncService
  private let poll: Duration
  private var monitor: Task<Void, Never>?
  private(set) var hasLocalChanges = false
  private(set) var mergeReview: MergeReview?
  func cancelReview() { mergeReview = nil }
  var hasSyncUpdate: Bool {
    sync.address != nil && sync.incomingHead != nil && sync.incomingHead != sync.head
  }
  var syncTitle: String {
    if hasSyncUpdate { return hasLocalChanges ? "本机和仓库都有改动" : "仓库有更新" }
    if hasLocalChanges { return "本机有未提交的修改" }
    if checkError != nil { return "暂时无法检查仓库" }
    return "已同步"
  }
  private var undoJSON: String?
  private var timer: Task<Void, Never>?
  @Published private var inspectorEdit: (owner: Selection, draft: TaskDraft)?
  private var inspectorTimer: Task<Void, Never>?
  private var storage: WorkspaceStorage?
  private var json = ""
  let root: URL
  var file: URL { root.appendingPathComponent("workspace.json") }
  var sync: SyncInfo { workspace?.sync ?? SyncInfo() }
  var theme: String { workspace?.theme ?? "system" }
  var editable: Bool { panel == nil && workspace != nil }
  init(
    root: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Daypick"),
    script: URL? = Bundle.main.url(forResource: "Domain", withExtension: "js"),
    syncService: SyncService = SyncService(), poll: Duration = .seconds(60),
    memberService: MemberService = MemberService()
  ) {
    self.memberService = memberService
    self.syncService = syncService
    self.poll = poll
    self.root = root
    do {
      guard let script else { throw Issue("缺少工作区模块") }
      let storage = try WorkspaceStorage(script)
      self.storage = storage
      try FileManager.default.createDirectory(
        at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let exists = FileManager.default.fileExists(atPath: file.path)
      let raw = exists ? try String(contentsOf: file, encoding: .utf8) : ""
      if exists && raw.clean.isEmpty { throw Issue("文件内容为空，原文件已保留") }
      try apply(storage.run(raw, "load"), save: !exists)
      profile = CollaborationProfile.load(from: root, repository: sync.repository)
    } catch { self.error = error.localizedDescription }
  }
  private func apply(_ value: String, save: Bool = true, snapshot: Workspace? = nil) throws {
    let data = Data(value.utf8)
    let next = try snapshot ?? JSONDecoder().decode(Workspace.self, from: data)
    guard !next.repos.isEmpty, next.repos.allSatisfy({ !$0.branches.isEmpty }) else {
      throw Issue("故事数据无效")
    }
    let changed: Bool
    if let info = next.sync, info.address != nil, let storage {
      changed = info.hash != Vault.hash(try storage.run(value, "repos"))
    } else {
      changed = false
    }
    if save { try data.write(to: file, options: .atomic) }
    hasLocalChanges = changed
    json = value
    if workspace?.selection != next.selection {
      let newStory = workspace?.space.storyID != next.space.storyID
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
          self.error = "无法完整移除旧仓库的协作信息，请检查本机钥匙串和数据文件夹。"
        }
      }
    }
    workspace = next
  }
  func query(_ action: String, _ fields: [String: Any] = [:]) throws -> String {
    guard let storage else { throw Issue("无法载入工作区") }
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
        if !ids.isEmpty, let directory = profile.directory,
          directory.path.lowercased() == sync.repository?.path.lowercased()
        {
          allowed = directory.members.filter { ids.contains($0.id) }.map(\.fields)
        }
        request["collaborators"] = allowed
      }
      if let command = LocalAction(rawValue: action) {
        guard let workspace, let storage else { throw Issue("无法载入工作区") }
        var commands = LocalCommands(workspace, author: profile.author)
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
    let next = SyncInfo(address: connection?.address, needsPull: connection?.needsPull)
    return change("sync", ["sync": next.dictionary])
  }
  // Poll only the ref. No background path opens a snapshot, reads a passphrase or pushes.
  func monitorRepository() {
    monitor?.cancel()
    guard sync.address != nil else { return }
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
    guard let address = info.address, !busy else { return }
    let root = root, service = syncService
    do {
      let head = try await Task.detached(priority: .utility) {
        try service.open(root, address).remoteHead()
      }.value
      // Discard a response that started before a manual operation or a repository switch.
      guard !Task.isCancelled, !busy, sync.address == address, sync.head == info.head,
        sync.incomingHead == info.incomingHead
      else { return }
      try noteRemoteHead(head)
      if head == nil && info.head != nil {
        checkError = "仓库中的同步分支已移除，请检查仓库。"
      }
    } catch {
      guard !Task.isCancelled, !busy, sync.address == address, sync.head == info.head,
        sync.incomingHead == info.incomingHead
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

  func disconnectRepository() async {
    guard !busy, let address = sync.address, setRepository(nil) else { return }
    monitor?.cancel()
    checkError = nil
    let secrets = syncService.secrets
    busy = true
    defer { busy = false }
    do { try await Task.detached { try secrets.remove(address) }.value } catch {
      self.error = error.localizedDescription
    }
  }

  func enableSync(_ info: SyncInfo, password: String, accepting remote: RemoteVersion? = nil)
    async throws
  {
    guard let address = info.address else { throw Issue("请先连接仓库。") }
    let root = root, service = syncService
    let old = try query("repos")
    var replacement = remote?.content
    if let remote, sync.address == address, info.needsPull != true,
      hasLocalChanges || mergeReview != nil
    {
      guard let review = mergeReview, review.address == address, review.baseHead == sync.head,
        review.localHash == Vault.hash(old), review.remote.head == remote.head,
        review.remote.content == remote.content
      else { throw Issue("本机或仓库已变化，请重新预览合并。") }
      replacement = review.result.content
    }
    let previousAddress = sync.address, previousHead = sync.head
    let next = try await Task.detached { () -> SyncInfo in
      let pass = try service.password(address, typed: password)
      guard pass.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count >= 12 else {
        throw Issue("请输入至少 12 个字符的加密口令。")
      }
      var next = info
      if let remote {
        let latest = try service.load(root: root, address: address, password: pass)
        guard latest.head == remote.head, latest.content == remote.content else {
          throw Issue("仓库已更新，请返回后重新预览。")
        }
        let folder = root.appendingPathComponent("Backups")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Vault.seal(old, password: pass).write(
          to: folder.appendingPathComponent("Daypick-" + UUID().uuidString + ".enc"),
          options: .atomic)
        next = SyncInfo(
          address: address, head: remote.head, hash: Vault.hash(remote.content),
          time: Date.now.timeIntervalSince1970 * 1000)
      } else if info.head != nil || info.needsPull == true {
        _ = try service.load(root: root, address: address, password: pass)
      }
      if !password.isEmpty { try service.secrets.write(pass, for: address) }
      return next
    }.value
    if let replacement {
      guard sync.address == previousAddress, sync.head == previousHead,
        try query("repos") == old else { throw Issue("本机数据已变更，请重新预览。") }
      try apply(
        query(
          "replace", ["content": replacement, "sync": next.dictionary, "keepSelection": true]))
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
    checkError = nil
    monitorRepository()
  }

  func previewUpdate(_ info: SyncInfo, password: String = "") async throws -> RemoteVersion? {
    guard let address = info.address else { throw Issue("请先连接仓库。") }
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
        throw Issue("同步版本已变化，请重新预览。")
      }
      let json = try query("reconcile", ["base": base, "remote": content])
      let result = try JSONDecoder().decode(MergeResult.self, from: Data(json.utf8))
      mergeReview = MergeReview(
        address: address, baseHead: head, localHash: Vault.hash(try query("repos")),
        remote: version, result: result)
    }
    return version
  }

  @discardableResult func submitChanges(replacing reviewedHead: String? = nil) async throws -> Bool {
    guard flushInspector() else { throw Issue(error ?? "未能保存卡片修改。") }
    // Never force a local snapshot over a newer head. Apply the reviewed merge
    // first, so even a failed push leaves both sets of changes on this device.
    if let reviewedHead {
      guard let review = mergeReview, review.remote.head == reviewedHead,
        sync.address == review.address, sync.head == review.baseHead
      else { throw Issue("请重新预览仓库更新。") }
      try await enableSync(sync, password: "", accepting: review.remote)
    }
    let info = sync
    guard let address = info.address, info.needsPull != true else {
      throw Issue("请先载入仓库数据。")
    }
    guard hasLocalChanges else { return false }
    let root = root, service = syncService
    let content = try query("repos")
    let result = try await Task.detached {
      try service.submit(root: root, address: address, content: content, base: info.head)
    }.value
    guard sync.address == address, sync.head == info.head else { throw Issue("仓库状态已变更。") }
    switch result {
    case .advanced(let head):
      try noteRemoteHead(head)
      throw Issue("仓库有新版本，未提交本机修改。请先点「从仓库更新」预览。")
    case .saved(let head):
      let next = SyncInfo(address: address, head: head, hash: Vault.hash(content),
        time: Date.now.timeIntervalSince1970 * 1000)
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
      guard let storage else { throw Issue("无法载入工作区") }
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
      error = "卡片已发生变化，请检查最新内容。"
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
      error = "请选择主线"
      return
    }
    guard let end = composerDeadline else {
      error = entryError ?? "请设置截止时间"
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
      undo: delete ? "支线已删除" : "支线已归档")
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
