import Foundation

// daypick-sync points to a small encrypted directory. Each entry addresses one
// immutable, depth-one Git snapshot. No story names or IDs appear in Git metadata.
struct StoryDirectory: Codable {
  struct Item: Codable, Identifiable {
    let id, name, revision: String
    let lines: [String]
  }
  let format: Int
  var stories: [Item]
  var order: [String]
  // Optional for pre-signature format 2 directories. Never used as authentication.
  var signatures: [String: String]?

  var displayNames: [String: String] {
    (signatures ?? [:]).filter { key, value in
      guard let id = Int64(key), id > 0, String(id) == key else { return false }
      return RepositorySignature.valid(value)
    }
  }

  func validate() throws {
    let ids = Set(stories.map(\.id)), lines = stories.flatMap(\.lines)
    guard format == 2, !stories.isEmpty, ids.count == stories.count,
      Set(lines).count == lines.count, order.count == lines.count, Set(lines) == Set(order),
      stories.allSatisfy({ item in !item.id.isEmpty && !item.name.isEmpty && !item.lines.isEmpty &&
        GitStore.validObject(item.revision) &&
        item.lines.allSatisfy { !$0.isEmpty && (!ids.contains($0) || $0 == item.id) } })
    else { throw OrderedJSON.invalid }
  }
}

enum StoryAssociationChoice: Equatable {
  case publishNew, existing(String)
}

struct RepositoryCatalog {
  typealias Value = OrderedJSON
  let head: String
  let directory: StoryDirectory
  private let legacy: [Value]?
  var isLegacy: Bool { legacy != nil }

  func joinableStories(for info: SyncInfo) -> [StoryDirectory.Item] {
    let active = info.remoteStoryIDs
    return directory.stories.filter { !active.contains($0.id) }
  }

  func canJoin(_ ids: Set<String>, in info: SyncInfo) -> Bool {
    !ids.isEmpty && ids.isSubset(of: joinableStories(for: info).map(\.id))
  }

  func validateAssociation(_ choice: StoryAssociationChoice, story: String) throws {
    let hasStory = directory.stories.contains { $0.id == story }
    switch choice {
    case .publishNew:
      guard !hasStory else { throw Issue(L("This repository already contains a story with this ID. Publishing another copy would be unsafe.")) }
    case .existing(let id):
      guard id == story else { throw Issue(L("The story IDs differ, so these stories cannot safely be linked.")) }
      guard hasStory else { throw Issue(L("The story has changed. Select it again.")) }
    }
  }

  init(git: GitStore, head: String, password: String) throws {
    self.head = head
    if head.isEmpty {
      directory = StoryDirectory(format: 2, stories: [], order: [])
      legacy = nil
      return
    }
    let clear = try Vault.open(git.baseSnapshot(head), password: password)
    if clear.first == "[" {
      let lines = try WorkspaceValidation.validate(Value(clear))
      legacy = lines
      let groups = Dictionary(grouping: lines, by: \.storyID)
      var seen = Set<String>()
      let items = lines.compactMap { line -> StoryDirectory.Item? in
        guard seen.insert(line.storyID).inserted else { return nil }
        return .init(id: line.storyID, name: line["name"].text!, revision: head,
          lines: groups[line.storyID]!.map(\.id))
      }
      directory = StoryDirectory(format: 2, stories: items, order: lines.map(\.id))
    } else {
      legacy = nil
      directory = try JSONDecoder().decode(StoryDirectory.self, from: Data(clear.utf8))
    }
    try directory.validate()
  }

  // Only requested revisions are fetched. The directory also authenticates
  // their membership, so an invalid record cannot import an unrelated story.
  func content(_ ids: Set<String>?, git: GitStore, password: String) throws -> Value {
    if let legacy { return .array(legacy.filter { ids?.contains($0.storyID) ?? true }) }
    var rows = [String: Value]()
    for item in directory.stories where ids?.contains(item.id) ?? true {
      let clear = try Vault.open(git.baseSnapshot(item.revision), password: password)
      let lines = try WorkspaceValidation.validate(Value(clear))
      guard lines.map(\.id) == item.lines,
        lines.allSatisfy({ $0.storyID == item.id && $0["name"].text == item.name })
      else { throw Value.invalid }
      for line in lines { rows[line.id] = line }
    }
    return .array(directory.order.compactMap { rows[$0] })
  }

  func matchingContent(_ id: String, local: [Value], git: GitStore, password: String) throws -> Value? {
    let remote = try content([id], git: git, password: password)
    guard !local.isEmpty, Value.array(local).json == remote.json else { return nil }
    return remote
  }

