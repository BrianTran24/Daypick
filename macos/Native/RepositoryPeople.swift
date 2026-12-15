import Foundation

struct GitHubMember: Codable, Equatable, Identifiable, Sendable {
  let id: Int64
  let login: String
  var label: String { "@" + login }
  var fields: [String: Any] { ["id": id, "login": login] }
  var valid: Bool {
    id > 0 && id <= 9_007_199_254_740_991 &&
      login.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9_-]{0,99}$"#, options: .regularExpression) != nil
  }
}

struct ChangeAuthor: Decodable {
  let github: GitHubMember?
  let localName: String?
  var label: String { github?.label ?? localName.map { $0 + " · 本地" } ?? "未记录" }
}

struct MemberDirectory: Codable, Sendable {
  let path: String
  let viewer: GitHubMember
  let members: [GitHubMember]
  let fetched: Date
}

// The profile stays on this Mac. Only selected assignees and the author of
// each new event travel in encrypted backups. No token enters the workspace.
struct CollaborationProfile: Codable {
  var localName = String(NSUserName().prefix(40))
  var directory: MemberDirectory?

  var author: [String: Any] {
    if let viewer = directory?.viewer { return ["github": viewer.fields] }
    return ["localName": localName]
  }
  func save(to root: URL) throws {
    try JSONEncoder().encode(self).write(
      to: root.appendingPathComponent("collaboration.json"), options: .atomic)
  }
  static func load(from root: URL, repository: GitHubRepository?) -> Self {
    guard let data = try? Data(contentsOf: root.appendingPathComponent("collaboration.json")),
      var profile = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
    if let directory = profile.directory,
      directory.path.lowercased() != repository?.path.lowercased() ||
        !directory.viewer.valid || !directory.members.allSatisfy(\.valid)
    {
      profile.directory = nil
    }
    return profile
  }
}

private final class GitHubSession: NSObject, URLSessionTaskDelegate {
  static let shared = GitHubSession()
  let session = URLSession(configuration: .ephemeral)
  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

struct MemberService: Sendable {
  var secrets: any SyncSecrets = SyncKeychain(
    service: (Bundle.main.bundleIdentifier ?? "app.daypick.desktop") + ".github-members")
  var fetch: @Sendable (URLRequest) async throws -> (Data, URLResponse) = { request in
    try await GitHubSession.shared.session.data(for: request, delegate: GitHubSession.shared)
  }

  func load(_ repo: GitHubRepository, token: String) async throws -> MemberDirectory {
    guard token.hasPrefix("github_pat_") || token.hasPrefix("ghp_"),
      !token.contains(where: \.isWhitespace)
    else { throw Issue("请输入 GitHub 个人访问令牌。工作区加密口令不能用于此处。") }
    func get(_ path: String) async throws -> (Data, Bool) {
      var request = URLRequest(url: URL(string: "https://api.github.com/" + path)!)
      request.timeoutInterval = 18
      request.setValue("Daypick", forHTTPHeaderField: "User-Agent")
      request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
      request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
      let (data, response) = try await fetch(request)
      guard let http = response as? HTTPURLResponse else { throw Issue("GitHub 响应异常。") }
      switch http.statusCode {
      case 200: return (data, http.value(forHTTPHeaderField: "Link")?.contains("rel=\"next\"") == true)
      case 401: throw Issue("GitHub 令牌无效或已过期，请重新验证。")
      case 403, 404: throw Issue("无法读取协作者，请检查仓库权限、令牌授权范围或 GitHub 请求限额。")
      default: throw Issue("GitHub 暂时无法提供参与者列表，请稍后重试。")
      }
    }

    let decoder = JSONDecoder()
    let (account, _) = try await get("user")
    let viewer = try decoder.decode(GitHubMember.self, from: account)
    guard viewer.valid else { throw Issue("无法确认 GitHub 用户。") }
    var members = [GitHubMember]()
    var seen = Set<Int64>()
    var page = 1
    while true {
      try Task.checkCancellation()
      let (data, more) = try await get("repos/\(repo.path)/collaborators?per_page=100&page=\(page)")
      let rows = try decoder.decode([GitHubMember].self, from: data)
      members += rows.filter { $0.valid && seen.insert($0.id).inserted }
      guard more else { break }
      guard !rows.isEmpty && page < 100 else { throw Issue("参与者列表未能完整加载。") }
      page += 1
    }
    members.sort { $0.login.localizedCaseInsensitiveCompare($1.login) == .orderedAscending }
    return MemberDirectory(path: repo.path, viewer: viewer, members: members, fetched: Date())
  }
}

extension Store {
  func setLocalName(_ value: String) throws {
    let name = value.clean
    guard !name.isEmpty, name.utf16.count <= 40,
      name.rangeOfCharacter(from: .controlCharacters) == nil
    else { throw Issue("请输入 1 至 40 个字符的署名。") }
    var next = profile
    next.localName = name
    try next.save(to: root)
    profile = next
  }

  func refreshMembers(token: String = "") async throws {
    guard let repo = sync.repository else { throw Issue("请先连接 GitHub 仓库。") }
    guard !loadingMembers else { return }
    loadingMembers = true
    defer { loadingMembers = false }
    let secrets = memberService.secrets
    let entered = token.clean
    let credential: String
    if entered.isEmpty {
      let saved: String?
      do { saved = try await Task.detached { try secrets.read(repo.path) }.value }
      catch { throw Issue("无法从本机钥匙串读取 GitHub 令牌。") }
      guard let stored = saved else { throw Issue("请先验证 GitHub 身份。") }
      credential = stored
    } else {
      credential = entered
    }
    let directory = try await memberService.load(repo, token: credential)
    try Task.checkCancellation()
    guard sync.repository == repo else { throw Issue("仓库已切换，请重新选择。") }
    var next = profile
    next.directory = directory
    if !entered.isEmpty {
      do { try secrets.write(entered, for: repo.path) }
      catch { throw Issue("无法在本机钥匙串保存 GitHub 令牌。") }
    }
    try next.save(to: root)
    profile = next
    // Preserve a removed assignee until the user explicitly reassigns or clears the draft.
    let refreshed = Dictionary(uniqueKeysWithValues: directory.members.map { ($0.id, $0) })
    draftAssignees = draftAssignees.map { refreshed[$0.id] ?? $0 }
  }

  func clearMembers() throws {
    guard let directory = profile.directory else { return }
    var next = profile
    next.directory = nil
    do { try memberService.secrets.remove(directory.path) }
    catch { throw Issue("无法移除本机钥匙串中的 GitHub 令牌。") }
    profile = next
    draftAssignee = nil
    try next.save(to: root)
  }
}
