import Foundation

final class RepositoryKeys: SyncSecrets, @unchecked Sendable {
  private let lock = NSLock()
  private var credentials = [String: String]()
  func read(_ address: String) -> String? { lock.withLock { credentials[address] } }
  func write(_ password: String, for address: String) { lock.withLock { credentials[address] = password } }
  func remove(_ address: String) { lock.withLock { credentials[address] = nil } }
}

extension RepositorySyncTests {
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
    let a = device("host-A"), b = device("host-B")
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
    task(guest, "local-B")
    precondition(!guest.change("renameSpace", ["space": id, "name": "forbidden"]))
    guest.error = nil
    guest.select(id)
    precondition(guest.draft == "unsaved-A")
    precondition(guest.change("project", ["name": "Strictly local"]))
    task(guest, "personal task")
    let privateSelection = guest.workspace!.selection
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
