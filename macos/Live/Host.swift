import SwiftUI

@testable import DaypickCore

struct LiveHost: View {
  // The development launcher creates a private, per-session directory.
  static let directory = Bundle.main.bundleURL.deletingLastPathComponent()
  @EnvironmentObject var store: Store
  @State private var generation = 0
  @State private var content: AnyView?
  @State private var failure: String?

  var body: some View {
    Group {
      if let content { content.id(generation) } else { ProgressView(L("Building Daypick Live…")) }
    }
    .overlay(alignment: .bottom) {
      if let failure { Text(failure).padding().background(.regularMaterial, in: Capsule()) }
    }
    .task {
      while !Task.isCancelled {
        if store.editable && !store.busy { loadIfNeeded() }
        try? await Task.sleep(for: .milliseconds(350))
      }
    }
  }
  private func loadIfNeeded() {
    guard
      let marker = try? String(
        contentsOf: Self.directory.appendingPathComponent("ready"), encoding: .utf8),
      let next = Int(marker), next > generation
    else { return }
    let module = "DaypickViews\(next)"
    let url = Self.directory.appendingPathComponent(module + ".dylib")
    // Older SwiftUI bodies may still be retained during transitions. Never unload them.
    guard dlopen(url.path, RTLD_NOW | RTLD_LOCAL) != nil,
      let factory = NSClassFromString(module + ".Factory") as? LiveFactory.Type
    else {
      failure = L("Couldn’t load the preview. Check the development console.")
      if let error = dlerror() { print(String(cString: error)) }
      return
    }
    content = factory.makeView()
    generation = next
    failure = nil
    print("Loaded interface #\(next) · PID \(getpid())")
    fflush(stdout)
  }
}
