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
    let refused = UpdateIssue.message(L("Daypick couldn’t quit. The update was cancelled. Close any other dialogs and try again."))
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
      catch { throw UpdateIssue.message(L("Couldn’t start the installer. Your current app is unchanged.")) }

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
