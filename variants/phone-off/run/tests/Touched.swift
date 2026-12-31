// Holds what is off on the screen, and what is on after each touch, against the page in a browser. Then writes in fields that are on and off.
import XCTest

struct Turn: Decodable { let touch: String, on: [Bool] }
struct Named: Decodable { let name: String, kind: String, off: Bool }
struct Turns: Decodable { let labels: [String], on: [Bool], turns: [Turn], named: [Named] }

@MainActor final class TouchedTests: XCTestCase {
  private let app = XCUIApplication(), out = URL(fileURLWithPath: "/tmp/out")
  private var said = ""
  private func log(_ line: String) { said += line + "\n"; try? said.write(to: out.appending(path: "touched.txt"), atomically: true, encoding: .utf8) }
  private func shoot(_ name: String) { try? XCUIScreen.main.screenshot().pngRepresentation.write(to: out.appending(path: "\(name).png")) }

  private struct Found { let isOn: Bool, isEnabled: Bool, kind: UInt, value: String }
  /// What there is to use, by what it is called.
  private func found() throws -> [String: Found] {
    var all: [String: Found] = [:]
    let kinds: Set<XCUIElement.ElementType> = [.button, .link, .switch, .toggle, .textField, .secureTextField, .textView, .slider]
    func look(_ one: XCUIElementSnapshot) {
      if kinds.contains(one.elementType), !one.label.isEmpty { all[one.label] = Found(isOn: "\(one.value ?? "")" == "1", isEnabled: one.isEnabled, kind: one.elementType.rawValue, value: "\(one.value ?? "")") }
      one.children.forEach(look)
    }
    look(try app.snapshot())
    return all
  }
  private func named(_ name: String) -> XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ AND elementType IN %@", name, [9, 39, 40, 41, 49, 50, 52, 33])).firstMatch }

  private func bring(_ one: XCUIElement) {
    var before: CGFloat?
    for _ in 0..<40 {
      let y = one.frame.midY
      if (120...620).contains(y) || y == before { return }
      before = y
      let by = max(-420, min(420, 400 - y)), from = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 385, dy: by < 0 ? 640 : 200))
      from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: by)), withVelocity: .fast, thenHoldForDuration: 0.3)
    }
  }
  /// Where it is and not what it is, since one that is off is to be touched as well.
  private func touch(_ one: XCUIElement) { one.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }

  func testWhatOneTouches() throws {
    continueAfterFailure = true
    let file = try XCTUnwrap(Bundle(for: TouchedTests.self).url(forResource: "turns", withExtension: "json"))
    let read = try JSONDecoder().decode(Turns.self, from: Data(contentsOf: file))
    app.launch()
    XCTAssertTrue(app.switches[read.labels[0]].firstMatch.waitForExistence(timeout: 90))
    shoot("begins")
    let all = try found()
    var right = 0
    for one in read.named {
      guard let is_ = all[one.name] else { log("\(one.name): MISSING"); XCTFail(one.name); continue }
      if is_.isEnabled == !one.off { right += 1 } else { log("\(one.name) (\(one.kind), type \(is_.kind)): \(is_.isEnabled ? "ON" : "OFF"), and not on the page") }
      XCTAssertEqual(is_.isEnabled, !one.off, one.name)
    }
    log("\(right) of \(read.named.count) are on or off as on the page")
    func now() throws -> [Bool?] { let all = try found(); return read.labels.map { all[$0]?.isOn } }
    let first = try now()
    log("begins: \(first == read.on ? "same" : "OTHER \(first) and not \(read.on)")")
    XCTAssertEqual(first, read.on)
    var same = 0
    for turn in read.turns {
      let one = app.switches[turn.touch].firstMatch
      bring(one); touch(one)
      let is_ = try now()
      if is_ == turn.on { same += 1 } else { log("\(turn.touch): \(is_) and not \(turn.on)") }
      XCTAssertEqual(is_, turn.on, turn.touch)
    }
    log("\(same) of \(read.turns.count) touches leave on what the page has on")
    // A field that is off takes no letter, and no keyboard comes up for it.
    for one in read.named where one.off && ["write", "choose"].contains(one.kind) {
      let field = named(one.name), before = "\(field.value ?? "")"
      bring(field); touch(field); Thread.sleep(forTimeInterval: 0.6)
      log("\(one.name): keyboard \(app.keyboards.count == 0 ? "stays away" : "COMES"), value \(before == "\(field.value ?? "")" ? "stays" : "CHANGED")")
      XCTAssertEqual(app.keyboards.count, 0, one.name)
    }
    let slides = read.named.filter { $0.kind == "slide" }
    for one in slides { let slider = named(one.name), before = "\(slider.value ?? "")"; bring(slider); slider.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).press(forDuration: 0.1, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))); log("\(one.name) (\(one.off ? "off" : "on")): \(before) → \(slider.value ?? "")") }
    shoot("ends")
    let memo = named("메모")
    bring(memo); memo.tap(); memo.typeText("!")
    log("written in one that is on: \(memo.value ?? "nothing")")
    shoot("written")
  }

  func testStyles() {
    app.launchArguments = ["styles"]
    app.launch()
    XCTAssertTrue(app.buttons["on by plain"].waitForExistence(timeout: 60))
    shoot("styles")
  }
}
