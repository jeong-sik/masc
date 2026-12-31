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
    for turn in read.turns {
      app.switches[turn.touch].firstMatch.tap()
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
