import SwiftUI
import UniformTypeIdentifiers

private struct BackupPreview {
  let content: String
  let summary: String
  let backup: Data
}

struct SyncPanel: View {
  @EnvironmentObject private var store: Store
  @State private var input = ""
  @State private var password = ""
  @State private var repeatPass = ""
  @State private var notice = ""
  @State private var preview: BackupPreview?
  @State private var candidate: SyncInfo?
  @State private var catalog: RepositoryCatalog?
  @State private var adding = Set<String>()
  @State private var joining = Set<String>()
  @State private var reports = [RepositoryReport]()
  @State private var destination = ""
  @Environment(\.scenePhase) private var scenePhase
  @State private var gitAvailable: Bool?
  @State private var checkID = 0
  @State private var requestingInstall = false
  @State private var started = false

  let local: Bool
  let action: SyncAction?

  init(local: Bool = false, action: SyncAction? = nil) {
    self.local = local
    self.action = action
  }

  private var invitation: String? { if case .join(let path) = action { return path }; return nil }
  private var linking: String? { if case .link(let id) = action { return id }; return nil }
  private var connection: SyncInfo { candidate ?? SyncInfo() }
  private var creating: Bool { candidate != nil && connection.head == nil && connection.needsPull != true }
  private var personalStories: [Story] {
    store.workspace?.stories.filter { store.workspace?.connection(for: $0.id) == nil } ?? []
  }
  private var showConnections: Bool {
    guard !store.connections.isEmpty else { return false }
    switch action {
    case nil, .update, .manage: return true
    default: return false
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text(local ? L("本地备份") : catalog != nil ? L("选择故事") :
          showConnections && candidate == nil ? L("更新") : L("关联仓库")).font(DaypickStyle.panelTitle)
        Spacer()
        Button { store.panel = nil } label: { Image(systemName: "xmark.circle.fill") }
          .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel(L("关闭"))
      }
      if let preview {
        Text(preview.summary)
        Text(store.connections.isEmpty ? L("导入前会备份本机工作区。") :
          L("导入会先备份本机工作区并断开仓库连接。恢复的故事只保存在本机，仓库数据不变。"))
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        HStack {
          Button(L("返回")) { self.preview = nil }
          Spacer()
          Button(L("确认替换"), role: .destructive) { restore(preview) }
        }
      } else if local {
        passwordFields
        HStack {
          Spacer()
          Button(L("导入加密备份…")) { importBackup() }
          Button(L("导出加密备份…")) { exportBackup() }.buttonStyle(.borderedProminent)
        }
      } else if gitAvailable == nil {
        ProgressView(L("正在检查系统 Git…")).controlSize(.small)
      } else if gitAvailable == false {
        gitSetup
      } else if let repo = connection.repository {
        repositoryDetails(repo)
        if let catalog {
          storyPicker(catalog)
        } else {
          passwordFields
          HStack {
            Button(L("返回")) { reset() }
            Spacer()
            Button(L("选择故事")) { run { try await choose(connection) } }
              .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
              .disabled(password.clean.utf16.count < 12 || (creating && repeatPass.isEmpty))
          }
        }
      } else if showConnections {
        updateList
      } else if let path = invitation {
        Label(path, systemImage: "lock.fill").font(DaypickStyle.heading)
        passwordFields
        HStack {
          Spacer()
          Button(L("选择故事")) { connect(path) }
            .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            .disabled(password.clean.utf16.count < 12)
        }
      } else {
        connectionForm
      }
      if store.busy {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text(L("正在处理…")).font(DaypickStyle.detail).foregroundStyle(.secondary)
        }
      }
      if !notice.isEmpty { Text(notice).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    }
    .disabled(store.busy)
    .onChange(of: scenePhase) { _, phase in
      if phase == .active && gitAvailable == false { checkID += 1 }
    }
    .task(id: checkID) {
      guard !local, gitAvailable != true else { return }
      let available = await Task.detached(priority: .userInitiated) { GitTools.available() }.value
      guard !Task.isCancelled else { return }
      gitAvailable = available
      guard available, !started else { return }
      started = true
      notice = ""
      if case .update = action { update() }
      if case .manage(let address) = action, let info = store.connection(address) {
        run { try await choose(info) }
      }
    }
  }

  private var updateList: some View {
    VStack(alignment: .leading, spacing: 12) {
      FadingScrollView {
        VStack(alignment: .leading, spacing: 12) {
          ForEach(store.connections, id: \.address) { info in
            let report = reports.first { $0.info.address == info.address }
            let names = store.workspace?.stories(in: info).map(\.name).joined(separator: L("、")) ?? ""
            VStack(alignment: .leading, spacing: 6) {
              HStack {
                Label(info.repository?.path ?? "", systemImage: "book.closed")
                  .font(DaypickStyle.heading).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button(L("选择故事")) { run { try await choose(info) } }.buttonStyle(.link)
              }
              if !names.isEmpty { Text(names).foregroundStyle(.secondary).lineLimit(2).help(names) }
              if let report {
                Text(report.message).foregroundStyle(report.failed ? Color.orange : Color.secondary)
                  .fixedSize(horizontal: false, vertical: true)
                if report.needsPassword {
                  Button(L("解锁")) { candidate = info; password = "" }.buttonStyle(.link)
                }
              } else if info.paused {
                Text(L("已退出全部共享故事")).foregroundStyle(.secondary)
              } else if info.hasUpdate || store.hasChanges(in: info) {
                Text(info.hasUpdate ? L("仓库有更新") : L("本机有待更新的修改")).foregroundStyle(.secondary)
              }
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.05), in: .rect(cornerRadius: 10))
          }
        }
      }.frame(height: min(280, CGFloat(store.connections.count) * 108))
      Text(L("只更新已关联的故事。不同字段的修改会合并，同一字段保留较新的修改。"))
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        if !reports.isEmpty && reports.allSatisfy({ !$0.failed }) {
          Button(L("完成")) { store.panel = nil }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
        } else {
          Button(reports.contains(where: \.needsConversion) ? L("转换并更新") : L("更新")) { update() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            .disabled(store.connections.allSatisfy(\.paused))
        }
      }
    }
  }

  private func update() {
    let converting = Set(reports.filter(\.needsConversion).map(\.id))
    run { reports = await store.synchronizeAll(.update, converting: converting) }
  }

  private var connectionForm: some View {
    VStack(alignment: .leading, spacing: 12) {
      if linking != nil && !store.connections.isEmpty {
        Picker(L("关联仓库"), selection: $destination) {
          Text(L("添加 GitHub 仓库…")).tag("")
          ForEach(store.connections, id: \.address) { info in
            Text(info.repository?.path ?? "").tag(info.address ?? "")
          }
        }
      }
      if destination.isEmpty {
        TextField(L("所有者/仓库名，或粘贴 GitHub 仓库地址"), text: $input)
          .accessibilityLabel(L("GitHub 仓库地址")).textFieldStyle(.roundedBorder).controlSize(.regular)
      }
      Text(L("可以只关联本机故事，也可以选择要加入的仓库故事。"))
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        if destination.isEmpty { Link(L("新建仓库"), destination: URL(string: "https://github.com/new")!) }
        Spacer()
        Button(L("继续")) {
          if let info = store.connection(destination) { run { try await choose(info) } }
          else { connect(input) }
        }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
          .disabled(destination.isEmpty && input.clean.isEmpty)
      }
    }
  }

  private func storyPicker(_ repo: RepositoryCatalog) -> some View {
    let active = Set((connection.storyIDs ?? []).map(connection.remoteID))
    let available = repo.directory.stories.filter { !active.contains($0.id) }
    let localRows = invitation == nil ? personalStories : []
    return VStack(alignment: .leading, spacing: 12) {
      if repo.isLegacy {
        Text(L("首次写入会把旧快照转换为独立加密的故事，请所有协作者升级客户端。"))
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      FadingScrollView {
        VStack(alignment: .leading, spacing: 8) {
          if !localRows.isEmpty {
            Text(L("关联本机故事")).font(DaypickStyle.heading)
            ForEach(localRows) { story in
              Toggle(story.name, isOn: checked(story.id, in: $adding))
            }
          }
          if !available.isEmpty {
            Text(L("加入仓库故事")).font(DaypickStyle.heading)
            ForEach(available) { item in
              Toggle(item.name, isOn: checked(item.id, in: $joining))
            }
          }
          if localRows.isEmpty && available.isEmpty { Text(L("已是最新")) }
        }.toggleStyle(.checkbox).frame(maxWidth: .infinity, alignment: .leading)
      }.frame(height: min(235, CGFloat(localRows.count + available.count) * 26 + 56))
      Text(L("勾选的本机故事将对仓库协作者可见。未选的仓库故事不会加入本机。"))
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        Button(L("返回")) { reset() }
        Spacer()
        Button(repo.isLegacy && (!adding.isEmpty || store.hasChanges(in: connection)) ? L("转换并更新") : L("更新")) {
          applyChoices(repo)
        }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
          .disabled(adding.isEmpty && joining.isEmpty && active.isEmpty)
      }
    }
  }

  private func checked(_ id: String, in ids: Binding<Set<String>>) -> Binding<Bool> {
    Binding(get: { ids.wrappedValue.contains(id) }, set: { on in
      if on { ids.wrappedValue.insert(id) } else { ids.wrappedValue.remove(id) }
    })
  }

  private func reset() {
    candidate = nil
    catalog = nil
    adding = []
    joining = []
    password = ""
    repeatPass = ""
    notice = ""
    reports = []
  }

  private func connect(_ input: String) {
    run {
      let root = store.root, service = store.syncService
      let path = try GitHubRepository(input).path.lowercased()
      guard !store.connections.contains(where: { $0.repository?.path.lowercased() == path })
      else { throw Issue(L("此仓库已连接。")) }
      let result = try await Task.detached {
        try GitStore.probe(input: input) { try service.open(root, $0) }
      }.value
      if !result.exists {
        if invitation != nil { throw Issue(L("仓库里没有可载入的数据。")) }
        if personalStories.isEmpty { throw Issue(L("请先新建本机故事，再连接空仓库。")) }
      }
      let info = SyncInfo(address: result.address, needsPull: result.exists)
      if invitation != nil { try await choose(info) } else { candidate = info }
    }
  }

  private func choose(_ info: SyncInfo) async throws {
    guard let address = info.address else { return }
    candidate = info
    if creating && password != repeatPass { throw Issue(L("两次口令不一致")) }
    let root = store.root, service = store.syncService, pass = password
    if info.needsScope && info.head != nil {
      try await store.restoreScope(password: pass, for: info)
      candidate = store.connection(address)
    }
    let repo = try await Task.detached {
      try service.catalog(root: root, address: address, password: pass)
    }.value
    guard !repo.head.isEmpty || (info.head == nil && info.needsPull != true) else {
      throw Issue(L("仓库中的同步分支已移除，请检查仓库。"))
    }
    adding = Set(personalStories.map(\.id).filter { $0 == linking })
    joining = []
    catalog = repo
  }

  private func applyChoices(_ repo: RepositoryCatalog) {
    run {
      if let path = invitation {
        guard store.awaitingConnection.contains(path), adding.isEmpty, !joining.isEmpty else {
          throw Issue(L("邀请已变更或失效，请检查最新列表。"))
        }
      }
      try await store.updateStories(connection, adding: adding, joining: joining, password: password, expected: repo.head,
        allowConversion: repo.isLegacy)
      if let id = repo.directory.stories.first(where: { joining.contains($0.id) })?.id, let address = connection.address, let info = store.connection(address),
        let first = store.workspace?.repos.first(where: { $0.storyID == (info.localIDs?[id] ?? id) }) {
        store.select(first.id)
        store.page = .board
      }
      store.panel = nil
    }
  }

  func run(_ work: @escaping @MainActor () async throws -> Void) {
    guard !store.busy else { return }
    notice = ""
    store.busy = true
    Task { @MainActor in
      defer { store.busy = false }
      do { try await work() } catch is SyncService.NeedsPassword {
        catalog = nil
        password = ""
        notice = L("请重新输入工作区加密口令。")
      } catch { store.error = error.localizedDescription }
    }
  }

  private func readBackup(_ file: URL) {
    run {
      let typed = password, old = try store.query("repos")
      let data = try await Task.detached {
        let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
        return (try Vault.open(bytes, password: typed), try Vault.seal(old, password: typed))
      }.value
      let value = try store.query("preview", ["content": data.0])
      let spaces = try JSONDecoder().decode([Space].self, from: Data(value.utf8))
      let summary = L("备份中有 ") + L("%1$@ 个故事、%2$@ 条主线、%3$@ 项任务。", Set(spaces.map(\.storyID)).count,
        spaces.count, spaces.flatMap(\.branches).flatMap(\.tasks).count)
      preview = BackupPreview(content: value, summary: summary, backup: data.1)
    }
  }

  private func restore(_ next: BackupPreview) {
    run {
      let folder = store.root.appendingPathComponent("Backups")
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try next.backup.write(to: folder.appendingPathComponent("Daypick-" + UUID().uuidString + ".enc"), options: .atomic)
      guard await store.restoreBackup(next.content) else { return }
      store.page = .board
      done(L("已载入并备份原工作区。"))
    }
  }

  private func done(_ message: String) {
    password = ""
    repeatPass = ""
    preview = nil
    notice = message
  }

  private var gitSetup: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label(L("同步需要系统 Git"), systemImage: "arrow.down.circle").font(DaypickStyle.heading)
      Text(L("macOS 会提示安装 Apple 命令行工具。安装需要联网，离线使用和本地备份不受影响。"))
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        Link(L("Apple 下载页"), destination: URL(string: "https://developer.apple.com/download/all/?q=Command%20Line%20Tools")!)
        Spacer()
        Button(L("重新检测")) { checkID += 1 }
        Button(L("安装命令行工具…")) {
          requestingInstall = true
          Task {
            defer { requestingInstall = false }
            do {
              try await Task.detached { try GitTools.requestInstallation() }.value
              notice = L("请在系统窗口中确认安装。完成后回到这里，或点「重新检测」。")
            } catch { notice = error.localizedDescription }
          }
        }.buttonStyle(.borderedProminent)
      }.disabled(requestingInstall)
    }
  }

  private func repositoryDetails(_ repo: GitHubRepository) -> some View {
    HStack(spacing: 12) {
      GitHubAvatar(repository: repo, directory: store.profile.members(for: connection), size: 36).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Link(destination: repo.webURL) {
          Text(verbatim: repo.path).font(DaypickStyle.heading).lineLimit(1).truncationMode(.middle)
        }.help(repo.path)
        if let time = connection.time {
          Text(
            L("上次同步 ")
              + Date(timeIntervalSince1970: time / 1000).formatted(.dateTime.locale(Localization.shared.locale).year().month().day().hour().minute())
          )
          .font(DaypickStyle.detail).foregroundStyle(.secondary)
        } else if catalog == nil {
          Text(connection.needsPull == true ? L("请输入原口令以选择故事。") : L("首次连接，请设置工作区加密口令。"))
            .font(DaypickStyle.detail).foregroundStyle(.secondary)
        }
      }
    }
  }

  private var passwordFields: some View {
    VStack(alignment: .leading, spacing: 10) {
      if local, let w = store.workspace {
        let count = w.repos.reduce(0) { total, line in
          total + line.branches.reduce(0) { $0 + $1.tasks.count }
        }
        Text(L("全部 %1$@ 个故事 · %2$@ 条主线 · %3$@ 项任务及历史", w.stories.count, w.repos.count, count))
          .font(DaypickStyle.detail).foregroundStyle(.secondary)
      }
      SecureField(L("工作区加密口令，至少 12 个字符"), text: $password)
      if local || creating {
        SecureField(local ? L("导出时确认口令") : L("再次输入加密口令"), text: $repeatPass)
      }
      Text(local ? L("请单独保管备份口令，遗失后无法恢复数据。") : L("同步口令将保存在本机钥匙串。换设备时还需输入，请另行妥善保管。"))
        .font(DaypickStyle.detail).foregroundStyle(.secondary).fixedSize(
          horizontal: false, vertical: true)
    }.textFieldStyle(.roundedBorder).controlSize(.regular)
  }

  func exportBackup() {
    guard password == repeatPass else {
      store.error = L("两次口令不一致")
      return
    }
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "Daypick.enc"
    guard panel.runModal() == .OK, let file = panel.url else { return }
    run {
      let content = try store.query("repos")
      let pass = password
      let data = try await Task.detached { try Vault.seal(content, password: pass) }.value
      try data.write(to: file, options: .atomic)
      done(L("已导出加密备份。"))
    }
  }
  func importBackup() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [UTType(filenameExtension: "enc") ?? .data]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    readBackup(url)
  }
}
