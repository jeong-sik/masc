// Marked words on an iPhone: as the system draws them, and as the page of a design has them.
import XCTest

@MainActor final class TypingTests: XCTestCase {
  private let out = URL(fileURLWithPath: "/tmp/out")
  private func shoot(_ name: String) { try? XCUIScreen.main.screenshot().pngRepresentation.write(to: out.appending(path: "marked-words/\(name).png")) }
  func testMarks() async throws {
    for page in ["ways", "marked-words"] {
      let app = XCUIApplication(); app.launchEnvironment["PAGE"] = page; app.launch()
      try await Task.sleep(for: .seconds(3)); shoot("\(page).top")
      app.swipeUp(); try await Task.sleep(for: .seconds(2)); shoot("\(page).end")
    }
  }
}
