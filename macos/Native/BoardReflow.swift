import Foundation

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
