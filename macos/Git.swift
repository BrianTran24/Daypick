import CryptoKit
import Foundation

struct Issue: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

struct GitHubRepository: Equatable {
  let owner: String
  let name: String
  var path: String { "\(owner)/\(name)" }
  var ssh: String { "git@github.com:\(path).git" }
  var https: String { "https://github.com/\(path).git" }
  var webURL: URL { URL(string: "https://github.com/\(path)")! }
  var avatarURL: URL { URL(string: "https://github.com/\(owner).png?size=80")! }

  init(_ input: String) throws {
    let pattern =
      #"^(?:https://github\.com/|git@github\.com:)?([A-Za-z0-9][A-Za-z0-9-]{0,38})/([A-Za-z0-9_.-]{1,104})/?$"#
    let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard
      let match = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive]).firstMatch(
        in: input, range: NSRange(input.startIndex..., in: input)),
      let owner = Range(match.range(at: 1), in: input),
      let name = Range(match.range(at: 2), in: input)
    else {
      throw Issue(L("Enter owner/repository or a GitHub repository URL without passwords or tokens."))
    }
    var repo = String(input[name])
    if repo.hasSuffix(".git") { repo.removeLast(4) }
    guard !["", ".", ".."].contains(repo) else { throw Issue(L("Invalid repository name.")) }
    guard repo.count <= 100 else { throw Issue(L("The repository name is too long.")) }
    self.owner = String(input[owner])
    self.name = repo
  }
}

// /usr/bin/git can be a launcher even on a Mac with no developer tools.
// Never invoke that launcher from a background check before a real Git is available.
enum GitTools {
  static func available() -> Bool {
    guard let directory = try? select("--print-path") else { return false }
    return available(developerDirectory: directory, executable: FileManager.default.isExecutableFile(atPath:))
  }

  static func available(developerDirectory: String, executable: (String) -> Bool) -> Bool {
    guard developerDirectory.hasPrefix("/"), executable("/usr/bin/git") else { return false }
    let git = URL(fileURLWithPath: developerDirectory).appendingPathComponent("usr/bin/git")
    return executable(git.path)
  }

  static func requestInstallation() throws {
    _ = try select("--install")
  }

  private static func select(_ argument: String) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
    process.arguments = [argument]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw Issue(L("Couldn’t open the installer. Check System Settings → General → Software Update, or download Command Line Tools from Apple."))
    }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

struct GitStore {
  private static let cacheInit = NSLock()
  static let branch = "refs/heads/daypick-sync"
  static let filename = "daypick.enc"
  let folder: URL
  let remote: String
  var browserToken: String?

  #if DAYPICK_TEST
  static func connect(input: String, open: (String) throws -> GitStore) throws
    -> (address: String, needsPull: Bool)
  {
    let target = try probe(input: input, open: open)
    if target.exists { _ = try target.git.readSnapshot() }
    return (target.address, target.exists)
  }

  // Only retry transport errors over HTTPS. A bad snapshot or passphrase must not trigger a fallback.
  static func probe(input: String, open: (String) throws -> GitStore) throws
    -> (address: String, git: GitStore, exists: Bool)
  {
    let repo = try GitHubRepository(input)
    var address = repo.ssh
    var git = try open(address)
    let exists: Bool
    do {
      exists = try git.hasSnapshot()
    } catch {
      if input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("git@") {
        throw error
      }
      address = repo.https
      git = try open(address)
      exists = try git.hasSnapshot()
    }
    return (address, git, exists)
  }
  #endif

