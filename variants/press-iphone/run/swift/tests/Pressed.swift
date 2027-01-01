// Chooses from the lists of a page, ticks its boxes and writes in its field, each with a finger where that lies, and holds what is shown then against the page in a browser.
import XCTest

struct State: Decodable { let lists: [String: String], ticks: [String: Bool], writes: String }
struct Turn: Decodable { let what: String, at: String, offer: String, lists: [String: String], ticks: [String: Bool], writes: String }
struct Place: Decodable { let x: CGFloat, y: CGFloat }
struct Told: Decodable { let lists: [String: String], ticks: [String: Bool], writes: String, title: String, above: CGFloat, sign: Place, turns: [Turn] }

@MainActor final class TypingTests: XCTestCase {
  private let out = URL(fileURLWithPath: "/tmp/out"), app = XCUIApplication()
  private func log(_ line: String) {
    let file = out.appending(path: "typed.txt"), before = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    try? (before + line + "\n").write(to: file, atomically: true, encoding: .utf8)
  }
  private func shoot(_ name: String) { try? XCUIScreen.main.screenshot().pngRepresentation.write(to: out.appending(path: "lists/\(name).png")) }
  /// A list says what is chosen as its value.
  private func list(_ name: String) -> XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ AND (elementType == %d OR elementType == %d)", name, XCUIElement.ElementType.button.rawValue, XCUIElement.ElementType.popUpButton.rawValue)).firstMatch }
  private func middle(_ one: XCUIElement) { one.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
  private func differs(_ lists: [String: String], _ ticks: [String: Bool], _ writes: String) -> [String] {
    var all: [String] = []
    for (name, chosen) in lists.sorted(by: { $0.key < $1.key }) { let one = list(name), its = one.exists ? "\(one.value ?? "nothing")" : "NO LIST"; if its != chosen { all.append("\(name) has «\(its)» and not «\(chosen)»") } }
    for (name, isOn) in ticks.sorted(by: { $0.key < $1.key }) { let one = app.switches[name].firstMatch, its = one.exists ? "\("\(one.value ?? "")" == "1")" : "NO BOX"; if its != "\(isOn)" { all.append("\(name) is \(its) and not \(isOn)") } }
    if app.keyboards.firstMatch.exists == writes.isEmpty { all.append(writes.isEmpty ? "somebody writes" : "nobody writes in \(writes)") }
    return all
  }

  func testLists() async throws {
    continueAfterFailure = true
    let told = try JSONDecoder().decode(Told.self, from: Data(contentsOf: out.appending(path: "turns.json")))
    app.launchEnvironment["PAGE"] = "lists"; app.launch()
    let title = app.staticTexts[told.title].firstMatch
    _ = title.waitForExistence(timeout: 90)
    try await Task.sleep(for: .seconds(2))
    shoot("swiftui.begins")
    try? app.debugDescription.write(to: out.appending(path: "tree.txt"), atomically: true, encoding: .utf8)
    let first = differs(told.lists, told.ticks, told.writes)
    log("begins: \(first.isEmpty ? "as on the page" : first.joined(separator: "; "))")
    var same = 0, opened: Set<String> = []
    for turn in told.turns {
      var note = ""
      if turn.what == "choose" {
        let one = list(turn.at)
        guard one.exists else { log("\(turn.at): there is NO LIST"); continue }
        middle(one); try await Task.sleep(for: .seconds(1.2))
        let offer = app.buttons[turn.offer].firstMatch, isOpen = offer.exists
        if opened.insert(turn.at).inserted { shoot("swiftui.open\(opened.count)"); if opened.count == 1 { try? app.debugDescription.write(to: out.appending(path: "tree-open.txt"), atomically: true, encoding: .utf8) } }
        note = isOpen ? " (it opened)" : " (nothing opened)"
        if isOpen { middle(offer); try await Task.sleep(for: .seconds(1.2)) }
      } else if turn.what == "touch" {
        let one = app.switches[turn.at].firstMatch
        guard one.exists else { log("\(turn.at): there is NO BOX"); continue }
        middle(one); try await Task.sleep(for: .seconds(0.6))
      } else if turn.what == "bar" {
        let one = app.buttons[turn.at].firstMatch
        guard one.exists else { log("\(turn.at): there is NO BAR"); continue }
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 195, dy: one.frame.midY)).tap()
        try await Task.sleep(for: .seconds(0.6)); shoot("swiftui.bar")
      } else {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: told.sign.x, dy: title.frame.minY + told.sign.y - told.above)).tap()
        try await Task.sleep(for: .seconds(2))
      }
      let wrong = differs(turn.lists, turn.ticks, turn.writes)
      if wrong.isEmpty { same += 1 }
      log("\(turn.what) \(turn.at)\(turn.offer.isEmpty ? "" : " → \(turn.offer)"): \(wrong.isEmpty ? "as on the page" : "OTHER: \(wrong.joined(separator: "; "))")\(note)")
    }
    shoot("swiftui.ends")
    log("\(same) of \(told.turns.count) turns leave what the page has")
  }
}
