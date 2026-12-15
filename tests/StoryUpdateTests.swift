import Foundation

extension RepositorySyncTests {
  static func checkStoryUpdates(_ root: URL) async throws {
    let address = "git@github.com:Example/Separate.git", pass = UUID().uuidString
    let remote = root.appendingPathComponent("stories.git")
    let keys = RepositoryKeys()
    func client(_ name: String) -> Store {
      let service = SyncService(secrets: keys) { dir, input in
        precondition(input == address)
        return try GitStore(folder: dir.appendingPathComponent("objects.git"), remote: remote.path)
      }
      return Store(root: root.appendingPathComponent("separate-" + name), syncService: service)
    }
    func add(_ store: Store, _ name: String) -> String {
      precondition(store.change("project", ["name": name]))
      return store.workspace!.space.storyID
    }
    func task(_ store: Store, _ title: String) {
      precondition(store.change("new", ["name": title, "day": "2026-12-20", "due": 900]))
    }
    func catalog(_ store: Store) throws -> RepositoryCatalog {
      try store.syncService.catalog(root: store.root, address: address, password: pass)
    }
    // Check the actual Git object cache. Merely hiding the story from the UI is insufficient.
    func has(_ store: Store, _ revision: String) throws -> Bool {
      let git = try store.syncService.open(store.root, address)
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      process.arguments = ["--git-dir=" + git.folder.path, "cat-file", "-e", revision + "^{commit}"]
      process.standardError = FileHandle.nullDevice
      try process.run()
      process.waitUntilExit()
      return process.terminationStatus == 0
    }
    let host = client("host")
    let c = add(host, "Story-C")
    task(host, "C must stay remote")
    try await host.updateStories(SyncInfo(address: address), adding: [c], password: pass, expected: "")
    let first = try catalog(host)
    let c1 = first.directory.stories.first!.revision
    let user = client("user")
    let a = add(user, "Story-A"), b = add(user, "Story-B")
    let personal = add(user, "never linked")
    let view = try catalog(user)
    precondition(view.directory.stories.map(\.id) == [c])
    try await user.updateStories(SyncInfo(address: address), adding: [a, b], password: pass, expected: view.head)
    let after = try catalog(user)
    let fetchedC = try has(user, c1)
    precondition(!fetchedC && Set(user.sync.storyIDs!) == [a,b] && !user.hasLocalChanges)
    precondition(user.workspace!.space.storyID == personal && !user.workspace!.sharingCurrentStory)
    precondition(!user.workspace!.stories.contains { $0.id == c })
    precondition(after.directory.stories.first(where: { $0.id == c })?.revision == c1)
    precondition(Set(after.directory.stories.map(\.id)) == [a,b,c])
    let b1 = after.directory.stories.first { $0.id == b }!.revision

    let guest = client("guest")
    try await guest.updateStories(SyncInfo(address: address), joining: [a], password: pass, expected: after.head)
    let onlyB = client("only-b")
    try await onlyB.updateStories(SyncInfo(address: address), joining: [b], password: pass)
    task(onlyB, "unrelated B")
    try await onlyB.updateStories(onlyB.sync)
    let interim = try catalog(onlyB)
    let unrelatedB = interim.directory.stories.first { $0.id == b }!.revision
    await guest.checkForUpdates()
    let downloadedB = try has(guest, unrelatedB)
    precondition(!downloadedB && guest.checkError == nil && !guest.hasAvatarNotification)
    precondition(guest.sync.head == after.head && guest.sync.incomingHead == nil)
    let recheck = client("guest")
    await recheck.checkForUpdates()
    precondition(!recheck.hasSyncUpdate && recheck.sync.head == after.head)
    let loadedB = try has(guest, b1), loadedC = try has(guest, c1)
    precondition(!loadedB && !loadedC && guest.workspace!.stories.map(\.id) == [a])
    task(guest, "concurrent guest A")
    user.select(a)
    task(user, "concurrent user A")
    user.select(b)
    task(user, "B revision two")
    let updated = await user.synchronizeAll(.update)
    precondition(updated.count == 1 && !updated[0].failed && !user.hasLocalChanges)
    await guest.checkForUpdates()
    precondition(guest.hasAvatarNotification && guest.sync.incomingStoryIDs == [a])
    let unread = client("guest")
    precondition(unread.hasSyncUpdate && unread.hasLocalChanges)
    let cachedA = try has(guest, catalog(user).directory.stories.first { $0.id == a }!.revision)
    precondition(!cachedA)
    let hostUpdate = await host.synchronizeAll(.update)
    precondition(!hostUpdate[0].failed && host.sync.storyIDs == [c])
    task(host, "C revision two")
    try await host.updateStories(host.sync)
    let changed = try catalog(host)
    let b2 = changed.directory.stories.first { $0.id == b }!.revision
    let c2 = changed.directory.stories.first { $0.id == c }!.revision
    precondition(b2 != b1 && c2 != c1)
    await guest.checkForUpdates()
    precondition(guest.hasSyncUpdate && guest.sync.incomingStoryIDs == [a])
    let merged = await guest.synchronizeAll(.update)
    precondition(merged.count == 1 && !merged[0].failed && !guest.hasLocalChanges && !guest.hasSyncUpdate)
    let guestData = try guest.query("repos")
    precondition(guestData.contains("concurrent user A") && guestData.contains("concurrent guest A"))
    let seenB = try has(guest, b2), seenC = try has(guest, c2)
    precondition(!seenB && !seenC && !guestData.contains("revision two"))
    let result = try catalog(guest)
    precondition(result.directory.stories.first { $0.id == b }?.revision == b2)
    precondition(result.directory.stories.first { $0.id == c }?.revision == c2)
    let full = try host.syncService.load(root: host.root, address: address, password: pass)
    precondition(full.content.contains("concurrent guest A") && full.content.contains("concurrent user A"))
    precondition(full.content.contains("B revision two") && full.content.contains("C revision two"))
    precondition(!full.content.contains("never linked"))
    let noChange = try await guest.updateStories(guest.sync)
    let same = try catalog(guest)
    precondition(!noChange && result.head == same.head)

    let all = client("all")
    try await all.updateStories(SyncInfo(address: address), joining: [a,b,c], password: pass)
    task(host, "unread C")
    try await host.updateStories(host.sync)
    await all.checkForUpdates()
    precondition(all.hasSyncUpdate && all.sync.incomingStoryIDs == [c])
    try await all.leaveStory(b)
    precondition(all.hasAvatarNotification)
    try await all.leaveStory(c)
    precondition(!all.hasAvatarNotification)
    let back = client("all")
    precondition(back.sync.storyIDs == [a] && !back.hasLocalChanges)
    task(back, "only A remains")
    task(host, "C revision three")
    try await host.updateStories(host.sync)
    let changedC = try catalog(host).directory.stories.first { $0.id == c }!.revision
    await back.checkForUpdates()
    precondition(!back.hasAvatarNotification && back.checkError == nil && back.hasLocalChanges)
    try await back.updateStories(back.sync)
    let hidden = try has(back, changedC)
    precondition(!hidden && back.workspace!.stories.map(\.id) == [a] && !back.hasLocalChanges)
    try await back.leaveStory(a)
    let local = add(back, "Story-D")
    try await back.updateStories(back.sync, adding: [local])
    precondition(back.sync.storyIDs == [local] && !back.sync.paused)
    let latest = try catalog(back)
    precondition(Set(latest.directory.stories.map(\.id)) == [a,b,c,local])
    let oldClient = client("old-format")
    let original = try host.syncService.open(host.root, address)
    let raw = try host.query("shared")
    let legacy = try original.push(Vault.seal(raw, password: pass), base: try original.readSnapshot()["head"]!)
    let localE = add(oldClient, "Story-E")
    do {
      try await oldClient.updateStories(SyncInfo(address: address), adding: [localE], password: pass, expected: legacy)
      fatalError("Converted legacy data without notifying the user")
    } catch is LegacyConversion {}
    let untouched = try original.remoteHead()
    precondition(untouched == legacy && oldClient.connections.isEmpty)
    try await oldClient.updateStories(SyncInfo(address: address), adding: [localE], password: pass,
      expected: legacy, allowConversion: true)
    let migrated = try catalog(oldClient)
    precondition(!migrated.isLegacy && oldClient.sync.storyIDs == [localE])
    let restored = try migrated.content([c], git: original, password: pass)
    precondition(restored.json == raw)
    print("Story notifications ignore unrelated revisions, retain unread edits and follow exits across restarts")
    print("Selective Git transfers, local association, single-action merge, leave, rejoin and legacy migration passed")
  }
}
