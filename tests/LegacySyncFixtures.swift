import Foundation

// Exercise historical full-snapshot workflows without routing the app through them.
struct RemoteVersion {
  let head: String
  let content: String
}

struct MergeResult: Decodable {
  let content: String
  let localWins, remoteWins, ties: Int
}

struct MergeReview {
  let address, baseHead, localHash: String
  let remote: RemoteVersion
  let result: MergeResult
}

extension SyncService {
  private func read(_ git: GitStore, password: String) throws -> RemoteVersion {
    let remote = try git.readSnapshot()
    guard let head = remote["head"] else { throw Issue(L("仓库数据不完整。")) }
    let catalog = try RepositoryCatalog(git: git, head: head, password: password)
    return RemoteVersion(head: head, content: try catalog.content(nil, git: git, password: password).json)
  }

  func invitedSnapshot(root: URL, address: String, password: String) throws -> RemoteVersion {
    let git = try open(root, address)
    guard try git.hasSnapshot() else { throw Issue(L("仓库里没有可载入的数据。")) }
    return try read(git, password: password)
  }

  func load(root: URL, address: String, password: String) throws -> RemoteVersion {
    guard let version = try update(root: root, address: address, after: nil, password: password)
    else { throw Issue(L("仓库里没有可载入的数据。")) }
    return version
  }

  func update(root: URL, address: String, after known: String?, password typed: String)
    throws -> RemoteVersion?
  {
    let git = try open(root, address)
    let head = try git.remoteHead()
    guard head != known else { return nil }
    guard head != nil else { throw Issue(L("仓库中的同步分支已移除，请检查仓库。")) }
    let pass = try password(address, typed: typed)
    do { return try read(git, password: pass) } catch is Vault.AuthenticationFailure
      where typed.isEmpty
    {
      throw NeedsPassword()
    }
  }

  enum Submission {
    case saved(String)
    case advanced(String)
  }

  // The legacy submission path must still match its reviewed preview.
  func submit(root: URL, address: String, content: String, base: String?,
    canManageStories: Bool = false, adding story: String? = nil) throws -> Submission {
    let pass = try password(address)
    let git = try open(root, address)
    if let head = try git.remoteHead() {
      guard head == base else { return .advanced(head) }
      let remote: RemoteVersion
      do { remote = try read(git, password: pass) } catch is Vault.AuthenticationFailure {
        throw NeedsPassword()
      }
      guard remote.head == base else { return .advanced(remote.head) }
      if remote.content == content { return .saved(remote.head) }
      if !canManageStories { try Self.requireUnchangedStories(from: remote.content, in: content, adding: story) }
    } else if base != nil {
      throw Issue(L("仓库中的同步分支已移除，未提交本机数据。"))
    }
    let data = try Vault.seal(content, password: pass)
    return .saved(try git.push(data, base: base ?? ""))
  }
}

extension Store {
  func loadInvitation(_ path: String, password: String) async throws {
    guard let viewer = inbox.viewer, awaitingConnection.contains(path) else {
      throw Issue(L("邀请已变更或失效，请检查最新列表。"))
    }
    guard password.clean.utf16.count >= 12 else { throw Issue(L("请输入至少 12 个字符的加密口令。")) }
    let service = syncService, root = root
    let address = try GitHubRepository(path).https
    guard profile.usesBrowser(for: address) else { throw MemberService.InvalidCredential() }
    let remote = try await Task.detached {
      try service.invitedSnapshot(root: root, address: address, password: password)
    }.value
    try Task.checkCancellation()
    guard inbox.viewer == viewer, awaitingConnection.contains(path) else {
      throw Issue(L("邀请已变更或失效，请检查最新列表。"))
    }
    // An invitation may only add an existing snapshot. Never initialize or publish a local story.
    let checked = try query("preview", ["content": remote.content])
    try await enableSync(SyncInfo(address: address, needsPull: true), password: password,
      accepting: RemoteVersion(head: remote.head, content: checked))
    if let info = connection(address), let first = workspace?.repos.first(where: { info.shares($0.storyID) }) {
      select(first.id)
      page = .board
    }
  }
}

struct RepositoryReport: Identifiable {
  let info: SyncInfo
  var message: String
  var update: RemoteVersion?
  var review: MergeReview?
  var needsPassword = false
  var needsConversion = false
  var failed = false
  var id: String { info.address ?? "" }
}

enum RepositoryOperation { case preview, submit, update }

extension Store {
  // Each repository keeps its own parent, allowlist, credentials and merge preview.
  // A network or permission error on one must not prevent checking the others.
  func synchronizeAll(_ operation: RepositoryOperation, converting: Set<String> = []) async -> [RepositoryReport] {
    var rows = [RepositoryReport]()
    defer { cancelReview() }
    for info in connections {
      guard !Task.isCancelled, let address = info.address else { break }
      var row = RepositoryReport(info: info, message: L("已同步"))
      do {
        if info.paused {
          row.message = L("已退出全部共享故事")
        } else if operation == .update {
          let changed = try await updateStories(info, allowConversion: converting.contains(address))
          row.message = changed ? L("已更新") : L("已是最新")
        } else if operation == .submit {
          if try await submitChanges(for: address) {
            row.message = L("已提交共享故事的修改。")
          } else if info.hasUpdate {
            row.message = L("仓库有更新")
          }
        } else if let version = try await previewUpdate(info) {
          let lines = try JSONDecoder().decode([Space].self, from: Data((mergeReview?.result.content ?? version.content).utf8))
            .filter { !(info.leftStoryIDs ?? []).contains($0.storyID) }
          var seen = Set<String>()
          let names = lines.filter { seen.insert($0.storyID).inserted }.map(\.name)
          let summary = L("%1$@ 个故事、%2$@ 条主线、%3$@ 项任务。", names.count, lines.count,
            lines.flatMap(\.branches).flatMap(\.tasks).count)
          row.message = (mergeReview == nil ? L("仓库中有 ") : L("合并后有 ")) + summary
            + names.prefix(5).joined(separator: L("、")) + (names.count > 5 ? "…" : "")
          row.update = version
          row.review = mergeReview
        } else if hasChanges(in: info) {
          row.message = L("共享故事有未提交的修改")
        }
      } catch {
        row.failed = true
        row.needsPassword = error is SyncService.NeedsPassword
        row.needsConversion = error is LegacyConversion
        row.message = error.localizedDescription
      }
      rows.append(row)
    }
    return rows
  }
}
