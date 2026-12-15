import Foundation

/// All horizontal hit testing uses the same unshifted slots as the board.
enum BoardMetrics {
  static let width: CGFloat = 256
  static let addWidth: CGFloat = 200
  static let gap: CGFloat = 12
  static let step = width + gap

  static func index(at x: CGFloat, count: Int) -> Int? {
    guard x >= 0, x < CGFloat(count) * step - gap / 2 else { return nil }
    return Int((x + gap / 2) / step)
  }

  static func fadeLength(hidden: CGFloat, extent: CGFloat) -> CGFloat {
    min(26, max(0, extent) / 4, max(0, hidden))
  }

  // Pin just the preview at the edge. The pointer still controls scrolling and hit testing.
  static func previewOrigin(_ position: CGFloat, length: CGFloat, extent: CGFloat) -> CGFloat {
    min(max(0, position), max(0, extent - length))
  }

  // Points per second. Leave room for precise positioning before accelerating.
  static func edgeSpeed(_ position: CGFloat, extent: CGFloat) -> CGFloat {
    guard extent > 0 else { return 0 }
    let distance = max(0, min(position, extent - position))
    let band = min(52, extent / 4)
    guard distance < band else { return 0 }
    let fraction = 1 - distance / band
    return (position < extent / 2 ? -1 : 1) * (60 + 600 * fraction * fraction)
  }

  // Only real lists are drag destinations. Leave the add-list entry to manual scrolling.
  static func nextIndex(pointer: CGPoint, viewport: CGSize, scrollX: CGFloat, count: Int) -> Int? {
    guard CGRect(origin: .zero, size: viewport).contains(pointer) else { return nil }
    let speed = edgeSpeed(pointer.x, extent: viewport.width)
    if speed < 0 {
      return (0..<count).last { CGFloat($0) * step < scrollX }
    }
    if speed > 0 {
      return (0..<count).first { CGFloat($0) * step + width > scrollX + viewport.width }
    }
    return nil
  }
}

struct ColumnDrag {
  let source: Int
  let target: Int
  let translation: CGFloat

  init(source: Int, translation: CGFloat, count: Int) {
    self.source = source
    self.translation = translation
    let crossed = Int((translation / BoardMetrics.step).rounded())
    target = min(count - 1, max(0, source + crossed))
  }

  func shift(_ index: Int) -> CGFloat {
    if source < index && index <= target { return -BoardMetrics.step }
    if target <= index && index < source { return BoardMetrics.step }
    return 0
  }
}

struct CardDrag {
  let task: Item
  let translation: CGSize
  let column: Int?
  let before: String?
}

/// Compute the preview from the unshifted rows. They remain the hit targets until release.
struct BoardReflow {
  static let spacing: CGFloat = 10
  private(set) var shifts = [String: CGFloat]()
  private(set) var slotY: CGFloat?
  private(set) var height: CGFloat = 0
  private(set) var extraHeight: CGFloat = 0

  init(_ items: [Item], status: Int, drag: CardDrag?, frames: [String: CGRect]) {
    guard let drag, let source = frames[drag.task.id], source.height > 0 else { return }
    height = source.height
    guard let destination = drag.column, status == destination || status == drag.task.status
    else { return }

    let step = height + Self.spacing
    let receiving = status == destination
    var shift: CGFloat = 0
    var y: CGFloat = 0
    for item in items {
      if item.id == drag.task.id {
        shift -= step
        continue
      }
      if receiving && item.id == drag.before {
        slotY = y
        shift += step
      }
      if shift != 0 { shifts[item.id] = shift }
      y += (frames[item.id]?.height ?? 0) + Self.spacing
    }
    if receiving && drag.before == nil { slotY = y }
    if receiving && status != drag.task.status {
      extraHeight = items.isEmpty ? height : step
    }
  }
}
