import Foundation

/// GitHub OAuth device authorization. Only the short user code goes to the UI.
struct GitHubOAuth: Sendable {
  enum Access: String {
    case invitations = "repo:invite"
    case repository = "repo"
    case collaboration = "repo read:org"

    func isGranted(by scope: String) -> Bool {
      let scopes = Set(scope.split { $0 == "," || $0.isWhitespace })
      switch self {
      case .invitations: return scopes.contains("repo:invite") || scopes.contains("repo")
      case .repository: return scopes.contains("repo")
      case .collaboration:
        return scopes.contains("repo") && !scopes.isDisjoint(with: ["read:org", "write:org", "admin:org"])
      }
    }
  }
  static let signInAccess: Access = .collaboration
  static let verificationURL = URL(string: "https://github.com/login/device")!
  static var bundledID: String {
    Bundle.main.object(forInfoDictionaryKey: "DaypickGitHubClientID") as? String ?? ""
  }

  static func validID(_ id: String) -> Bool {
    (12...32).contains(id.utf8.count) && id.utf8.allSatisfy {
      (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
    }
  }

  let clientID: String
  let access: Access
  let fetch: @Sendable (URLRequest) async throws -> (Data, URLResponse)
  var wait: @Sendable (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }

  private struct Reply: Decodable {
    let error, user_code, device_code, verification_uri: String?
    let expires_in, interval: Int?
    let access_token, token_type, scope: String?
  }

  private var invalid: Issue { Issue(L("Invalid authorization response from GitHub. Try again.")) }
  private var expired: Issue { Issue(L("This code has expired. Sign in again.")) }

  private func post(_ path: String, _ fields: [String: String]) async throws -> Reply {
    try Task.checkCancellation()
    var request = URLRequest(url: URL(string: "https://github.com/login/" + path)!,
      cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
    request.httpMethod = "POST"
    request.httpShouldHandleCookies = false
    request.setValue("Daypick", forHTTPHeaderField: "User-Agent")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    var form = URLComponents()
    form.queryItems = [URLQueryItem(name: "client_id", value: clientID)] +
      fields.map { URLQueryItem(name: $0.key, value: $0.value) }
    request.httpBody = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
    let (data, response) = try await fetch(request)
    try Task.checkCancellation()
    guard let http = response as? HTTPURLResponse, http.url == request.url else { throw invalid }
    if http.statusCode == 429 { throw Issue(L("GitHub’s rate limit was reached. Try again later.")) }
    guard data.count <= 32_768, let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw invalid }
    switch reply.error {
    case "access_denied": throw Issue(L("GitHub authorization canceled."))
    case "expired_token": throw expired
    case "device_flow_disabled", "incorrect_client_credentials":
      throw Issue(L("Check the Client ID and enable Device Flow in your GitHub OAuth App."))
    case "authorization_pending", "slow_down", nil: break
    default: throw invalid
    }
    guard http.statusCode == 200 || (http.statusCode == 400 && reply.error != nil) else { throw invalid }
    return reply
  }

  func authorize(showCode: @MainActor (String) -> Void) async throws -> String {
    guard Self.validID(clientID) else {
      throw Issue(L("Check the Client ID and enable Device Flow in your GitHub OAuth App."))
    }
    let start = ContinuousClock.now
    let grant = try await post("device/code", ["scope": access.rawValue])
    guard grant.error == nil, grant.verification_uri == Self.verificationURL.absoluteString,
      let code = grant.user_code, code.range(of: #"^[A-Z0-9]{4}-[A-Z0-9]{4}$"#, options: .regularExpression) != nil,
      let device = grant.device_code, !device.isEmpty,
      let lifetime = grant.expires_in, (1...3600).contains(lifetime),
      var interval = grant.interval, (1...lifetime).contains(interval)
    else { throw invalid }
    let deadline = start.advanced(by: .seconds(lifetime))
    await showCode(code)
    while ContinuousClock.now < deadline {
      try Task.checkCancellation()
      guard ContinuousClock.now.advanced(by: .seconds(interval)) < deadline else { throw expired }
      try await wait(interval)
      guard ContinuousClock.now < deadline else { throw expired }
      let result = try await post("oauth/access_token", [
        "device_code": device, "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
      ])
      guard ContinuousClock.now < deadline else { throw expired }
      if result.error == "authorization_pending" { continue }
      if result.error == "slow_down" {
        interval = max(interval + 5, result.interval ?? 0)
        guard interval <= lifetime else { throw expired }
        continue
      }
      guard result.token_type?.lowercased() == "bearer", let token = result.access_token,
        token.hasPrefix("gho_"), token.count > 4, !token.contains(where: \.isWhitespace) else { throw invalid }
      guard access.isGranted(by: result.scope ?? "") else {
        throw Issue(L("GitHub did not grant the required permissions. Authorize again."))
      }
      return token
    }
    throw expired
  }
}
