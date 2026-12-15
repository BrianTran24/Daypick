import Foundation
import Security

protocol SyncSecrets: Sendable {
  func read(_ address: String) throws -> String?
  func write(_ password: String, for address: String) throws
  func remove(_ address: String) throws
}

struct SyncKeychain: SyncSecrets {
  let service: String
  init(service: String = (Bundle.main.bundleIdentifier ?? "app.daypick.desktop") + ".sync") {
    self.service = service
  }
  private func query(_ address: String) throws -> [String: Any] {
    let path = try GitHubRepository(address).path.lowercased()
    return [
      kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
      kSecAttrAccount as String: path,
    ]
  }
  func read(_ address: String) throws -> String? {
    var request = try query(address)
    request[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(request as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let bytes = result as? Data,
      let password = String(data: bytes, encoding: .utf8)
    else { throw Issue(L("无法读取加密口令，请检查本机钥匙串。")) }
    return password
  }
  func write(_ password: String, for address: String) throws {
    let request = try query(address)
    let values = [kSecValueData as String: Data(password.utf8)]
    var item = request.merging(values) { _, value in value }
    item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    var status = SecItemAdd(item as CFDictionary, nil)
    if status == errSecDuplicateItem {
      status = SecItemUpdate(request as CFDictionary, values as CFDictionary)
    }
    guard status == errSecSuccess else { throw Issue(L("无法在本机钥匙串保存加密口令。")) }
  }
  func remove(_ address: String) throws {
    let status = SecItemDelete(try query(address) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw Issue(L("无法清除钥匙串中的同步口令。"))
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
  var open: @Sendable (URL, String) throws -> GitStore = { try GitStore(root: $0, address: $1) }

  struct NeedsPassword: LocalizedError {
    var errorDescription: String? { L("请重新输入工作区加密口令。") }
  }

  func password(_ address: String, typed: String = "") throws -> String {
    if !typed.isEmpty { return typed }
    guard let saved = try secrets.read(address) else { throw NeedsPassword() }
    return saved
  }

  private func read(_ git: GitStore, password: String) throws -> RemoteVersion {
    let remote = try git.readSnapshot()
    guard let head = remote["head"], let blob = remote["data"], let data = Data(base64Encoded: blob)
    else { throw Issue(L("仓库数据不完整。")) }
    return RemoteVersion(head: head, content: try Vault.open(data, password: password))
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
    guard let address = info.address, let head = info.head, let hash = info.hash else {
      throw Issue(L("没有共同的同步版本，请先导出本机备份。两份数据均已保留。"))
    }
    let bytes = try open(root, address).baseSnapshot(head)
    let base: String
    do { base = try Vault.open(bytes, password: password(address, typed: typed)) }
    catch is Vault.AuthenticationFailure where typed.isEmpty { throw NeedsPassword() }
    guard Vault.hash(base) == hash else {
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
  static func requireUnchangedStories(from parent: String, in proposed: String) throws {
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
      guard let previous = original[line.story]?.first, line.name == previous.name,
        line.nameChangedAt == previous.nameChangedAt else {
        throw Issue(L("只有仓库所有者能修改共享故事的名称。"))
      }
    }
  }

  // Only a manual submission can write. A reviewed conflict must still match its preview.
  func submit(root: URL, address: String, content: String, base: String?,
    canManageStories: Bool = false) throws -> Submission {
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
      if !canManageStories { try Self.requireUnchangedStories(from: remote.content, in: content) }
    } else if base != nil {
      throw Issue(L("仓库中的同步分支已移除，未提交本机数据。"))
    }
    let data = try Vault.seal(content, password: pass)
    return .saved(try git.push(data, base: base ?? ""))
  }
}