  // Keep other stories' revisions unchanged. A legacy file is split once,
  // on the first actual write. No intermediate version is pushed separately.
  func stage(_ rows: [Value], changing changed: Set<String>, git: GitStore, password: String,
    signature: RepositorySignature?)
    throws -> (String, StoryDirectory)
  {
    var names = directory.signatures ?? [:]
    if let signature { names[String(signature.id)] = signature.name }
    guard !changed.isEmpty || names != (directory.signatures ?? [:]) else { return (head, directory) }
    var parent = head
    let groups = Dictionary(grouping: rows, by: \.storyID)
    let previous = Dictionary(uniqueKeysWithValues: directory.stories.map { ($0.id, $0) })
    var items = [StoryDirectory.Item]()
    var ids = directory.stories.map(\.id)
    for line in rows where !ids.contains(line.storyID) { ids.append(line.storyID) }
    for id in ids {
      if !changed.contains(id), let old = previous[id], legacy == nil {
        items.append(old)
        continue
      }
      let lines = changed.contains(id) ? groups[id] : legacy?.filter { $0.storyID == id }
      guard let lines, !lines.isEmpty else { continue }
      let sealed = try Vault.seal(Value.array(lines).json, password: password)
      parent = try git.encryptedCommit(sealed, parent: parent)
      items.append(.init(id: id, name: lines[0]["name"].text!, revision: parent, lines: lines.map(\.id)))
    }
    let original = Set(directory.order)
    let lines = items.flatMap(\.lines), remaining = Set(lines)
    let order = directory.order.filter { remaining.contains($0) } + lines.filter { !original.contains($0) }
    let index = StoryDirectory(format: 2, stories: items, order: order, signatures: names.isEmpty ? nil : names)
    try index.validate()
    let data = try Vault.seal(Value(encoding: index).json, password: password)
    return (try git.encryptedCommit(data, parent: parent), index)
  }
}

struct LegacyConversion: LocalizedError {
  var errorDescription: String? { L("The first write converts the older snapshot to individually encrypted stories. All collaborators will need the updated app.") }
}

struct StoryUpdate {
  let parent, head, content: String
  let excluded: [String]
  let present: Set<String>
  let changed: Bool
  let bases: [String: StoryBase]?
  let unread: [String]
  let signatures: [String: String]
  var publishing: Bool { parent != head }
}

extension SyncInfo {
  func hasEdits(_ local: String) throws -> Bool {
    guard let storyBases else { return (visibleHash ?? hash) != Vault.hash(local) }
    let groups = Dictionary(grouping: try OrderedJSON(local).rows, by: \.storyID)
    return remoteStoryIDs.contains { storyBases[$0]?.hash != Vault.hash(OrderedJSON.array(groups[$0] ?? []).json) }
  }
}

extension SyncService {
  // Read only the requested merge bases. A sibling may still be at an older
  // directory head even after this device published the current one.
  func appliedRows(_ bases: [String: StoryBase], ids: Set<String>, git: GitStore, password: String) throws -> [OrderedJSON] {
    guard ids.isSubset(of: bases.keys) else { throw OrderedJSON.invalid }
    var result = [OrderedJSON]()
    for (head, members) in Dictionary(grouping: ids, by: { bases[$0]!.head }) {
      let catalog = try RepositoryCatalog(git: git, head: head, password: password)
      let rows = try catalog.content(Set(members), git: git, password: password).rows
      let groups = Dictionary(grouping: rows, by: \.storyID)
      for id in members where Vault.hash(OrderedJSON.array(groups[id] ?? []).json) != bases[id]?.hash {
        throw Issue(L("Merge stopped because the last synced content couldn’t be verified."))
      }
      result += rows
    }
    return result
  }

  // Compare with the last *applied* directory. An unrelated commit after an
  // unread edit must never clear the notification for that edit.
  func changedStories(git: GitStore, info: SyncInfo, head: String) throws -> [String] {
    try directoryChanges(git: git, info: info, head: head).stories
  }

  func directoryChanges(git: GitStore, info: SyncInfo, head: String) throws
    -> (stories: [String], names: [String: String]?) {
    guard let address = info.address, info.head != nil else { return ([], nil) }
    let ids = info.remoteStoryIDs
    guard !ids.isEmpty else { return ([], nil) }
    let pass = try password(address)
    let after = try RepositoryCatalog(git: git, head: head, password: pass)
    return (try changedStories(git: git, info: info, ids: ids, after: after, password: pass),
      after.directory.displayNames)
  }

