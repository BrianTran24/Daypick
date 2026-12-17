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

struct KeychainItem: Hashable, Sendable {
  let service: String
  let account: String
}

protocol KeychainItems: Sendable {
  func data(_ item: KeychainItem, interactive: Bool) throws -> Data?
  func store(_ data: Data, at item: KeychainItem, replacing: Bool) throws
  func delete(_ item: KeychainItem, interactive: Bool) throws
  func deleteLegacy(service: String) throws
}

private struct LoginKeychain: KeychainItems {
  private func query(_ item: KeychainItem) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: item.service,
      kSecAttrAccount as String: item.account]
  }

  // The login keychain interaction setting is process-wide. DaypickKeychain
  // serializes foreground and silent operations under the same lock.
  private func perform<T>(_ interactive: Bool, _ work: () throws -> T) throws -> T {
    if interactive { return try work() }
    var previous: DarwinBoolean = false
    guard SecKeychainGetUserInteractionAllowed(&previous) == errSecSuccess,
      SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else {
      throw Issue(L("无法读取加密口令，请检查本机钥匙串。"))
    }
    defer { if previous.boolValue { _ = SecKeychainSetUserInteractionAllowed(true) } }
    return try work()
  }

  func data(_ item: KeychainItem, interactive: Bool) throws -> Data? {
    try perform(interactive) {
      var request = query(item)
      request[kSecReturnData as String] = true
      var result: CFTypeRef?
      let status = SecItemCopyMatching(request as CFDictionary, &result)
      if status == errSecItemNotFound { return nil }
      guard status == errSecSuccess, let data = result as? Data else {
        throw Issue(L("无法读取加密口令，请检查本机钥匙串。"))
      }
      return data
    }
  }

  func store(_ data: Data, at item: KeychainItem, replacing: Bool) throws {
    let request = query(item)
    let values = [kSecValueData as String: data]
    let status: OSStatus
    if replacing {
      status = SecItemUpdate(request as CFDictionary, values as CFDictionary)
    } else {
      var attributes = request.merging(values) { _, value in value }
      attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      status = SecItemAdd(attributes as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw Issue(L("无法在本机钥匙串保存加密口令。")) }
  }

  func deleteLegacy(service: String) throws {
    // Request metadata only. Some file-based keychains reject a bulk delete
    // even when the owner can remove each individual password.
    let request: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecReturnAttributes as String: true,
      kSecMatchLimit as String: kSecMatchLimitAll
    ]
    var result: CFTypeRef?
    let status = SecItemCopyMatching(request as CFDictionary, &result)
    if status == errSecItemNotFound { return }
    let failure = Issue(L("无法移除本机钥匙串中的 GitHub 令牌。"))
    guard status == errSecSuccess, let entries = result as? [[String: Any]] else { throw failure }
    for entry in entries {
      guard let account = entry[kSecAttrAccount as String] as? String else { throw failure }
      try delete(KeychainItem(service: service, account: account), interactive: true)
    }
    guard SecItemCopyMatching(request as CFDictionary, nil) == errSecItemNotFound else { throw failure }
  }

  func delete(_ item: KeychainItem, interactive: Bool) throws {
    try perform(interactive) {
      let status = SecItemDelete(query(item) as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else {
        throw Issue(L("无法清除钥匙串中的同步口令。"))
      }
    }
  }
}

// One system authorization boundary, with separate namespaces for repository
// passwords, personal tokens, browser logins and the invitation-only account.
final class DaypickKeychain: @unchecked Sendable {
  static let shared = DaypickKeychain(items: LoginKeychain())
  private static let lock = NSLock()
  private let items: any KeychainItems
  private let identifier: String
  private let item: KeychainItem
  private struct Archive: Codable {
    var version = 1
    var entries = [String: [String: String]]()
  }
  private var cached: Archive?

  struct Unavailable: LocalizedError {
    var errorDescription: String? { L("无法读取加密口令，请检查本机钥匙串。") }
  }

  init(items: any KeychainItems, identifier: String = Bundle.main.bundleIdentifier ?? "app.daypick.desktop") {
    self.items = items
    self.identifier = identifier
    self.item = KeychainItem(service: identifier + ".credentials", account: "Daypick")
  }

  private func load(interactive: Bool) throws -> Archive? {
    if let cached { return cached }
    do {
      guard let data = try items.data(item, interactive: interactive) else { return nil }
      let archive = try JSONDecoder().decode(Archive.self, from: data)
      guard archive.version == 1 else { throw Unavailable() }
      cached = archive
      return archive
    } catch { throw Unavailable() }
  }