  init(root: URL, address: String) throws {
    let repo = try GitHubRepository(address)
    let url = address == repo.https ? repo.https : repo.ssh
    let id = SHA256.hash(data: Data(url.utf8)).map { String(format: "%02x", $0) }.joined()
    try self.init(folder: root.appendingPathComponent("GitCache/" + id), remote: url)
  }
  // The local transport is only available to the isolated integration tests.
  init(folder: URL, remote: String) throws {
    #if !DAYPICK_TEST
      let repo = try GitHubRepository(remote)
      guard remote == repo.ssh || remote == repo.https else { throw Issue(L("Invalid repository address.")) }
    #endif
    guard GitTools.available() else {
      throw Issue(L("Git is missing. Open GitHub Sync to install Command Line Tools."))
    }
    self.folder = folder
    self.remote = remote
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    // The first manual submit and the ref monitor can open this cache together.
    try Self.cacheInit.withLock {
      if !FileManager.default.fileExists(atPath: folder.appendingPathComponent("HEAD").path) {
        _ = try run(["init", "--bare", "--quiet", "--template="])
      }
    }
  }
  // Keep authorization out of argv, git config, URLs and the system credential helper.
  func browserAuthorization(for args: [String]) -> (option: String, header: String)? {
    guard let browserToken, remote.hasPrefix("https://github.com/"), args.contains(remote),
      let operation = args.first, ["ls-remote", "fetch", "push"].contains(operation) else { return nil }
    let value = Data("x-access-token:\(browserToken)".utf8).base64EncodedString()
    return ("--config-env=http.\(remote).extraHeader=DAYPICK_GIT_AUTH", "Authorization: Basic " + value)
  }

