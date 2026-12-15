import SwiftUI
import UniformTypeIdentifiers

private struct PreviewData {
  let content: String, head: String?, summary: String, backup: Data?
  let merge: MergeResult?
}

struct SyncPanel: View {
  @EnvironmentObject private var store: Store
  @State private var input = ""
  @State private var password = ""
  @State private var repeatPass = ""
  @State private var notice = ""
  @State private var preview: PreviewData?
  @State private var candidate: SyncInfo?
  @State private var selectedStory: String?
  @State private var unlock = false
  @Environment(\.scenePhase) private var scenePhase
  @State private var gitAvailable: Bool?
  @State private var checkID = 0
  @State private var requestingInstall = false
  @State private var started = false
  private var connection: SyncInfo { candidate ?? store.sync }
  private var setup: Bool {
    candidate != nil || unlock || connection.needsPull == true || creating
  }
  private var creating: Bool { connection.head == nil && connection.needsScope }
  let local: Bool
  let action: SyncAction?

  init(local: Bool = false, action: SyncAction? = nil) {
    self.local = local
    self.action = action
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text(local ? L("本地备份") : L("GitHub 仓库同步")).font(DaypickStyle.panelTitle)
        Spacer()
        Button {
          store.panel = nil
        } label: {
          Image(systemName: "xmark.circle.fill")
        }.buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel(L("关闭"))
      }
      if let preview {
        Text(preview.summary)
        if let merge = preview.merge, let head = preview.head {
          Text(L("不同字段的修改都会保留。同一字段以设备记录的最后修改时间为准，合并前会备份本机数据。"))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          if merge.localWins + merge.remoteWins > 0 {
            Text(L("同时修改的内容中，本机较新 %1$@ 处，仓库较新 %2$@ 处。", merge.localWins, merge.remoteWins))
          } else if merge.ties == 0 {
            Text(L("没有需要取舍的修改。"))
          }
          if merge.ties > 0 {
            Text(L("另有 %1$@ 处修改时间相同，保留仓库值。", merge.ties)).foregroundStyle(.secondary)
          }
          HStack {
            Button(L("返回")) { store.cancelReview(); self.preview = nil }
            Spacer()
            Button(L("合并到本机")) { apply(preview) }
            if merge.content != preview.content {
              Button(L("合并并提交")) { submit(replacing: head) }.buttonStyle(.borderedProminent)
            }
          }
        } else {
          Text(local ? (store.sync.address == nil ? L("导入前会备份本机工作区。") :
            L("导入会先备份本机工作区并断开仓库连接。恢复的故事只保存在本机，仓库数据不变。")) :
            L("只更新仓库中的共享故事，本机个人故事会保留。更新前会自动备份。"))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          HStack {
            Button(L("返回")) { self.preview = nil }
            Spacer()
            Button(local ? L("确认替换") : L("载入共享故事"), role: local ? .destructive : nil) { apply(preview) }
          }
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
        if setup {
          if creating, let w = store.workspace {
            Picker(L("共享故事"), selection: Binding(
              get: { selectedStory ?? w.space.storyID }, set: { selectedStory = $0 })
            ) {
              ForEach(w.stories) { story in Text(story.name).tag(story.id) }
            }
            Text(L("首次提交只上传所选故事的全部主线、支线、任务和历史。其他故事及以后新建的故事仅保存在本机。"))
              .font(DaypickStyle.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }
          passwordFields
          HStack {
            if candidate != nil {
              Button(L("返回")) {
                candidate = nil
                done("")
              }
            }
            Spacer()
            Button(connection.needsPull == true ? L("解锁并预览") : (unlock ? L("解锁") : L("连接仓库"))) {
              if connection.needsPull == true { pull() } else { enable() }
            }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
              .disabled(password.isEmpty || (creating && repeatPass.isEmpty))
          }
        } else if connection.paused {
          Text(L("已退出全部共享故事")).font(DaypickStyle.heading)
          Text(L("已暂停同步。如需重新加入，请断开后重新连接仓库。"))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if connection.needsScope {
          Text(L("旧版连接需要从上次同步的加密快照识别共享故事。确认前不会上传任何内容。"))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          Button(L("确认共享范围")) {
            run { try await store.restoreScope() }
          }.buttonStyle(.borderedProminent)
        } else {
          syncStatus
        }
      } else {
        connectionForm
      }
      if store.busy {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text(!local && store.sync.repository == nil ? L("正在检查仓库…") : L("正在处理…"))
            .font(DaypickStyle.detail).foregroundStyle(.secondary)
        }
      }
      if !notice.isEmpty { Text(notice).foregroundStyle(.secondary) }
    }
    .disabled(store.busy)
    .onDisappear { store.cancelReview() }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active && gitAvailable == false { checkID += 1 }
    }
    .task(id: checkID) {
      guard !local, gitAvailable != true else { return }
      let available = await Task.detached(priority: .userInitiated) { GitTools.available() }.value
      guard !Task.isCancelled else { return }
      gitAvailable = available
      // After a missing dependency, let the user initiate any transfer again.
      guard available else { started = true; return }
      notice = ""
      guard !started, !setup else { return }
      started = true
      switch action {
      case .submit: submit()
      case .update: pull()
      case nil: break
      }
    }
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

