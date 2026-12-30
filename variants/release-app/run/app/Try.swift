import OvenNoteDesign
import SlowBreadDesign
import SwiftUI

@main struct TryApp: App {
  private let asked = ProcessInfo.processInfo.arguments
  var body: some Scene {
    WindowGroup {
      Group { if asked.contains("slow-bread") { SlowBreadScreen() } else { OvenNoteScreen() } }
        .defaultScrollAnchor(asked.contains("bottom") ? .bottom : .top)
    }
  }
}
