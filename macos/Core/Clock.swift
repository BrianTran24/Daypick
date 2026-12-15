import Foundation

enum Clock {
  static let calendar: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.firstWeekday = 2
    return c
  }()
  static let format: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.calendar = calendar
    f.dateFormat = "yyyy-MM-dd"
    return f
  }()
  static var today: String { key(Date()) }
  static func stamp(_ date: Date) -> String {
    let minute = minutes(date)
    return key(date) + String(format: " %02d:%02d", minute / 60, minute % 60)
  }
  static func key(_ d: Date) -> String { format.string(from: d) }
  static func date(_ key: String, _ minute: Int = 0) -> Date {
    let d = format.date(from: key) ?? Date()
    return calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: d) ?? d
  }
  static func minutes(_ d: Date) -> Int {
    calendar.component(.hour, from: d) * 60 + calendar.component(.minute, from: d)
  }
  static func add(_ d: Date, _ n: Int, _ unit: Calendar.Component = .day) -> Date {
    calendar.date(byAdding: unit, value: n, to: d) ?? d
  }
  static func first(_ d: Date, _ unit: Calendar.Component) -> Date {
    calendar.dateInterval(of: unit, for: d)?.start ?? d
  }
}
/// The month grid includes adjoining days, all of which have clickable tasks.
struct ScheduleRange {
  let unit: Calendar.Component
  let start: Date
  let first: Date
  let count: Int

  init(_ day: Date, period: Int) {
    unit = [.day, .weekOfYear, .month][period]
    start = Clock.first(day, unit)
    first = period == 2 ? Clock.first(start, .weekOfYear) : start
    count = [1, 7, 42][period]
  }

  var days: ClosedRange<String> { Clock.key(first)...Clock.key(Clock.add(first, count - 1)) }
}
