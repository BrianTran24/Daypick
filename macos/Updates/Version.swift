import Foundation

struct AppVersion: Comparable, CustomStringConvertible {
  private let parts: [Int]
  static var installed: Self? {
    (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap(Self.init)
  }
  init?(_ value: String) {
    let fields = value.dropFirst(value.hasPrefix("v") ? 1 : 0).split(separator: ".", omittingEmptySubsequences: false)
    guard fields.count == 3 else { return nil }
    let numbers = fields.compactMap { Int($0) }
    guard numbers.count == 3, zip(fields, numbers).allSatisfy({ $1 >= 0 && String($1) == $0 }) else { return nil }
    parts = numbers
  }
  static func < (lhs: Self, rhs: Self) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }
  var description: String { parts.map(String.init).joined(separator: ".") }
  static func latest(_ tags: [String]) -> String? {
    tags.compactMap { tag in AppVersion(tag).map { ($0, tag) } }.max { $0 < $1 }?.1
  }
}

enum UpdateIssue: LocalizedError {
  case access
  case message(String)
  var errorDescription: String? {
    switch self {
    case .access: return L("Daypick releases are unavailable publicly. Sign in with a GitHub account that has read access.")
    case .message(let text): return text
    }
  }
}
