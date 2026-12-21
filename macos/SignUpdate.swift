// Run on the release Mac only. Never copy the signing key into the checkout or a client.
import CryptoKit
import Foundation

let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/daypick-release")
let file = folder.appendingPathComponent("ed25519.key")
let fm = FileManager.default
func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data((message + "\n").utf8))
  exit(1)
}

do {
  let args = CommandLine.arguments
  if args.count == 2 && args[1] == "init" {
    try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    if !fm.fileExists(atPath: file.path) {
      let bytes = Curve25519.Signing.PrivateKey().rawRepresentation
      let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
      guard descriptor >= 0 else { fail("Unable to create the release key.") }
      let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
      try output.write(contentsOf: bytes)
      try output.close()
    }
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: file))
    print(key.publicKey.rawRepresentation.base64EncodedString())
  } else {
    guard args.count == 3 else { fail("The update package path and the trusted public key are required.") }
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: file))
    guard key.publicKey.rawRepresentation.base64EncodedString() == args[2] else {
      fail("The current key does not match the Daypick public key. Nothing was signed.")
    }
    let package = URL(fileURLWithPath: args[1])
    let archive = try Data(contentsOf: package)
    let output = package.appendingPathExtension("sig")
    try key.signature(for: archive).write(to: output, options: .atomic)
    guard key.publicKey.isValidSignature(try Data(contentsOf: output), for: archive) else {
      fail("Update package signature verification failed.")
    }
    print("Signed " + package.lastPathComponent)
  }
} catch { fail("Unable to read the release key or signature. Check the release machine’s key and the package.") }
