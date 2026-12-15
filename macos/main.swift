import SwiftUI

@main struct Daypick: App {
  #if DAYPICK_LIVE
    @StateObject private var store = Store(
      root: URL.applicationSupportDirectory.appendingPathComponent("Daypick Live"))
    private let title = "Daypick Live"
  #else
    @StateObject private var store = Store()
    private let title = "Daypick"
  #endif
  // Silent checks read public version tags only. An SSH check is always user initiated.
  @AppStorage("lastAppTagCheck") private var lastAppTagCheck = 0.0
  @Environment(\.scenePhase) private var scenePhase
  var body: some Scene {
    Window(title, id: "workspace") {
      Group {
        #if DAYPICK_LIVE
          LiveHost()
        #else
          Root()
        #endif
      }.environmentObject(store)
        .onAppear { store.monitorRepository() }
        #if !DAYPICK_LIVE
        .task(id: scenePhase) {
          guard scenePhase == .active, Date().timeIntervalSince1970 - lastAppTagCheck >= 86400,
            let current = AppVersion.installed else { return }
          lastAppTagCheck = Date().timeIntervalSince1970
          guard let result = try? await GitHubUpdate().latest(allowSSH: false),
            !Task.isCancelled, store.panel?.id != "appUpdate" else { return }
          if let tag = result.tag, let version = AppVersion(tag), version > current {
            store.availableAppTag = tag
          }
        }
        #endif
        .onChange(of: scenePhase) { _, phase in
          if phase == .active { store.monitorRepository() }
          else { store.flushInspector() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
          store.flushInspector()
        }
        .frame(minWidth: 840, minHeight: 520)
        .preferredColorScheme(
          store.theme == "system" ? nil : store.theme == "light" ? .light : .dark
        )
        .environment(\.locale, Locale(identifier: "zh_CN"))
    }
    .windowToolbarStyle(.unified(showsTitle: false))
    .defaultSize(width: 1180, height: 760)
    .commands {
      #if !DAYPICK_LIVE
      CommandGroup(after: .appInfo) {
        Button(store.appUpdateTitle) { store.panel = .appUpdate }
          .disabled(!store.editable || store.busy)
      }
      #endif
      CommandGroup(replacing: .newItem) {
        Button("添加卡片") { store.focusID = UUID() }.keyboardShortcut("n").disabled(!store.editable)
        Button("GitHub 仓库同步…") { store.panel = .sync() }.keyboardShortcut(",").disabled(
          !store.editable)
        Button("在访达中显示数据文件夹") { NSWorkspace.shared.open(store.root) }
      }
      CommandGroup(after: .toolbar) {
        ForEach(Array(Page.allCases.enumerated()), id: \.offset) { n, p in
          Button(p.rawValue) { store.page = p }.keyboardShortcut(
            KeyEquivalent(Character(String(n + 1)))
          ).disabled(!store.editable)
        }
      }
    }
  }
}