  private func save(_ archive: Archive) throws {
    let data = try JSONEncoder().encode(archive)
    do {
      try items.store(data, at: item, replacing: cached != nil)
      cached = archive
    } catch {
      cached = nil
      throw error
    }
  }

  // A login upgrade is not account sign-out. Keep every workspace password,
  // including disconnected repositories, and never touch the system Git helper.
  struct ResetResult {
    var cleared = false
    var legacyRemovalFailed = false
  }
  func resetGitHubCredentials() throws -> ResetResult {
    try Self.lock.withLock {
      let services = [".github-members", ".github-invitations", ".github-oauth"].map { identifier + $0 }
      cached = nil
      let archive = try load(interactive: true)
      var result = ResetResult()
      for service in services {
        do { try items.deleteLegacy(service: service) }
        catch { result.legacyRemovalFailed = true }
      }
      guard var next = archive else { return result }
      let before = next.entries.count
      for service in services { next.entries[service] = nil }
      guard next.entries.count != before else { return result }
      if next.entries.isEmpty {
        try items.delete(item, interactive: true)
        cached = nil
      } else {
        try save(next)
      }
      result.cleared = true
      return result
    }
  }

  func read(_ key: KeychainItem, interactive: Bool) throws -> String? {
    try Self.lock.withLock {
      var archive = try load(interactive: interactive) ?? Archive()
      if let value = archive.entries[key.service]?[key.account] { return value }
      // Never revive a legacy login, even if macOS denied deleting it.
      guard key.service == identifier + ".sync" else { return nil }
      guard let data = try items.data(key, interactive: interactive) else { return nil }
      guard let value = String(data: data, encoding: .utf8) else {
        throw Issue(L("无法读取加密口令，请检查本机钥匙串。"))
      }
      if interactive {
        archive.entries[key.service, default: [:]][key.account] = value
        do {
          try save(archive)
          // Never prompt again for cleanup. Leave the original intact unless
          // the persisted replacement can be independently verified.
          if let saved = try items.data(item, interactive: false),
            try JSONDecoder().decode(Archive.self, from: saved).entries[key.service]?[key.account] == value {
            try items.delete(key, interactive: false)
          }
        } catch { /* A failed migration must not prevent use of the original. */ }
      }
      return value
    }
  }

  func write(_ value: String, for key: KeychainItem) throws {
    try Self.lock.withLock {
      var archive = try load(interactive: true) ?? Archive()
      if archive.entries[key.service]?[key.account] == value { return }
      archive.entries[key.service, default: [:]][key.account] = value
      try save(archive)
    }
  }

  func remove(_ key: KeychainItem) throws {
    try Self.lock.withLock {
      let archive = try load(interactive: true)
      // Only sync passphrases still have a legacy fallback.
      if key.service == identifier + ".sync" { try items.delete(key, interactive: true) }
      guard var next = archive, next.entries[key.service]?.removeValue(forKey: key.account) != nil else { return }
      if next.entries[key.service]?.isEmpty == true { next.entries[key.service] = nil }
      if next.entries.isEmpty {
        try items.delete(item, interactive: true)
        cached = nil
      } else {
        try save(next)
      }
    }
  }
}

final class SyncKeychain: SyncSecrets, @unchecked Sendable {
  enum Scope { case repository, account }
  private let service: String
  private let scope: Scope
  private let keychain: DaypickKeychain

  init(service: String = (Bundle.main.bundleIdentifier ?? "app.daypick.desktop") + ".sync",
    scope: Scope = .repository, keychain: DaypickKeychain = .shared) {
    self.service = service
    self.scope = scope
    self.keychain = keychain
  }

  private func item(_ address: String) throws -> KeychainItem {
    let account: String
    switch scope {
    case .repository: account = try GitHubRepository(address).path.lowercased()
    case .account:
      guard let id = Int64(address), id > 0 else { throw Issue(L("无法确认 GitHub 用户。")) }
      account = String(id)
    }
    return KeychainItem(service: service, account: account)
  }

  func read(_ address: String) throws -> String? {
    try read(address, allowingInteraction: true)
  }
  func read(_ address: String, allowingInteraction: Bool) throws -> String? {
    try keychain.read(item(address), interactive: allowingInteraction)
  }
  func write(_ password: String, for address: String) throws {
    try keychain.write(password, for: item(address))
  }
  func remove(_ address: String) throws {
    try keychain.remove(item(address))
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
