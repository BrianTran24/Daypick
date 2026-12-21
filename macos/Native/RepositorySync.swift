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
      throw Issue(L("Can’t read the encryption passphrase. Check Keychain on this Mac."))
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
        throw Issue(L("Can’t read the encryption passphrase. Check Keychain on this Mac."))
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
    guard status == errSecSuccess else { throw Issue(L("Can’t save the encryption passphrase in Keychain.")) }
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
    let failure = Issue(L("Can’t remove the GitHub token from Keychain."))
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
        throw Issue(L("Can’t remove the sync passphrase from Keychain."))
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
    var errorDescription: String? { L("Can’t read the encryption passphrase. Check Keychain on this Mac.") }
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
        throw Issue(L("Can’t read the encryption passphrase. Check Keychain on this Mac."))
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
      guard let id = Int64(address), id > 0 else { throw Issue(L("Couldn’t verify the GitHub user.")) }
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

struct SyncService: Sendable {
  var secrets: any SyncSecrets = SyncKeychain()
  var allowsKeychainInteraction = true
  var open: @Sendable (URL, String) throws -> GitStore = { try GitStore(root: $0, address: $1) }

  struct NeedsPassword: LocalizedError {
    var errorDescription: String? { L("Reenter the workspace passphrase.") }
  }

  func password(_ address: String, typed: String = "") throws -> String {
    if !typed.isEmpty { return typed }
    guard let saved = try secrets.read(address, allowingInteraction: allowsKeychainInteraction)
    else { throw NeedsPassword() }
    return saved
  }

  func commonBase(root: URL, info: SyncInfo, password typed: String) throws -> String {
    guard let address = info.address, let head = info.head else {
      throw Issue(L("No common sync version was found. Export a local backup first. Both copies have been preserved."))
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
      throw Issue(L("Merge stopped because the last synced content couldn’t be verified."))
    }
    return base
  }

  // Edits pending across an account switch can bypass the menu.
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
      throw Issue(L("Sync stopped because a shared story is missing on this Mac. Only the repository owner can delete shared stories."))
    }
    for line in updates {
      // Only an explicitly confirmed new story may extend a collaborator's scope.
      if line.story == story && original[line.story] == nil { continue }
      guard let previous = original[line.story]?.first, line.name == previous.name,
        line.nameChangedAt == previous.nameChangedAt else {
        throw Issue(L("Only the repository owner can rename a shared story."))
      }
    }
  }

}