  private func changedStories(git: GitStore, info: SyncInfo, ids: Set<String>,
    after: RepositoryCatalog, password pass: String) throws -> [String] {
    guard let base = info.head else { return [] }
    var changed = [String]()
    for (head, group) in Dictionary(grouping: ids, by: { info.storyBases?[$0]?.head ?? base }) {
      guard head != after.head else { continue }
      let before = try RepositoryCatalog(git: git, head: head, password: pass)
      changed += try differences(Set(group), before: before, after: after, git: git, password: pass)
    }
    return changed.sorted()
  }

  private func differences(_ ids: Set<String>, before: RepositoryCatalog, after: RepositoryCatalog,
    git: GitStore, password pass: String) throws -> [String] {
    if before.isLegacy || after.isLegacy {
      // The monolithic format has no per-story revision. A format conversion
      // alone must not look like an edit to every story.
      func rows(_ catalog: RepositoryCatalog) throws -> [String: [OrderedJSON]] {
        let selected = try catalog.content(ids, git: git, password: pass)
        return Dictionary(grouping: selected.rows, by: \.storyID)
      }
      let old = try rows(before), new = try rows(after)
      return ids.filter { old[$0] != new[$0] }.sorted()
    }
    func revisions(_ directory: StoryDirectory) -> [String: String] {
      Dictionary(uniqueKeysWithValues: directory.stories.map { ($0.id, $0.revision) })
    }
    let old = revisions(before.directory), new = revisions(after.directory)
    return ids.filter { old[$0] != new[$0] }.sorted()
  }

  func catalog(root: URL, address: String, password typed: String) throws -> RepositoryCatalog {
    let git = try open(root, address)
    let head = try git.remoteHead() ?? ""
    let pass = try password(address, typed: typed)
    guard pass.clean.utf16.count >= 12 else {
      if typed.isEmpty { throw NeedsPassword() }
      throw Issue(L("Use a passphrase of at least 12 characters."))
    }
    do { return try RepositoryCatalog(git: git, head: head, password: pass) }
    catch is Vault.AuthenticationFailure where typed.isEmpty { throw NeedsPassword() }
  }

