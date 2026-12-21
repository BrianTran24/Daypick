import DaypickCore
import Foundation

/// Exercise the same dynamic lookup as the preview host, without opening a window
/// or touching either workspace. Both generations must coexist in this process.
@main struct Check {
  static func main() {
    for path in CommandLine.arguments.dropFirst() {
      let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
      guard dlopen(path, RTLD_NOW | RTLD_LOCAL) != nil,
        NSClassFromString(name + ".Factory") is LiveFactory.Type else {
        if let error = dlerror() { print(String(cString: error)) }
        print("Unable to load " + name)
        exit(1)
      }
      print("Verified " + name)
    }
  }
}
