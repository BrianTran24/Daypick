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
  @State private var unlock = false
  @Environment(\.scenePhase) private var scenePhase
  @State private var gitAvailable: Bool?
  @State private var checkID = 0
  @State private var requestingInstall = false
  @State private var started = false
  private var connection: SyncInfo { candidate ?? store.sync }
  private var setup: Bool { candidate != nil || unlock || connection.needsPull == true }
  private var creating: Bool { connection.head == nil && connection.needsPull != true }
  let local: Bool
  let action: SyncAction?

  init(local: Bool = false, action: SyncAction? = nil) {
    self.local = local
    self.action = action
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text(local ? "本地备份" : "GitHub 仓库同步").font(DaypickStyle.panelTitle)
        Spacer()
        Button {
          store.panel = nil
        } label: {
          Image(systemName: "xmark.circle.fill")
        }.buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("关闭")
      }
      if let preview {
        Text(preview.summary)
        if let merge = preview.merge, let head = preview.head {
          Text("不同字段的修改都会保留。同一字段以设备记录的最后修改时间为准，合并前会备份本机数据。")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          if merge.localWins + merge.remoteWins > 0 {
            Text("同时修改的内容中，本机较新 \(merge.localWins) 处，仓库较新 \(merge.remoteWins) 处。")
          } else if merge.ties == 0 {
            Text("没有需要取舍的修改。")
          }
          if merge.ties > 0 {
            Text("另有 \(merge.ties) 处修改时间相同，保留仓库值。").foregroundStyle(.secondary)
          }
          HStack {
            Button("返回") { store.cancelReview(); self.preview = nil }
            Spacer()
            Button("合并到本机") { apply(preview) }
            if merge.content != preview.content {
              Button("合并并提交") { submit(replacing: head) }.buttonStyle(.borderedProminent)
            }
          }
        } else {
          Text(local ? "导入前会备份本机工作区。导入后仅修改本机数据。" : "更新前会备份本机工作区，确认后使用仓库版本。")
            .foregroundStyle(.secondary)
          HStack {
            Button("返回") { self.preview = nil }
            Spacer()
            Button(local ? "确认替换" : "使用仓库版本", role: .destructive) { apply(preview) }
          }
        }
      } else if local {
        passwordFields
        HStack {
          Spacer()
          Button("导入加密备份…") { importBackup() }
          Button("导出加密备份…") { exportBackup() }.buttonStyle(.borderedProminent)
        }
      } else if gitAvailable == nil {
        ProgressView("正在检查系统 Git…").controlSize(.small)
      } else if gitAvailable == false {
        gitSetup
      } else if let repo = connection.repository {
        repositoryDetails(repo)
        if setup {
          passwordFields
          HStack {
            if candidate != nil {
              Button("返回") {
                candidate = nil
                done("")
              }
            }
            Spacer()
            Button(connection.needsPull == true ? "解锁并预览" : (unlock ? "解锁" : "连接仓库")) {
              if connection.needsPull == true { pull() } else { enable() }
            }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
              .disabled(password.isEmpty || (creating && repeatPass.isEmpty))
          }
        } else {
          syncStatus
        }
      } else {
        connectionForm
      }
      if store.busy {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text(!local && store.sync.repository == nil ? "正在检查仓库…" : "正在处理…")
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
      Label("同步需要系统 Git", systemImage: "arrow.down.circle").font(DaypickStyle.heading)
      Text("macOS 会提示安装 Apple 命令行工具。安装需要联网，离线使用和本地备份不受影响。")
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        Link("Apple 下载页", destination: URL(string: "https://developer.apple.com/download/all/?q=Command%20Line%20Tools")!)
        Spacer()
        Button("重新检测") { checkID += 1 }
        Button("安装命令行工具…") {
          requestingInstall = true
          Task {
            defer { requestingInstall = false }
            do {
              try await Task.detached { try GitTools.requestInstallation() }.value
              notice = "请在系统窗口中确认安装。完成后回到这里，或点「重新检测」。"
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
    Label(store.syncTitle, systemImage: statusIcon)
      .font(DaypickStyle.heading)
    if let error = store.checkError {
      Text(error).foregroundStyle(.secondary)
    } else if store.hasSyncUpdate && store.hasLocalChanges {
      Text("请先预览合并结果，同一字段以最后修改时间为准。").foregroundStyle(.secondary)
    } else {
      Text("手动提交整个工作区。更新时可先预览仓库中的数据。").foregroundStyle(.secondary)
    }
    HStack {
      Spacer()
      Button("提交本机修改") { submit() }
        .disabled(!store.hasLocalChanges || store.hasSyncUpdate)
      Button("从仓库更新…") { pull() }.buttonStyle(.borderedProminent)
    }
  }

  private var connectionForm: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("用自己的 GitHub 仓库存储整个工作区，包括所有故事、主线、支线、任务和历史记录。")
        .fixedSize(horizontal: false, vertical: true)
      TextField("所有者/仓库名，或粘贴 GitHub 仓库地址", text: $input)
        .accessibilityLabel("GitHub 仓库地址").textFieldStyle(.roundedBorder).controlSize(.regular)
      Text("建议使用本机 Git 可读写的私有仓库。连接后可手动提交或更新工作区。")
        .font(DaypickStyle.detail).foregroundStyle(.secondary).fixedSize(
          horizontal: false, vertical: true)
      HStack {
        Link("新建仓库", destination: URL(string: "https://github.com/new")!)
        Spacer()
        Button("继续") { connect() }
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
            "上次同步 "
              + Date(timeIntervalSince1970: time / 1000).formatted(
                date: .abbreviated, time: .shortened)
          )
          .font(DaypickStyle.detail).foregroundStyle(.secondary)
        } else if connection.needsPull == true {
          Text("仓库中已有数据，请用原口令载入并预览。").font(DaypickStyle.detail).foregroundStyle(.secondary)
        } else {
          Text(setup ? "首次连接，请设置工作区加密口令。" : "尚未提交本机数据。")
            .font(DaypickStyle.detail).foregroundStyle(.secondary)
        }
      }
    }
  }

  private var passwordFields: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let w = store.workspace {
        let count = w.repos.reduce(0) { total, line in
          total + line.branches.reduce(0) { $0 + $1.tasks.count }
        }
        Text("全部 \(w.stories.count) 个故事 · \(w.repos.count) 条主线 · \(count) 项任务及历史")
          .font(DaypickStyle.detail).foregroundStyle(.secondary)
      }
      SecureField("工作区加密口令，至少 12 个字符", text: $password)
      if local || creating {
        SecureField(local ? "导出时确认口令" : "再次输入加密口令", text: $repeatPass)
      }
      Text(local ? "请单独保管备份口令，遗失后无法恢复数据。" : "同步口令将保存在本机钥匙串。换设备时还需输入，请另行妥善保管。")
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
        notice = "请先输入工作区加密口令，解锁后再提交或更新。"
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
      if creating && password != repeatPass { throw Issue("两次口令不一致") }
      try await store.enableSync(connection, password: password)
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
          done("仓库没有新版本，本机数据未改变。")
          return
        }
        value = remote.content
        head = remote.head
        backup = nil
      }
      let merge = local ? nil : store.mergeReview?.result
      let spaces = try JSONDecoder().decode([Space].self, from: Data((merge?.content ?? value).utf8))
      let summary =
        "\(Set(spaces.map(\.storyID)).count) 个故事、\(spaces.count) 条主线、\(spaces.flatMap(\.branches).flatMap(\.tasks).count) 项任务。"
      preview = PreviewData(
        content: value, head: head,
        summary: (merge != nil ? "合并后有 " : local ? "备份中有 " : "仓库中有 ") + summary,
        backup: backup, merge: merge)
    }
  }

  private func submit(replacing head: String? = nil) {
    run {
      let sent = try await store.submitChanges(replacing: head)
      done(sent ? "已提交本机修改。" : "没有需要提交的修改。")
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
        guard store.change("replace", ["content": next.content, "sync": store.sync.dictionary])
        else { return }
      }
      store.page = .board
      if next.merge != nil {
        done(store.hasLocalChanges ? "已合并并备份。请提交本机修改以更新仓库。" : "已合并并备份，当前与仓库一致。")
      } else {
        done("已载入并备份原工作区。")
      }
    }
  }
  func exportBackup() {
    guard password == repeatPass else {
      store.error = "两次口令不一致"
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
      done("已导出加密备份。")
    }
  }
  func importBackup() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [UTType(filenameExtension: "enc") ?? .data]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    pull(file: url)
  }
}
