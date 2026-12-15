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

struct Board: View {
  @Environment(\.boardColumns) private var columns
  @EnvironmentObject var store: Store
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let scope: TaskScope
  @Binding var selection: String?
  @Binding var showDetails: Bool
  @State private var frames = [String: CGRect]()
  @GestureState private var drag: CardDrag?
  @FocusState private var focusedCard: String?
  @State private var refocusAfterMove: String?
  @State private var activeColumn: Int?
  @State private var draftColumn = 0
  private let gap: CGFloat = 12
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
  private func target(_ t: Item, _ v: DragGesture.Value, _ size: CGSize) -> CardDrag {
    let pt = v.location
    let index = Int((pt.x + gap / 2) / (size.width + gap))
    guard pt.x >= 0, pt.y >= 0, pt.y < size.height, columns.indices.contains(index) else {
      return CardDrag(task: t, translation: v.translation, column: nil, before: nil)
    }
    let column = columns[index].id
    let next = ordered(column).first { item in
      guard item.id != t.id, let rect = frames[item.id] else { return false }
      return rect.midY > pt.y
    }
    return CardDrag(task: t, translation: v.translation, column: column, before: next?.id)
  }
  func gesture(_ t: Item, _ size: CGSize) -> some Gesture {
    DragGesture(minimumDistance: 4, coordinateSpace: .named("board")).updating($drag) {
      v, state, _ in
      state = target(t, v, size)
    }.onEnded { v in
      let dest = target(t, v, size)
      if let col = dest.column {
        move(t, to: col, before: dest.before)
      }
    }
  }
  var body: some View {
    GeometryReader { geo in
      let count = CGFloat(columns.count)
      let available = geo.size.width - gap * count
      let addWidth = min(220, max(72, min(available / (count + 1), available - count * 174)))
      let width = max(162, (available - addWidth) / count)
      let size = CGSize(width: width, height: geo.size.height)
      ScrollViewReader { reader in
        ScrollView(.horizontal) {
          HStack(alignment: .top, spacing: gap) {
            ForEach(columns) { list in
              column(list, size).frame(width: width).id(list.id)
            }
            AddColumn().frame(width: addWidth)
          }
          .frame(height: geo.size.height)
          .overlay(alignment: .topLeading) { dragPreview }
          .coordinateSpace(name: "board")
        }
        .onChange(of: columns.count) { old, new in
          if new > old, let last = columns.last {
            reader.scrollTo(last.id, anchor: .trailing)
          }
        }
        .onChange(of: selectedColumn) {
          if let selectedColumn, showDetails { reader.scrollTo(selectedColumn) }
        }
        .onChange(of: activeColumn) {
          if let activeColumn { reader.scrollTo(activeColumn) }
        }
      }
      .onChange(of: activeColumn) { if let activeColumn { draftColumn = activeColumn } }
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
  @ViewBuilder private var dragPreview: some View {
    if let drag, let r = frames[drag.task.id] {
      Card(item: drag.task, origin: scope.origins[drag.task.id])
        .frame(width: r.width, height: r.height)
        .shadow(color: .black.opacity(0.24), radius: 12, y: 6)
        .position(x: r.midX + drag.translation.width, y: r.midY + drag.translation.height)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
  }
  func column(_ list: BoardColumn, _ size: CGSize) -> some View {
    let status = list.id
    let items = ordered(status)
    let preview = BoardReflow(items, status: status, drag: drag, frames: frames)
    let motion: Animation? = reduceMotion || drag == nil ? nil : .spring(duration: 0.24, bounce: 0.08)
    let well = RoundedRectangle(cornerRadius: 22, style: .continuous)
    return VStack(alignment: .leading, spacing: 0) {
      ColumnHeading(column: list, count: items.count)
        .padding(.horizontal, 6).padding(.top, 7)
      BoardAddCard(status: status, activeColumn: $activeColumn)
        .padding(.horizontal, 10).padding(.top, 6)
      BoardList(adding: activeColumn == status, firstID: items.first?.id) {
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
              .gesture(gesture(item, size))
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
                    Button(destination.name, systemImage: destination.icon) {
                      move(item, to: destination.id)
                    }
                  }
                }
              }
          }
          if items.isEmpty && preview.slotY == nil {
            Text("暂无任务").font(DaypickStyle.detail).foregroundStyle(.tertiary).padding(.top, 40)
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
    .background(statusTint(status).opacity(drag?.column == status ? 0.085 : 0), in: well)
    .background(.black.opacity(scheme == .dark ? 0.20 : 0.035), in: well)
  }
}

/// Fade only where the column continues offscreen. The header and drag preview stay outside the mask.
private struct BoardList<Content: View>: View {
  let adding: Bool
  let firstID: String?
  @ViewBuilder let content: Content
  @State private var fade = EdgeInsets()

  var body: some View {
    ScrollViewReader { reader in
      ScrollView {
        content
          .padding(.horizontal, 10)
          .padding(.vertical, 12)
          .onGeometryChange(for: EdgeInsets.self) { proxy in
            guard let viewport = proxy.bounds(of: .scrollView(axis: .vertical)) else {
              return EdgeInsets()
            }
            let limit = min(26, viewport.height / 4)
            return EdgeInsets(
              top: min(limit, max(0, viewport.minY)), leading: 0,
              bottom: min(limit, max(0, proxy.size.height - viewport.maxY)), trailing: 0)
          } action: { fade = $0 }
          .id("columnTop")
      }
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
      RoundedRectangle(cornerRadius: radius, style: .continuous)
        .fill(LinearGradient(
          colors: dark ? [Color(white: 0.24), Color(white: 0.185)] : [.white, Color(white: 0.995)],
          startPoint: .topLeading, endPoint: .bottomTrailing))
        .shadow(color: .black.opacity(dark ? 0.20 : 0.065), radius: 0.8, y: 1)
        .shadow(color: .black.opacity(dark ? 0.14 : 0.045), radius: 3, y: 2)
    }
  }
}
