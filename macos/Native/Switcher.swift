import SwiftUI

struct SwitcherTrack: View {
  @Environment(\.colorScheme) private var scheme
  var inTitleBar = false

  private var track: Color {
    if scheme == .light { return .black.opacity(0.055) }
    // The dark title bar is already black. Keep the track just visible there.
    return inTitleBar ? .white.opacity(0.06) : .black.opacity(0.16)
  }

  var body: some View { Capsule().fill(track) }
}

private struct SwitcherSurface: ViewModifier {
  let focus: FocusState<Bool>.Binding
  var inTitleBar = false

  func body(content: Content) -> some View {
    content.padding(3)
      .background { SwitcherTrack(inTitleBar: inTitleBar) }
      .focusable().focused(focus).focusEffectDisabled()
  }
}

/// The title bar shows the selected page's name. Inline groups keep every label visible.
struct Switcher<Option: Hashable, Leading: View>: View {
  let title: String
  let options: [Option]
  @Binding var selection: Option
  var symbol: ((Option) -> String)? = nil
  var expand = false
  @ViewBuilder let leading: (Option) -> Leading
  let label: (Option) -> String
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var scheme
  @FocusState private var focused: Bool
  private let spacing: CGFloat = 2
  private let iconWidth: CGFloat = 36
  private let pageWidth: CGFloat = 90
  private var motion: Animation? { reduceMotion ? nil : .smooth(duration: 0.37) }

  var body: some View {
    HStack(spacing: spacing) {
      ForEach(options, id: \.self) { option in
        let selected = selection == option
        let name = label(option)
        Button {
          focused = true
          selection = option
        } label: {
          Group {
            if let symbol {
              HStack(spacing: 0) {
                Image(systemName: symbol(option)).font(.system(size: 14, weight: .medium))
                  .foregroundStyle(
                    selected ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary.opacity(0.7))
                  )
                  .frame(width: 18)
                Text(name).font(DaypickStyle.heading)
                  .foregroundStyle(.primary).fixedSize().padding(.leading, 6)
                  .frame(width: selected ? nil : 0, alignment: .leading)
                  .clipped().opacity(selected ? 1 : 0)
              }.frame(width: selected ? pageWidth : iconWidth, height: 31)
            } else {
              HStack(spacing: 4) {
                leading(option)
                Text(name).font(DaypickStyle.body.weight(.medium))
                  .foregroundStyle(Color.primary.opacity(selected ? 1 : 0.68))
                  .lineLimit(1).minimumScaleFactor(0.85)
              }
                .padding(.horizontal, Leading.self == EmptyView.self ? 12 : 4)
                .frame(minWidth: 40, maxWidth: .infinity, minHeight: 26)
            }
          }
          .contentShape(Capsule())
        }
        .buttonStyle(.plain).focusable(false)
        .help(name).accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
      }
    }
    .background {
      GeometryReader { proxy in
        if let index = options.firstIndex(of: selection) {
          // Each preceding page will be collapsed. Never chase its animated width.
          let stride =
            symbol == nil
            ? (proxy.size.width + spacing) / CGFloat(options.count) : iconWidth + spacing
          let destination = CGFloat(index) * stride
          let base = Color.white.opacity(scheme == .dark ? 0.11 : 0.94)
          Capsule()
            .fill(base.shadow(.drop(color: .black.opacity(0.09), radius: 1.5, y: 1)))
            .overlay { Capsule().fill(.tint.opacity(focused ? 0.12 : 0.025)) }
            .frame(width: symbol == nil ? max(0, stride - spacing) : pageWidth)
            .offset(x: destination)
            .animation(motion, value: selection)
            .allowsHitTesting(false)
        }
      }
    }
    .modifier(SwitcherSurface(focus: $focused, inTitleBar: symbol != nil))
    .fixedSize(horizontal: !expand, vertical: true)
    .animation(motion, value: selection)
    .accessibilityElement(children: .contain).accessibilityLabel(title)
    .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
      let forward = key.key == .rightArrow
      let index = options.firstIndex(of: selection) ?? (forward ? -1 : options.count)
      let next = index + (forward ? 1 : -1)
      if options.indices.contains(next) { selection = options[next] }
      return .handled
    }
  }
}

extension Switcher where Leading == EmptyView {
  init(
    title: String, options: [Option], selection: Binding<Option>,
    symbol: ((Option) -> String)? = nil, expand: Bool = false,
    label: @escaping (Option) -> String
  ) {
    self.init(
      title: title, options: options, selection: selection, symbol: symbol, expand: expand,
      leading: { _ in EmptyView() }, label: label)
  }
}

/// Open-ended date ranges use previous and next actions around the current period.
struct DateSwitcher: View {
  let unit: Calendar.Component
  let label: String
  let step: (Int) -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @FocusState private var focused: Bool

  var body: some View {
    HStack(spacing: 4) {
      arrow(-1)
      Text(label).font(DaypickStyle.heading).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
        .foregroundStyle(.primary)
        .contentTransition(reduceMotion ? .identity : .numericText())
      arrow(1)
    }
    .modifier(SwitcherSurface(focus: $focused))
    .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: label)
    .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
      step(key.key == .leftArrow ? -1 : 1)
      return .handled
    }
  }

  private func arrow(_ delta: Int) -> some View {
    let name =
      switch unit {
      case .year: delta < 0 ? L("Previous year") : L("Next year")
      case .month: delta < 0 ? L("Previous month") : L("Next month")
      case .weekOfYear: delta < 0 ? L("Previous week") : L("Next week")
      default: delta < 0 ? L("Previous day") : L("Next day")
      }
    return Button {
      focused = true
      step(delta)
    } label: {
      Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
        .font(.callout.weight(.semibold)).frame(width: 26, height: 26)
        .foregroundStyle(
          focused ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary.opacity(0.78)))
    }
    .buttonStyle(MenuRow()).focusable(false)
    .help(name).accessibilityLabel(name)
  }
}
