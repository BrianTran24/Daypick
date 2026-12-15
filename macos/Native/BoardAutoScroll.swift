import SwiftUI

/// The timer runs in tracking mode as well as the default run loop, even without new drag events.
struct BoardAutoScroll: NSViewRepresentable {
  let axis: Axis
  let speed: CGFloat
  var trailingInset: CGFloat = 0

  func makeNSView(context: Context) -> Driver { Driver() }

  func updateNSView(_ view: Driver, context: Context) {
    view.axis = axis
    view.trailingInset = trailingInset
    view.speed = speed
  }

  static func dismantleNSView(_ view: Driver, coordinator: ()) {
    view.speed = 0
  }

  final class Driver: NSView {
    var axis: Axis = .horizontal
    var trailingInset: CGFloat = 0
    var speed: CGFloat = 0 {
      didSet { if oldValue != speed { updateTimer() } }
    }
    private var timer: Timer?
    private var lastTick: TimeInterval = 0

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateTimer()
    }

    private func updateTimer() {
      guard window != nil, speed != 0 else {
        timer?.invalidate()
        timer = nil
        return
      }
      guard timer == nil else { return }
      lastTick = ProcessInfo.processInfo.systemUptime
      let clock = Timer(timeInterval: 1.0 / 60, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
      RunLoop.main.add(clock, forMode: .common)
      timer = clock
    }

    @objc private func tick() {
      guard let scroll = enclosingScrollView else { return }
      let clip = scroll.contentView
      let now = ProcessInfo.processInfo.systemUptime
      let delta = speed * min(now - lastTick, 1.0 / 20)
      lastTick = now
      var rect = clip.bounds
      if axis == .horizontal {
        let end = clip.documentRect.maxX - rect.width - trailingInset
        rect.origin.x += delta > 0 ? min(delta, max(0, end - rect.minX)) : delta
      } else {
        rect.origin.y += clip.isFlipped ? delta : -delta
      }
      let origin = clip.constrainBoundsRect(rect).origin
      guard origin != clip.bounds.origin else { return }
      clip.scroll(to: origin)
      scroll.reflectScrolledClipView(clip)
    }
  }
}
