// What stands behind the clock of an iPhone: before a page moves, after it did, and once a touch on the clock brought it back to its top.
import XCTest

@MainActor final class TypingTests: XCTestCase {
  private let out = URL(fileURLWithPath: "/tmp/out")
  private func log(_ line: String) {
    let file = out.appending(path: "typed.txt"), before = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    try? (before + line + "\n").write(to: file, atomically: true, encoding: .utf8)
  }
  private func shoot(_ page: String, _ name: String) { try? XCUIScreen.main.screenshot().pngRepresentation.write(to: out.appending(path: "\(page)/\(name).png")) }

  func testClock() async throws {
    continueAfterFailure = true
    let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    for page in ["clock-layer", "clock-block", "clock-band", "clock-head", "typing-bar"] {
      let app = XCUIApplication(); app.launchEnvironment["PAGE"] = page; app.launch()
      try await Task.sleep(for: .seconds(3))
      let title = app.staticTexts["빵을 맡아 둘까요"].firstMatch, began = Int(title.frame.minY)
      shoot(page, "still")
      app.swipeUp(velocity: .slow); try await Task.sleep(for: .seconds(1.5))
      let moved = Int(title.frame.minY); shoot(page, "moved")
      board.statusBars.firstMatch.tap(); try await Task.sleep(for: .seconds(2))
      let ends = Int(title.frame.minY); shoot(page, "touched")
      log("\(page): the title began at \(began), moved to \(moved), is at \(ends) after the touch: \(moved >= began ? "IT NEVER MOVED" : ends == began ? "back at the top" : "NOT AT THE TOP")")
    }
  }
}