  private var statusIcon: String {
    if store.hasSyncUpdate { return "arrow.down.circle" }
    if store.hasLocalChanges { return "arrow.up.circle" }
    return store.checkError == nil ? "checkmark.circle" : "exclamationmark.triangle"
  }

  @ViewBuilder private var syncStatus: some View {
    if let stories = store.workspace?.sharedStories {
      let names = stories.map(\.name).joined(separator: L("、"))
      Label(L("共享故事 · ") + names, systemImage: "person.2")
        .font(DaypickStyle.heading).lineLimit(3).help(names)
    }
    Label(store.syncTitle, systemImage: statusIcon)
      .font(DaypickStyle.heading)
    if let error = store.checkError {
      Text(error).foregroundStyle(.secondary)
    } else if store.hasSyncUpdate && store.hasLocalChanges {
      Text(L("请先预览合并结果，同一字段以最后修改时间为准。")).foregroundStyle(.secondary)
    } else {
      Text(L("只提交共享故事的修改。本机个人故事不会上传。")).foregroundStyle(.secondary)
    }
    HStack {
      Spacer()
      Button(L("提交共享故事")) { submit() }
        .disabled(!store.hasLocalChanges || store.hasSyncUpdate)
      Button(L("从仓库更新…")) { pull() }.buttonStyle(.borderedProminent)
    }
  }

