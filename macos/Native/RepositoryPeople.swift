import Foundation

struct MemberDirectory: Codable, Sendable {
  let path: String
  let viewer: GitHubMember
  let members: [GitHubMember]
  let fetched: Date
  var roles: [String: String]? = nil
}

// The profile stays on this Mac. Only selected assignees and the author of
// each new event travel in encrypted backups. No token enters the workspace.
struct CollaborationProfile: Codable {
  var localName = String(NSUserName().prefix(40))
  var directory: MemberDirectory?
  var otherDirectories: [MemberDirectory]?
  var joinedRepositories: [String: [String]]?
  // Local invitation provenance survives connecting via system Git. Never use
  // it to grant authorship, repository permissions or story ownership.
  var invitationConnections: [String: Int64]?
  // Browser identity is independent of each repository's verified roster.
  var browserAccount: GitHubMember?
  var browserClientID: String?
  var browserRepositories: [String]?

  var loginClientID: String {
    GitHubOAuth.bundledID.isEmpty ? browserClientID ?? "" : GitHubOAuth.bundledID
  }

  func usesBrowser(for address: String) -> Bool {
    guard browserAccount != nil, let repo = try? GitHubRepository(address),
      address == repo.https else { return false }
    return browserRepositories?.contains(repo.path.lowercased()) == true
  }

  var directories: [MemberDirectory] { [directory].compactMap { $0 } + (otherDirectories ?? []) }

  func members(for info: SyncInfo) -> MemberDirectory? {
    guard let path = info.repository?.path.lowercased() else { return nil }
    return directories.first { $0.path.lowercased() == path }
  }

  func accountID(for info: SyncInfo) -> Int64? {
    guard let path = info.repository?.path.lowercased() else { return nil }
    if let viewer = members(for: info)?.viewer { return viewer.id }
    if let id = invitationConnections?[path] { return id }
    if let address = info.address, usesBrowser(for: address) { return browserAccount?.id }
    // A legacy SSH/HTTPS connection alone does not identify a GitHub user.
    return nil
  }

  mutating func align(with workspace: Workspace) {
    let paths = Set(workspace.connections.compactMap { $0.repository?.path.lowercased() })
    invitationConnections = invitationConnections?.filter { paths.contains($0.key) }
    let kept = workspace.connections.compactMap { members(for: $0) }
    let path = workspace.currentConnection?.repository?.path.lowercased()
    directory = kept.first { $0.path.lowercased() == path }
    let others = kept.filter { $0.path.lowercased() != path }
    otherDirectories = others.isEmpty ? nil : others
  }
  // A dedicated invitation token never grants authorship or story ownership.
  var invitationAccount: GitHubMember?

  var author: ChangeAuthor {
    ChangeAuthor(github: directory?.viewer, localName: directory == nil ? localName : nil)
  }
  func save(to root: URL) throws {
    try JSONEncoder().encode(self).write(
      to: root.appendingPathComponent("collaboration.json"), options: .atomic)
  }
  static func load(from root: URL, workspace: Workspace?) -> Self {
    guard let data = try? Data(contentsOf: root.appendingPathComponent("collaboration.json")),
      var profile = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
    let valid = profile.directories.filter { $0.viewer.valid && $0.members.allSatisfy(\.valid) }
    profile.directory = nil
    profile.otherDirectories = valid
    if let workspace { profile.align(with: workspace) }
    if profile.invitationAccount?.valid != true { profile.invitationAccount = nil }
    if profile.browserAccount?.valid != true {
      profile.browserAccount = nil
      profile.browserRepositories = nil
    }
    return profile
  }
}

// Local names are presentation only. Never put them in the roster or task snapshots.
struct AssigneeChoice: Identifiable {
  let member: GitHubMember
  let label: String
  let available: Bool
  var id: Int64 { member.id }

  static func rows(directory: MemberDirectory?, localName: String, selection: [GitHubMember], search: String) -> [Self] {
    let members = directory?.members ?? []
    let ids = Set(members.map(\.id))
    let previous = selection.filter { !ids.contains($0.id) }
    let name = localName.clean
    let query = search.clean
    return (previous + members).compactMap { member in
      let isViewer = member.id == directory?.viewer.id
      let label = isViewer && !name.isEmpty ? name + " " + member.label : member.label
      guard query.isEmpty || label.localizedCaseInsensitiveContains(query) else { return nil }
      return Self(member: member, label: label, available: ids.contains(member.id))
    }
  }

