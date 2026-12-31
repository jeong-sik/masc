import XCTest

@MainActor final class TypingTests: XCTestCase {
  func testTops() async throws {
    let app = XCUIApplication(); app.launch()
    try await Task.sleep(for: .seconds(3))
    try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/out/close-lines/tops.png"))
  }
}
