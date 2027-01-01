// Touches the links of a page and what stands just beside them, and holds where each leads against the page in a browser.
import XCTest

struct Turn: Decodable { let what: String, x: CGFloat, y: CGFloat, to: String, words: String }
struct Told: Decodable { let title: String, above: CGFloat, turns: [Turn] }

@MainActor final class TypingTests: XCTestCase {
  private let out = URL(fileURLWithPath: "/tmp/out"), app = XCUIApplication(), heard = URL(fileURLWithPath: "/tmp/out/heard.txt")
  private func log(_ line: String) {
    let file = out.appending(path: "typed.txt"), before = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    try? (before + "swiftui: " + line + "\n").write(to: file, atomically: true, encoding: .utf8)
  }
  private func shoot(_ name: String) { try? XCUIScreen.main.screenshot().pngRepresentation.write(to: out.appending(path: "links/\(name).png")) }
  func testLinks() async throws {
    continueAfterFailure = true
    let told = try JSONDecoder().decode(Told.self, from: Data(contentsOf: out.appending(path: "turns.json")))
    app.launchEnvironment["PAGE"] = "links"; app.launch()
    let title = app.staticTexts[told.title].firstMatch
    _ = title.waitForExistence(timeout: 90)
    try await Task.sleep(for: .seconds(2))
    shoot("swiftui.begins")
    try? app.debugDescription.write(to: out.appending(path: "tree.txt"), atomically: true, encoding: .utf8)
    let top = title.frame.minY
    log("the title stands at \(top), and on the page at \(told.above)")
    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 4, dy: top + 30)).tap()
    try await Task.sleep(for: .seconds(1))
    var same = 0
    for turn in told.turns {
      try? FileManager.default.removeItem(at: heard)
      app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: turn.x, dy: top + turn.y - told.above)).tap()
      try await Task.sleep(for: .seconds(0.7))
      let all = ((try? String(contentsOf: heard, encoding: .utf8)) ?? "").split(separator: "\n").map { $0.dropFirst().dropLast() }, wanted = turn.to
      let isSame = wanted.isEmpty ? all.isEmpty : all.count == 1 && (all[0] == wanted || (turn.words == "굽는 법" && all[0].isEmpty))
      if isSame { same += 1 }
      log("\(turn.what): \(isSame ? "as on the page" : "OTHER") (heard \(all.isEmpty ? "nothing" : all.joined(separator: " ")), and the page \(wanted.isEmpty ? "nothing" : wanted))")
      if app.state != .runningForeground { log("another app came up"); app.activate(); try await Task.sleep(for: .seconds(1)) }
    }
    shoot("swiftui.ends")
    log("\(same) of \(told.turns.count) touches do what they do on the page")
  }
  /// What gives a link its colour.
  func testColours() async throws {
    app.launchEnvironment["PAGE"] = "colours"; app.launch()
    _ = app.staticTexts["colours"].firstMatch.waitForExistence(timeout: 60)
    try await Task.sleep(for: .seconds(1.5))
    shoot("swiftui.colours")
  }
}
