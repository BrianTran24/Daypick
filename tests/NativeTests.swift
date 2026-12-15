import Foundation

@main struct NativeTests {
  @MainActor private static func checkBranchDetails(root: URL, script: URL, original: Space) throws {
    let dir = root.appendingPathComponent("branch-detail")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: root.appendingPathComponent("workspace.json"),
      to: dir.appendingPathComponent("workspace.json"))
    let store = Store(root: dir, script: script)
    let raw = try store.query("repos")
    let main = original.branches[0], a = original.branches[1], b = original.branches[2]
    precondition(main.ownTasks == main.tasks && main.ownTasks.count == 8)
    precondition(a.tasks.count == 7 && b.tasks.count == 8)
    precondition(a.ownTasks.count == 2 && b.ownTasks.count == 2)
    let inherited = b.tasks.first { main.tasks.contains($0) }!
    store.select(original.id, b.id)
    precondition(store.workspace!.branch.ownTasks == b.ownTasks)
    store.select(original.id, a.id)
    precondition(store.workspace!.branch.ownTasks == a.ownTasks)
    let untouched = try store.query("repos")
    precondition(raw == untouched)
    store.select(original.id, b.id)
    precondition(store.change("move", ["id": inherited.id, "status": 2]))
    let own = store.workspace!.branch.ownTasks
    precondition(own == b.ownTasks && !own.contains { $0.id == inherited.id })
    struct Detail: Decodable {
      struct Timeline: Decodable {
        struct Track: Decodable { let id, name: String; let index, colorSlot: Int }
        let rows: [Track]
      }
      let timeline: Timeline
    }
    let overview = try store.read("lineDetail", as: Detail.self).timeline.rows
    let solo = try store.read("branchDetail", as: Detail.self).timeline.rows
    precondition(solo.count == 1 && solo[0].index == 0 && solo[0].id == b.id && solo[0].name == b.name)
    precondition(solo[0].colorSlot == original.colorSlot(b.id))
    precondition(solo[0].colorSlot == overview.first { $0.id == b.id }?.colorSlot)
    precondition(solo[0].colorSlot != original.colorSlot(a.id) && solo[0].colorSlot != 0)
    let detail = try store.query("branchDetail")
    precondition(own.allSatisfy { detail.contains($0.id) })
    precondition(!detail.contains(inherited.id) && !detail.contains(a.id))
    store.select(original.id)
    precondition(store.workspace!.branch.ownTasks == main.tasks)
    precondition(store.change("branch", ["name": "空支线"]))
    precondition(store.workspace!.branch.ownTasks.isEmpty)
    let empty = try store.read("branchDetail", as: Detail.self).timeline.rows
    precondition(empty.count == 1 && empty[0].index == 0)
    precondition(empty[0].id == store.workspace!.branch.id)
    precondition(!overview.contains { $0.colorSlot == empty[0].colorSlot })
    store.composerDeadline = Clock.date("2026-12-15", 1439)
    store.draft = main.tasks[0].title
    store.add()
    let added = store.workspace!.branch.ownTasks
    precondition(added.count == 1 && added[0].id != main.tasks[0].id)
    precondition(store.workspace!.space.tasks == main.tasks)
    print("Selected branch tasks, legacy copies, empty branches and independent additions passed")
  }

  @MainActor private static func checkMainOverview(root: URL, script: URL) throws {
    let dir = root.appendingPathComponent("main-overview")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: root.appendingPathComponent("workspace.json"),
      to: dir.appendingPathComponent("workspace.json"))
    let store = Store(root: dir, script: script)
    let w = store.workspace!
    let line = w.space
    let a = line.branches[1], b = line.branches[2]
    let task = a.ownTasks[0]
    let scope = w.taskScope
    precondition(scope.tasks.count == 12 && line.taskCount == 12)
    precondition(scope.origins.count == 4 && scope.origins[task.id] == a.name)
    precondition(scope.tasks == line.tasks + a.ownTasks + b.ownTasks)
    let graph = try store.query("lineDetail")
    precondition(scope.tasks.allSatisfy { graph.contains($0.id) })
    precondition(!graph.contains(w.repos[1].tasks[0].id))
    precondition(store.change("edit", ["id":task.id, "name":"从主线编辑", "day":"", "due":1439, "priority":0, "notes":""]))
    precondition(store.change("move", ["id":task.id, "status":1]))
    precondition(store.change("schedule", ["id":task.id, "day":"2026-12-16", "due":620]))
    let after = store.workspace!
    precondition(after.selection == w.selection && after.space.tasks == line.tasks)
    precondition(after.space.branches[2].tasks == b.tasks)
    let edited = after.space.branches[1].ownTasks.first { $0.id == task.id }!
    precondition(edited.title == "从主线编辑" && edited.status == 1 && edited.due == 620)
    precondition(store.change("remove", ["id":task.id], undo:"撤销"))
    precondition(store.workspace!.taskScope.tasks.count == 11 && store.workspace!.space.tasks == line.tasks)
    store.undo()
    store.select(line.id, a.id)
    precondition(store.workspace!.taskScope.tasks.count == 2)
    precondition(store.workspace!.taskScope.tasks.contains(edited))
    precondition(store.workspace!.taskScope.origins.isEmpty)
    store.select(line.id, b.id)
    precondition(store.workspace!.taskScope.tasks == b.ownTasks)
    store.select(line.id)
    precondition(store.workspace!.taskScope.tasks.count == 12)
    precondition(store.change("newLine", ["space":line.storyID, "name":"同一故事的独立主线"]))
    precondition(store.workspace!.taskScope.tasks.isEmpty)
    store.select(line.id)
    precondition(store.workspace!.taskScope.tasks.count == 12)
    print("Main line overview, origin routing, undo and sibling isolation passed")
  }

  @MainActor static func main() async throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1])
    let script = root.appendingPathComponent("Domain.js")
    let store = Store(root: root, script: script)
    guard let w = store.workspace else { throw Issue(store.error ?? "load failed") }
    let json = try store.query("repos")
    let pass = "备份测试密钥-e\u{301}-daypick"
    let reference = try Data(contentsOf: root.appendingPathComponent("reference.enc"))
    let clear = try Vault.open(reference, password: pass)
    precondition(json == clear)
    let native = try Vault.seal(json, password: pass)
    try native.write(to: root.appendingPathComponent("native.enc"))
    var tampered = native
    tampered[42] ^= 1
    precondition((try? Vault.open(tampered, password: pass)) == nil)
    precondition((try? Vault.open(native, password: "wrong-password-test")) == nil)
    precondition(w.branch.tasks.count == 8)
    try checkBranchDetails(root: root, script: script, original: w.space)
    try checkMainOverview(root: root, script: script)
    precondition(store.change("branch", ["name": "独立分支"]))
    store.draft = "准备评审 明天 11:30 P1 // 评审材料"
    store.add()
    let b = store.workspace!.branch
    let t = b.tasks[0]
    precondition(t.title == "准备评审" && t.due == 690 && t.priority == 0 && t.notes == "评审材料")
    precondition(store.change("move", ["id": t.id, "status": 1]))
    precondition(store.workspace!.branch.tasks.first { $0.id == t.id }!.status == 1)
    precondition(store.change("schedule", ["id": t.id, "day": "2026-12-20", "due": 600]))
    let graph = try store.query("timeline")
    precondition(graph.contains("2026-12-20"))
    store.closeBranch(false, true)
    precondition(store.workspace!.space.history[0].tasks!.allSatisfy { $0.status == 2 })
    precondition(store.workspace!.branch.tasks == w.branch.tasks)
    store.undo()
    precondition(store.workspace!.branch.id == b.id)
    precondition(store.change("merge", ["choices": [String: String]()]))
    let restored = Store(root: root, script: script)
    precondition(restored.workspace!.branch.tasks.count == 9)
    precondition(restored.workspace!.space.history.first?.id == b.id)
    let before = try Data(contentsOf: store.file)
    precondition(!store.change("replace", ["content": "[]", "sync": [:]]))
    let after = try Data(contentsOf: store.file)
    precondition(before == after)
    let initial = restored.workspace!.space
    let first = initial.tasks[0]
    let second = initial.tasks[1]
    let foreign = restored.workspace!.repos[1].tasks[0]
    precondition(!restored.change("branch", ["name": "无效", "parentTaskId": foreign.id]))
    precondition(restored.change("branch", ["name": "来源测试", "parentTaskId": first.id]))
    let linked = restored.workspace!.branch
    precondition(linked.tasks == initial.tasks)
    let groups = restored.workspace!.space.branchGroups
    precondition(groups[first.id]?.contains { $0.id == linked.id } == true)
    precondition(groups[second.id]?.contains { $0.id == linked.id } != true)
    precondition(restored.change("branch", ["name": "旧版分支"]))
    let legacy = restored.workspace!.branch
    precondition(restored.workspace!.space.branchGroups[nil]?.first?.id == legacy.id)
    func link(_ branch: String, _ task: Item) -> Bool {
      restored.change("linkBranch", ["repo": initial.id, "id": branch, "parentTaskId": task.id])
    }
    precondition(!link("main", first))
    precondition(!link(legacy.id, foreign))
    precondition(link(legacy.id, first))
    precondition(restored.workspace!.branch.tasks == legacy.tasks)
    let reload = Store(root: root, script: script)
    let children = reload.workspace!.space.branchGroups[first.id]!.map(\.id)
    precondition(children.contains(legacy.id) && children.contains(linked.id))
    reload.select(initial.id)
    precondition(reload.change("remove", ["id": first.id], undo: "移除来源"))
    precondition(reload.workspace!.space.branchGroups[nil]?.map(\.id) == children)
    reload.undo()
    precondition(reload.workspace!.space.branchGroups[first.id]?.map(\.id) == children)
    let origin = CGPoint(x: 30, y: 14)
    precondition(MenuAim.contains(CGPoint(x: 125, y: 71), from: origin, right: 174, height: 126))
    precondition(!MenuAim.contains(CGPoint(x: 36, y: 51), from: origin, right: 174, height: 126))
    precondition(!MenuAim.contains(CGPoint(x: 22, y: 12), from: origin, right: 174, height: 126))
    let storyID = reload.workspace!.space.storyID
    precondition(reload.change("newLine", ["space": storyID, "name": "第二条主线"]))
    precondition(reload.workspace!.lines.count == 2)
    precondition(reload.workspace!.stories.count == 2)
    precondition(reload.change("new", ["name": "主线独有", "priority": 1, "day": "2026-12-15", "due": 1439]))
    precondition(reload.change("branch", ["name": "并行支线"]))
    precondition(reload.workspace!.branch.tasks.isEmpty)
    precondition(reload.workspace!.space.tasks.count == 1)
    precondition(reload.change("deleteSpace", ["space": storyID], undo: "删除故事"))
    precondition(reload.workspace!.stories.count == 1)
    reload.undo()
    precondition(reload.workspace!.lines.count == 2)
    precondition(reload.workspace!.branch.name == "并行支线")
    let allStories = try reload.query("repos")
    let repo = try GitHubRepository("Example/Private")
    precondition(reload.setRepository((repo.ssh, true)))
    let linkedStore = Store(root: root, script: script)
    precondition(linkedStore.sync.repository == repo && linkedStore.sync.needsPull == true)
    let encrypted = try Vault.seal(linkedStore.query("repos"), password: pass)
    let opened = try Vault.open(encrypted, password: pass)
    let validated = try linkedStore.query("preview", ["content": opened])
    precondition(validated == allStories && !validated.contains(repo.ssh))
    let synced = SyncInfo(address: repo.ssh, head: "abc", hash: Vault.hash(allStories), time: 1234)
    precondition(linkedStore.change("sync", ["sync": synced.dictionary]))
    precondition(linkedStore.sync.needsPull == nil && linkedStore.sync.time == 1234)
    precondition(linkedStore.setRepository(nil))
    let offline = Store(root: root, script: script)
    let stillLocal = try offline.query("repos")
    precondition(offline.sync.dictionary.isEmpty && stillLocal == allStories)
    precondition(offline.setRepository((repo.https, false)))
    precondition(offline.sync.address == repo.https && offline.sync.head == nil && offline.sync.hash == nil)
    precondition(offline.sync.time == nil && offline.sync.needsPull == false)
    print("Full workspace encryption, repository settings, disconnect and reconnect passed")
    try testComposer(root: root, script: script)
    testBoardCreation(root: root, script: script)
    try testSidebarActions(root: root, script: script)
    testBoardInspector(root: root, script: script)
    testGraphInspector(root: root, script: script)
    try await testInspectorAutosave(root: root, script: script)
    testBoardReflow()
    print("Story navigation, parallel branches and menu aim passed")
    print("Task branch grouping, linking, persistence and orphan recovery passed")
    print("Native workspace, branch, task, persistence and vault checks passed")
  }

  private static func testBoardReflow() {
    func card(_ id: String, _ status: Int = 0) -> Item {
      Item(id: id, title: id, notes: "", day: "", due: 1439, priority: 1, status: status, rank: 0)
    }
    let source = [card("a"), card("b"), card("c"), card("d")]
    let target = [card("e", 1), card("f", 1)]
    let frames = ["a": 60, "b": 92, "c": 74, "d": 60, "e": 82, "f": 62].mapValues {
      CGRect(x: 0, y: 0, width: 200, height: $0)
    }
    func preview(_ destination: Int?, before: String?, in column: Int = 0) -> BoardReflow {
      let drag = CardDrag(task: source[1], translation: .zero, column: destination, before: before)
      return BoardReflow(
        column == 0 ? source : column == 1 ? target : [], status: column, drag: drag, frames: frames)
    }
    let step = 92 + BoardReflow.spacing
    let unchanged = preview(0, before: "c")
    precondition(unchanged.shifts.isEmpty && unchanged.slotY == 60 + BoardReflow.spacing)
    let above = preview(0, before: "a")
    precondition(above.shifts == ["a": step] && above.slotY == 0)
    let below = preview(0, before: "d")
    precondition(below.shifts == ["c": -step] && below.slotY == 134 + 2 * BoardReflow.spacing)
    let last = preview(0, before: nil)
    precondition(last.shifts == ["c": -step, "d": -step] && last.extraHeight == 0)
    precondition(last.slotY == 194 + 3 * BoardReflow.spacing)
    let leaving = preview(1, before: "f")
    precondition(leaving.shifts == last.shifts && leaving.slotY == nil)
    let receiving = preview(1, before: "f", in: 1)
    precondition(receiving.shifts == ["f": step] && receiving.slotY == 82 + BoardReflow.spacing)
    precondition(receiving.height == 92 && receiving.extraHeight == step)
    let empty = preview(2, before: nil, in: 2)
    precondition(empty.slotY == 0 && empty.extraHeight == 92 && empty.shifts.isEmpty)
    let cancelled = preview(nil, before: nil)
    precondition(cancelled.slotY == nil && cancelled.extraHeight == 0 && cancelled.shifts.isEmpty)
    print("Board drag spacing, variable heights, ordering, empty columns and cancellation passed")
  }

  @MainActor private static func testBoardCreation(root: URL, script: URL) {
    let folder = root.appendingPathComponent("board-creation")
    let store = Store(root: folder, script: script)
    precondition(store.change("branch", ["name": "列内添加"]))
    let target = store.workspace!.selection
    for column in [1, 1, 2, 0] {
      let previous = store.workspace!.branch.ownTasks
      store.draft = "第\(previous.count)张 明天 15:00 P1"
      store.add(in: column)
      let tasks = store.workspace!.branch.ownTasks
      precondition(tasks.count == previous.count + 1 && store.workspace!.selection == target)
      let card = tasks[0]
      precondition(card.status == column && card.priority == 0 && card.due == 900)
      precondition(previous.allSatisfy { $0.status != column || $0.rank > card.rank })
      precondition(!store.hasTaskDraft && store.error == nil)
    }
    let restored = Store(root: folder, script: script)
    precondition(restored.workspace!.branch.ownTasks.map(\.status) == [0, 2, 1, 1])
    precondition(priorityOrder.map { priorities[$0] } == ["低", "中", "高"])
    for (label, expected) in [("低", 2), ("中", 1), ("高", 0)] {
      restored.draft = "审核材料 明天 10:00 " + label + " // 校对"
      precondition(restored.draftPriority == expected)
      restored.add()
      let created = restored.workspace!.branch.ownTasks[0]
      precondition(created.title == "审核材料" && created.notes == "校对")
      precondition(created.priority == expected && created.due == 600 && restored.priority == 1)
    }
    restored.draft = "发布 明天 高"
    restored.draftPriority = 2
    restored.add()
    let saved = Store(root: folder, script: script).workspace!.branch.ownTasks
    precondition(saved.prefix(4).map(\.priority) == [2, 0, 1, 2] && saved[0].title == "发布")
    print("Board column creation, repeated entry and persistence passed")
  }

  @MainActor static func testBoardInspector(root: URL, script: URL) {
    let store = Store(root: root.appendingPathComponent("inspector"), script: script)
    let line = store.workspace!.space
    precondition(store.change("branch", ["name": "详情归属"]))
    let owner = store.workspace!.selection
    precondition(store.workspace!.taskScope.boardItem(nil, filter: -1) == nil)
    store.draft = "编辑测试"
    store.composerDeadline = Clock.date("2026-12-15", 1439)
    store.add()
    let task = store.workspace!.branch.ownTasks[0]
    store.select(line.id)
    let scope = store.workspace!.taskScope
    precondition(scope.owners[task.id] == owner)
    precondition(scope.boardItem(task.id, filter: -1) == task)
    precondition(scope.boardItem(task.id, filter: (task.priority + 1) % 3)?.id != task.id)
    let first = scope.tasks.min { ($0.status, $0.rank) < ($1.status, $1.rank) }
    precondition(scope.boardItem("removed", filter: -1) == first)
    var edited = task
    edited.title = "  更新卡片  "
    edited.notes = "详情备注"
    edited.deadline = Clock.date("2027-12-15", 680)
    edited.selectedTags = [TaskTag(name: "评审", color: "red")]
    edited.priority = 0
    let draft = TaskDraft(original: task, item: edited)
    precondition(!draft.matches(edited))
    precondition(store.change("move", ["id": task.id, "status": 1]))
    let moved = store.workspace!.taskScope.boardItem(task.id, filter: -1)!
    precondition(draft.matches(moved) && store.saveTask(draft.item))
    precondition(store.workspace!.selection.repoId == line.id && store.workspace!.space.tasks == line.tasks)
    store.select(owner.repoId, owner.branchId)
    let saved = store.workspace!.branch.ownTasks[0]
    precondition(saved.title == "更新卡片" && saved.notes == edited.notes && saved.status == 1)
    precondition(saved.priority == 0 && saved.tags == edited.tags && saved.deadline == edited.deadline)
    precondition(!draft.matches(saved) && store.workspace!.taskScope.owners[task.id] == owner)
    edited.deadline = nil
    edited.selectedTags = []
    precondition(edited.day.isEmpty && edited.due == 1439 && edited.tags == nil)
    edited.title = "  "
    precondition(!store.saveTask(edited))
    print("Board inspector selection, branch ownership, draft conflict and saving after drag passed")
  }

  @MainActor static func testGraphInspector(root: URL, script: URL) {
    let store = Store(root: root.appendingPathComponent("graph-inspector"), script: script)
    let main = store.workspace!.selection
    precondition(store.change("branch", ["name": "详情支线"]))
    let owner = store.workspace!.selection
    store.draft = "支线任务"
    store.composerDeadline = Clock.date("2026-12-15", 1439)
    store.add()
    let task = store.workspace!.branch.ownTasks[0]
    store.select(main.repoId)
    store.filter = (task.priority + 1) % 3
    let scope = store.workspace!.taskScope
    precondition(scope.inspectorItem(task.id, page: .board, filter: store.filter)?.id != task.id)
    store.page = .graph
    precondition(store.page.supportsInspector)
    precondition(scope.inspectorItem(task.id, page: store.page, filter: store.filter) == task)
    store.editInspector(task.id, owner: scope.owners[task.id]!, \.title, to: "图中修改")
    store.page = .board
    precondition(store.workspace!.selection == main)
    precondition(!store.workspace!.space.tasks.contains { $0.id == task.id })
    store.select(owner.repoId, owner.branchId)
    precondition(store.workspace!.branch.ownTasks.first?.title == "图中修改")
    print("Graph inspector ignores board filters and saves to the originating branch on navigation")
  }

  @MainActor static func testInspectorAutosave(root: URL, script: URL) async throws {
    struct Event: Decodable {
      let task: Item?
      let author: ChangeAuthor?
    }
    let directory = root.appendingPathComponent("autosave")
    let store = Store(root: directory, script: script)
    try store.setLocalName("编辑者")
    let line = store.workspace!.space
    let main = store.workspace!.selection
    let other = line.tasks[0]
    precondition(store.change("branch", ["name": "自动保存测试"]))
    let owner = store.workspace!.selection
    store.draft = "原任务 明天"
    store.add()
    let task = store.workspace!.branch.ownTasks[0]
    store.select(line.id)
    func current() -> Item { store.workspace!.taskScope.tasks.first { $0.id == task.id }! }
    func history() throws -> [Event] { try store.read("history", as: [Event].self) }
    let before = try history().count
    for title in ["新", "新的", "新的 名称  "] {
      store.editInspector(task.id, owner: owner, \.title, to: title)
    }
    precondition(store.inspectorItem(task, owner: owner).title == "新的 名称")
    precondition(store.inspectorItem(other, owner: main) == other)
    let during = try history().count
    precondition(during == before)
    try await Task.sleep(for: .milliseconds(650))
    let changes = try history()
    precondition(current().title == "新的 名称" && changes.count == before + 1)
    precondition(changes.first?.task == current() && changes.first?.author?.localName == "编辑者")
    let saved = Store(root: directory, script: script)
    precondition(saved.workspace?.taskScope.tasks.first { $0.id == task.id } == current())
    store.editInspector(task.id, owner: owner, \.title, to: "    ")
    store.editInspector(task.id, owner: owner, \.title, to: current().title)
    precondition(store.flushInspector())
    let noOp = try history().count
    precondition(noOp == changes.count)
    store.editInspector(task.id, owner: owner, \.notes, to: "保存备注")
    store.editInspector(task.id, owner: owner, \.priority, to: 0)
    let tags = [TaskTag(name: "核对", color: "green")]
    let date = Clock.date("2027-02-17", 680)
    store.editInspector(task.id, owner: owner, \.selectedTags, to: tags)
    store.editInspector(task.id, owner: owner, \.deadline, to: date)
    precondition(current().notes == "保存备注" && current().priority == 0)
    precondition(current().selectedTags == tags && current().deadline == date)
    store.editInspector(task.id, owner: owner, \.deadline, to: nil)
    store.editInspector(task.id, owner: owner, \.selectedTags, to: [])
    precondition(current().deadline == nil && current().tags == nil)
    store.editInspector(task.id, owner: owner, \.title, to: "拖动前的名称")
    precondition(store.change("move", ["id": task.id, "status": 1]))
    precondition(current().status == 1 && current().title == "拖动前的名称")
    store.editInspector(task.id, owner: owner, \.notes, to: "切换前的备注")
    store.editInspector(other.id, owner: main, \.notes, to: "另一张卡片")
    precondition(current().notes == "切换前的备注")
    store.page = .graph
    precondition(store.workspace!.space.tasks[0].notes == "另一张卡片")
    store.page = .board
    store.editInspector(task.id, owner: owner, \.notes, to: "切换支线前")
    store.select(owner.repoId, owner.branchId)
    precondition(store.workspace!.branch.ownTasks[0].notes == "切换支线前")
    store.editInspector(task.id, owner: main, \.title, to: "错误归属")
    store.editInspector(task.id, owner: owner, \.notes, to: "")
    store.panel = .backup
    precondition(current().notes.isEmpty && current().title == "拖动前的名称")
    store.panel = nil
    store.editInspector(task.id, owner: owner, \.notes, to: "删除前")
    precondition(store.change("remove", ["id": task.id], undo: "已删除"))
    store.undo()
    precondition(current().notes == "删除前" && store.error == nil)
    let final = try store.query("repos")
    try await Task.sleep(for: .milliseconds(500))
    let restored = try Store(root: directory, script: script).query("repos")
    precondition(final == restored)
    print("Inspector live preview, batched history, immediate fields, navigation and undo passed")
  }

  @MainActor static func testSidebarActions(root: URL, script: URL) throws {
    let store = Store(root: root.appendingPathComponent("sidebar"), script: script)
    let first = store.workspace!.space
    precondition(store.change("branch", ["name": "正在浏览"]))
    let selected = store.workspace!.selection
    precondition(store.change("newLine", ["space": first.storyID, "name": "第二主线"]))
    precondition(store.change("branch", ["name": "菜单目标"]))
    let target = store.workspace!.selection
    store.select(first.id, selected.branchId)
    store.filter = 2
    store.draft = "尚未提交"
    store.taskTarget = target
    store.closeBranch(true, false, target: target)
    precondition(store.workspace!.selection == selected && store.filter == 2)
    precondition(store.workspace!.lines.last!.history.first?.id == target.branchId)
    precondition(store.taskTarget == nil && store.draft == "尚未提交")
    store.undo()
    store.taskTarget = target
    precondition(store.change("moveBranch", [
      "repo": target.repoId, "id": target.branchId, "target": first.id,
    ]))
    precondition(store.workspace!.selection == selected && store.filter == 2)
    precondition(store.taskTarget == Selection(repoId: first.id, branchId: target.branchId))
  }

  @MainActor static func testComposer(root: URL, script: URL) throws {
    let folder = root.appendingPathComponent("composer")
    let store = Store(root: folder, script: script)
    let first = store.workspace!.space
    let foreign = store.workspace!.repos[1]
    precondition(store.change("newLine", ["space": first.storyID, "name": "主线二"]))
    let second = store.workspace!.space
    precondition(store.change("branch", ["name": "仅测试新增"]))
    let branch = store.workspace!.branch
    precondition(branch.tasks.isEmpty && second.tasks.isEmpty)
    store.select(first.id)
    let tags = [TaskTag(name: "设计", color: "red"), TaskTag(name: "评审", color: "blue")]
    let title = "检查交付"
    store.draft = title
    store.tags = tags
    store.priority = 2
    store.composerDeadline = Clock.date("2028-02-29", 1439)
    let before = try Data(contentsOf: store.file)
    store.taskTarget = Selection(repoId: second.id, branchId: branch.id)
    store.composerDeadline = nil
    store.add()
    let afterRejected = try Data(contentsOf: store.file)
    precondition(afterRejected == before && store.error?.contains("截止时间") == true)
    precondition(store.draft == title && store.tags == tags && store.priority == 2)
    precondition(store.taskTarget == Selection(repoId: second.id, branchId: branch.id))
    store.error = nil
    store.composerDeadline = Clock.date("2028-02-29", 1439)
    for bad in [
      nil, Selection(repoId: first.id, branchId: branch.id),
      Selection(repoId: second.id, branchId: "missing"),
      Selection(repoId: foreign.id, branchId: "main"),
    ] {
      store.taskTarget = bad
      store.add()
      let data = try Data(contentsOf: store.file)
      precondition(store.error != nil && data == before)
      precondition(store.draft == title && store.tags == tags && store.priority == 2)
      store.error = nil
    }
    store.taskTarget = Selection(repoId: second.id, branchId: branch.id)
    precondition(store.workspace!.space.id == first.id)
    store.add()
    let added = store.workspace!.branch.tasks[0]
    precondition(store.workspace!.branch.id == branch.id && added.title == title)
    precondition(
      store.workspace!.space.id == second.id && added.tags == tags && added.priority == 2)
    precondition(added.day == "2028-02-29" && added.due == 1439 && added.status == 0)
    precondition(store.workspace!.space.tasks == second.tasks)
    precondition(store.workspace!.lines[0].tasks == first.tasks)
    precondition(store.tags.isEmpty && store.priority == 1 && store.deadline == nil)
    precondition(store.taskTarget == Selection(repoId: second.id, branchId: branch.id))
    let saved = Store(root: folder, script: script)
    precondition(saved.workspace!.branch.tasks[0] == added && saved.taskTarget == store.taskTarget)
    precondition(saved.workspace!.tagOptions == tags)
    precondition(
      saved.change(
        "edit",
        [
          "id": added.id, "name": added.title, "notes": "已确认", "day": "", "due": 1439,
          "priority": 0, "tags": [tags[1].fields],
        ]))
    let edited = saved.workspace!.branch.tasks[0]
    precondition(edited.priority == 0 && edited.tags == [tags[1]] && edited.day.isEmpty)
    saved.taskTarget = Selection(repoId: first.id, branchId: "main")
    saved.page = .calendar
    saved.day = Clock.date("2027-01-31")
    precondition(saved.composerDeadline == Clock.date("2027-01-31", 1439))
    saved.composerDeadline = nil
    saved.draft = "留在主线 P1"
    precondition(saved.draftPriority == 0)
    let beforeClear = try saved.query("repos")
    saved.add()
    let afterClear = try saved.query("repos")
    precondition(saved.error?.contains("截止时间") == true && beforeClear == afterClear)
    precondition(saved.draft == "留在主线 P1" && saved.composerDeadline == nil)
    saved.error = nil
    saved.composerDeadline = Clock.date("2027-01-31", 0)
    saved.add()
    var calendarTask = saved.workspace!.space.tasks[0]
    precondition(calendarTask.day == "2027-01-31" && calendarTask.due == 0)
    // Clearing stays available when editing an existing task.
    calendarTask.deadline = nil
    precondition(saved.saveTask(calendarTask))
    let task = saved.workspace!.space.tasks[0]
    precondition(task.title == "留在主线" && task.day.isEmpty && task.priority == 0)
    precondition(saved.workspace!.branch.id == "main" && saved.workspace!.space.id == first.id)
    precondition(saved.workspace!.lines[1].branches[1].tasks == [edited])
    saved.select(second.id, branch.id)
    precondition(saved.change("merge", ["choices": [String: String]()]))
    precondition(saved.workspace!.space.tasks == [edited])
    precondition(saved.workspace!.lines[0].tasks == [task] + first.tasks)
    let json = try saved.query("repos")
    let pass = "roundtrip-composer"
    let clear = try Vault.open(Vault.seal(json, password: pass), password: pass)
    let preview = try saved.query("preview", ["content": clear])
    precondition(json == preview)
    let restored = Store(root: folder, script: script)
    precondition(restored.taskTarget == nil)
    restored.select(foreign.id)
    precondition(restored.taskTarget == Selection(repoId: foreign.id, branchId: "main"))
    precondition(restored.workspace!.tagOptions.isEmpty)
    restored.select(first.id)
    precondition(restored.taskTarget == nil)
    restored.taskTarget = Selection(repoId: first.id, branchId: "main")
    restored.draft = "准备材料 2027-01-12 11:30 P1 // 评审"
    precondition(restored.composerDeadline == Clock.date("2027-01-12", 690))
    precondition(restored.draftPriority == 0)
    restored.draftPriority = 2
    precondition(restored.composerDeadline == Clock.date("2027-01-12", 690))
    restored.composerDeadline = nil
    let original = try restored.query("repos")
    restored.add()
    let rejected = try restored.query("repos")
    precondition(rejected == original && restored.error?.contains("截止时间") == true)
    precondition(restored.composerDeadline == nil && restored.draftPriority == 2)
    precondition(restored.draft == "准备材料 // 评审")
    restored.error = nil
    restored.composerDeadline = Clock.date("2027-01-13", 700)
    restored.add()
    var scheduled = restored.workspace!.branch.tasks[0]
    precondition(scheduled.day == "2027-01-13" && scheduled.due == 700)
    scheduled.deadline = nil
    precondition(restored.saveTask(scheduled))
    let manual = restored.workspace!.branch.tasks[0]
    precondition(manual.title == "准备材料" && manual.notes == "评审")
    precondition(manual.day.isEmpty && manual.priority == 2 && restored.draftPriority == nil)
    precondition(restored.workspace!.space.boardColumns == BoardColumn.defaults)
    precondition(restored.change("saveColumn", ["name": "复查", "icon": "eye"]))
    let review = restored.workspace!.space.boardColumns.last!
    restored.draft = "复查交付"
    restored.composerDeadline = Clock.date("2027-01-20", 540)
    restored.add(in: review.id)
    precondition(restored.workspace!.branch.tasks.first?.status == review.id)
    precondition(restored.change("saveColumn", ["id": review.id, "name": "检查", "icon": "flag"]))
    let reopened = Store(root: folder, script: script)
    let savedColumn = reopened.workspace!.space.boardColumns.last!
    precondition(savedColumn.id == review.id && savedColumn.name == "检查" && savedColumn.icon == "flag")
    precondition(reopened.workspace!.branch.tasks.first?.status == review.id)
    print("Native column placement, editing and persistence passed")
    print(
      "Composer routing, tags, priority, date clearing, persistence and encrypted round trip passed"
    )
  }
}
