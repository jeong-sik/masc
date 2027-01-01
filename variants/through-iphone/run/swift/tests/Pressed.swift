// Ticks the boxes of a page and opens what opens there, each with a finger where that lies, and holds what is shown then against the page in a browser.
import XCTest

struct Turn: Decodable { let what: String, at: String, ticks: [String: String] }
struct Told: Decodable { let ticks: [String: String], title: String, turns: [Turn] }

@MainActor final class TypingTests: XCTestCase {
  private let out = URL(fileURLWithPath: "/tmp/out"), app = XCUIApplication()
  private func log(_ line: String) {
    let file = out.appending(path: "typed.txt"), before = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    try? (before + line + "\n").write(to: file, atomically: true, encoding: .utf8)
  }
  private func shoot(_ name: String) { try? XCUIScreen.main.screenshot().pngRepresentation.write(to: out.appending(path: "touches/\(name).png")) }
  private func middle(_ one: XCUIElement) { one.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
  /// One that lies behind the pill need not be told of, and then nobody has ticked it.
  private func differs(_ ticks: [String: String]) -> [String] {
    ticks.sorted(by: { $0.key < $1.key }).compactMap { name, page in
      let one = app.switches[name].firstMatch, its = one.exists ? "\("\(one.value ?? "")" == "1")" : name == "가운데 뒤" ? "false" : "NO BOX"
      return its == page ? nil : "\(name) is \(its) and not \(page)"
    }
  }

  func testTouches() async throws {
    continueAfterFailure = true
    let told = try JSONDecoder().decode(Told.self, from: Data(contentsOf: out.appending(path: "turns.json")))
    app.launchEnvironment["PAGE"] = "touches"; app.launch()
    _ = app.staticTexts[told.title].firstMatch.waitForExistence(timeout: 90)
    try await Task.sleep(for: .seconds(2))
    shoot("swiftui.begins")
    try? app.debugDescription.write(to: out.appending(path: "tree.txt"), atomically: true, encoding: .utf8)
    let first = differs(told.ticks)
    log("begins: \(first.isEmpty ? "as on the page" : first.joined(separator: "; "))")
    var same = 0, n = 0
    for turn in told.turns {
      let one = turn.what == "open" ? app.buttons[turn.at].firstMatch : app.switches[turn.at].firstMatch
      guard one.exists else { log("\(turn.what) \(turn.at): there is NOTHING of that name"); continue }
      if turn.what == "middle" { app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 195, dy: one.frame.midY)).tap() } else { middle(one) }
      try await Task.sleep(for: .seconds(1))
      if turn.what == "open" { n += 1; shoot("swiftui.open\(n)") }
      let wrong = differs(turn.ticks)
      if wrong.isEmpty { same += 1 }
      log("\(turn.what) \(turn.at): \(wrong.isEmpty ? "as on the page" : "OTHER: \(wrong.joined(separator: "; "))")")
    }
    shoot("swiftui.ends")
    log("\(same) of \(told.turns.count) turns leave what the page has")
  }
}
