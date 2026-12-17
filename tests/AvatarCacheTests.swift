import Foundation
import ImageIO

private actor AvatarServer {
  var requests = [URL]()
  private let data: Data?

  init(_ data: Data?) { self.data = data }

  func get(_ url: URL) async throws -> Data {
    requests.append(url)
    await Task.yield()
    try Task.checkCancellation()
    guard let data else { throw URLError(.notConnectedToInternet) }
    return data
  }
}

extension NativeTests {
  @MainActor static func checkAvatarCache(root: URL) async throws {
    func png(_ width: Int) -> Data {
      let context = CGContext(data: nil, width: width, height: width, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      context.fill(CGRect(x: 0, y: 0, width: width, height: width))
      let bytes = NSMutableData()
      let sink = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil)!
      CGImageDestinationAddImage(sink, context.makeImage()!, nil)
      precondition(CGImageDestinationFinalize(sink))
      return bytes as Data
    }
    let folder = root.appending(path: "avatar-cache")
    func cache(_ server: AvatarServer) -> AvatarCache {
      AvatarCache(folder: folder) { url in try await server.get(url) }
    }
    let repo = try GitHubRepository("Example/Work")
    let owner = GitHubMember(id: 42, login: "example")
    let viewer = GitHubMember(id: 123, login: "guest")
    let directory = MemberDirectory(path: repo.path, viewer: viewer, members: [viewer, owner], fetched: Date())
    let repositoryAvatar = AvatarSource(repository: repo, directory: directory)
    let member = AvatarSource(member: owner)
    // The menu follows the signed-in person even when the new repository has no roster.
    let local = root.appending(path: "account-avatar")
    let store = Store(root: local)
    precondition(store.accountAvatar == nil)
    store.profile.invitationAccount = viewer
    precondition(store.accountAvatar == nil)
    store.profile.browserAccount = viewer
    try store.profile.save(to: local)
    let expected = AvatarSource(member: viewer)
    precondition(store.accountAvatar?.key == expected.key && store.accountAvatar?.initial == "G")
    precondition(store.change("project", ["name": "Shared project"]))
    let story = store.workspace!.space.storyID
    precondition(store.setRepository((repo.ssh, false)))
    precondition(store.workspace!.sharingCurrentStory && store.sync.repository == repo)
    precondition(store.accountAvatar?.url == expected.url && store.verifiedViewer == nil)
    let restoredStore = Store(root: local)
    precondition(restoredStore.accountAvatar?.key == expected.key)
    precondition(!restoredStore.sync.isOwner(restoredStore.verifiedViewer))
    store.profile.directory = directory
    store.profile.invitationAccount = nil
    precondition(store.accountAvatar?.key == expected.key && store.accountAvatar?.key != repositoryAvatar.key)
    precondition(store.sync.otherOwner(of: story, viewer: store.verifiedViewer) == repo)
    store.profile.directory = nil
    store.profile.browserAccount = nil
    precondition(store.accountAvatar == nil && store.sync.repository == repo)
    print("Account avatar before and after linking, restart, roster and sign-out passed")

    let firstImage = png(160)
    let network = AvatarServer(firstImage)
    let first = cache(network)
    let entry = first.entry(for: member)
    precondition(entry === first.entry(for: repositoryAvatar))
    precondition(entry === first.entry(for: AvatarSource(member: GitHubMember(id: 42, login: "renamed"))))
    precondition(entry !== first.entry(for: AvatarSource(member: GitHubMember(id: 43, login: "example"))))
    let organization = AvatarSource(repository: try GitHubRepository("Acme/App"), directory: directory)
    let otherRepo = AvatarSource(repository: try GitHubRepository("acme/Docs"), directory: nil)
    precondition(first.entry(for: organization) === first.entry(for: otherRepo))
    precondition(organization.url.absoluteString == "https://github.com/Acme.png?size=80")

    // A disappearing cell must not cancel a request shared by visible cells.
    let disappearing = Task { await first.load(entry) }
    disappearing.cancel()
    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<25 {
        group.addTask { @MainActor in await first.load(first.entry(for: repositoryAvatar)) }
      }
    }
    await disappearing.value
    precondition(entry.image?.width == 80)
    await first.load(entry)
    let requests = await network.requests
    precondition(requests.map(\.absoluteString) == ["https://avatars.githubusercontent.com/u/42?s=80"])

    let file = folder.appending(path: member.key)
    let offline = AvatarServer(nil)
    let restart = cache(offline)
    let restored = restart.entry(for: repositoryAvatar)
    await restart.load(restored)
    let reads = await offline.requests
    precondition(restored.image?.width == 80 && reads.isEmpty)

    let old = Date().addingTimeInterval(-25 * 3600)
    try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
    let stale = cache(offline)
    let fallback = stale.entry(for: member)
    await stale.load(fallback)
    await stale.load(fallback)
    let retries = await offline.requests
    precondition(retries.count == 1 && fallback.image?.width == 80)
    let invalid = cache(AvatarServer(Data("invalid response".utf8)))
    await invalid.load(invalid.entry(for: member))
    let intact = try Data(contentsOf: file)
    precondition(intact == firstImage)

    let updated = png(32)
    let online = AvatarServer(updated)
    let refreshed = cache(online)
    let fresh = refreshed.entry(for: member)
    await refreshed.load(fresh)
    let newBytes = try Data(contentsOf: file)
    precondition(fresh.image?.width == 32 && newBytes == updated)
    try Data("damaged".utf8).write(to: file)
    let recovery = cache(online)
    let repaired = recovery.entry(for: member)
    await recovery.load(repaired)
    let repairedBytes = try Data(contentsOf: file)
    let downloads = await online.requests
    precondition(downloads.count == 2 && repairedBytes == updated && repaired.image != nil)
    print("Shared GitHub avatars, single download, disk reuse, stale fallback, refresh and repair passed")
  }
}
