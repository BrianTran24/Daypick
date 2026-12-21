import Foundation

/// Workspace hashes cover the original order of object members, including fields
/// a newer client added. A keyed Codable container cannot reproduce that order.
/// Keep this representation at the storage boundary, outside the task models.
enum OrderedJSON: Equatable, ExpressibleByDictionaryLiteral {
  struct Member: Equatable {
    let key: String
    var value: OrderedJSON
  }
  case object([Member]), array([OrderedJSON]), string(String), number(String), bool(Bool), null
  // Absence is distinct from a stored null. Assigning it removes a field.
  case missing

  init(dictionaryLiteral elements: (String, OrderedJSON)...) {
    self = .object(elements.compactMap { $1 == .missing ? nil : Member(key: $0, value: $1) })
  }

  init(_ source: String) throws {
    var reader = Reader(bytes: Array(source.utf8))
    self = try reader.value(depth: 0)
    reader.whitespace()
    guard reader.i == reader.bytes.count else { throw Self.invalid }
  }

  init<T: Encodable>(encoding value: T) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    try self.init(String(decoding: encoder.encode(value), as: UTF8.self))
  }

  static var invalid: Issue { Issue(L("Workspace data is incomplete. Loading stopped.")) }
  var text: String? { if case .string(let s) = self { return s }; return nil }
  var integer: Int? {
    guard case .number(let s) = self else { return nil }
    if let n = Int(s) { return n }
    return Double(s).flatMap(Int.init(exactly:))
  }
  var positiveTime: Bool { integer.map { (1...9_007_199_254_740_991).contains($0) } ?? false }
  var rows: [Self] { if case .array(let a) = self { return a }; return [] }
  var members: [Member] { if case .object(let fields) = self { return fields }; return [] }
  var isArray: Bool { if case .array = self { return true }; return false }
  var id: String { self["id"].text ?? self["id"].integer.map(String.init) ?? "" }
  var storyID: String { self["spaceId"].text ?? id }

  subscript(key: String) -> Self {
    get { members.first { $0.key == key }?.value ?? .missing }
    set {
      var fields = members
      if let i = fields.firstIndex(where: { $0.key == key }) {
        if newValue == .missing { fields.remove(at: i) } else { fields[i].value = newValue }
      } else if newValue != .missing {
        fields.append(Member(key: key, value: newValue))
      }
      self = .object(fields)
    }
  }

  func overlay(_ patch: Self) -> Self {
    var result = self
    for field in patch.members { result[field.key] = field.value }
    return result
  }

  var json: String {
    var output = [UInt8]()
    write(to: &output)
    return String(decoding: output, as: UTF8.self)
  }

  private static func quote(_ text: String, into bytes: inout [UInt8]) {
    bytes.append(34)
    for byte in text.utf8 {
      switch byte {
      case 34, 92: bytes.append(92); bytes.append(byte)
      case 8: bytes += [92, 98]
      case 9: bytes += [92, 116]
      case 10: bytes += [92, 110]
      case 12: bytes += [92, 102]
      case 13: bytes += [92, 114]
      case 0...31: bytes += String(format: "\\u%04x", byte).utf8
      default: bytes.append(byte)
      }
    }
    bytes.append(34)
  }

  private func write(to bytes: inout [UInt8]) {
    switch self {
    case .object(let fields):
      bytes.append(123)
      for (index, entry) in fields.enumerated() {
        if index != 0 { bytes.append(44) }
        Self.quote(entry.key, into: &bytes)
        bytes.append(58)
        entry.value.write(to: &bytes)
      }
      bytes.append(125)
    case .array(let values):
      bytes.append(91)
      for (index, value) in values.enumerated() {
        if index != 0 { bytes.append(44) }
        value.write(to: &bytes)
      }
      bytes.append(93)
    case .number(let number): bytes += number.utf8
    case .string(let value): Self.quote(value, into: &bytes)
    case .bool(let value): bytes += (value ? "true" : "false").utf8
    case .null: bytes += "null".utf8
    case .missing: preconditionFailure("Missing field in stored JSON")
    }
  }

  private struct Reader {
    let bytes: [UInt8]
    var i = 0
    var next: UInt8 { i < bytes.count ? bytes[i] : 0 }
    mutating func whitespace() {
      while next == 32 || next == 9 || next == 10 || next == 13 { i += 1 }
    }
    mutating func take(_ byte: UInt8) -> Bool {
      guard next == byte else { return false }
      i += 1
      return true
    }
    mutating func string() throws -> String {
      guard take(34) else { throw invalid }
      let start = i
      var escaped = false
      while next >= 32 {
        if take(34) {
          if escaped {
            // Foundation handles escape sequences and UTF-16 surrogate pairs.
            return try JSONDecoder().decode(String.self, from: Data(bytes[(start-1)..<i]))
          }
          return String(decoding: bytes[start..<(i-1)], as: UTF8.self)
        }
        if take(92) { escaped = true }
        i += 1
      }
      throw invalid
    }
    mutating func value(depth: Int) throws -> OrderedJSON {
      guard depth < 128 else { throw invalid }
      whitespace()
      switch next {
      case 123:
        i += 1
        whitespace()
        var fields = [Member]()
        var keys = Set<String>()
        if !take(125) {
          repeat {
            whitespace()
            let key = try string()
            whitespace()
            guard keys.insert(key).inserted, take(58) else { throw invalid }
            fields.append(Member(key: key, value: try value(depth: depth+1)))
            whitespace()
          } while take(44)
          guard take(125) else { throw invalid }
        }
        return .object(fields)
      case 91:
        i += 1
        whitespace()
        var values = [OrderedJSON]()
        if !take(93) {
          repeat {
            values.append(try value(depth: depth+1))
            whitespace()
          } while take(44)
          guard take(93) else { throw invalid }
        }
        return .array(values)
      case 34: return .string(try string())
      case 116, 102, 110:
        let literal = next == 116 ? "true" : next == 102 ? "false" : "null"
        guard bytes[i...].starts(with: literal.utf8) else { throw invalid }
        i += literal.utf8.count
        return literal == "null" ? .null : .bool(literal == "true")
      case 45, 48...57:
        let start = i
        _ = take(45)
        if !take(48) { try digits() }
        if take(46) { try digits() }
        if take(101) || take(69) {
          if !take(43) { _ = take(45) }
          try digits()
        }
        let token = String(decoding: bytes[start..<i], as: UTF8.self)
        guard Double(token)?.isFinite == true else { throw invalid }
        return .number(token)
      default: throw invalid
      }
    }
    mutating func digits() throws {
      guard (48...57).contains(next) else { throw invalid }
      while (48...57).contains(next) { i += 1 }
    }
  }
}

extension Array where Element == OrderedJSON {
  var byID: [String: OrderedJSON] {
    Dictionary(map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
  }
}