  func toggle(in selection: inout [GitHubMember]) {
    if selection.contains(where: { $0.id == id }) {
      selection.removeAll { $0.id == id }
    } else if available {
      selection.append(member)
    }
  }
}

// Access metadata is confined to the local roster, never copied into task snapshots.
private struct CollaboratorRow: Decodable {
  let id: Int64
  let login: String
  let role_name: String?
  let permissions: [String: Bool]?
  var user: GitHubMember { GitHubMember(id: id, login: login) }
  var role: String {
    if let role_name, !role_name.isEmpty { return role_name }
    return ["admin", "maintain", "push", "triage", "pull"].first { permissions?[$0] == true } ?? ""
  }
}

struct RepositoryInvitation: Decodable, Identifiable, Sendable {
  let id: Int64
  let invitee: GitHubMember?
  let permissions: String?
  var label: String { invitee?.label ?? L("邀请 #%1$@", id) }
}

enum InvitationAction: Identifiable {
  case send(GitHubMember)
  case cancel(RepositoryInvitation)
  var id: String {
    switch self {
    case .send(let user): "send-\(user.id)"
    case .cancel(let invitation): "cancel-\(invitation.id)"
    }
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

enum CollaborationTokenKind: CaseIterable {
  case fineGrained, classic

  func creationURL(for repo: GitHubRepository) -> URL {
    var page = URLComponents(string: "https://github.com")!
    switch self {
    case .fineGrained:
      // GitHub can preselect the resource owner, but not an individual repository.
      page.path = "/settings/personal-access-tokens/new"
      page.queryItems = [
        URLQueryItem(name: "name", value: "Daypick " + repo.name.prefix(32)),
        URLQueryItem(name: "description", value: "Daypick collaborators for " + repo.path),
        URLQueryItem(name: "target_name", value: repo.owner),
        URLQueryItem(name: "metadata", value: "read"),
        URLQueryItem(name: "expires_in", value: "30")
      ]
    case .classic:
      page.path = "/settings/tokens/new"
      page.queryItems = [
        URLQueryItem(name: "description", value: "Daypick collaborators"),
        URLQueryItem(name: "scopes", value: "repo,read:org")
      ]
    }
    return page.url!
  }
}

struct MemberService: Sendable {
  var browserSecrets: any SyncSecrets = SyncKeychain(
    service: (Bundle.main.bundleIdentifier ?? "app.daypick.desktop") + ".github-oauth", scope: .account)
  var secrets: any SyncSecrets = SyncKeychain(
    service: (Bundle.main.bundleIdentifier ?? "app.daypick.desktop") + ".github-members")
  var invitationSecrets: any SyncSecrets = SyncKeychain(
    service: (Bundle.main.bundleIdentifier ?? "app.daypick.desktop") + ".github-invitations", scope: .account)
  var fetch: @Sendable (URLRequest) async throws -> (Data, URLResponse) = { request in
    try await GitHubSession.shared.session.data(for: request, delegate: GitHubSession.shared)
  }

  func request(
    _ path: String, token: String, method: String = "GET", accepting: [Int] = [200]
  ) async throws -> (data: Data, status: Int, more: Bool) {
    guard token.hasPrefix("github_pat_") || token.hasPrefix("ghp_") || token.hasPrefix("gho_"),
      !token.contains(where: \.isWhitespace)
    else { throw Issue(L("请输入 GitHub 个人访问令牌。工作区加密口令不能用于此处。")) }
    try Task.checkCancellation()
    guard let url = URL(string: "https://api.github.com/" + path) else { throw Issue(L("GitHub 地址无效。")) }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
    request.httpMethod = method
    request.setValue("Daypick", forHTTPHeaderField: "User-Agent")
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    if method == "PUT" {
      // GitHub defaults to write access and requires zero length when omitting parameters.
      request.setValue("0", forHTTPHeaderField: "Content-Length")
    }
    let (data, response) = try await fetch(request)
    guard let http = response as? HTTPURLResponse else { throw Issue(L("GitHub 响应异常。")) }
    let status = http.statusCode
    if accepting.contains(status) {
      return (data, status, http.value(forHTTPHeaderField: "Link")?.contains("rel=\"next\"") == true)
    }
    if status == 429 || http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" {
      throw Issue(L("GitHub 请求次数已达上限，请稍后重试。"))
    }
    switch status {
    case 401: throw Issue(L("GitHub 令牌无效或已过期，请重新验证。"))
    case 404 where path.hasPrefix("user/repository_invitations/"):
      throw Issue(L("邀请已失效或无法访问，请刷新收到的邀请。"))
    case 403 where path.hasPrefix("user/repository_invitations"), 404 where path.hasPrefix("user/repository_invitations"):
      throw Issue(L("无法访问收到的邀请，请检查邀请令牌的权限。"))
    case 404 where path.hasPrefix("users/"): throw Issue(L("找不到该 GitHub 用户，请检查用户名。"))
    case 404 where method == "DELETE": throw Issue(L("邀请可能已失效或被接受，请刷新列表。"))
    case 403, 404:
      if method != "GET" || path.contains("/invitations?") {
        throw Issue(L("请确认账号有仓库管理权限，令牌已授权此仓库的「Administration」读写，并检查组织的邀请限制。"))
      }
      throw Issue(L("无法读取 GitHub 数据，请检查仓库和令牌权限。"))
    case 422: throw Issue(L("GitHub 未接受邀请，请刷新列表并检查用户名、邀请限额及组织限制。"))
    default: throw Issue(L("GitHub 无法完成操作，请刷新后再试。"))
    }
  }

  func pages<Row: Decodable>(_ path: String, token: String, as: Row.Type) async throws -> [Row] {
    var result = [Row]()
    for page in 1...100 {
      let response = try await request("\(path)?per_page=100&page=\(page)", token: token)
      let rows = try JSONDecoder().decode([Row].self, from: response.data)
      result += rows
      if !response.more { return result }
      if rows.isEmpty { break }
    }
    throw Issue(L("GitHub 列表未能完整加载。"))
  }

  func viewer(token: String) async throws -> GitHubMember {
    let account = try await request("user", token: token)
    let viewer = try JSONDecoder().decode(GitHubMember.self, from: account.data)
    guard viewer.valid else { throw Issue(L("无法确认 GitHub 用户。")) }
    return viewer
  }

  func load(_ repo: GitHubRepository, token: String) async throws -> MemberDirectory {
    let viewer = try await viewer(token: token)
    let rows = try await pages("repos/\(repo.path)/collaborators", token: token, as: CollaboratorRow.self)
    var roles = [String: String]()
    var members = [GitHubMember]()
    for row in rows {
      let user = row.user
      guard user.valid, roles[String(user.id)] == nil else { continue }
      roles[String(user.id)] = row.role
      members.append(user)
    }
    members.sort { $0.login.localizedCaseInsensitiveCompare($1.login) == .orderedAscending }
    return MemberDirectory(path: repo.path, viewer: viewer, members: members, fetched: Date(), roles: roles)
  }

  func pending(_ repo: GitHubRepository, token: String) async throws -> [RepositoryInvitation] {
    var seen = Set<Int64>()
    return try await pages("repos/\(repo.path)/invitations", token: token, as: RepositoryInvitation.self)
      .filter { $0.id > 0 && seen.insert($0.id).inserted }
  }

  func lookup(_ text: String, token: String) async throws -> GitHubMember {
    let login = text.clean.hasPrefix("@") ? String(text.clean.dropFirst()) : text.clean
    guard !login.hasPrefix("github_pat_"), !login.hasPrefix("ghp_"),
      login.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,99}$"#, options: .regularExpression) != nil
    else { throw Issue(L("请输入完整的 GitHub 用户名。")) }
    let response = try await request("users/\(login)", token: token)
    let account = try JSONDecoder().decode(GitHubMember.self, from: response.data)
    guard account.valid, account.login.caseInsensitiveCompare(login) == .orderedSame else {
      throw Issue(L("GitHub 账号已变更，请重新查找。"))
    }
    return account
  }

