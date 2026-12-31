// Where the letters of a field stand on an iPhone: before somebody touches it, when the cursor is in it, and after one word and two lines.
import XCTest

@MainActor final class TypingTests: XCTestCase {
  private let out = URL(fileURLWithPath: "/tmp/out"), names = ["하나", "둘", "셋", "넷", "다섯"]
  private func log(_ line: String) {
    let file = out.appending(path: "typed.txt"), before = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    try? (before + line + "\n").write(to: file, atomically: true, encoding: .utf8)
  }
  private func shoot(_ page: String, _ name: String) { try? XCUIScreen.main.screenshot().pngRepresentation.write(to: out.appending(path: "\(page)/\(name).png")) }

  func testMeasures() async throws {
    let app = XCUIApplication(); app.launchEnvironment["PAGE"] = "measures"; app.launch()
    try await Task.sleep(for: .seconds(4))
    app.swipeUp(velocity: .fast); try await Task.sleep(for: .seconds(1))
  }
  func testClose() async throws {
    for page in ["clips", "close-lines"] {
      let app = XCUIApplication(); app.launchEnvironment["PAGE"] = page; app.launch()
      try await Task.sleep(for: .seconds(3)); shoot("close-lines", "\(page).top")
      app.swipeUp(); try await Task.sleep(for: .seconds(2)); shoot("close-lines", "\(page).end")
    }
  }
  func testLines() async throws {
    continueAfterFailure = true
    for (i, name) in names.enumerated() {
      let app = XCUIApplication(); app.launchEnvironment["PAGE"] = "typing-lines"; app.launch()
      try await Task.sleep(for: .seconds(2))
      if i == 0 { shoot("typing-lines", "0.still") }
      let field = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ AND (elementType == %d OR elementType == %d)", name, XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue)).firstMatch
      guard field.exists else { log("\(name): there is none"); shoot("typing-lines", "\(i + 1).none"); continue }
      func at() -> String { "\(field.frame.minY) to \(field.frame.maxY)" }
      let still = at()
      field.tap(); try await Task.sleep(for: .seconds(2)); shoot("typing-lines", "\(i + 1).empty"); let empty = at()
      field.typeText("bread"); try await Task.sleep(for: .seconds(1)); shoot("typing-lines", "\(i + 1).word"); let word = at()
      if i > 0 { field.typeText("\nand rye"); try await Task.sleep(for: .seconds(1)); shoot("typing-lines", "\(i + 1).lines") }
      log("\(name): still \(still) | touched \(empty) | one word \(word) | two lines \(at())")
    }
  }
}
