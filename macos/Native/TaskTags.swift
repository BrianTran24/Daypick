import SwiftUI

private let palette: [(key: String, title: String, color: Color)] = [
  ("red", "红色", .red), ("orange", "橙色", .orange), ("yellow", "黄色", .yellow),
  ("green", "绿色", .green), ("teal", "青色", .teal), ("blue", "蓝色", .blue),
  ("purple", "紫色", .purple), ("pink", "粉色", .pink),
]

extension TaskTag {
  var tint: Color { palette.first { $0.key == color }?.color ?? .secondary }
}

struct TagDots: View {
  let tags: [TaskTag]
  var limit = 4

  var body: some View {
    if !tags.isEmpty {
      let names = tags.map(\.name).joined(separator: L("、"))
      HStack(spacing: 4) {
        ForEach(tags.prefix(limit)) { tag in
          Circle().fill(tag.tint).frame(width: 8, height: 8)
        }
        if tags.count > limit {
          Text("+\(tags.count - limit)").font(.caption2).foregroundStyle(.secondary)
        }
      }.fixedSize().help(names).accessibilityElement(children: .ignore)
        .accessibilityLabel(L("标签，") + names)
    }
  }
}

struct TagPanel: View {
  @Binding var tags: [TaskTag]
  let saved: [TaskTag]
  var finish: (() -> Void)?
  var close: (() -> Void)?
  @Environment(\.dismiss) private var dismiss
  @State private var name = ""
  @State private var color = "red"
  @State private var created = [TaskTag]()
  @State private var cursor: String?
  @FocusState private var listFocused: Bool
  @FocusState private var editing: Bool

  private var options: [TaskTag] {
    let defaults = [
      TaskTag(name: L("工作"), color: "blue"), TaskTag(name: L("生活"), color: "green"),
      TaskTag(name: L("学习"), color: "purple"), TaskTag(name: L("跟进"), color: "orange"),
    ]
    var seen = Set<String>()
    return (saved + created + defaults + tags).filter { seen.insert($0.id).inserted }
  }

  private func toggle(_ tag: TaskTag) {
    if tags.contains(where: { $0.id == tag.id }) {
      tags.removeAll { $0.id == tag.id }
    } else {
      tags.append(tag)
    }
  }

  private func add() {
    guard !name.clean.isEmpty else {
      done()
      return
    }
    let candidate = TaskTag(name: name.clean, color: color)
    let match = options.first { $0.id == candidate.id }
    if match == nil { created.append(candidate) }
    if !tags.contains(where: { $0.id == candidate.id }) { tags.append(match ?? candidate) }
    name = ""
  }

  private func done() {
    if let action = finish ?? close { action() } else { dismiss() }
  }

  var body: some View {
    let choices = options
    let existing = choices.first { $0.id == name.clean.lowercased() }
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(L("标签")).font(DaypickStyle.heading)
        Spacer()
        Button(L("清空")) { tags = [] }.disabled(tags.isEmpty)
          .buttonStyle(.plain).foregroundStyle(.secondary)
        Button(finish == nil ? L("完成") : L("添加卡片")) {
          if !name.clean.isEmpty { add() }
          done()
        }.buttonStyle(.borderedProminent)
      }
      tagList(choices)
      VStack(spacing: 9) {
        HStack {
          TextField(L("新标签名称"), text: $name).textFieldStyle(.plain).focused($editing).onSubmit(add)
          Button(action: add) {
            Image(systemName: existing == nil ? "plus.circle.fill" : "checkmark.circle.fill")
              .font(.title2).foregroundStyle(.tint)
          }.buttonStyle(.plain).disabled(name.clean.isEmpty)
            .accessibilityLabel(existing == nil ? L("添加标签") : L("选用已有标签"))
        }.padding(.horizontal, 10).frame(height: 32)
          .background(.primary.opacity(0.055), in: .rect(cornerRadius: 9))
        if let existing {
          Label(L("使用已有的「%1$@」", existing.name), systemImage: "tag.fill")
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        } else {
          HStack(spacing: 0) {
            ForEach(palette, id: \.key) { entry in
              Button {
                color = entry.key
              } label: {
                Circle().fill(entry.color).frame(width: 15, height: 15)
                  .padding(3).overlay {
                    if color == entry.key { Circle().strokeBorder(entry.color, lineWidth: 1.5) }
                  }.frame(maxWidth: .infinity, minHeight: 25).contentShape(Rectangle())
              }.buttonStyle(.plain).help(L(entry.title)).accessibilityLabel(L(entry.title))
                .accessibilityAddTraits(color == entry.key ? .isSelected : [])
            }
          }
        }
      }
    }.padding(12).frame(width: 274).font(DaypickStyle.body).fontDesign(.rounded)
  }

  private func tagList(_ choices: [TaskTag]) -> some View {
    ScrollViewReader { proxy in
      FadingScrollView {
        LazyVStack(spacing: 0) {
          ForEach(choices) { tag in
            let selected = tags.contains { $0.id == tag.id }
            Button {
              toggle(tag)
            } label: {
              HStack(spacing: 9) {
                Circle().fill(tag.tint).frame(width: 9, height: 9)
                Text(tag.name).lineLimit(1)
                Spacer()
                if selected {
                  Image(systemName: "checkmark").font(.callout.bold()).foregroundStyle(.tint)
                }
              }.padding(.horizontal, 10).frame(height: DaypickStyle.menuRow)
            }.buttonStyle(MenuRow(selected: listFocused && cursor == tag.id))
              .accessibilityValue(selected ? L("已选") : L("未选"))
          }
        }
      }
      .frame(height: CGFloat(min(6, choices.count)) * DaypickStyle.menuRow)
      .onChange(of: cursor) { if let cursor { proxy.scrollTo(cursor) } }
      .focusable().focusEffectDisabled().focused($listFocused)
      .onAppear { listFocused = true }
      .onKeyPress(keys: [.upArrow, .downArrow, .space, .return, .tab]) { key in
        let index = choices.firstIndex { $0.id == cursor }
        switch key.key {
        case .return: done()
        case .tab: editing = true
        case .space:
          let tag = choices[index ?? 0]
          cursor = tag.id
          toggle(tag)
        default:
          let down = key.key == .downArrow
          let next = (index ?? (down ? -1 : 0)) + (down ? 1 : -1)
          cursor = choices[(next + choices.count) % choices.count].id
        }
        return .handled
      }
      .help(L("上下键选择，空格勾选，Tab 新建，回车完成"))
    }
  }
}
