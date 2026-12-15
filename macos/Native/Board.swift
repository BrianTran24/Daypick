import SwiftUI

private struct CardRects: PreferenceKey {
  static let defaultValue: [String: CGRect] = [:]
  static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
    value.merge(nextValue(), uniquingKeysWith: { _, b in b })
  }
}

/// Animate compression alongside displacement, even if the drag ends mid-spring
/// and the original card height is no longer available in the preview.
private struct MakeRoom: ViewModifier, Animatable {
  var animatableData: AnimatablePair<CGFloat, CGFloat>

  init(shift: CGFloat) {
    animatableData = AnimatablePair(shift, shift == 0 ? 0 : 1)
  }

  func body(content: Content) -> some View {
    let progress = min(1, abs(animatableData.second))
    content
      .scaleEffect(x: 1, y: 1 - 0.14 * progress * (1 - progress))
      .offset(y: animatableData.first)
  }
}

// The pointer stays in viewport coordinates while the board scrolls underneath it.
private struct BoardGrab {
  enum Source { case column(Int), card(Item) }
  let source: Source
  let start: CGPoint
  let cardFrame: CGRect?
  var pointer: CGPoint

  init(_ source: Source, _ value: DragGesture.Value, scrollX: CGFloat, frames: [String: CGRect]) {
    self.source = source
    // The source row may scroll offscreen while the pointer stays still.
    if case .card(let item) = source { cardFrame = frames[item.id] } else { cardFrame = nil }
    start = CGPoint(x: value.startLocation.x + scrollX, y: value.startLocation.y)
    pointer = value.location
  }

  func translation(_ scrollX: CGFloat) -> CGSize {
    CGSize(width: pointer.x + scrollX - start.x, height: pointer.y - start.y)
  }
}

struct Board: View {
  @Environment(\.boardColumns) private var columns
  @EnvironmentObject var store: Store
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let scope: TaskScope
  @Binding var selection: String?
  @Binding var showDetails: Bool
  let line: String
  let branch: String?
  @State private var frames = [String: CGRect]()
  @GestureState private var grab: BoardGrab?
  @State private var visible = CGRect.zero
  private var scrollX: CGFloat { visible.minX }
  private var contentWidth: CGFloat { CGFloat(columns.count) * BoardMetrics.step + BoardMetrics.addWidth }
  @FocusState private var focusedCard: String?
  @State private var refocusAfterMove: String?
  @State private var activeColumn: Int?
  @State private var draftColumn = 0
  private func inspect(_ id: String) {
    focusedCard = id
    selection = id
    showDetails = true
  }
  private func move(_ item: Item, to status: Int, before: String? = nil) {
    // Only moves initiated here should restore card focus. The inspector keeps its own focus.
    let restore = item.status != status && showDetails && selection == item.id && focusedCard != nil
    if store.change("move", ["id": item.id, "status": status, "before": before ?? ""]), restore {
      refocusAfterMove = item.id
    }
  }
  func ordered(_ status: Int) -> [Item] {
    scope.tasks.filter {
      $0.status == status && ($0.priority == store.filter || store.filter == -1)
    }.sorted { $0.rank < $1.rank }
  }
  private func cardDrag(_ grab: BoardGrab?, in viewport: CGSize) -> CardDrag? {
    guard let grab, case .card(let t) = grab.source else { return nil }
    let pt = grab.pointer
    let translation = grab.translation(scrollX)
    guard CGRect(origin: .zero, size: viewport).contains(pt),
      let index = BoardMetrics.index(at: pt.x + scrollX, count: columns.count)
    else {
      return CardDrag(task: t, translation: translation, column: nil, before: nil)
    }
    let column = columns[index].id
    let next = ordered(column).first { item in
      guard item.id != t.id, let rect = frames[item.id] else { return false }
      return rect.midY > pt.y
    }
    return CardDrag(task: t, translation: translation, column: column, before: next?.id)
  }

  private func columnDrag(_ grab: BoardGrab?) -> ColumnDrag? {
    guard let grab, case .column(let id) = grab.source,
      let source = columns.firstIndex(where: { $0.id == id }) else { return nil }
    return ColumnDrag(source: source, translation: grab.translation(scrollX).width, count: columns.count)
  }

  private func reorder(_ source: Int, to target: Int) {
    guard columns.indices.contains(source), columns.indices.contains(target), source != target else { return }
    let selected = selection
    let fields = ["id": columns[source].id, "target": columns[target].id]
    if store.change("moveColumn", fields), showDetails {
      // The inspector may be showing the first card by default. Keep that card open.
      selection = selected
    }
  }

