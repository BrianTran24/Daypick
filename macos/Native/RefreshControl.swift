import SwiftUI

struct RefreshGlyph: View {
  var systemImage = "arrow.clockwise"
  let active: Bool
  var activeColor: Color?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let icon = Image(systemName: systemImage)
    let tint = activeColor.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.tint)
    if active && !reduceMotion {
      TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
        icon.foregroundStyle(tint)
          .rotationEffect(.degrees(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360))
      }
    } else if active {
      icon.foregroundStyle(tint)
    } else {
      icon
    }
  }
}

struct RefreshIconButton: View {
  let title: String
  var size: CGFloat = 24
  let active: Bool
  var unavailable = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      RefreshGlyph(active: active).frame(width: size, height: size)
    }
    .buttonStyle(MenuRow()).disabled(unavailable || active)
    .help(title).accessibilityLabel(title)
    .accessibilityValue(active ? L("Working…") : "")
  }
}

struct RefreshLabel: View {
  let title: String
  let active: Bool

  var body: some View {
    Label {
      Text(title)
    } icon: {
      RefreshGlyph(active: active).frame(width: 14, height: 14)
    }
    .labelStyle(.titleAndIcon)
    .accessibilityValue(active ? L("Working…") : "")
  }
}
