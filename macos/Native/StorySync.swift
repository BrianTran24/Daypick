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

struct RepositoryCatalog {
  typealias Value = OrderedJSON
  let head: String
  let directory: StoryDirectory
  private let legacy: [Value]?
  var isLegacy: Bool { legacy != nil }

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

  // Keep other stories' revisions unchanged. A legacy file is split once,
  // on the first actual write. No intermediate version is pushed separately.
  func stage(_ rows: [Value], changing changed: Set<String>, git: GitStore, password: String)
    throws -> (String, StoryDirectory)
  {
    guard !changed.isEmpty else { return (head, directory) }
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
    let index = StoryDirectory(format: 2, stories: items, order: order)
    try index.validate()
    let data = try Vault.seal(Value(encoding: index).json, password: password)
    return (try git.encryptedCommit(data, parent: parent), index)
  }
}

struct LegacyConversion: LocalizedError {
  var errorDescription: String? { L("首次写入会把旧快照转换为独立加密的故事，请所有协作者升级客户端。") }
}

struct StoryUpdate {
  let parent, head, content: String
  let excluded: [String]
  let present: Set<String>
  let changed: Bool
  var publishing: Bool { parent != head }
}

extension SyncService {
  // Compare with the last *applied* directory. An unrelated commit after an
  // unread edit must never clear the notification for that edit.
  func changedStories(git: GitStore, info: SyncInfo, head: String) throws -> [String] {
    guard let address = info.address, let base = info.head else { return [] }
    let ids = info.remoteStoryIDs
    guard !ids.isEmpty else { return [] }
    let pass = try password(address)
    let before = try RepositoryCatalog(git: git, head: base, password: pass)
    let after = try RepositoryCatalog(git: git, head: head, password: pass)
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
    do { return try RepositoryCatalog(git: git, head: head, password: pass) }
    catch is Vault.AuthenticationFailure where typed.isEmpty { throw NeedsPassword() }
  }

  func prepare(root: URL, info: SyncInfo, password typed: String, local: String,
    adding: Set<String>, joining: Set<String>, owner: Bool, expected: String?,
    allowConversion: Bool) throws -> StoryUpdate {
    guard let address = info.address else { throw Issue(L("请先连接仓库。")) }
    let git = try open(root, address)
    let pass = try password(address, typed: typed)
    guard pass.clean.utf16.count >= 12 else { throw Issue(L("请输入至少 12 个字符的加密口令。")) }
    let repo: RepositoryCatalog
    do {
      repo = try RepositoryCatalog(git: git, head: git.remoteHead() ?? "", password: pass)
    } catch is Vault.AuthenticationFailure where typed.isEmpty { throw NeedsPassword() }
    // A new story elsewhere must not force this user to re-open the picker.
    // A newly initialized or removed branch still requires fresh confirmation.
    if let expected, expected.isEmpty != repo.head.isEmpty {
      throw Issue(L("仓库已更新，请重新选择故事。"))
    }
    if repo.head.isEmpty && info.head != nil { throw Issue(L("仓库中的同步分支已移除，请检查仓库。")) }
    let active = info.remoteStoryIDs
    let ids = Set(repo.directory.stories.map(\.id))
    let selected = active.union(joining)
    guard joining.isSubset(of: ids), joining.isDisjoint(with: active),
      adding.isDisjoint(with: ids.union(active)), !selected.isEmpty || !adding.isEmpty
    else { throw Issue(L("此故事与仓库中已有的故事冲突，无法关联。")) }
    typealias Value = OrderedJSON
    let myRows = try Value(local).rows
    let mine = Dictionary(grouping: myRows, by: \.storyID)
    guard Set(mine.keys).isSubset(of: active.union(adding)), adding.isSubset(of: Set(mine.keys)) else {
      throw Issue(L("故事已变更，请重新选择"))
    }
    let remote = try repo.content(selected, git: git, password: pass)
    let theirs = Dictionary(grouping: remote.rows, by: \.storyID)
    var base = [String: [Value]]()
    if let head = info.head, !active.isEmpty {
      if head == repo.head { base = theirs }
      else {
        let previous = try commonBase(root: root, info: info, password: pass)
        base = Dictionary(grouping: try Value(previous).rows, by: \.storyID)
      }
    } else if !repo.head.isEmpty && !active.isEmpty {
      throw Issue(L("仓库已更新，请重新选择故事。"))
    }

    var changed = Set<String>()
    var final = [Value]()
    var visited = Set<String>()
    for id in (myRows.map(\.storyID) + repo.directory.stories.map(\.id) + active.sorted())
      where (selected.contains(id) || adding.contains(id)) && visited.insert(id).inserted {
      let old = base[id] ?? [], here = mine[id] ?? [], there = theirs[id] ?? []
      let result: [Value]
      if joining.contains(id) || here == old { result = there }
      else if there == old || here == there { result = here }
      else {
        guard !old.isEmpty && !here.isEmpty && !there.isEmpty else {
          throw Issue(L("两端对故事或支线做了不兼容的修改，无法自动合并。两份数据均已保留。"))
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
    if repo.isLegacy && !changed.isEmpty && !allowConversion { throw LegacyConversion() }
    let (head, index) = try repo.stage(final, changing: changed, git: git, password: pass)
    let lines = final.byID
    let content = Value.array(index.order.compactMap { lines[$0] }).json
    let excluded = index.stories.map(\.id).filter { !selected.contains($0) && !adding.contains($0) }
    return StoryUpdate(parent: repo.head, head: head, content: content, excluded: excluded,
      present: Set(final.map(\.storyID)),
      changed: local != content || !adding.isEmpty || !changed.isEmpty)
  }
}
