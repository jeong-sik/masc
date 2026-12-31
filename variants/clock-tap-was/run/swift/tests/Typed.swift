// Whether a touch on the clock brings a page back to its top, as it does in every app of an iPhone.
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
    for page in ["typing-long", "typing-bar", "typing-short"] {
      let app = XCUIApplication(); app.launchEnvironment["PAGE"] = page; app.launch()
      try await Task.sleep(for: .seconds(2))
      let title = app.staticTexts.firstMatch, began = Int(title.frame.minY), called = title.label
      for (way, touch) in [
        ("the bar of the system", { board.statusBars.firstMatch.tap() }),
        ("the place of the clock", { app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 52, dy: 28)).tap() }),
        ("the middle of the top", { app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 195, dy: 12)).tap() }),
      ] as [(String, () -> Void)] {
        app.swipeUp(velocity: .fast); try await Task.sleep(for: .seconds(1.5))
        let title = app.staticTexts[called].firstMatch, moved = Int(title.frame.minY)
        if way == "the bar of the system" { shoot(page, "moved") }
        touch(); try await Task.sleep(for: .seconds(2))
        let ends = Int(title.frame.minY)
        if way == "the bar of the system" { shoot(page, "touched") }
        log("\(page), \(way): the title began at \(began), moved to \(moved), is at \(ends) after the touch: \(moved >= began ? "IT NEVER MOVED" : ends == began ? "back at the top" : "NOT AT THE TOP")")
      }
    }
  }
}
