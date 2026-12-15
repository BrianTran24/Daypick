import SwiftUI

extension Array where Element == GitHubMember {
  var labels: String { map(\.label).joined(separator: L("、")) }
}

struct MemberAvatar: View {
  let member: GitHubMember
  let size: CGFloat

  var body: some View {
    // Only use the numeric account ID on GitHub's public avatar host.
    AsyncImage(url: URL(string: "https://avatars.githubusercontent.com/u/\(member.id)?s=64")) { phase in
      if let image = phase.image {
        image.resizable().scaledToFill()
      } else {
        Text(member.login.prefix(1).uppercased())
          .font(.system(size: size * 0.52, weight: .semibold, design: .rounded))
          .foregroundStyle(.white)
          .frame(width: size, height: size)
          .background(Color(hue: Double(member.id % 29) / 29, saturation: 0.58, brightness: 0.62))
      }
    }
    .frame(width: size, height: size).clipShape(Circle())
    .overlay(Circle().strokeBorder(.white.opacity(0.5), lineWidth: 0.8))
    .accessibilityHidden(true)
  }
}

struct AssigneeAvatars: View {
  let members: [GitHubMember]
  var size: CGFloat = 21

  var body: some View {
    let visible = members.prefix(members.count > 3 ? 2 : 3)
    let hidden = members.count - visible.count
    HStack(spacing: -size * 0.28) {
      ForEach(visible) { member in MemberAvatar(member: member, size: size) }
      if hidden > 0 {
        Text("+\(hidden)").font(.system(size: 10, weight: .semibold, design: .rounded))
          .lineLimit(1).minimumScaleFactor(0.65)
          .padding(.horizontal, 2).frame(minWidth: size, maxWidth: size + 8, minHeight: size)
          .background(.background, in: Capsule())
      }
    }.fixedSize()
      .help(members.labels)
      .accessibilityElement(children: .ignore).accessibilityLabel(L("负责人 ") + members.labels)
  }
}

struct AssigneeRow: View {
  @Binding var members: [GitHubMember]
  @State private var open = false

  var body: some View {
    Button { open = true } label: {
      HStack(spacing: 6) {
        Label(L("负责人"), systemImage: "person.2").foregroundStyle(Color.primary.opacity(0.64))
          .fixedSize()
        Spacer(minLength: 4)
        if members.isEmpty {
          Text(L("未指派")).foregroundStyle(Color.primary.opacity(0.48))
        } else {
          AssigneeAvatars(members: members, size: 20)
          if members.count == 1 {
            Text(members.labels).lineLimit(1).truncationMode(.middle)
          }
        }
      }.frame(minHeight: 32)
    }.buttonStyle(MenuRow())
      .accessibilityLabel(L("负责人，") + (members.isEmpty ? L("未指派") : members.labels))
      .help(members.isEmpty ? L("选择 GitHub 仓库协作者") : members.labels)
      .popover(isPresented: $open) {
        MemberPicker(selection: $members) { open = false }
      }
  }
}

struct MemberPicker: View {
  @EnvironmentObject private var store: Store
  @Binding var selection: [GitHubMember]
  let finish: () -> Void
  @State private var search = ""
  @State private var cursor: Int64?
  @State private var error: String?
  @FocusState private var focused: Bool

  private var directory: MemberDirectory? {
    store.workspace?.sharingCurrentStory == true ? store.profile.directory : nil
  }

  private func toggle(_ member: GitHubMember) {
    if selection.contains(where: { $0.id == member.id }) {
      selection.removeAll { $0.id == member.id }
    } else if directory?.members.contains(member) == true {
      selection.append(member)
    }
  }

