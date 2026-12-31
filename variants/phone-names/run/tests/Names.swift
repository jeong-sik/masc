import XCTest

@MainActor final class NamesTests: XCTestCase {
  func testNames() throws {
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.sliders.firstMatch.waitForExistence(timeout: 90))
    var said = ""
    func look(_ one: XCUIElementSnapshot) {
      if !one.identifier.isEmpty { said += "\(one.identifier) | type \(one.elementType.rawValue) | label «\(one.label)» | placeholder «\(one.placeholderValue ?? "")» | value «\(one.value ?? "")»\n" }
      one.children.forEach(look)
    }
    look(try app.snapshot())
    try said.write(to: URL(fileURLWithPath: "/tmp/out/names.txt"), atomically: true, encoding: .utf8)
    try app.debugDescription.write(to: URL(fileURLWithPath: "/tmp/out/tree.txt"), atomically: true, encoding: .utf8)
  }
}
