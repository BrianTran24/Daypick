import CryptoKit
import Foundation

@main struct UpdateTests {
  static func main() async throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let target = root.appendingPathComponent("0.2.1/Daypick.app")
    let old = AppVersion("0.2.1")!, new = AppVersion("v0.10.0")!
    precondition(new > old && new == AppVersion("0.10.0"))
    precondition(AppVersion.latest(["v0.9.7", "0.10.0", "v1.0.0-rc1", "docs", "1.8"]) == "0.10.0")
    for invalid in ["1.0.0/..", "v01.0.0", "-1.2.3", "v.1.0", "0.99.1-beta.1", "v2.0.0+build"] {
      precondition(AppVersion(invalid) == nil)
    }
    precondition(GitHubUpdate.website.absoluteString == "https://github.com/ltfishchan/Daypick/releases")
    let source = GitHubUpdate(fetch: { request in
      precondition(request.url!.path == "/repos/ltfishchan/Daypick/tags")
      precondition(request.url!.host == "api.github.com" && request.value(forHTTPHeaderField: "Authorization") == nil)
      let page = request.url!.query!.hasSuffix("page=1")
      let names = page ? Array(repeating: ["name": "v0.9.0"], count: 100) : [["name": "v0.10.0"]]
      return (try JSONSerialization.data(withJSONObject: names), 200)
    }, ssh: { preconditionFailure("Public checks must never use Git credentials") })
    let result = try await source.latest(allowSSH: false)
    precondition(result.tag == "v0.10.0" && !result.viaSSH)
    let privateRepo = GitHubUpdate(fetch: { _ in (Data(), 404) }, ssh: {
      try GitStore(folder: root.appendingPathComponent("cache"), remote: root.appendingPathComponent("source").path)
        .versionTags()
    })
    do {
      _ = try await privateRepo.latest(allowSSH: false)
      preconditionFailure("Silent lookup must not use SSH")
    } catch UpdateIssue.access {}
    let tags = try await privateRepo.latest(allowSSH: true)
    precondition(tags.tag == "v0.10.0" && tags.viaSSH)
    guard case .current = try await source.checkVersion(current: new),
      case .needsAccess(_, let privateTag) = try await privateRepo.checkVersion(current: old),
      privateTag == "v0.10.0" else { fatalError("Missing current or private release state") }
    let offline = GitHubUpdate(fetch: { _ in throw URLError(.notConnectedToInternet) })
    do {
      _ = try await offline.checkVersion(current: old)
      fatalError("Failed checks must not present an update")
    } catch let failure as URLError { precondition(failure.code == .notConnectedToInternet) }
    var redirect = URLRequest(url: URL(string: "https://release-assets.githubusercontent.com/example")!)
    redirect.setValue("Bearer test-only", forHTTPHeaderField: "Authorization")
    let redirected = ReleaseRedirects.checked(redirect)
    precondition(redirected != nil && redirected?.value(forHTTPHeaderField: "Authorization") == nil)
    redirect.url = URL(string: "https://github.com.example.invalid/update")
    precondition(ReleaseRedirects.checked(redirect) == nil)
    let apiRedirect = URL(string: "https://api.github.com/repositories/123/tags?per_page=100&page=1")!
    redirect.url = apiRedirect
    redirect.setValue("fixture=1", forHTTPHeaderField: "Cookie")
    guard let clean = ReleaseRedirects.checked(redirect) else { fatalError("Rejected GitHub API redirect") }
    precondition(clean.url == apiRedirect && clean.value(forHTTPHeaderField: "Authorization") == nil)
    precondition(clean.value(forHTTPHeaderField: "Cookie") == nil && !clean.httpShouldHandleCookies)
    redirect.httpMethod = "POST"
    precondition(ReleaseRedirects.checked(redirect) == nil)
    redirect.httpMethod = "GET"
    for invalid in ["http://api.github.com/repos", "https://api.github.com.example.invalid/repos",
                    "https://example.invalid@api.github.com/repos", "https://api.github.com:8443/repos",
                    "https://api.github.com@example.invalid/repos", "https://other.github.com/repos"] {
      redirect.url = URL(string: invalid)!
      precondition(ReleaseRedirects.checked(redirect) == nil)
    }