  fileprivate func apply(_ action: InvitationAction, repo: GitHubRepository, token: String) async throws -> String {
    let path = "repos/\(repo.path)"
    switch action {
    case .send(let user):
      guard user.valid else { throw Issue(L("GitHub 账号无效。")) }
      let response = try await request("\(path)/collaborators/\(user.login)", token: token,
        method: "PUT", accepting: [201, 204])
      return response.status == 201 ? L("已邀请 %1$@，等待对方接受。", user.label) : L("GitHub 已确认 %1$@ 有仓库访问权限。", user.label)
    case .cancel(let invitation):
      guard invitation.id > 0 else { throw Issue(L("邀请编号无效。")) }
      _ = try await request("\(path)/invitations/\(invitation.id)", token: token,
        method: "DELETE", accepting: [204])
      return L("已撤销给 %1$@ 的邀请。", invitation.label)
    }
  }
}

extension Store {
  func setLocalName(_ value: String) throws {
    let name = value.clean
    guard !name.isEmpty, name.utf16.count <= 40,
      name.rangeOfCharacter(from: .controlCharacters) == nil
    else { throw Issue(L("请输入 1 至 40 个字符的署名。")) }
    var next = profile
    next.localName = name
    try next.save(to: root)
    profile = next
  }

  func memberToken(for repo: GitHubRepository) async throws -> String {
    let secrets = memberService.secrets
    let saved: String?
    do { saved = try await Task.detached { try secrets.read(repo.path) }.value }
    catch { throw Issue(L("无法从本机钥匙串读取 GitHub 令牌。")) }
    guard let saved else { throw Issue(L("请先验证 GitHub 身份。")) }
    guard sync.repository == repo, profile.directory?.path.lowercased() == repo.path.lowercased()
    else { throw Issue(L("仓库已切换，请重新打开协作者管理。")) }
    return saved
  }

