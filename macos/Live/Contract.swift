import SwiftUI

// The host and every generation of views link the same Store and SwiftUI types.
@MainActor public protocol LiveFactory {
  static func makeView() -> AnyView
}