  func prepare(root: URL, info: SyncInfo, password typed: String, local: String,
    adding: Set<String>, joining: Set<String>, owner: Bool, expected: String?,
    allowConversion: Bool, only: String? = nil, matchingExisting: Bool = false,
    signature: RepositorySignature? = nil) throws -> StoryUpdate {
    guard let address = info.address else { throw Issue(L("Connect a repository first.")) }
    let git = try open(root, address)
    let pass = try password(address, typed: typed)
    guard pass.clean.utf16.count >= 12 else { throw Issue(L("Use a passphrase of at least 12 characters.")) }
    let repo: RepositoryCatalog
    do {
      repo = try RepositoryCatalog(git: git, head: git.remoteHead() ?? "", password: pass)
    } catch is Vault.AuthenticationFailure where typed.isEmpty { throw NeedsPassword() }
    // A new story elsewhere must not force this user to re-open the picker.
    // A newly initialized or removed branch still requires fresh confirmation.
    if let expected, expected.isEmpty != repo.head.isEmpty {
      throw Issue(L("The repository changed. Choose stories again."))
    }
    if repo.head.isEmpty && info.head != nil { throw Issue(L("The sync branch was removed. Check the repository.")) }
    let linked = info.remoteStoryIDs
    // Joining is a read of the selected stories. Existing links keep both their
    // pending local edits and their own last-applied remote revisions.
    let joiningOnly = !joining.isEmpty && adding.isEmpty
    let partial = only != nil || joiningOnly
    let active = joiningOnly ? [] : (only.map { linked.intersection([$0]) } ?? linked)
    let matching = matchingExisting ? Set([only].compactMap { $0 }) : []
    if let only, !joining.isEmpty || (adding != [only] && matching.isEmpty && !(adding.isEmpty && linked.contains(only))) {
      throw Issue(L("The story has changed. Select it again."))
    }
    let ids = Set(repo.directory.stories.map(\.id))
    let selected = active.union(joining).union(matching)
    guard joining.isSubset(of: ids), joining.isDisjoint(with: linked),
      matching.isSubset(of: ids), matching.isDisjoint(with: linked),
      adding.isDisjoint(with: ids.union(active)), !selected.isEmpty || !adding.isEmpty
    else { throw Issue(L("This story conflicts with an existing story in this repository.")) }
    typealias Value = OrderedJSON
    let allRows = try Value(local).rows
    let myRows = joiningOnly ? [] : allRows.filter { only == nil || $0.storyID == only }
    let mine = Dictionary(grouping: myRows, by: \.storyID)
    guard Set(mine.keys).isSubset(of: active.union(adding).union(matching)), adding.isSubset(of: Set(mine.keys)) else {
      throw Issue(L("The story has changed. Select it again."))
    }
    let remote: Value
    if let id = matching.first {
      guard let content = try repo.matchingContent(id, local: myRows, git: git, password: pass) else {
        throw Issue(L("The local story differs from the repository story. Both copies have been kept."))
      }
      remote = content
    } else {
      remote = try repo.content(selected, git: git, password: pass)
    }
    let theirs = Dictionary(grouping: remote.rows, by: \.storyID)
    var base = [String: [Value]]()
    var bases = info.storyBases ?? [:]
    if let head = info.head, !active.isEmpty || (partial && !linked.isEmpty) {
      if let saved = info.storyBases {
        base = Dictionary(grouping: try appliedRows(saved, ids: active, git: git, password: pass), by: \.storyID)
      } else if partial {
        // Upgrade a pre-existing shared hash once, using the verified old version,
        // never this machine's unsent edits as the base for a sibling.
        let previous = (info.visibleHash ?? info.hash) == Vault.hash(local) ? local :
          try commonBase(root: root, info: info, password: pass)
        base = Dictionary(grouping: try Value(previous).rows, by: \.storyID)
        for id in linked {
          guard let rows = base[id] else { throw OrderedJSON.invalid }
          bases[id] = StoryBase(head: head, hash: Vault.hash(Value.array(rows).json))
        }
      } else if head == repo.head { base = theirs }
      else {
        let previous = try commonBase(root: root, info: info, password: pass)
        base = Dictionary(grouping: try Value(previous).rows, by: \.storyID)
      }
    } else if !repo.head.isEmpty && !active.isEmpty {
      throw Issue(L("The repository changed. Choose stories again."))
    }

    var changed = Set<String>()
    var final = [Value]()
    var visited = Set<String>()
    for id in (myRows.map(\.storyID) + repo.directory.stories.map(\.id) + active.sorted())
      where (selected.contains(id) || adding.contains(id)) && visited.insert(id).inserted {
      let old = base[id] ?? [], here = mine[id] ?? [], there = theirs[id] ?? []
      let result: [Value]
      if joining.contains(id) || matching.contains(id) || here == old { result = there }
      else if there == old || here == there { result = here }
      else {
        guard !old.isEmpty && !here.isEmpty && !there.isEmpty else {
          throw Issue(L("Incompatible changes to stories or branches can’t be merged automatically. Both copies have been kept."))
        }
        let merged = try WorkspaceMerge().merge(base: .array(old), local: .array(here), remote: .array(there))
        guard let content = merged["content"].text else { throw Value.invalid }
        result = try Value(content).rows
      }
      if result != there {
        if !owner && !adding.contains(id) && info.head != nil {
          try Self.requireUnchangedStories(from: Value.array(there).json, in: Value.array(result).json)
        }
        changed.insert(id)
      }
      final += result
    }
    if !final.isEmpty { try WorkspaceValidation.validate(.array(final)) }
    if repo.isLegacy && (!changed.isEmpty || signature != nil) && !allowConversion { throw LegacyConversion() }
    let (head, index) = try repo.stage(final, changing: changed, git: git, password: pass, signature: signature)
    let lines = final.byID
    let ordered = index.order.compactMap { lines[$0] }
    // acceptShared expects the complete linked set. Carry existing local rows
    // through verbatim, outside the merge, staging and applied-base calculations.
    let content = Value.array(joiningOnly ? allRows + ordered : ordered).json
    let siblings = linked.subtracting(active)
    let unread = try changedStories(git: git, info: info, ids: siblings, after: repo, password: pass)
    let excluded = index.stories.map(\.id).filter { !linked.contains($0) && !selected.contains($0) && !adding.contains($0) }
    let present = Set(final.map(\.storyID)).union(siblings)
    bases = bases.filter { siblings.contains($0.key) }
    if present.count > 1 || !siblings.isEmpty {
      for (id, rows) in Dictionary(grouping: ordered, by: \.storyID) {
        bases[id] = StoryBase(head: head, hash: Vault.hash(Value.array(rows).json))
      }
    } else { bases.removeAll() }
    return StoryUpdate(parent: repo.head, head: head, content: content, excluded: excluded,
      present: present, changed: Value.array(myRows).json != content || !adding.isEmpty || head != repo.head,
      bases: bases.isEmpty ? nil : bases, unread: unread, signatures: index.displayNames)
  }
}
