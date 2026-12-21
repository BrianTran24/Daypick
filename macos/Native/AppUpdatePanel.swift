import SwiftUI

extension Store {
  func openAppUpdate() {
    guard panel == nil else { return }
    loadBeforeOpening(L("Checking GitHub tags…")) {
      try await GitHubUpdate().checkVersion()
    } present: { [self] result in
      availableAppTag = result.availableTag
      panel = .appUpdate(result)
    }
  }
}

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

  init(check: GitHubUpdate.Check, onInstall: @escaping (StagedUpdate) -> Void) {
    self.onInstall = onInstall
    _phase = State(initialValue: Self.phase(for: check))
    if case .needsAccess = check { _needsAccess = State(initialValue: true) }
  }

  private static func phase(for result: GitHubUpdate.Check) -> Phase {
    switch result {
    case .current(let message): .current(message)
    case .needsAccess(let message, _): .failed(message)
    case .available(let release): .available(release)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 12) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
        VStack(alignment: .leading, spacing: 4) {
          Text(L("Daypick Update")).font(DaypickStyle.panelTitle)
          Text(L("Current version %1$@", AppVersion.installed?.description ?? L("Unknown"))).foregroundStyle(.secondary)
        }
        Spacer()
        Link(L("Release notes ↗"), destination: GitHubUpdate.website)
      }
      Divider()
      Group {
        switch phase {
        case .checking: ProgressView(L("Checking GitHub tags…"))
        case .current(let text): Text(text)
        case .failed(let text): Text(text)
        case .available(let release):
          Text(L("Version %1$@ is available", release.tag)).font(DaypickStyle.title)
          Text(L("Daypick will verify the signature after downloading %1$@ and ask before installing.", ByteCountFormatter.string(fromByteCount: Int64(release.zip.size), countStyle: .file)))
            .foregroundStyle(.secondary)
        case .downloading: ProgressView(L("Downloading and verifying the update…"))
        case .ready(let update):
          Text(L("Version %1$@ verified", update.to.description)).font(DaypickStyle.title)
          Text(L("Daypick will quit, replace the app, and reopen. Your workspace and repository settings will be preserved."))
            .foregroundStyle(.secondary)
          if store.hasAnyTaskDraft {
            Text(L("You have a new task draft. Close this window and finish the draft first.")).foregroundStyle(.orange)
          }
        case .installing: ProgressView(L("Restarting Daypick…"))
        }
      }.controlSize(.small).fixedSize(horizontal: false, vertical: true)
      if needsAccess {
        if let account = store.profile.browserAccount {
          Button(L("Use %1$@ to access private Daypick releases", store.accountLabel(account, for: store.storyRepository))) {
            Task {
              do {
                let value = try await store.verifiedLoginToken(for: account)
                try Task.checkCancellation()
                guard case .appUpdate = store.panel else { return }
                token = value
                checkID += 1
              } catch { phase = .failed(error.localizedDescription) }
            }
          }.buttonStyle(.link)
        } else {
          Button(L("Sign In to GitHub")) { store.panel = .githubLogin }.buttonStyle(.link)
        }
      }
      HStack {
        Spacer()
        if case .installing = phase {
          EmptyView()
        } else {
          Button(L("Close")) { store.panel = nil }.keyboardShortcut(.cancelAction)
          switch phase {
          case .available(let release):
            downloadButton(release)
          case .downloading:
            downloadButton(nil)
          case .ready(let update):
            Button(L("Install and Restart")) { install(update) }
              .disabled(store.hasAnyTaskDraft || store.busy).buttonStyle(.borderedProminent)
          case .failed, .current:
            recheckButton(active: false)
          case .checking where checkID > 0:
            recheckButton(active: true)
          default: EmptyView()
          }
        }
      }
    }
    .task(id: checkID) { if checkID > 0 { await check() } }
    .onDisappear {
      transfer?.cancel()
      if case .ready(let update) = phase { update.discard() }
      token = ""
    }
  }

  private func recheckButton(active: Bool) -> some View {
    Button { checkID += 1 } label: {
      RefreshLabel(title: L("Check Again"), active: active)
    }.keyboardShortcut(.defaultAction).disabled(active)
  }

  private func downloadButton(_ release: GitHubUpdate.Download?) -> some View {
    Button {
      if let release { download(release) }
    } label: {
      RefreshLabel(title: L("Download Update"), active: release == nil)
    }.buttonStyle(.borderedProminent).disabled(release == nil)
  }

  @MainActor private func check() async {
    phase = .checking
    needsAccess = false
    let source = GitHubUpdate(token: token)
    do {
      let result = try await source.checkVersion()
      try Task.checkCancellation()
      store.availableAppTag = result.availableTag
      if case .needsAccess = result { needsAccess = true }
      phase = Self.phase(for: result)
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
          let key = Data(base64Encoded: value) else { throw UpdateIssue.message(L("Update settings are missing from this build.")) }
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
