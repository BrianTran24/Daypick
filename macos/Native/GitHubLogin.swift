import SwiftUI

struct GitHubLoginPanel: View {
  @EnvironmentObject private var store: Store
  @Environment(\.openURL) private var openURL
  var repository: String?
  let cancel: () -> Void
  let completed: () -> Void
  @State private var clientID = ""
  @State private var code: String?
  @State private var issue: String?
  @State private var request: Task<Void, Never>?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Label(repository == nil ? L("登录 GitHub") : L("授权仓库同步"), systemImage: "person.crop.circle")
          .font(DaypickStyle.panelTitle)
        Spacer()
        Button {
          request?.cancel()
          cancel()
        } label: { Image(systemName: "xmark.circle.fill") }
          .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel(L("关闭"))
      }
      if let repository {
        Text(verbatim: repository).font(DaypickStyle.heading).lineLimit(1).truncationMode(.middle)
        Text(L("请使用 %1$@ 授权。GitHub 的 repo 权限可读写该账号有权访问的所有公开和私有仓库。Daypick 只用于你单独授权的仓库。也可以返回使用本机 Git 凭据。", store.inbox.viewer?.label ?? ""))
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      } else {
        Text(L("登录后即可查看和接受故事邀请。只申请邀请权限，不会连接仓库或上传本机故事。"))
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      if let code {
        Text(L("在 GitHub 输入下方验证码并确认授权。请勿分享验证码。"))
          .fixedSize(horizontal: false, vertical: true)
        Text(verbatim: code).font(.system(size: 24, weight: .semibold, design: .monospaced))
          .textSelection(.enabled).frame(maxWidth: .infinity).padding(.vertical, 12)
          .background(.primary.opacity(0.055), in: .rect(cornerRadius: 12))
        HStack {
          Link("github.com/login/device", destination: GitHubOAuth.verificationURL)
          Spacer()
          Button(L("复制验证码并打开 GitHub")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
            openURL(GitHubOAuth.verificationURL)
          }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        }
      }
      if request != nil {
        HStack {
          ProgressView().controlSize(.small)
          Text(code == nil ? L("正在请求验证码…") : L("正在等待浏览器授权…")).foregroundStyle(.secondary)
        }
      } else {
        if GitHubOAuth.bundledID.isEmpty && (repository == nil || !GitHubOAuth.validID(clientID)) {
          Text(L("此构建需要 Daypick 的 OAuth Client ID。只填公开的 Client ID，不要输入密钥或令牌。"))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          TextField(String("Client ID"), text: $clientID).textFieldStyle(.roundedBorder)
          Link(L("注册 OAuth App 并启用 Device Flow"),
            destination: URL(string: "https://github.com/settings/applications/new")!)
        }
        if let issue { Text(issue).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        HStack {
          Button(repository == nil ? L("继续本地使用") : L("返回"), action: cancel)
          Spacer()
          Button(L("获取 GitHub 验证码"), action: start)
            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            .disabled(!GitHubOAuth.validID(clientID.clean))
        }
      }
    }
    .onAppear {
      clientID = store.profile.loginClientID
      if repository == nil && GitHubOAuth.validID(clientID) { start() }
    }
    .onDisappear { request?.cancel() }
  }

  private func start() {
    guard request == nil else { return }
    issue = nil
    let oauth = GitHubOAuth(clientID: clientID.clean, access: repository == nil ? .invitations : .repository,
      fetch: store.memberService.fetch)
    request = Task { @MainActor in
      defer { code = nil; request = nil }
      do {
        try await store.authorizeGitHub(oauth, repository: repository) { if !Task.isCancelled { code = $0 } }
        if !Task.isCancelled { completed() }
      } catch {
        if !Task.isCancelled { issue = error.localizedDescription }
      }
    }
  }
}

struct GitHubJoinButton: View {
  @EnvironmentObject private var store: Store

  var body: some View {
    HStack {
      if let viewer = store.inbox.viewer {
        GitHubAvatar(member: viewer, size: 22)
        Text(viewer.label).lineLimit(1)
        Button(store.inbox.title) { store.panel = .receivedInvitations }
      } else {
        Button(L("登录 GitHub")) { store.panel = .githubLogin }.buttonStyle(.borderedProminent)
      }
      Spacer()
      Button(L("连接 GitHub 仓库…")) { store.panel = .sync() }
    }
  }
}
