import SwiftUI

@main struct TypingApp: App {
  var body: some Scene { WindowGroup { Pages(name: ProcessInfo.processInfo.environment["PAGE"] ?? "none") } }
}
