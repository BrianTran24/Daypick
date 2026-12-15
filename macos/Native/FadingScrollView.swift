import SwiftUI

/// Measure the content inside its own scroll view so a nested list has independent edges.
struct FadingScrollView<Content: View>: View {
  private let axis: Axis
  private let content: Content
  private struct Edges: Equatable {
    var start: CGFloat = 0
    var end: CGFloat = 0
  }

  @State private var fade = Edges()

  init(_ axis: Axis = .vertical, @ViewBuilder content: () -> Content) {
    self.axis = axis
    self.content = content()
  }

  var body: some View {
    let axes: Axis.Set = axis == .vertical ? .vertical : .horizontal
    ScrollView(axes) {
      content
        .onGeometryChange(for: Edges.self) { proxy in
          guard let view = proxy.bounds(of: .scrollView(axis: axis)) else { return Edges() }
          let vertical = axis == .vertical
          let extent = vertical ? view.height : view.width
          let start = vertical ? view.minY : view.minX
          let end = vertical ? proxy.size.height - view.maxY : proxy.size.width - view.maxX
          // Leave most of a compact 26-point menu row legible.
          let limit: CGFloat = vertical ? 16 : 26
          return Edges(
            start: min(limit, BoardMetrics.fadeLength(hidden: start, extent: extent)),
            end: min(limit, BoardMetrics.fadeLength(hidden: end, extent: extent)))
        } action: { fade = $0 }
    }
    .mask { ScrollFadeMask(axis: axis, start: fade.start, end: fade.end) }
  }
}

struct ScrollFadeMask: View {
  let axis: Axis
  let start: CGFloat
  let end: CGFloat

  var body: some View {
    if axis == .horizontal {
      HStack(spacing: 0) {
        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
          .frame(width: start)
        Color.black
        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
          .frame(width: end)
      }
    } else {
      VStack(spacing: 0) {
        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
          .frame(height: start)
        Color.black
        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
          .frame(height: end)
      }
    }
  }
}