  private func gesture(_ source: BoardGrab.Source, in viewport: CGSize) -> some Gesture {
    DragGesture(minimumDistance: 5, coordinateSpace: .named("boardViewport"))
      .updating($grab) { value, state, _ in
        if state == nil { state = BoardGrab(source, value, scrollX: scrollX, frames: frames) }
        state?.pointer = value.location
      }
      .onEnded { value in
        guard CGRect(origin: .zero, size: viewport).contains(value.location) else { return }
        var final = grab ?? BoardGrab(source, value, scrollX: scrollX, frames: frames)
        final.pointer = value.location
        if let slide = columnDrag(final) {
          reorder(slide.source, to: slide.target)
        } else if let card = cardDrag(final, in: viewport), let destination = card.column {
          move(card.task, to: destination, before: card.before)
        }
      }
  }

  var body: some View {
    ScrollViewReader { reader in
      VStack(spacing: 12) {
        HStack(spacing: 7) {
          Image(systemName: "square.stack").foregroundStyle(.secondary)
          Text(line).fontWeight(.medium)
          if let branch {
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
            Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary)
            Text(branch).fontWeight(.medium)
          }
          Spacer(minLength: 0)
          if visible.width > 0 && contentWidth > visible.width + 1 {
            HStack(spacing: 2) {
              arrow(left: true, reader: reader)
              arrow(left: false, reader: reader)
            }
            .padding(2).background(.black.opacity(scheme == .dark ? 0.16 : 0.045), in: Capsule())
          }
        }
        .lineLimit(1).truncationMode(.middle)
        .frame(height: 28).padding(.leading, 12)
        lists(reader)
      }
    }
  }

  private func arrow(left: Bool, reader: ScrollViewProxy) -> some View {
    let label = left ? L("向左滚动列表") : L("向右滚动列表")
    let enabled = left ? visible.minX > 1 : visible.maxX < contentWidth - 1
    return Button {
      let step = BoardMetrics.step
      let index = left ? Int(ceil((scrollX - 1) / step)) - 1 : Int(floor((scrollX + 1) / step)) + 1
      withAnimation(reduceMotion ? nil : .smooth(duration: 0.26)) {
        if columns.indices.contains(index) {
          reader.scrollTo(columns[index].id, anchor: .leading)
        }
      }
    } label: {
      Image(systemName: left ? "chevron.left" : "chevron.right")
        .font(.callout.weight(.semibold)).frame(width: 28, height: 24)
        .foregroundStyle(Color.primary.opacity(enabled ? 0.75 : 0.22))
    }
    .buttonStyle(MenuRow()).disabled(!enabled).help(label).accessibilityLabel(label)
  }

  private func horizontalSpeed(in viewport: CGSize) -> CGFloat {
    guard let pointer = grab?.pointer,
      BoardMetrics.nextIndex(pointer: pointer, viewport: viewport, scrollX: scrollX, count: columns.count) != nil
    else { return 0 }
    return BoardMetrics.edgeSpeed(pointer.x, extent: viewport.width)
  }

  private func lists(_ reader: ScrollViewProxy) -> some View {
    GeometryReader { geo in
      let viewport = geo.size
      let drag = cardDrag(grab, in: viewport)
      let slide = columnDrag(grab)
      let speed = horizontalSpeed(in: viewport)
      let shadowRoom: CGFloat = slide == nil ? 0 : 12
      ScrollView(.horizontal) {
        HStack(alignment: .top, spacing: BoardMetrics.gap) {
          ForEach(Array(columns.enumerated()), id: \.element.id) { index, list in
            movingColumn(list, index: index, viewport: viewport, drag: drag, slide: slide)
              .id(list.id)
          }
          AddColumn().frame(width: BoardMetrics.addWidth)
        }
        .frame(height: viewport.height)
        .background {
          BoardAutoScroll(axis: .horizontal, speed: speed, trailingInset: BoardMetrics.addWidth + BoardMetrics.gap)
        }
        .coordinateSpace(.named("board"))
        .onGeometryChange(for: CGRect.self) { proxy in
          proxy.bounds(of: .scrollView(axis: .horizontal)) ?? .zero
        } action: { visible = $0 }
      }
      .coordinateSpace(.named("boardViewport"))
      // Only crop the lifted list's shadow at edges that fade into more columns.
      .scrollClipDisabled(slide != nil)
      .padding(shadowRoom)
      .mask {
        HStack(spacing: 0) {
          LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
            .frame(width: BoardMetrics.fadeLength(hidden: visible.minX, extent: visible.width))
          Color.black
          LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
            .frame(width: BoardMetrics.fadeLength(hidden: contentWidth - visible.maxX, extent: visible.width))
        }
        .padding(.leading, visible.minX > 0 ? shadowRoom : 0)
        .padding(.trailing, visible.maxX < contentWidth ? shadowRoom : 0)
      }
      .padding(-shadowRoom)
      .overlay(alignment: .topLeading) { dragPreview(drag, in: viewport) }
      .onChange(of: columns.count) { old, new in
        if new > old, let last = columns.last {
          reader.scrollTo(last.id, anchor: .trailing)
        }
      }
      .onChange(of: selectedColumn) {
        if let selectedColumn, showDetails { reader.scrollTo(selectedColumn) }
      }
      .onChange(of: viewport.width) { previous, width in
        // Keep a visible selection in view when the inspector or sidebar opens.
        guard width < previous, let selectedColumn, showDetails, grab == nil,
          let index = columns.firstIndex(where: { $0.id == selectedColumn }) else { return }
        let x = CGFloat(index) * BoardMetrics.step - scrollX
        if x < previous && x + BoardMetrics.width > width { reader.scrollTo(selectedColumn) }
      }
      .onChange(of: activeColumn) {
        if let activeColumn {
          draftColumn = activeColumn
          reader.scrollTo(activeColumn)
        }
      }
      .onChange(of: store.focusID) {
        // A successful add also refocuses the field for continuous entry in the same column.
        if activeColumn == nil {
          activeColumn = store.hasTaskDraft ? columns.column(draftColumn).id : 0
        }
      }
      .onChange(of: store.panel?.id) { if store.panel != nil { activeColumn = nil } }
      .onPreferenceChange(CardRects.self) { frames = $0 }
      .onChange(of: focusedCard) {
        // Moving a card between columns lets macOS focus its former neighbour.
        // While the inspector is open, only explicit activation changes its task.
        if !showDetails, let focusedCard { selection = focusedCard }
      }
    }
  }
  private var selectedColumn: Int? {
    scope.tasks.first { $0.id == selection }?.status
  }
  @ViewBuilder private func dragPreview(_ drag: CardDrag?, in viewport: CGSize) -> some View {
    if let drag, let r = grab?.cardFrame {
      let x = r.minX + drag.translation.width - scrollX
      let y = r.minY + drag.translation.height
      Card(item: drag.task, origin: scope.origins[drag.task.id],
        lift: .drop(color: .black.opacity(0.24), radius: 12, y: 6))
        .frame(width: r.width, height: r.height)
        .offset(
          x: BoardMetrics.previewOrigin(x, length: r.width, extent: viewport.width),
          y: BoardMetrics.previewOrigin(y, length: r.height, extent: viewport.height))
        .allowsHitTesting(false).accessibilityHidden(true)
    }
  }
  private func movingColumn(
    _ list: BoardColumn, index: Int, viewport: CGSize, drag: CardDrag?, slide: ColumnDrag?
  ) -> some View {
    let lifted = slide?.source == index
    let shift = slide?.shift(index) ?? 0
    let origin = CGFloat(index) * BoardMetrics.step - scrollX
    let previewX = BoardMetrics.previewOrigin(
      origin + (slide?.translation ?? 0), length: BoardMetrics.width, extent: viewport.width)
    let motion: Animation? = reduceMotion || slide == nil ? nil : .spring(duration: 0.26, bounce: 0.06)
    let well = RoundedRectangle(cornerRadius: 22, style: .continuous)
    return column(list, index: index, viewport: viewport, drag: drag)
      .frame(width: BoardMetrics.width)
      .clipShape(well)
      .background {
        // A single opaque surface keeps cards in other columns out of the lifted list.
        if lifted {
          let base = Color(white: scheme == .dark ? 0.15 : 0.94)
          let shadow = Color.black.opacity(scheme == .dark ? 0.32 : 0.14)
          well.fill(base.shadow(.drop(color: shadow, radius: 6, y: 2)))
        } else {
          well.fill(.black.opacity(scheme == .dark ? 0.20 : 0.035))
            .overlay { if drag?.column == list.id { well.fill(statusTint(list.id).opacity(0.085)) } }
        }
      }
      .offset(x: shift)
      .animation(motion, value: shift)
      .offset(x: lifted ? previewX - origin : 0)
      .zIndex(lifted ? 1 : 0)
  }
  private func column(_ list: BoardColumn, index: Int, viewport: CGSize, drag: CardDrag?) -> some View {
    let status = list.id
    let items = ordered(status)
    let preview = BoardReflow(items, status: status, drag: drag, frames: frames)
    let motion: Animation? = reduceMotion || drag == nil ? nil : .spring(duration: 0.24, bounce: 0.08)
    return VStack(alignment: .leading, spacing: 0) {
      ColumnHeading(column: list, count: items.count)
        .highPriorityGesture(gesture(.column(status), in: viewport))
        .accessibilityAction(named: L("列表左移")) { reorder(index, to: index - 1) }
        .accessibilityAction(named: L("列表右移")) { reorder(index, to: index + 1) }
        .padding(.horizontal, 6).padding(.top, 7)
      BoardAddCard(status: status, activeColumn: $activeColumn)
        .padding(.horizontal, 10).padding(.top, 6)
      BoardList(adding: activeColumn == status, firstID: items.first?.id,
        pointerY: drag?.column == status ? grab?.pointer.y : nil) {
        VStack(spacing: BoardReflow.spacing) {
          ForEach(items) { item in
            let selected = showDetails && selection == item.id
            let shift = preview.shifts[item.id, default: 0]
            Card(item: store.inspectorItem(item, owner: scope.owners[item.id]), origin: scope.origins[item.id],
              focused: showDetails ? selected : focusedCard == item.id)
              .brightness(showDetails && !selected && focusedCard == item.id ? (scheme == .dark ? 0.065 : -0.05) : 0)
              .onAppear {
                if refocusAfterMove == item.id {
                  refocusAfterMove = nil
                  focusedCard = item.id
                }
              }
              .modifier(MakeRoom(shift: shift))
              .animation(motion, value: shift)
              // Measure outside the animated transform so moving rows never move their thresholds.
              .background(
                GeometryReader { geo in
                  Color.clear.preference(
                    key: CardRects.self, value: [item.id: geo.frame(in: .named("board"))])
                }
              )
              .opacity(drag?.task.id == item.id ? 0 : 1)
              .gesture(gesture(.card(item), in: viewport))
              .onTapGesture { inspect(item.id) }
              .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
              .accessibilityAddTraits(selected ? .isSelected : [])
              .accessibilityAction { inspect(item.id) }
              .focusable().focused($focusedCard, equals: item.id).focusEffectDisabled()
              .onKeyPress(keys: [.return, .space]) { _ in
                inspect(item.id)
                return .handled
              }
              .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
                guard key.modifiers.contains(.option),
                  let index = columns.firstIndex(where: { $0.id == status })
                else { return .ignored }
                let next = index + (key.key == .leftArrow ? -1 : 1)
                guard columns.indices.contains(next) else { return .ignored }
                move(item, to: columns[next].id)
                return .handled
              }
              .contextMenu {
                ForEach(columns) { destination in
                  if destination.id != status {
                    Button(destination.displayName, systemImage: destination.icon) {
                      move(item, to: destination.id)
                    }
                  }
                }
              }
          }
          if items.isEmpty && preview.slotY == nil {
            Text(L("暂无任务")).font(DaypickStyle.detail).foregroundStyle(.tertiary).padding(.top, 40)
          }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, preview.extraHeight)
        .background(alignment: .top) {
          if let y = preview.slotY {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
              .fill(statusTint(status).opacity(0.07))
              .frame(height: preview.height)
              .offset(y: y)
              .animation(motion, value: y)
              .allowsHitTesting(false)
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Fade only where the column continues offscreen. The header and drag preview stay outside the mask.
private struct BoardList<Content: View>: View {
  let adding: Bool
  let firstID: String?
  let pointerY: CGFloat?
  @ViewBuilder let content: Content
  @State private var verticalBounds: ClosedRange<CGFloat> = 0...0
  @State private var fade = EdgeInsets()

  private var scrollSpeed: CGFloat {
    guard let pointerY else { return 0 }
    let top = verticalBounds.lowerBound
    let speed = BoardMetrics.edgeSpeed(pointerY - top, extent: verticalBounds.upperBound - top)
    let remaining = speed < 0 ? fade.top : fade.bottom
    return remaining > 0 ? speed : 0
  }

  var body: some View {
    ScrollViewReader { reader in
      ScrollView {
        content
          .padding(.horizontal, 10)
          .padding(.vertical, 12)
          .background { BoardAutoScroll(axis: .vertical, speed: scrollSpeed) }
          .onGeometryChange(for: EdgeInsets.self) { proxy in
            guard let viewport = proxy.bounds(of: .scrollView(axis: .vertical)) else {
              return EdgeInsets()
            }
            return EdgeInsets(
              top: BoardMetrics.fadeLength(hidden: viewport.minY, extent: viewport.height), leading: 0,
              bottom: BoardMetrics.fadeLength(hidden: proxy.size.height - viewport.maxY, extent: viewport.height),
              trailing: 0)
          } action: { fade = $0 }
          .id("columnTop")
      }
      .onGeometryChange(for: ClosedRange<CGFloat>.self) { proxy in
        let frame = proxy.frame(in: .named("boardViewport"))
        return frame.minY...frame.maxY
      } action: { verticalBounds = $0 }
      .onChange(of: firstID) {
        if adding { reader.scrollTo("columnTop", anchor: .top) }
      }
    }
    .mask {
      VStack(spacing: 0) {
        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
          .frame(height: fade.top)
        Color.black
        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
          .frame(height: fade.bottom)
      }
    }
  }
}

/// Show focus inside the card without changing its layout or drag target.
struct TaskCardSurface: ViewModifier {
  let status: Int
  let radius: CGFloat
  let baseOpacity: Double
  let focused: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovered = false

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    let tint = statusTint(status)
    let strength = focused ? 0.18 : hovered ? 0.06 : 0
    let compact = radius < 10
    let motion = reduceMotion ? nil : Animation.easeOut(duration: 0.16)
    content
      .background {
        shape.fill(LinearGradient(
          colors: [tint.opacity(baseOpacity + strength), tint.opacity(baseOpacity + strength * 0.18)],
          startPoint: .leading, endPoint: .trailing))
          .animation(motion, value: strength)
      }
      .overlay(alignment: .leading) {
        Capsule().fill(tint)
          .frame(width: compact ? 2 : 3, height: compact ? 10 : 18)
          .padding(.leading, compact ? 1 : 5)
          .opacity(focused ? 1 : 0)
          .animation(motion, value: focused)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
      .contentShape(shape)
      .onHover { hovered = $0 }
  }
}

struct Card: View {
  let item: Item
  var origin: String? = nil
  var focused = false
  var lift: ShadowStyle?
  @Environment(\.colorScheme) var scheme
  private let radius: CGFloat = 14
  private var dark: Bool { scheme == .dark }

  private var deadline: some View {
    Text(item.stamp)
      .foregroundStyle(item.status != 2 && item.date < Date() ? Color.red : Color.primary.opacity(0.64))
      .fixedSize()
  }

  private var metadata: some View {
    HStack(spacing: 6) {
      TagDots(tags: item.tags ?? [], limit: 3)
      PriorityLabel(priority: item.priority).foregroundStyle(Color.primary.opacity(0.64))
    }.fixedSize()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let origin {
        Label(origin, systemImage: "arrow.triangle.branch")
          .font(.caption).foregroundStyle(.secondary).lineLimit(1).help(origin)
      }
      HStack(alignment: .top, spacing: 6) {
        Text(item.title).font(DaypickStyle.title.weight(.medium)).lineLimit(3)
          .multilineTextAlignment(.leading).strikethrough(item.status == 2)
          .foregroundStyle(item.status == 2 ? .secondary : .primary)
          .frame(maxWidth: .infinity, alignment: .leading)
        if !item.assignees.isEmpty {
          AssigneeAvatars(members: item.assignees)
        }
      }
      if !item.notes.isEmpty {
        Text(item.notes).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 0) {
          if !item.day.isEmpty { deadline }
          Spacer(minLength: 6)
          metadata
        }
        VStack(alignment: .leading, spacing: 5) {
          if !item.day.isEmpty { deadline }
          metadata.frame(maxWidth: .infinity, alignment: .trailing)
        }
      }.font(.caption).padding(.top, 5)
    }
    .padding(.horizontal, 15).padding(.vertical, 13)
    .frame(maxWidth: .infinity, alignment: .leading)
    .modifier(TaskCardSurface(
      status: item.status, radius: radius, baseOpacity: dark ? 0.17 : 0.07, focused: focused))
    .background {
      // An opaque base isolates the status tint from the glass behind the board.
      let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
      let base = LinearGradient(
        colors: dark ? [Color(white: 0.24), Color(white: 0.185)] : [.white, Color(white: 0.995)],
        startPoint: .topLeading, endPoint: .bottomTrailing)
        .shadow(.drop(color: .black.opacity(dark ? 0.20 : 0.065), radius: 0.8, y: 1))
        .shadow(.drop(color: .black.opacity(dark ? 0.14 : 0.045), radius: 3, y: 2))
      if let lift {
        shape.fill(base.shadow(lift))
      } else {
        shape.fill(base)
      }
    }
  }
}
