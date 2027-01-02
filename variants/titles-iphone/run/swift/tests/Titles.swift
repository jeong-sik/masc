// Presses every title of a page, to and fro, and holds what is shown then against the page in a browser.
import XCTest

struct Far: Decodable { let x: CGFloat, y: CGFloat, h: CGFloat }
struct Turn: Decodable { let what: String, at: String, picture: String, open: [String: Bool], ticks: [String: Bool], lies: [String: [String: Far]] }
struct Told: Decodable { let open: [String: Bool], ticks: [String: Bool], items: [String: [String]], title: String, shown: [String], turns: [Turn] }
/// One thing that is on the screen, as a screen reader is told of it.
struct One { let label: String, value: String, isTick: Bool, frame: CGRect }

@MainActor final class TypingTests: XCTestCase {
  private let out = URL(fileURLWithPath: "/tmp/out"), app = XCUIApplication()
  private var shots: [String: CGFloat] = [:]
  private func log(_ line: String) {
    let file = out.appending(path: "typed.txt"), before = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    try? (before + line + "\n").write(to: file, atomically: true, encoding: .utf8)
  }
  private func shoot(_ name: String, _ y: CGFloat? = nil) {
    shots[name] = y ?? 0
    try? XCUIScreen.main.screenshot().pngRepresentation.write(to: out.appending(path: "titles/swiftui.\(name).png"))
  }
  private func all() throws -> [One] {
    func under(_ one: any XCUIElementSnapshot) -> [One] { [One(label: one.label, value: "\(one.value ?? "")", isTick: one.elementType == .switch, frame: one.frame)] + one.children.flatMap(under) }
    return under(try app.snapshot())
  }
  private func of(_ all: [One], _ name: String) -> One? { all.filter { isNamed($0, name) && $0.frame.width > 0 && $0.frame.height > 0 }.min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height } }
  /// A title says all that stands in it, one after the other.
  private func isNamed(_ one: One, _ name: String) -> Bool { ([one.label] + one.label.components(separatedBy: ", ")).contains { $0.trimmingCharacters(in: CharacterSet(charactersIn: "▸▾ ")) == name } }
  private func tick(_ all: [One], _ name: String) -> One? { all.first { $0.isTick && $0.label == name } }
  private func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)) }
  private func pull(_ by: CGFloat, from: CGFloat) { at(12, from).press(forDuration: 0.05, thenDragTo: at(12, from + by), withVelocity: .slow, thenHoldForDuration: 0.4) }
  private func isOpen(_ told: Told, _ all: [One], _ name: String) -> Bool { told.items[name]!.contains { of(all, $0) != nil } }
  private func differs(_ told: Told, _ all: [One], _ open: [String: Bool], _ ticks: [String: Bool]) -> [String] {
    open.sorted { $0.key < $1.key }.compactMap { name, isOpenThere in isOpen(told, all, name) == isOpenThere ? nil : "\(name) is \(isOpenThere ? "closed and not open" : "open and not closed")" }
      + ticks.sorted { $0.key < $1.key }.compactMap { name, isOn in tick(all, name).flatMap { ($0.value == "1") == isOn ? nil : "\(name) is \(isOn ? "off" : "on")" } }
  }
  /// How much lower what is in an open menu stands than the page has it.
  private func lower(_ all: [One], _ turn: Turn) -> [String] {
    turn.lies.sorted { $0.key < $1.key }.flatMap { name, items -> [String] in
      guard let title = of(all, name) else { return [] }
      return items.sorted { $0.key < $1.key }.compactMap { item, far in
        guard let one = of(all, item) else { return nil }
        let by = one.frame.midY - title.frame.midY - far.y
        return abs(by) > 3 ? "\(item) stands \(String(format: "%.1f", by)) lower" : nil
      }
    }
  }
  /// How far what is in the open menus lies from where the page has it, held against their titles.
  private func away(_ all: [One], _ turn: Turn) -> [String] {
    turn.lies.sorted { $0.key < $1.key }.flatMap { name, items -> [String] in
      guard let title = of(all, name) else { return [] }
      return items.sorted { $0.key < $1.key }.map { item, far in
        guard let one = of(all, item) else { return "\(item) is not there" }
        return "\(item) \(String(format: "%.1f,%.1f", one.frame.midX - title.frame.midX - far.x, one.frame.midY - title.frame.midY - far.y))"
      }
    }
  }
  /// Moves the page until that can be touched.
  private func bring(_ name: String) async throws -> (all: [One], one: One?) {
    for _ in 0..<9 {
      let now = try all()
      guard let one = of(now, name) else { return (now, nil) }
      if one.frame.midY > 90, one.frame.midY < 560 { return (now, one) }
      pull(max(-380, min(380, 300 - one.frame.midY)), from: one.frame.midY < 90 ? 260 : 620)
      try await Task.sleep(for: .seconds(0.6))
    }
    let now = try all()
    return (now, of(now, name))
  }

  func testTitles() async throws {
    continueAfterFailure = true
    let told = try JSONDecoder().decode(Told.self, from: Data(contentsOf: out.appending(path: "turns.json")))
    app.launchEnvironment["PAGE"] = "titles"; app.launch()
    _ = app.staticTexts[told.title].firstMatch.waitForExistence(timeout: 90)
    try await Task.sleep(for: .seconds(2))
    shoot("begins")
    try? app.debugDescription.write(to: out.appending(path: "tree.txt"), atomically: true, encoding: .utf8)
    let first = differs(told, try all(), told.open, told.ticks)
    log("swiftui: begins: \(first.isEmpty ? "as on the page" : first.joined(separator: "; "))")
    var same = 0, before: [String: CGPoint] = [:]
    for turn in told.turns {
      let middle: CGPoint?
      // What something lies over stands where it stood before that.
      if turn.what == "over" { middle = before[turn.at] } else {
        let (now, one) = try await bring(turn.at), aim = turn.what == "tick" ? tick(now, turn.at) : one
        middle = aim.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
        if turn.what == "press" {
          before = [:]
          for name in told.ticks.keys { if let one = tick(now, name) { before[name] = CGPoint(x: one.frame.midX, y: one.frame.midY) } }
          for name in told.open.keys { if let one = of(now, name) { before[name] = CGPoint(x: one.frame.midX, y: one.frame.midY) } }
        }
      }
      guard let middle else { log("swiftui: \(turn.at): there is NO SUCH THING"); continue }
      if turn.what == "scroll" { pull(-120, from: 640) } else { at(middle.x, middle.y).tap() }
      try await Task.sleep(for: .seconds(0.9))
      let now = try all(), wrong = differs(told, now, turn.open, turn.ticks) + lower(now, turn), far = away(now, turn)
      if wrong.isEmpty { same += 1 }
      shoot(turn.picture, of(now, turn.at)?.frame.midY)
      if turn.what == "scroll" { shoot("moved", of(now, turn.at)?.frame.midY) }
      log("swiftui: \(turn.what) \(turn.at): \(wrong.isEmpty ? "as on the page" : "OTHER: \(wrong.joined(separator: "; "))")\(far.isEmpty ? "" : " [\(far.joined(separator: " | "))]")")
    }
    shoot("ends")
    try? JSONEncoder().encode(shots).write(to: out.appending(path: "titles/swiftui.shots.json"))
    log("swiftui: \(same) of \(told.turns.count) turns leave what the page has")
  }
}
