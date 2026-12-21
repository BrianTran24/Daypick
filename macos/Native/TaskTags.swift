import SwiftUI

private let palette: [(key: String, title: String, color: Color)] = [
  ("red", "Red", .red), ("orange", "Orange", .orange), ("yellow", "Yellow", .yellow),
  ("green", "Green", .green), ("teal", "Teal", .teal), ("blue", "Blue", .blue),
  ("purple", "Purple", .purple), ("pink", "Pink", .pink),
]

extension TaskTag {
  var tint: Color { palette.first { $0.key == color }?.color ?? .secondary }
}

struct TagDots: View {
  let tags: [TaskTag]
  var limit = 4

  var body: some View {
    if !tags.isEmpty {
      let names = tags.map(\.name).joined(separator: L("List separator"))
      HStack(spacing: 4) {
        ForEach(tags.prefix(limit)) { tag in
          Circle().fill(tag.tint).frame(width: 8, height: 8)
        }
        if tags.count > limit {
          Text("+\(tags.count - limit)").font(.caption2).foregroundStyle(.secondary)
        }
      }.fixedSize().help(names).accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Tags, ") + names)
    }
  }
}

struct TagPanel: View {
  @Binding var tags: [TaskTag]
  @EnvironmentObject private var store: Store
  var finish: (() -> Void)?
  var close: (() -> Void)?
  @Environment(\.dismiss) private var dismiss
  @State private var name = ""
  @State private var color = "red"
  @State private var created = [TaskTag]()
  @State private var target: TagTarget?
  @State private var cursor: String?
  @FocusState private var listFocused: Bool
  @FocusState private var editing: Bool

  private var options: [TaskTag] {
    store.workspace?.tagChoices(extra: created + tags) ?? []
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
    Group {
      if let target {
        TagEditor(target: target, choices: options + store.tags, cancel: { self.target = nil }) { change in
          guard store.manageTag(change) else { return }
          created = change.applying(to: created)
          cursor = change.replacement?.id
          self.target = nil
        }
      } else {
        picker
      }
    }.padding(12).frame(width: 274).font(DaypickStyle.body).fontDesign(.rounded)
  }

  private var picker: some View {
    let choices = options
    let existing = choices.first { $0.id == name.clean.lowercased() }
    return VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(L("Tags")).font(DaypickStyle.heading)
        Spacer()
        Button(L("Clear All")) { tags = [] }.disabled(tags.isEmpty)
          .buttonStyle(.plain).foregroundStyle(.secondary)
        Button(finish == nil ? L("Done") : L("Add Card")) {
          if !name.clean.isEmpty { add() }
          done()
        }.buttonStyle(.borderedProminent)
      }
      if !choices.isEmpty { tagList(choices) }
      VStack(spacing: 9) {
        HStack {
          TextField(L("New tag name"), text: $name).textFieldStyle(.plain).focused($editing).onSubmit(add)
            .onAppear { if choices.isEmpty { editing = true } }
          Button(action: add) {
            Image(systemName: existing == nil ? "plus.circle.fill" : "checkmark.circle.fill")
              .font(.title2).foregroundStyle(.tint)
          }.buttonStyle(.plain).disabled(name.clean.isEmpty)
            .accessibilityLabel(existing == nil ? L("Add tag") : L("Use existing tag"))
        }.padding(.horizontal, 10).frame(height: 32)
          .background(.primary.opacity(0.055), in: .rect(cornerRadius: 9))
        if let existing {
          Label(L("Use existing tag “%1$@”", existing.name), systemImage: "tag.fill")
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        } else {
          TagPalette(color: $color)
        }
      }
    }
  }

  private func tagList(_ choices: [TaskTag]) -> some View {
    ScrollViewReader { proxy in
      FadingScrollView {
        LazyVStack(spacing: 0) {
          ForEach(choices) { tag in
            let selected = tags.contains { $0.id == tag.id }
            HStack(spacing: 2) {
              Button {
                toggle(tag)
              } label: {
                HStack(spacing: 9) {
                  Circle().fill(tag.tint).frame(width: 9, height: 9)
                  Text(tag.name).lineLimit(1).help(tag.name)
                  Spacer()
                  if selected {
                    Image(systemName: "checkmark").font(.callout.bold()).foregroundStyle(.tint)
                  }
                }.padding(.horizontal, 10).frame(height: DaypickStyle.menuRow)
              }.buttonStyle(MenuRow(selected: listFocused && cursor == tag.id))
                .accessibilityValue(selected ? L("Selected") : L("Not selected"))
              Button {
                target = store.workspace?.tagTarget(tag)
              } label: {
                Image(systemName: "pencil").foregroundStyle(.secondary)
                  .frame(width: DaypickStyle.menuRow, height: DaypickStyle.menuRow)
              }.buttonStyle(MenuRow()).help(L("Edit Tag"))
                .accessibilityLabel(L("Edit tag “%1$@”", tag.name))
            }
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
      .help(L("Use ↑ and ↓ to navigate, Space to select, Tab to create, and Return to finish."))
    }
  }
}

private struct TagPalette: View {
  @Binding var color: String

  var body: some View {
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

private struct TagEditor: View {
  let target: TagTarget
  let choices: [TaskTag]
  let cancel: () -> Void
  let commit: (TagChange) -> Void
  @State private var name: String
  @State private var color: String
  @State private var confirming = false
  @FocusState private var focused: Bool

  init(target: TagTarget, choices: [TaskTag], cancel: @escaping () -> Void, commit: @escaping (TagChange) -> Void) {
    self.target = target
    self.choices = choices
    self.cancel = cancel
    self.commit = commit
    _name = State(initialValue: target.tag.name)
    _color = State(initialValue: target.tag.color)
  }

  var body: some View {
    let tag = TaskTag(name: name.clean, color: color)
    let duplicate = tag.id != target.tag.id && choices.contains { $0.id == tag.id }
    let canSave = !tag.name.isEmpty && !duplicate && tag != target.tag
    VStack(alignment: .leading, spacing: 12) {
      Text(L("Edit Tag")).font(DaypickStyle.heading)
      HStack(spacing: 9) {
        Circle().fill(tag.tint).frame(width: 9, height: 9)
        TextField(L("Tag name"), text: $name).textFieldStyle(.plain).focused($focused)
          .onSubmit { if canSave { commit(TagChange(target: target, replacement: tag)) } }
      }.padding(.horizontal, 10).frame(height: 32)
        .background(.primary.opacity(0.055), in: .rect(cornerRadius: 9))
      TagPalette(color: $color)
      if duplicate {
        Text(L("This tag name is already in use.")).font(.caption).foregroundStyle(.red)
      } else {
        Text(L("Tasks using this tag in this story: %1$@", target.uses.count))
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        Button(role: .destructive) { confirming = true } label: {
          Label(L("Delete Tag"), systemImage: "trash")
        }.buttonStyle(.plain).foregroundStyle(.red)
        Spacer()
        Button(L("Cancel"), action: cancel)
        Button(L("Save")) { commit(TagChange(target: target, replacement: tag)) }
          .buttonStyle(.borderedProminent).disabled(!canSave)
      }
    }
    .onAppear { focused = true }
    .onExitCommand(perform: cancel)
    .alert(L("Delete tag “%1$@”?", target.tag.name), isPresented: $confirming) {
      Button(L("Cancel"), role: .cancel) {}
      Button(L("Delete Tag"), role: .destructive) { commit(TagChange(target: target, replacement: nil)) }
    } message: {
      Text(L("This removes the tag from %1$@ task(s) and any draft in this story. All tasks, other tags and history will be kept.", target.uses.count))
    }
  }
}
