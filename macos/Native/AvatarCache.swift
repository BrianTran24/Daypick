import Foundation
import ImageIO
import Observation

// Use the stable GitHub ID across renames and display sizes. An organization or
// an owner outside the verified directory may only have a public login.
struct AvatarSource: Sendable {
  let key: String
  let url: URL
  let initial: String

  init(member: GitHubMember) {
    initial = member.login.prefix(1).uppercased()
    key = "id-\(member.id)"
    url = URL(string: "https://avatars.githubusercontent.com/u/\(member.id)?s=80")!
  }

  init(repository repo: GitHubRepository, directory: MemberDirectory?) {
    if let directory, directory.path.caseInsensitiveCompare(repo.path) == .orderedSame {
      func matches(_ user: GitHubMember) -> Bool {
        user.login.caseInsensitiveCompare(repo.owner) == .orderedSame
      }
      if let owner = matches(directory.viewer) ? directory.viewer : directory.members.first(where: matches) {
        self = AvatarSource(member: owner)
        return
      }
    }
    initial = repo.owner.prefix(1).uppercased()
    key = "owner-" + repo.owner.lowercased()
    url = repo.avatarURL
  }
}

extension Store {
  // Use the same verified account as the invitation menu, independent of story ownership.
  var accountAvatar: AvatarSource? { inbox.viewer.map(AvatarSource.init(member:)) }
}

@MainActor final class AvatarCache {
  static let shared = AvatarCache(folder: URL.cachesDirectory
    .appending(path: Bundle.main.bundleIdentifier ?? "app.daypick.desktop")
    .appending(path: "GitHubAvatars"))

  @Observable final class Entry {
    let source: AvatarSource
    fileprivate(set) var image: CGImage?
    @ObservationIgnored fileprivate var retryAfter = Date.distantPast
    fileprivate init(_ source: AvatarSource) { self.source = source }
  }

  private let lifetime: TimeInterval = 24 * 3600
  private let memory = NSCache<NSString, Entry>()
  private var loading = [String: Entry]()
  private let files: AvatarFiles

  init(folder: URL, download: @escaping @Sendable (URL) async throws -> Data = { try await AvatarFiles.fetch($0) }) {
    files = AvatarFiles(folder: folder, download: download)
    memory.countLimit = 256
  }

  func entry(for source: AvatarSource) -> Entry {
    if let entry = loading[source.key] ?? memory.object(forKey: source.key as NSString) { return entry }
    let entry = Entry(source)
    memory.setObject(entry, forKey: source.key as NSString)
    return entry
  }

  // The request belongs to the account. Removing one card must not cancel the
  // load for other views observing the same entry.
  func load(_ entry: Entry) async {
    let source = entry.source
    guard entry.retryAfter <= Date(), loading[source.key] == nil else { return }
    loading[source.key] = entry
    await Task {
      if entry.image == nil, let cached = await files.read(source) {
        entry.image = cached.image
        entry.retryAfter = cached.date.addingTimeInterval(lifetime)
      }
      if entry.retryAfter <= Date() {
        if let image = await files.refresh(source) {
          entry.image = image
          entry.retryAfter = Date().addingTimeInterval(lifetime)
        } else {
          entry.retryAfter = Date().addingTimeInterval(5 * 60)
        }
      }
      memory.setObject(entry, forKey: source.key as NSString)
      loading[source.key] = nil
    }.value
  }
}

// Only public image bytes go into the system cache, outside workspace backups.
private actor AvatarFiles {
  let folder: URL
  let download: @Sendable (URL) async throws -> Data
  private var writesUntilTrim = 0
  private static let session = URLSession(configuration: .ephemeral)

  init(folder: URL, download: @escaping @Sendable (URL) async throws -> Data) {
    self.folder = folder
    self.download = download
  }

  static func fetch(_ url: URL) async throws -> Data {
    let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    let (data, response) = try await session.data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200,
      response.mimeType?.hasPrefix("image/") == true else { throw URLError(.badServerResponse) }
    return data
  }

  private func decode(_ bytes: Data) -> CGImage? {
    guard bytes.count <= 512 * 1024,
      let source = CGImageSourceCreateWithData(bytes as CFData, nil),
      CGImageSourceGetStatus(source) == .statusComplete else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(source, 0, [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: 80,
      kCGImageSourceShouldCacheImmediately: true
    ] as CFDictionary)
  }

  func read(_ source: AvatarSource) -> (image: CGImage, date: Date)? {
    let url = folder.appending(path: source.key)
    guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
      let bytes = try? Data(contentsOf: url), let image = decode(bytes) else { return nil }
    return (image, date)
  }

  func refresh(_ source: AvatarSource) async -> CGImage? {
    guard let data = try? await download(source.url), let image = decode(data) else { return nil }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try? data.write(to: folder.appending(path: source.key), options: .atomic)
    if writesUntilTrim == 0 {
      trim()
      writesUntilTrim = 32
    }
    writesUntilTrim -= 1
    return image
  }

  private func trim() {
    let keys: Set<URLResourceKey> = [.contentModificationDateKey]
    guard let files = try? FileManager.default.contentsOfDirectory(at: folder,
      includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles), files.count > 256 else { return }
    let entries = files.compactMap { file -> (URL, Date)? in
      guard file.lastPathComponent.hasPrefix("id-") || file.lastPathComponent.hasPrefix("owner-"),
        let date = try? file.resourceValues(forKeys: keys).contentModificationDate else { return nil }
      return (file, date)
    }
    for (file, _) in entries.sorted(by: { $0.1 > $1.1 }).dropFirst(256) {
      try? FileManager.default.removeItem(at: file)
    }
  }
}
