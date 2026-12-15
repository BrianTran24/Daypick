import AppKit

extension StagedUpdate {
  // SwiftUI can deliver onDismiss before AppKit has finished detaching the sheet.
  // If opening another panel or a termination veto interrupts the handoff, never
  // leave an installer waiting to run on an unrelated quit.
  @MainActor func restart(
    timeout: Duration = .seconds(3),
    isModal: @MainActor () -> Bool = {
      NSApp.modalWindow != nil || NSApp.windows.contains { $0.attachedSheet != nil }
    },
    terminate: @MainActor () -> Void = { NSApp.terminate(nil) },
    canQuit: @MainActor () -> Bool
  ) async throws {
    let refused = UpdateIssue.message(L("Daypick 未能退出，更新已取消。请关闭其他弹窗后重试。"))
    let deadline = ContinuousClock.now + timeout
    do {
      while isModal() {
        guard ContinuousClock.now < deadline else { throw refused }
        try await Task.sleep(for: .milliseconds(50))
      }
      try Task.checkCancellation()
      guard canQuit() else { throw refused }
      let installer: Process
      do { installer = try launchHelper() }
      catch { throw UpdateIssue.message(L("无法启动安装程序，当前应用已保留。")) }

      terminate()
      // A normal quit exits this process. If it survives, recover the UI.
      try? await Task.sleep(for: timeout)
      if installer.isRunning { installer.terminate() }
      throw refused
    } catch {
      discard()
      throw error
    }
  }
}
