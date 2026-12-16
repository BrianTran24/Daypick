import Foundation
import Security

protocol SyncSecrets: Sendable {
  func read(_ address: String) throws -> String?
  func read(_ address: String, allowingInteraction: Bool) throws -> String?
  func write(_ password: String, for address: String) throws
  func remove(_ address: String) throws
}

extension SyncSecrets {
  func read(_ address: String, allowingInteraction: Bool) throws -> String? { try read(address) }
}

final class SyncKeychain: SyncSecrets, @unchecked Sendable {
  enum Scope { case repository, account }
  // These items use the macOS login keychain. Its interaction setting applies
  // to the process, so silent queries and foreground operations share a lock.
  private static let lock = NSLock()
  let service: String
  let scope: Scope
  private var unlocked = [String: String]()
  init(service: String = (Bundle.main.bundleIdentifier ?? "app.daypick.desktop") + ".sync",
    scope: Scope = .repository) {
    self.service = service
    self.scope = scope
  }
  private func account(_ address: String) throws -> String {
    switch scope {
    case .repository: return try GitHubRepository(address).path.lowercased()
    case .account:
      guard let id = Int64(address), id > 0 else { throw Issue(L("无法确认 GitHub 用户。")) }
      return String(id)
    }
  }
  private func query(_ account: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
  }
  func read(_ address: String) throws -> String? {
    try read(address, allowingInteraction: true)
  }
  func read(_ address: String, allowingInteraction: Bool) throws -> String? {
    let key = try account(address)
    return try Self.lock.withLock {
      if let password = unlocked[key] { return password }
      var request = query(key)
      request[kSecReturnData as String] = true
      let failure = Issue(L("无法读取加密口令，请检查本机钥匙串。"))
      var previous: DarwinBoolean = false
      if !allowingInteraction {
        guard SecKeychainGetUserInteractionAllowed(&previous) == errSecSuccess,
          SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else { throw failure }
      }
      defer { if previous.boolValue { _ = SecKeychainSetUserInteractionAllowed(true) } }
      var result: CFTypeRef?
      let status = SecItemCopyMatching(request as CFDictionary, &result)
      if status == errSecItemNotFound { return nil }
      guard status == errSecSuccess, let bytes = result as? Data,
        let password = String(data: bytes, encoding: .utf8)
      else { throw failure }
      unlocked[key] = password
      return password
    }
  }
  func write(_ password: String, for address: String) throws {
    let key = try account(address)
    try Self.lock.withLock {
      let request = query(key)
      let values = [kSecValueData as String: Data(password.utf8)]
      var item = request.merging(values) { _, value in value }
      item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      var status = SecItemAdd(item as CFDictionary, nil)
      if status == errSecDuplicateItem {
        status = SecItemUpdate(request as CFDictionary, values as CFDictionary)
      }
      guard status == errSecSuccess else { throw Issue(L("无法在本机钥匙串保存加密口令。")) }
      unlocked[key] = password
    }
  }
  func remove(_ address: String) throws {
    let key = try account(address)
    try Self.lock.withLock {
      let status = SecItemDelete(query(key) as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else {
        throw Issue(L("无法清除钥匙串中的同步口令。"))
      }
      unlocked[key] = nil
    }
  }
}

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

struct SyncService: Sendable {
  var secrets: any SyncSecrets = SyncKeychain()
  var allowsKeychainInteraction = true
  var open: @Sendable (URL, String) throws -> GitStore = { try GitStore(root: $0, address: $1) }

  struct NeedsPassword: LocalizedError {
    var errorDescription: String? { L("请重新输入工作区加密口令。") }
  }

  func password(_ address: String, typed: String = "") throws -> String {
    if !typed.isEmpty { return typed }
    guard let saved = try secrets.read(address, allowingInteraction: allowsKeychainInteraction)
    else { throw NeedsPassword() }
    return saved
  }

  private func read(_ git: GitStore, password: String) throws -> RemoteVersion {
    let remote = try git.readSnapshot()
    guard let head = remote["head"] else { throw Issue(L("仓库数据不完整。")) }
    let catalog = try RepositoryCatalog(git: git, head: head, password: password)
    return RemoteVersion(head: head, content: try catalog.content(nil, git: git, password: password).json)
  }

  func invitedSnapshot(root: URL, path: String, password: String) throws -> (String, RemoteVersion) {
    let target = try GitStore.probe(input: path) { try open(root, $0) }
    guard target.exists else { throw Issue(L("仓库里没有可载入的数据。")) }
    return (target.address, try read(target.git, password: password))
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

  func commonBase(root: URL, info: SyncInfo, password typed: String) throws -> String {
    guard let address = info.address, let head = info.head else {
      throw Issue(L("没有共同的同步版本，请先导出本机备份。两份数据均已保留。"))
    }
    let git = try open(root, address)
    let pass = try password(address, typed: typed)
    let base: String
    do {
      if let bases = info.storyBases {
        return try OrderedJSON.array(appliedRows(bases, ids: info.remoteStoryIDs, git: git, password: pass)).json
      }
      let catalog = try RepositoryCatalog(git: git, head: head, password: pass)
      let selected = info.selectedOnly == true ? Set((info.storyIDs ?? []).map(info.remoteID)) : nil
      base = try catalog.content(selected, git: git, password: pass).json
    }
    catch is Vault.AuthenticationFailure where typed.isEmpty { throw NeedsPassword() }
    guard Vault.hash(base) == info.hash else {
      throw Issue(L("无法确认上次同步的内容，已停止合并。"))
    }
    return base
  }

  enum Submission {
    case saved(String)
    case advanced(String)
  }

  // Old clients and edits pending across an account switch can bypass the menu.
  // Check the actual decrypted parent, even if the local allowlist has changed.
  static func requireUnchangedStories(from parent: String, in proposed: String, adding story: String? = nil) throws {
    struct Line: Decodable {
      let id: String
      let spaceId: String?
      let name: String
      let nameChangedAt: Int64?
      var story: String { spaceId ?? id }
    }
    func lines(_ content: String) throws -> [Line] {
      try JSONDecoder().decode([Line].self, from: Data(content.utf8))
    }
    let original = Dictionary(grouping: try lines(parent), by: \.story)
    let updates = try lines(proposed)
    guard Set(original.keys).isSubset(of: Set(updates.map(\.story))) else {
      throw Issue(L("本机缺少仓库中的共享故事。只有仓库所有者能删除共享故事，已停止同步。"))
    }
    for line in updates {
      // Only an explicitly confirmed new story may extend a collaborator's scope.
      if line.story == story && original[line.story] == nil { continue }
      guard let previous = original[line.story]?.first, line.name == previous.name,
        line.nameChangedAt == previous.nameChangedAt else {
        throw Issue(L("只有仓库所有者能修改共享故事的名称。"))
      }
    }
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
