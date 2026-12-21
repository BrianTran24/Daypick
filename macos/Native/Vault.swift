import CommonCrypto
import CryptoKit
import Foundation

// Keep the original DPK1 envelope for existing backups. Git receives only authenticated ciphertext.
enum Vault {
  static func key(_ password: String, salt: Data) throws -> SymmetricKey {
    guard password.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count >= 12 else {
      throw Issue(L("Use a separate passphrase of at least 12 characters."))
    }
    let pass = Array(password.precomposedStringWithCanonicalMapping.utf8)
    var out = [UInt8](repeating: 0, count: 32)
    let status = pass.withUnsafeBytes { raw in
      salt.withUnsafeBytes { bytes in
        CCKeyDerivationPBKDF(
          CCPBKDFAlgorithm(kCCPBKDF2), raw.bindMemory(to: Int8.self).baseAddress, pass.count,
          bytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600000, &out, 32)
      }
    }
    guard status == kCCSuccess else { throw Issue(L("Couldn’t derive the encryption key.")) }
    return SymmetricKey(data: out)
  }
  static func seal(_ repos: String, password: String) throws -> Data {
    var random = [UInt8](repeating: 0, count: 28)
    guard SecRandomCopyBytes(kSecRandomDefault, 28, &random) == errSecSuccess else {
      throw Issue(L("Couldn’t generate random data."))
    }
    let header = Data("DPK1".utf8) + Data(random)
    let clear = Data(("{\"version\":1,\"repos\":" + repos + "}").utf8)
    guard clear.count <= 32 * 1024 * 1024 - 48 else { throw Issue(L("The workspace exceeds 32 MB.")) }
    let box = try AES.GCM.seal(
      clear, using: key(password, salt: header.subdata(in: 4..<20)),
      nonce: AES.GCM.Nonce(data: header.suffix(12)), authenticating: header)
    return header + box.ciphertext + box.tag
  }
  struct AuthenticationFailure: LocalizedError {
    var errorDescription: String? { L("Incorrect passphrase or damaged file. No data was changed.") }
  }
  static func open(_ data: Data, password: String) throws -> String {
    try GitStore.envelope(data)
    let header = data.prefix(32)
    let k = try key(password, salt: header.subdata(in: 4..<20))
    let box = try AES.GCM.SealedBox(combined: data.dropFirst(20))
    guard let clear = try? AES.GCM.open(box, using: k, authenticating: header) else {
      throw AuthenticationFailure()
    }
    // Keep the original property order for the existing task comparison and sync hashes.
    let text = String(decoding: clear, as: UTF8.self)
    let prefix = "{\"version\":1,\"repos\":"
    guard text.hasPrefix(prefix), text.hasSuffix("}") else { throw Issue(L("Unrecognized backup version.")) }
    return String(text.dropFirst(prefix.count).dropLast())
  }
  static func hash(_ content: String) -> String {
    Data(SHA256.hash(data: Data(content.utf8))).base64EncodedString()
  }
}
