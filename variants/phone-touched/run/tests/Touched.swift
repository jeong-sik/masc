// Touches everything on the screen that one can tick, in the turn of turns.json, and holds what is on then against the page in a browser.
import XCTest

struct Turn: Decodable { let touch: String, on: [Bool] }
struct Turns: Decodable { let labels: [String], on: [Bool], turns: [Turn] }

@MainActor final class TouchedTests: XCTestCase {
  private let app = XCUIApplication(), out = URL(fileURLWithPath: "/tmp/out")
  private var said = ""
  private func log(_ line: String) { said += line + "\n"; try? said.write(to: out.appending(path: "touched.txt"), atomically: true, encoding: .utf8) }
  private func shoot(_ name: String) { try? XCUIScreen.main.screenshot().pngRepresentation.write(to: out.appending(path: "\(name).png")) }

  /// What there is to tick, by what it is called, and whether it is on.
  private func ticked() throws -> [String: Bool] {
    var found: [String: Bool] = [:]
    func look(_ one: XCUIElementSnapshot) {
      if one.elementType == .switch || one.elementType == .toggle { found[one.label] = "\(one.value ?? "")" == "1" }
      one.children.forEach(look)
    }
    look(try app.snapshot())
    return found
  }

  /// The bar at the end of the screen lies over the page. What stands behind it is there for the test and not for a finger, so it is moved out from there first.
  private func bring(_ one: XCUIElement, clearOf bar: CGFloat) {
    var before: CGFloat?
    for _ in 0..<80 {
      let y = one.frame.midY
      if (90...(bar - 40)).contains(y) || y == before { return }
      before = y
      let by = max(-420, min(420, 400 - y)), from = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 381, dy: by < 0 ? 640 : 200))
      from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: by)), withVelocity: .fast, thenHoldForDuration: 0.3)
    }
  }

  func testWhatOneTouches() throws {
    continueAfterFailure = true
    let file = try XCTUnwrap(Bundle(for: TouchedTests.self).url(forResource: "turns", withExtension: "json"))
    let read = try JSONDecoder().decode(Turns.self, from: Data(contentsOf: file))
    app.launch()
    XCTAssertTrue(app.switches[read.labels[0]].firstMatch.waitForExistence(timeout: 90))
    func now() throws -> [Bool?] { let all = try ticked(); return read.labels.map { all[$0] } }
    let first = try now()
    log("begins: \(first == read.on ? "same" : "OTHER \(first) and not \(read.on)")")
    XCTAssertEqual(first, read.on)
    shoot("begins")
    var same = 0
    let bar = app.switches["카드"].firstMatch.frame.midY - 33
    log("the bar begins at \(bar)")
    for turn in read.turns {
      let one = app.switches[turn.touch].firstMatch
      if !["카드", "현금"].contains(turn.touch) { bring(one, clearOf: bar) }
      one.tap()
      let is_ = try now()
      if is_ == turn.on { same += 1 } else { log("\(turn.touch): \(is_) and not \(turn.on)") }
      XCTAssertEqual(is_, turn.on, turn.touch)
    }
    log("\(same) of \(read.turns.count) touches leave on what the page has on")
    shoot("ends")
    let memo = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR placeholderValue == %@", "메모", "메모")).firstMatch
    memo.tap()
    memo.typeText("bread")
    log("typed: \(memo.elementType.rawValue) \(memo.value ?? "nothing")")
    let secret = app.secureTextFields["비밀번호"]
    log("a field for a password: \(secret.exists ? "there" : "MISSING")")
    if secret.exists { secret.tap(); shoot("secret-empty"); secret.typeText("rye-44"); Thread.sleep(forTimeInterval: 3); log("written there: \(secret.value ?? "nothing")"); shoot("secret") }
    let more = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "더 보기")).firstMatch, inside = app.staticTexts["열어야 보이는 글이에요"]
    log("closed: \(inside.exists ? "OPEN" : "closed")")
    more.tap()
    log("touched: \(inside.waitForExistence(timeout: 5) ? "open" : "CLOSED")")
    shoot("opened")
  }
}