  private var connectionForm: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(L("连接新仓库可以选择一个故事共享。加入已有仓库只同步其中的故事，个人故事保留在本机。"))
        .fixedSize(horizontal: false, vertical: true)
      TextField(L("所有者/仓库名，或粘贴 GitHub 仓库地址"), text: $input)
        .accessibilityLabel(L("GitHub 仓库地址")).textFieldStyle(.roundedBorder).controlSize(.regular)
      Text(L("建议使用本机 Git 可读写的私有仓库。连接后可手动提交或更新工作区。"))
        .font(DaypickStyle.detail).foregroundStyle(.secondary).fixedSize(
          horizontal: false, vertical: true)
      HStack {
        Link(L("新建仓库"), destination: URL(string: "https://github.com/new")!)
        Spacer()
        Button(L("继续")) { connect() }
          .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(
            input.clean.isEmpty)
      }
    }
  }

  private func repositoryDetails(_ repo: GitHubRepository) -> some View {
    HStack(spacing: 12) {
      RepositoryAvatar(repository: repo, size: 36).accessibilityHidden(true)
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
        } else if connection.needsPull == true {
          Text(L("仓库中已有数据，请用原口令载入并预览。")).font(DaypickStyle.detail).foregroundStyle(.secondary)
        } else {
          Text(setup ? L("首次连接，请设置工作区加密口令。") : L("尚未提交本机数据。"))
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

  private func connect() {
    run {
      let root = store.root
      let value = input
      let connection = try await Task.detached {
        try GitStore.connect(root: root, input: value)
      }.value
      candidate = SyncInfo(address: connection.address, needsPull: connection.needsPull)
      selectedStory = store.workspace?.space.storyID
    }
  }

  func run(_ work: @escaping @MainActor () async throws -> Void) {
    guard !store.busy else { return }
    notice = ""
    store.busy = true
    Task { @MainActor in
      defer { store.busy = false }
      do { try await work() } catch is SyncService.NeedsPassword {
        preview = nil
        unlock = true
        notice = L("请先输入工作区加密口令，解锁后再提交或更新。")
      } catch {
        if preview?.merge != nil && store.mergeReview == nil { preview = nil }
        store.error = error.localizedDescription
      }
    }
  }
  func done(_ msg: String) {
    password = ""
    repeatPass = ""
    notice = msg
    preview = nil
  }
  private func enable() {
    run {
      if creating && password != repeatPass { throw Issue(L("两次口令不一致")) }
      var info = connection
      if creating, let id = selectedStory ?? store.workspace?.space.storyID {
        info.storyIDs = [id]
      }
      try await store.enableSync(info, password: password)
      candidate = nil
      unlock = false
      done("")
    }
  }

  private func pull(file: URL? = nil) {
    run {
      let value: String
      let head: String?
      let backup: Data?
      if let file {
        let typed = password
        let old = try store.query("repos")
        let data = try await Task.detached {
          let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
          return (try Vault.open(bytes, password: typed), try Vault.seal(old, password: typed))
        }.value
        value = try store.query("preview", ["content": data.0])
        head = nil
        backup = data.1
      } else {
        guard let remote = try await store.previewUpdate(connection, password: password) else {
          done(L("仓库没有新版本，本机数据未改变。"))
          return
        }
        value = remote.content
        head = remote.head
        backup = nil
      }
      let merge = local ? nil : store.mergeReview?.result
      let excluded = Set(local ? [] : connection.leftStoryIDs ?? [])
      let spaces = try JSONDecoder().decode([Space].self, from: Data((merge?.content ?? value).utf8))
        .filter { !excluded.contains($0.storyID) }
      var seen = Set<String>()
      let names = spaces.filter { seen.insert($0.storyID).inserted }.map(\.name)
      let summary =
        L("%1$@ 个故事、%2$@ 条主线、%3$@ 项任务。", names.count, spaces.count, spaces.flatMap(\.branches).flatMap(\.tasks).count)
        + (local ? "" : L("\n共享故事 · ") + names.prefix(5).joined(separator: L("、")) + (names.count > 5 ? "…" : ""))
      preview = PreviewData(
        content: value, head: head,
        summary: (merge != nil ? L("合并后有 ") : local ? L("备份中有 ") : L("仓库中有 ")) + summary,
        backup: backup, merge: merge)
    }
  }

  private func submit(replacing head: String? = nil) {
    run {
      let sent = try await store.submitChanges(replacing: head)
      done(sent ? L("已提交共享故事的修改。") : L("共享故事没有需要提交的修改。"))
    }
  }

  private func apply(_ next: PreviewData) {
    run {
      if let head = next.head {
        let remote = RemoteVersion(head: head, content: next.content)
        try await store.enableSync(connection, password: password, accepting: remote)
        candidate = nil
        unlock = false
      } else if let backup = next.backup {
        let folder = store.root.appendingPathComponent("Backups")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try backup.write(
          to: folder.appendingPathComponent("Daypick-" + UUID().uuidString + ".enc"),
          options: .atomic
        )
        guard await store.restoreBackup(next.content) else { return }
      }
      store.page = .board
      if next.merge != nil {
        done(store.hasLocalChanges ? L("已合并并备份。请提交共享故事以更新仓库。") : L("已合并并备份，当前与仓库一致。"))
      } else {
        done(L("已载入并备份原工作区。"))
      }
    }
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
    pull(file: url)
  }
}