    let zip = try Data(contentsOf: root.appendingPathComponent("update.zip"))
    let key = Curve25519.Signing.PrivateKey()
    let signature = try key.signature(for: zip)
    func mock(_ extra: String = "", prerelease: Bool = false) -> GitHubUpdate {
      GitHubUpdate(token: "temp", fetch: { request in
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer temp")
        switch request.url!.lastPathComponent {
        case "tags": return (Data(#"[{"name":"v0.10.0"}]"#.utf8), 200)
        case "v0.10.0":
          let json = """
          {"tag_name":"v0.10.0","draft":false,"prerelease":\(prerelease),"assets":[
            {"id":31,"name":"Daypick-macOS.zip","size":\(zip.count),"state":"uploaded"}\(extra)]}
          """
          return (Data(json.utf8), 200)
        case "31": return (zip, 200)
        case "32": return (signature, 200)
        default: preconditionFailure("Unexpected request")
        }
      })
    }
    let attached = #",{"id":32,"name":"Daypick-macOS.zip.sig","size":64,"state":"uploaded"}"#
    for invalid in [mock(), mock(attached, prerelease: true), mock(attached + attached)] {
      let rejected = try? await invalid.release("v0.10.0")
      precondition(rejected == nil)
    }
    let api = mock(attached)
    guard case .available(let checked) = try await api.checkVersion(current: old),
      checked.tag == "v0.10.0", checked.zip.id == 31, checked.signature.id == 32 else {
      fatalError("Opening the update panel requires both assets")
    }
    let release = try await api.release("v0.10.0")
    let data = try await api.download(release)
    precondition(data.0 == zip && data.1 == signature)
    func prepare(_ bytes: Data, to: AppVersion) throws -> StagedUpdate {
      try StagedUpdate.prepare(zip: bytes, signature: data.1, publicKey: key.publicKey.rawRepresentation,
        target: target, from: old, to: to)
    }
    let untouched = root.appendingPathComponent("0.2.1/workspace.json")
    try Data("must remain unchanged".utf8).write(to: untouched)
    precondition((try? prepare(zip + Data([0]), to: new)) == nil)
    precondition((try? prepare(zip, to: old)) == nil)
    precondition((try? prepare(zip, to: AppVersion("0.1.0")!)) == nil)
    precondition((try? prepare(zip, to: AppVersion("1.0.0")!)) == nil)
    // A blocking sheet must prevent the helper and the quit request. When dismissal
    // is delayed, termination may only be requested after the last sheet is gone.
    let blocked = try prepare(zip, to: new)
    do {
      try await blocked.restart(timeout: .zero, isModal: { true },
        terminate: { preconditionFailure("Quit with a sheet attached") },
        canQuit: { preconditionFailure("Reached handoff with a sheet attached") })
      preconditionFailure("Ignored blocked application")
    } catch UpdateIssue.message(let reason) {
      precondition(reason.contains("未能退出"))
    }
    precondition(!FileManager.default.fileExists(atPath: blocked.folder.path))

    let vetoed = try prepare(zip, to: new)
    var checks = 0, quitRequests = 0
    do {
      try await vetoed.restart(timeout: .milliseconds(350), isModal: {
        checks += 1
        return checks == 1
      }, terminate: {
        precondition(checks == 2)
        quitRequests += 1 // Simulate AppKit refusing to exit.
      }, canQuit: { true })
      preconditionFailure("Ignored refused termination")
    } catch UpdateIssue.message(let reason) {
      precondition(reason.contains("未能退出"))
    }
    precondition(quitRequests == 1 && !FileManager.default.fileExists(atPath: vetoed.folder.path))
    try StagedUpdate.check(target, version: old)

    let draft = try prepare(zip, to: new)
    do {
      try await draft.restart(isModal: { false },
        terminate: { preconditionFailure("Quit with a new draft") }, canQuit: { false })
      preconditionFailure("Ignored draft")
    } catch UpdateIssue.message(let reason) {
      precondition(reason.contains("未能退出"))
    }
    precondition(!FileManager.default.fileExists(atPath: draft.folder.path))
    print("Modal timeout, delayed sheet dismissal, draft recheck and termination veto passed")

    let cancelled = try prepare(data.0, to: new)
    cancelled.discard()
    try StagedUpdate.check(target, version: old)
    let damaged = try prepare(data.0, to: new)
    try Data("damaged".utf8).write(to: damaged.candidate.appendingPathComponent("Contents/MacOS/Daypick"))
    do {
      try damaged.install { _ in preconditionFailure("Launched damaged bundle") }
      preconditionFailure("Invalid code signature accepted")
    } catch {}
    damaged.discard()
    let rollback = try prepare(data.0, to: new)
    var attempts = 0
    do {
      try rollback.install { _ in attempts += 1; throw Issue("Simulated launch failure") }
      preconditionFailure("No rollback after failure")
    } catch {}
    precondition(attempts == 1)
    try StagedUpdate.check(target, version: old)
    rollback.discard()
    let success = try prepare(data.0, to: new)
    try success.install { app in
      precondition(app == target)
      try StagedUpdate.run(app.appendingPathComponent("Contents/MacOS/Daypick").path, [], failure: "launch failed")
    }
    try StagedUpdate.check(target, version: new)
    let retained = try String(contentsOf: untouched, encoding: .utf8)
    precondition(retained == "must remain unchanged" && !FileManager.default.fileExists(atPath: success.folder.path))
    print("GitHub tags, private SSH fallback, asset access, signatures, downgrade, cancellation, swap and rollback passed")
  }
}