  @discardableResult
  private func run(_ args: [String], input: Data? = nil) throws -> Data {
    let process = Process()
    process.currentDirectoryURL = folder
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = [
      "-c", "core.hooksPath=/dev/null", "-c", "protocol.allow=never", "-c",
      "protocol.ssh.allow=always",
    ]
    if remote.hasPrefix("https://github.com/") {
      // Git may request "store" or "erase" after authentication. Never change existing credentials.
      process.arguments?.append(contentsOf: [
        "-c", "protocol.https.allow=always", "-c", "http.followRedirects=false",
        "-c", "http.lowSpeedLimit=1", "-c", "http.lowSpeedTime=30",
        "-c", "credential.helper=",
      ])
      if browserToken == nil {
        process.arguments?.append(contentsOf: ["-c",
          #"credential.helper=!f() { if test "$1" = get; then git credential-osxkeychain get; fi; }; f"#])
      }
    }
    #if DAYPICK_TEST
      process.arguments?.append(contentsOf: ["-c", "protocol.file.allow=always"])
    #endif
    var env = [
      "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "LC_ALL": "C", "GIT_CONFIG_NOSYSTEM": "1",
      "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_TERMINAL_PROMPT": "0",
      "GIT_SSH_COMMAND":
        "/usr/bin/ssh -o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=12 -o ServerAliveInterval=12 -o ServerAliveCountMax=2",
      "GIT_AUTHOR_NAME": "Daypick", "GIT_COMMITTER_NAME": "Daypick",
      "GIT_AUTHOR_EMAIL": "sync@daypick.invalid", "GIT_COMMITTER_EMAIL": "sync@daypick.invalid",
    ]
    env["SSH_AUTH_SOCK"] = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"]
    if let authorization = browserAuthorization(for: args) {
      env["DAYPICK_GIT_AUTH"] = authorization.header
      process.arguments?.append(authorization.option)
    }
    process.arguments?.append(contentsOf: args)
    process.environment = env
    let out = Pipe()
    let err = Pipe()
    let stdin = Pipe()
    process.standardOutput = out
    process.standardError = err
    process.standardInput = input == nil ? FileHandle.nullDevice : stdin.fileHandleForReading
    do { try process.run() } catch { throw Issue(L("Check that Git and Command Line Tools are available on this Mac.")) }
    let errors = DispatchGroup()
    errors.enter()
    DispatchQueue.global().async {
      _ = err.fileHandleForReading.readDataToEndOfFile()
      errors.leave()
    }
    if let input {
      try stdin.fileHandleForWriting.write(contentsOf: input)
      try stdin.fileHandleForWriting.close()
    }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    errors.wait()
    guard process.terminationStatus == 0 else {
      if args.first == "push" { throw Issue(L("Update failed. Check your repository write access and try again.")) }
      throw Issue(L("Can’t read the repository. Check the address, network, and GitHub SSH or HTTPS access on this Mac."))
    }
    return data
  }
  private func text(_ args: [String], input: Data? = nil) throws -> String {
    String(decoding: try run(args, input: input), as: UTF8.self).trimmingCharacters(
      in: .whitespacesAndNewlines)
  }
  static func envelope(_ bytes: Data) throws {
    guard bytes.count > 48, bytes.count <= 32 * 1024 * 1024, bytes.starts(with: Data("DPK1".utf8))
    else { throw Issue(L("Only encrypted Daypick files up to 32 MB are supported.")) }
  }
  func versionTags() throws -> [String] {
    let refs = try text(["ls-remote", "--tags", "--refs", remote])
    return refs.split(separator: "\n").compactMap { line in
      let fields = line.split(separator: "\t")
      guard fields.count == 2, fields[1].hasPrefix("refs/tags/") else { return nil }
      return String(fields[1].dropFirst("refs/tags/".count))
    }
  }

  func remoteHead() throws -> String? {
    let refs = try text(["ls-remote", "--refs", remote, Self.branch])
    if refs.isEmpty { return nil }
    let parts = refs.split(separator: "\t")
    guard parts.count == 2, parts[1] == Self.branch,
      parts[0].range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil
    else { throw Issue(L("Couldn’t verify the repository version.")) }
    return String(parts[0])
  }
  func hasSnapshot() throws -> Bool { try remoteHead() != nil }
  #if DAYPICK_TEST
  func fetch() throws -> [String: String] {
    guard try hasSnapshot() else { return ["head": ""] }
    return try readSnapshot()
  }
  func readSnapshot() throws -> [String: String] {
    try run(["fetch", "--quiet", "--no-tags", "--depth=1", remote, Self.branch])
    let head = try text(["rev-parse", "--verify", "FETCH_HEAD^{commit}"])
    let bytes = try snapshotData(at: head)
    return ["head": head, "data": bytes.base64EncodedString()]
  }
  #endif

  // A depth-one fetch may leave the previous snapshot only in the local object
  // cache. Recover just that commit if needed, without disturbing FETCH_HEAD.
  func baseSnapshot(_ head: String) throws -> Data {
    guard head.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil
    else { throw Issue(L("The last synced version is invalid.")) }
    if (try? run(["cat-file", "-e", head + "^{commit}"])) == nil {
      try run(["fetch", "--quiet", "--no-tags", "--depth=1", "--no-write-fetch-head", remote, head])
    }
    return try snapshotData(at: head)
  }

  private func snapshotData(at head: String) throws -> Data {
    let path = head + ":" + Self.filename
    guard try text(["ls-tree", "--name-only", head]) == Self.filename,
      let size = Int(try text(["cat-file", "-s", path])), size <= 32 * 1024 * 1024
    else { throw Issue(L("Sync stopped because the remote branch contains other files or uses an incompatible format.")) }
    let bytes = try run(["cat-file", "blob", path])
    try Self.envelope(bytes)
    return bytes
  }
  #if DAYPICK_TEST
  func push(_ bytes: Data, base: String) throws -> String {
    try Self.envelope(bytes)
    if !base.isEmpty {
      guard base.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil,
        try text(["rev-parse", "--verify", "FETCH_HEAD^{commit}"]) == base
      else { throw Issue(L("The remote branch has changed. Pull again.")) }
    }
    let head = try encryptedCommit(bytes, parent: base)
    try publish(head, base: base)
    return head
  }
  #endif

  // Build a private chain locally. Only the final encrypted directory is ever
  // advertised as the branch head, guarded by the exact head that we read.
  func encryptedCommit(_ bytes: Data, parent base: String) throws -> String {
    try Self.envelope(bytes)
    guard base.isEmpty || Self.validObject(base) else { throw Issue(L("The repository state changed.")) }
    let blob = try text(["hash-object", "-w", "--stdin"], input: bytes)
    let tree = try text(["mktree"], input: Data("100644 blob \(blob)\t\(Self.filename)\n".utf8))
    return try text(
      ["commit-tree", tree] + (base.isEmpty ? [] : ["-p", base]) + ["-m", "Encrypted snapshot"])
  }

  static func validObject(_ id: String) -> Bool {
    id.utf8.count == 40 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  func publish(_ head: String, base: String) throws {
    guard Self.validObject(head), base.isEmpty || Self.validObject(base) else { throw Issue(L("The repository state changed.")) }
    try run([
      "push", "--quiet", "--force-with-lease=" + Self.branch + ":" + base, remote,
      head + ":" + Self.branch,
    ])
  }
}
