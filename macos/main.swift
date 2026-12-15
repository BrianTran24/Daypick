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
    let locale = Localization.shared.locale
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
        .onChange(of: store.theme, initial: true) { _, theme in NSApp.appearance = theme == "system" ? nil : NSAppearance(named: theme == "light" ? .aqua : .darkAqua) }
        .environment(\.locale, locale)
    }
    .windowToolbarStyle(.unified(showsTitle: false))
    .defaultSize(width: 1180, height: 760)
    .commands {
      CommandGroup(after: .appInfo) {
        LanguageMenu()
        #if !DAYPICK_LIVE
        Button(store.appUpdateTitle) { store.panel = .appUpdate }
          .disabled(!store.editable || store.busy)
        #endif
      }
      CommandGroup(replacing: .newItem) {
        Button(L("添加卡片")) { store.focusID = UUID() }.keyboardShortcut("n").disabled(!store.editable)
        Button(L("GitHub 仓库同步…")) { store.panel = .sync() }.keyboardShortcut(",").disabled(
          !store.editable)
        Button(L("在访达中显示数据文件夹")) { NSWorkspace.shared.open(store.root) }
      }
      CommandGroup(after: .toolbar) {
        ForEach(Array(Page.allCases.enumerated()), id: \.offset) { n, p in
          Button(L(p.rawValue)) { store.page = p }.keyboardShortcut(
            KeyEquivalent(Character(String(n + 1)))
          ).disabled(!store.editable)
        }
      }
    }
  }
}