  func manageInvitation(_ action: InvitationAction, for repo: GitHubRepository) async throws -> String {
    let token = try await memberToken(for: repo)
    guard let viewer = profile.directory?.viewer else { throw Issue(L("请先验证 GitHub 身份。")) }
    // GitHub's add endpoint can also change an existing collaborator's role.
    // Recheck the confirmed identity and both lists immediately before a write.
    let current = try await memberService.pending(repo, token: token)
    switch action {
    case .send(let user):
      guard !current.contains(where: { $0.invitee?.id == user.id }) else {
        throw Issue(L("该用户已有待接受的邀请，请刷新列表。"))
      }
      let found = try await memberService.lookup(user.login, token: token)
      guard found == user else { throw Issue(L("GitHub 账号已变更，请重新查找。")) }
      let directory = try await memberService.load(repo, token: token)
      guard directory.viewer.id == viewer.id else { throw Issue(L("GitHub 身份已更换，请重新验证。")) }
      guard viewer.id != user.id, !directory.members.contains(where: {
        $0.id == user.id || $0.login.caseInsensitiveCompare(user.login) == .orderedSame
      }) else { throw Issue(L("该用户已经是仓库协作者，无需邀请。")) }
    case .cancel(let invitation):
      guard current.contains(where: {
        $0.id == invitation.id && $0.invitee?.id == invitation.invitee?.id
      }) else { throw Issue(L("邀请可能已失效或被接受，请刷新列表。")) }
    }
    try Task.checkCancellation()
    guard sync.repository == repo, profile.directory?.viewer.id == viewer.id else {
      throw Issue(L("仓库或账号已切换，请重新打开协作者管理。"))
    }
    return try await memberService.apply(action, repo: repo, token: token)
  }

  func refreshMembers(token: String = "") async throws {
    guard let repo = sync.repository else { throw Issue(L("请先连接 GitHub 仓库。")) }
    guard !loadingMembers else { return }
    loadingMembers = true
    defer { loadingMembers = false }
    let entered = token.clean
    let credential = entered.isEmpty ? try await memberToken(for: repo) : entered
    let directory = try await memberService.load(repo, token: credential)
    try Task.checkCancellation()
    guard sync.repository == repo else { throw Issue(L("仓库已切换，请重新选择。")) }
    var next = profile
    next.directory = directory
    if !entered.isEmpty {
      do { try memberService.secrets.write(entered, for: repo.path) }
      catch { throw Issue(L("无法在本机钥匙串保存 GitHub 令牌。")) }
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
    catch { throw Issue(L("无法移除本机钥匙串中的 GitHub 令牌。")) }
    profile = next
    draftAssignee = nil
    try next.save(to: root)
  }
}
