import SwiftUI

struct AppUpdatePanel: View {
  @EnvironmentObject private var store: Store
  let onInstall: (StagedUpdate) -> Void
  @State private var token = ""
  @State private var needsAccess = false
  @State private var checkID = 0
  @State private var phase: Phase = .checking
  @State private var transfer: Task<Void, Never>?

  private enum Phase {
    case checking, downloading, installing
    case current(String), failed(String)
    case available(GitHubUpdate.Download), ready(StagedUpdate)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 12) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
        VStack(alignment: .leading, spacing: 4) {
          Text(L("Daypick 更新")).font(DaypickStyle.panelTitle)
          Text(L("当前版本 %1$@", AppVersion.installed?.description ?? L("未知"))).foregroundStyle(.secondary)
        }
        Spacer()
        Link(L("发布记录 ↗"), destination: GitHubUpdate.website)
      }
      Divider()
      Group {
        switch phase {
        case .checking: ProgressView(L("正在检查 GitHub 版本标签…"))
        case .current(let text): Text(text)
        case .failed(let text): Text(text)
        case .available(let release):
          Text(L("发现新版本 %1$@", release.tag)).font(DaypickStyle.title)
          Text(L("下载 %1$@ 后会先验证签名，再由你确认安装。", ByteCountFormatter.string(fromByteCount: Int64(release.zip.size), countStyle: .file)))
            .foregroundStyle(.secondary)
        case .downloading: ProgressView(L("正在下载并验证更新包…"))
        case .ready(let update):
          Text(L("版本 %1$@ 已通过验证", update.to.description)).font(DaypickStyle.title)
          Text(L("Daypick 将退出、替换当前应用并重新打开。工作区和仓库设置会保留。"))
            .foregroundStyle(.secondary)
          if store.hasAnyTaskDraft {
            Text(L("还有未提交的新任务。请先关闭此窗口并处理草稿。")).foregroundStyle(.orange)
          }
        case .installing: ProgressView(L("正在重启 Daypick…"))
        }
      }.controlSize(.small).fixedSize(horizontal: false, vertical: true)
      if needsAccess {
        SecureField(L("Daypick 发布仓库的 GitHub 只读令牌"), text: $token)
          .textFieldStyle(.roundedBorder).autocorrectionDisabled()
        Text(L("私有发布需要 ChenShayZeak/Daypick 的 Contents 读取权限。令牌仅在本次窗口中使用。"))
          .foregroundStyle(.secondary).font(DaypickStyle.detail).fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        Spacer()
        if case .installing = phase {
          EmptyView()
        } else {
          Button(L("关闭")) { store.panel = nil }.keyboardShortcut(.cancelAction)
          switch phase {
          case .available(let release):
            Button(L("下载更新")) { download(release) }.buttonStyle(.borderedProminent)
          case .ready(let update):
            Button(L("安装并重启")) { install(update) }
              .disabled(store.hasAnyTaskDraft || store.busy).buttonStyle(.borderedProminent)
          case .failed, .current:
            Button(L("重新检查")) { checkID += 1 }.keyboardShortcut(.defaultAction)
          default: EmptyView()
          }
        }
      }
    }
    .task(id: checkID) { await check() }
    .onDisappear {
      transfer?.cancel()
      if case .ready(let update) = phase { update.discard() }
      token = ""
    }
  }

  @MainActor private func check() async {
    phase = .checking
    needsAccess = false
    let source = GitHubUpdate(token: token)
    do {
      guard let current = AppVersion.installed else { throw UpdateIssue.message(L("无法识别当前版本。")) }
      let result = try await source.latest(allowSSH: true)
      try Task.checkCancellation()
      store.availableAppTag = nil
      guard let tag = result.tag, let version = AppVersion(tag) else {
        phase = .current(L("仓库尚未发布正式版本标签。"))
        return
      }
      guard version > current else { phase = .current(L("你正在使用最新版本。")); return }
      store.availableAppTag = tag
      if result.viaSSH {
        needsAccess = true
        phase = .failed(L("发现新版本 %1$@。读取私有 Release 的安装包需要单独授权。", tag))
        return
      }
      let release = try await source.release(tag)
      try Task.checkCancellation()
      phase = .available(release)
    } catch {
      guard !Task.isCancelled else { return }
      if case UpdateIssue.access = error { needsAccess = true }
      if !token.isEmpty { needsAccess = true }
      phase = .failed(error.localizedDescription)
    }
  }

  @MainActor private func download(_ release: GitHubUpdate.Download) {
    phase = .downloading
    let source = GitHubUpdate(token: token)
    transfer = Task {
      do {
        guard let current = AppVersion.installed, let next = AppVersion(release.tag),
          let value = Bundle.main.object(forInfoDictionaryKey: "DaypickUpdatePublicKey") as? String,
          let key = Data(base64Encoded: value) else { throw UpdateIssue.message(L("此客户端缺少更新配置。")) }
        let (zip, signature) = try await source.download(release)
        try Task.checkCancellation()
        let target = Bundle.main.bundleURL
        let update = try await Task.detached(priority: .userInitiated) {
          try StagedUpdate.prepare(zip: zip, signature: signature, publicKey: key, target: target, from: current, to: next)
        }.value
        if Task.isCancelled { update.discard(); return }
        phase = .ready(update)
      } catch {
        if !Task.isCancelled { phase = .failed(error.localizedDescription) }
      }
    }
  }

  @MainActor private func install(_ update: StagedUpdate) {
    guard !store.busy, !store.hasAnyTaskDraft, store.flushInspector() else { return }
    // Transfer ownership before dismissing so onDisappear only discards cancelled downloads.
    phase = .installing
    onInstall(update)
  }
}
