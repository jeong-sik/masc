import SwiftUI

@main struct TypingApp: App {
  /// What stands above the keys is a part of the keyboard as well, and a test sees only the keys.
  private let keyboard = NotificationCenter.default.publisher(for: UIResponder.keyboardDidChangeFrameNotification)
  var body: some Scene {
    WindowGroup {
      Pages(name: ProcessInfo.processInfo.environment["PAGE"] ?? "none")
        .onReceive(keyboard) { told in
          guard let ends = told.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
          try? "\(ends.minY)".write(toFile: "/tmp/out/keys.txt", atomically: true, encoding: .utf8)
        }
    }
  }
}
