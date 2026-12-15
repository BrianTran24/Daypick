import SwiftUI

final class Factory: NSObject, LiveFactory {
  @MainActor static func makeView() -> AnyView { AnyView(Root()) }
}
