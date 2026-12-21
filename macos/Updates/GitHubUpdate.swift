import Foundation

// No task repository, collaboration credentials or workspace state enter these requests.
struct GitHubUpdate {
  static let repository = "ltfishchan/Daypick"
  static let archive = "Daypick-macOS.zip"
  static let website = URL(string: "https://github.com/" + repository + "/releases")!
  static let maximumBytes = 64 * 1024 * 1024

  enum Check {
    case current(String)
    case needsAccess(String, tag: String?)
    case available(Download)

    var availableTag: String? {
      switch self {
      case .available(let release): release.tag
      case .needsAccess(_, let tag): tag
      case .current: nil
      }
    }
  }

  func checkVersion(current: AppVersion? = .installed) async throws -> Check {
    guard let current else { throw UpdateIssue.message(L("Couldn’t identify the installed version.")) }
    do {
      let result = try await latest(allowSSH: true)
      try Task.checkCancellation()
      guard let tag = result.tag, let version = AppVersion(tag) else {
        return .current(L("No stable release tags are available yet."))
      }
      guard version > current else { return .current(L("You’re up to date.")) }
      if result.viaSSH {
        return .needsAccess(L("Version %1$@ is available. Separate authorization is required to download a private release.", tag), tag: tag)
      }
      return .available(try await release(tag))
    } catch UpdateIssue.access {
      return .needsAccess(UpdateIssue.access.localizedDescription, tag: nil)
    }
  }

  struct Asset: Decodable {
    let id: Int64
    let name, state: String
    let size: Int
  }
  struct Release: Decodable {
    let tag_name: String
    let draft, prerelease: Bool
    let assets: [Asset]
  }
  struct Download {
    let tag: String
    let zip, signature: Asset
  }
  private struct Tag: Decodable { let name: String }
  typealias Fetch = (URLRequest) async throws -> (Data, Int)
  let token: String
  let fetch: Fetch
  let ssh: () throws -> [String]

  init(token: String = "", fetch: @escaping Fetch = GitHubUpdate.request,
    ssh: @escaping () throws -> [String] = GitHubUpdate.privateTags) {
    self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
    self.fetch = fetch
    self.ssh = ssh
  }

  static func privateTags() throws -> [String] {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let remote = "git@github.com:" + repository + ".git"
    return try GitStore(folder: directory, remote: remote).versionTags()
  }

  static func request(_ request: URLRequest) async throws -> (Data, Int) {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForResource = 120
    let session = URLSession(configuration: config, delegate: ReleaseRedirects(), delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    let (url, response) = try await session.download(for: request)
    defer { try? FileManager.default.removeItem(at: url) }
    guard let http = response as? HTTPURLResponse else { throw UpdateIssue.message(L("GitHub returned an invalid response.")) }
    guard http.statusCode == 200 else { return (Data(), http.statusCode) }
    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max
    guard size <= maximumBytes else { throw UpdateIssue.message(L("The file from GitHub is too large.")) }
    return (try Data(contentsOf: url, options: .mappedIfSafe), http.statusCode)
  }

  private func get(_ path: String, binary: Bool = false) async throws -> Data {
    try Task.checkCancellation()
    let endpoint = URL(string: "https://api.github.com/repos/\(Self.repository)/\(path)")!
    var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
    request.setValue("Daypick-macOS", forHTTPHeaderField: "User-Agent")
    request.setValue(binary ? "application/octet-stream" : "application/vnd.github+json", forHTTPHeaderField: "Accept")
    if !token.isEmpty { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
    let (data, status) = try await fetch(request)
    switch status {
    case 200: return data
    case 401: throw UpdateIssue.access
    case 404 where path.hasPrefix("tags?"): throw UpdateIssue.access
    case 404: throw UpdateIssue.message(L("No stable release is available for this tag, or your account can’t access the assets."))
    case 403, 429: throw UpdateIssue.message(L("GitHub temporarily restricted access. Check read permissions or try again later."))
    default: throw UpdateIssue.message(L("Can’t access GitHub (HTTP %1$@).", status))
    }
  }

  // Tag listing order is independent of numeric version order.
  func latest(allowSSH: Bool) async throws -> (tag: String?, viaSSH: Bool) {
    var names = [String]()
    do {
      for page in 1...100 {
        let data = try await get("tags?per_page=100&page=\(page)")
        let rows = try JSONDecoder().decode([Tag].self, from: data)
        names.append(contentsOf: rows.map(\.name))
        if rows.count < 100 { return (AppVersion.latest(names), false) }
      }
      throw UpdateIssue.message(L("Too many release tags to identify the latest version reliably."))
    } catch UpdateIssue.access where allowSSH && token.isEmpty {
      do { return (try AppVersion.latest(ssh()), true) }
      catch { throw UpdateIssue.access }
    }
  }

  func release(_ tag: String) async throws -> Download {
    guard AppVersion(tag) != nil else { throw UpdateIssue.message(L("Invalid version tag.")) }
    let info = try await get("releases/tags/" + tag)
    let record = try JSONDecoder().decode(Release.self, from: info)
    guard record.tag_name == tag, !record.draft, !record.prerelease else {
      throw UpdateIssue.message(L("This version hasn’t been released yet."))
    }
    func asset(_ name: String) throws -> Asset {
      let matches = record.assets.filter { $0.name == name && $0.state == "uploaded" }
      guard matches.count == 1, let file = matches.first, file.id > 0, file.size > 0,
        file.size <= Self.maximumBytes else { throw UpdateIssue.message(L("The release is missing a valid %1$@.", name)) }
      return file
    }
    return try Download(tag: tag, zip: asset(Self.archive), signature: asset(Self.archive + ".sig"))
  }

  func download(_ release: Download) async throws -> (Data, Data) {
    guard release.signature.size == 64 else { throw UpdateIssue.message(L("Invalid update signature length.")) }
    func file(_ asset: Asset) async throws -> Data {
      let bytes = try await get("releases/assets/\(asset.id)", binary: true)
      guard bytes.count == asset.size else { throw UpdateIssue.message(L("Incomplete download. Try again.")) }
      return bytes
    }
    let signature = try await file(release.signature)
    return (try await file(release.zip), signature)
  }
}

final class ReleaseRedirects: NSObject, URLSessionTaskDelegate {
  static func checked(_ request: URLRequest) -> URLRequest? {
    guard request.httpMethod == "GET", let url = request.url, url.scheme == "https", let host = url.host?.lowercased(),
      url.user == nil, url.password == nil, url.port == nil || url.port == 443,
      host == "api.github.com" || host == "github.com" || host.hasSuffix(".githubusercontent.com")
    else { return nil }
    // Repository transfers redirect to api.github.com/repositories/<id>. Never forward credentials.
    var clean = request
    clean.setValue(nil, forHTTPHeaderField: "Authorization")
    clean.setValue(nil, forHTTPHeaderField: "Cookie")
    clean.httpShouldHandleCookies = false
    return clean
  }

  func urlSession(_ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(Self.checked(request))
  }
}
