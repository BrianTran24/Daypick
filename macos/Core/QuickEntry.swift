import Foundation

/// The composer preview and the saved task share one interpretation of the input.
struct EntryHint: Codable, Equatable {
  var title, notes, day, error: String?
  var due, priority: Int?

  static func validDay(_ day: String) -> Bool {
    guard day.utf8.count == 10, let date = Clock.format.date(from: day) else { return false }
    return Clock.key(date) == day
  }

  private static let relativeDays = [
    // 今天 today, 明天 tomorrow, 后天 / 後天 the day after tomorrow.
    "今天": 0, "明天": 1, "后天": 2, "後天": 2, "today": 0, "tomorrow": 1, "+2d": 2,
  ]

  static func parse(_ raw: String, today: String) -> Self {
    var hint = Self()
    let split = raw.range(of: #"\s+//"#, options: .regularExpression)
    let head = split.map { raw[..<$0.lowerBound] } ?? raw[...]
    hint.notes = split.map { String(raw[$0.upperBound...]).clean } ?? ""
    var parts = head.split(whereSeparator: \.isWhitespace).map(String.init)
    while parts.count > 1, let token = parts.last {
      if hint.priority == nil, let index = priorities.firstIndex(of: token) {
        hint.priority = index
      } else if hint.priority == nil, token.range(of: #"^[pP!！][123]$"#, options: .regularExpression) != nil,
        let n = token.last?.wholeNumberValue {
        hint.priority = n - 1
      } else if hint.due == nil, token.range(of: #"^[0-9]{1,2}[:：][0-9]{1,2}$"#, options: .regularExpression) != nil {
        let time = token.split { $0 == ":" || $0 == "：" }.compactMap { Int($0) }
        guard time.count == 2, time[0] < 24, time[1] < 60 else {
          return Self(error: L("Enter a valid time, such as 18:30."))
        }
        hint.due = time[0] * 60 + time[1]
      } else if hint.day == nil, let offset = relativeDays[token.lowercased()] {
        hint.day = Clock.key(Clock.add(Clock.date(today, 720), offset))
      } else if hint.day == nil,
        token.range(of: #"^(?:[0-9]{4}[-/])?[0-9]{1,2}[-/][0-9]{1,2}$"#, options: .regularExpression) != nil {
        let date = token.split { $0 == "-" || $0 == "/" }.map(String.init)
        let year = date.count == 3 ? date[0] : String(today.prefix(4))
        let month = ("0" + date[date.count - 2]).suffix(2)
        let number = ("0" + date[date.count - 1]).suffix(2)
        let day = "\(year)-\(month)-\(number)"
        guard validDay(day) else { return Self(error: L("Check the year, month, and day.")) }
        hint.day = day
      } else { break }
      parts.removeLast()
    }
    hint.title = parts.joined(separator: " ")
    return hint
  }
}