  var body: some View {
    let members = directory?.members ?? []
    let ids = Set(members.map(\.id))
    // Historical assignees outside the directory are removable, never selectable.
    let previous = selection.filter { !ids.contains($0.id) }
    let rows = (previous + members).filter {
      search.clean.isEmpty || $0.label.localizedCaseInsensitiveContains(search.clean)
    }
    let current = rows.first { $0.id == cursor } ?? rows.first
    VStack(alignment: .leading, spacing: 9) {
      HStack(spacing: 8) {
        Text(selection.isEmpty ? L("指派给") : L("已选 %1$@ 人", selection.count)).font(DaypickStyle.heading)
        if directory != nil {
          Button {
            Task {
              error = nil
              do { try await store.refreshMembers() } catch { self.error = error.localizedDescription }
            }
          } label: {
            Image(systemName: "arrow.clockwise").frame(width: 22, height: 22)
          }.buttonStyle(MenuRow()).disabled(store.loadingMembers)
            .help(L("刷新仓库协作者")).accessibilityLabel(L("刷新仓库协作者"))
        }
        Spacer()
        if !selection.isEmpty {
          Button(L("清空")) { selection = [] }.buttonStyle(.plain).foregroundStyle(.secondary)
        }
        Button(L("完成"), action: finish).buttonStyle(.borderedProminent)
      }
      if directory != nil {
        TextField(L("搜索 GitHub 协作者"), text: $search).textFieldStyle(.roundedBorder)
          .focused($focused).onChange(of: search) { cursor = nil }
          .onSubmit {
            if search.clean.isEmpty { finish() }
            else if let current { toggle(current); search = "" }
          }
          .onKeyPress(keys: [.upArrow, .downArrow, .space]) { key in
            guard let current, let index = rows.firstIndex(of: current) else { return .handled }
            if key.key == .space {
              toggle(current)
            } else {
              let delta = key.key == .upArrow ? -1 : 1
              cursor = rows[(index + delta + rows.count) % rows.count].id
            }
            return .handled
          }
          .help(L("上下键选择，空格勾选，回车完成。搜索时可按回车勾选匹配项。"))
      }
      if !rows.isEmpty {
        ScrollViewReader { reader in
          ScrollView {
            LazyVStack(spacing: 0) {
              ForEach(rows) { member in
                row(member, highlighted: focused && current?.id == member.id,
                  available: ids.contains(member.id))
              }
            }
          }
          .frame(height: CGFloat(min(rows.count, 6)) * 30)
          .onChange(of: current?.id, initial: true) { if let current { reader.scrollTo(current.id) } }
        }
      } else if directory != nil {
        Text(search.clean.isEmpty ? L("没有可选的仓库协作者") : L("没有匹配的协作者"))
          .foregroundStyle(.secondary)
      }
      if let error {
        Text(error).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      } else if store.sync.repository != nil && store.workspace?.sharingCurrentStory != true {
        Text(L("只有共享故事可以指派给仓库协作者。")).foregroundStyle(.secondary)
      } else if directory == nil {
        let connected = store.sync.repository != nil
        Text(connected ? L("在「协作与署名」验证 GitHub 身份后即可指派任务。") : L("连接 GitHub 仓库后可选择协作者。"))
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if store.panel == nil {
          Button(connected ? L("协作与署名…") : L("连接 GitHub 仓库…")) {
            store.panel = connected ? .collaboration : .sync()
          }.buttonStyle(.link)
        }
      }
    }
    .padding(12).frame(width: 288).font(DaypickStyle.body)
    .onAppear { focused = true }
    .task {
      // Only refresh verified members here. Invitations belong to the avatar menu.
      if directory != nil { try? await store.refreshMembers() }
    }
  }

