import CryptoKit
import Darwin
import Foundation

struct StagedUpdate {
  let id: UUID
  let target: URL
  let from, to: AppVersion
  var folder: URL {
    target.deletingLastPathComponent().appendingPathComponent(".daypick-update-" + id.uuidString, isDirectory: true)
  }
  var candidate: URL { folder.appendingPathComponent("Daypick.app", isDirectory: true) }

  static func run(_ path: String, _ args: [String], failure: String) throws {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: path)
    task.arguments = args
    task.standardInput = FileHandle.nullDevice
    task.standardOutput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    try task.run()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else { throw UpdateIssue.message(failure) }
  }

  static func check(_ app: URL, version: AppVersion) throws {
    guard try app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
      let info = try PropertyListSerialization.propertyList(
        from: Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")), format: nil) as? [String: Any],
      info["CFBundleIdentifier"] as? String == "app.daypick.desktop",
      info["CFBundlePackageType"] as? String == "APPL",
      info["CFBundleExecutable"] as? String == "Daypick",
      info["CFBundleShortVersionString"] as? String == version.description else {
      throw UpdateIssue.message(L("Installation stopped. The app identifier or version doesn’t match the tag."))
    }
    if let minimum = info["LSMinimumSystemVersion"] as? String {
      let os = ProcessInfo.processInfo.operatingSystemVersion
      let current = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
      guard current.compare(minimum, options: .numeric) != .orderedAscending else {
        throw UpdateIssue.message(L("This release requires macOS %1$@ or later.", minimum))
      }
    }
    #if arch(arm64)
      let architecture = CPU_TYPE_ARM64
    #else
      let architecture = CPU_TYPE_X86_64
    #endif
    guard Bundle(url: app)?.executableArchitectures?.contains(NSNumber(value: architecture)) == true else {
      throw UpdateIssue.message(L("This package doesn’t support the processor in this Mac."))
    }
    try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path], failure: L("App signature verification failed."))
  }

  static func prepare(zip: Data, signature: Data, publicKey: Data, target: URL,
    from: AppVersion, to: AppVersion) throws -> Self {
    guard to > from else { throw UpdateIssue.message(L("Only newer versions can be installed.")) }
    let key = try Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
    guard key.isValidSignature(signature, for: zip) else {
      throw UpdateIssue.message(L("Installation stopped because the release signature is invalid."))
    }
    let update = Self(id: UUID(), target: target, from: from, to: to)
    let fm = FileManager.default
    try check(target, version: from)
    guard !target.path.contains("/AppTranslocation/"), target.pathExtension == "app",
      fm.isWritableFile(atPath: target.deletingLastPathComponent().path) else {
      throw UpdateIssue.message(L("Daypick can’t be replaced here. Move it to Applications in your home folder and reopen it."))
    }
    // Keep both apps on the same volume. A swap never leaves the install location empty.
    try fm.createDirectory(at: update.folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    do {
      let archive = update.folder.appendingPathComponent("download.zip")
      try zip.write(to: archive, options: .withoutOverwriting)
      try run("/usr/bin/ditto", ["-x", "-k", archive.path, update.folder.path], failure: L("Couldn’t extract the update."))
      try fm.removeItem(at: archive)
      try check(update.candidate, version: to)
      return update
    } catch {
      update.discard()
      throw error
    }
  }

  func discard() { try? FileManager.default.removeItem(at: folder) }

  // The installed helper performs the exchange only after the host finishes saving and exits.
  func launchHelper() throws -> Process {
    let process = Process()
    process.executableURL = target.appendingPathComponent("Contents/Helpers/DaypickInstaller")
    process.arguments = [String(getpid()), id.uuidString, from.description, to.description]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    return process
  }

  private func swap() throws {
    guard renamex_np(target.path, candidate.path, UInt32(RENAME_SWAP)) == 0 else {
      throw UpdateIssue.message(L("Couldn’t replace the app. Check write access to the installation folder."))
    }
  }

  func install(launch: (URL) throws -> Void) throws {
    guard to > from else { throw UpdateIssue.message(L("The version changed. Check for updates again.")) }
    try Self.check(target, version: from)
    try Self.check(candidate, version: to)
    try swap()
    do {
      try Self.check(target, version: to)
      try launch(target)
    } catch {
      do { try swap() }
      catch { throw UpdateIssue.message(L("Couldn’t restore the previous version. It’s still available at %1$@.", candidate.path)) }
      throw UpdateIssue.message(L("The update couldn’t start. The previous version has been restored."))
    }
    // Only remove the previous bundle after macOS accepts the new launch.
    discard()
  }
}