  private func row(_ member: GitHubMember, highlighted: Bool, available: Bool) -> some View {
    let selected = selection.contains { $0.id == member.id }
    return Button { toggle(member) } label: {
      HStack(spacing: 7) {
        MemberAvatar(member: member, size: 20)
        Text(member.label).lineLimit(1).truncationMode(.middle).help(member.label)
        if !available {
          Text(L("仅可移除")).foregroundStyle(.secondary).fixedSize()
        } else if member.id == directory?.viewer.id {
          Text(L("我")).foregroundStyle(.secondary)
        }
        Spacer(minLength: 4)
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.45))
      }.padding(.horizontal, 8).frame(height: 30)
    }
    .buttonStyle(MenuRow())
    .background(.tint.opacity(highlighted ? 0.15 : 0), in: .rect(cornerRadius: 11))
    .accessibilityLabel(member.label + (available ? "" : L("，仅可移除")))
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

struct CollaborationPanel: View {
  @EnvironmentObject private var store: Store
  @State private var token = ""
  @State private var name = ""
  @State private var message: String?
  @State private var replacing = false
  private var directory: MemberDirectory? { store.profile.directory }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text(L("协作与署名")).font(DaypickStyle.panelTitle)
        Spacer()
        Button { store.panel = nil } label: { Image(systemName: "xmark.circle.fill") }
          .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel(L("关闭"))
      }
      if let repo = store.sync.repository {
        Label(repo.path, systemImage: "person.2").font(DaypickStyle.heading)
          .lineLimit(1).truncationMode(.middle).help(repo.path)
        if let directory {
          HStack {
            Text(directory.viewer.label).fontWeight(.medium).lineLimit(1)
              .truncationMode(.middle).help(directory.viewer.label)
            Text(L("· %1$@ 位参与者", directory.members.count)).foregroundStyle(.secondary).fixedSize()
            Spacer()
            Button(L("刷新")) { verify() }
          }
          Text(L("新记录使用此账号署名。上次更新 %1$@", directory.fetched.formatted(.dateTime.locale(Localization.shared.locale).year().month().day().hour().minute())))
            .foregroundStyle(.secondary)
          HStack {
            Button(replacing ? L("取消更换") : L("更换账号")) { replacing.toggle(); token = ""; message = nil }
            Button(L("移除本机令牌")) {
              do { try store.clearMembers(); message = nil; token = ""; replacing = false }
              catch { message = error.localizedDescription }
            }
          }
        }
        if directory == nil || replacing {
          Text(L("用有权查看协作者的 GitHub 账号创建细粒度令牌，选择此仓库并保留「元数据」读取权限。令牌只保存在这台 Mac 的钥匙串中。"))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          SecureField(L("GitHub 个人访问令牌"), text: $token).textFieldStyle(.roundedBorder)
          HStack {
            Link(L("在 GitHub 创建令牌"), destination: URL(string: "https://github.com/settings/personal-access-tokens/new")!)
            Spacer()
            Button(L("验证并保存")) { verify(token) }.disabled(token.clean.isEmpty)
              .buttonStyle(.borderedProminent)
          }
        }
      } else {
        Text(L("连接 GitHub 仓库后，可验证协作身份并读取参与者列表。"))
        Button(L("连接 GitHub 仓库…")) { store.panel = .sync() }
      }
      if directory == nil {
        Divider()
        Text(L("本地署名")).font(DaypickStyle.heading)
        Text(L("未验证 GitHub 身份时，新记录会标明「本地」，署名随任务同步给协作者。修改署名只对新记录生效。"))
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        HStack {
          TextField(L("本地署名"), text: $name).textFieldStyle(.roundedBorder)
          Button(L("保存署名")) {
            do { try store.setLocalName(name); store.panel = nil }
            catch { message = error.localizedDescription }
          }.disabled(name.clean.isEmpty || name.clean == store.profile.localName)
        }
      }
      if store.loadingMembers { ProgressView(L("正在读取 GitHub 参与者…")).controlSize(.small) }
      if let message { Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    }.disabled(store.loadingMembers)
      .onAppear { name = store.profile.localName }
  }

  private func verify(_ credential: String = "") {
    token = ""
    message = nil
    Task {
      do { try await store.refreshMembers(token: credential); replacing = false }
      catch { message = error.localizedDescription }
    }
  }
}
