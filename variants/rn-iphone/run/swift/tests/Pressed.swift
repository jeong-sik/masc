// Presses through two pages in an app of React Native, each time with a finger where that lies, and holds what is shown then against the page in a browser.
import XCTest

struct Far: Decodable { let x: CGFloat, y: CGFloat, h: CGFloat }
struct MenuTurn: Decodable { let what: String, at: String, open: [String: Bool], ticks: [String: Bool], lies: [String: [String: Far]] }
struct Menus: Decodable { let open: [String: Bool], ticks: [String: Bool], items: [String: [String]], title: String, shown: [String], turns: [MenuTurn] }
struct ListTurn: Decodable { let what: String, at: String, offer: String, lists: [String: String], ticks: [String: Bool], writes: String }
struct Place: Decodable { let x: CGFloat, y: CGFloat }
struct Lists: Decodable { let lists: [String: String], ticks: [String: Bool], writes: String, title: String, above: CGFloat, sign: Place, turns: [ListTurn] }

/// One thing that is on the screen, as a screen reader is told of it. React Native says all the words of what it groups, one after the other.
struct One {
  let label: String, value: String, frame: CGRect
  func says(_ name: String) -> Bool { label == name || label.components(separatedBy: ", ").contains(name) }
  func has(_ word: String) -> Bool { value.components(separatedBy: ", ").contains(word) }
  var isTick: Bool { has("checked") || has("unchecked") }
}

struct Gap {
  let item: String, x: CGFloat, y: CGFloat
  var said: String { "\(item) " + String(format: "%.1f,%.1f", x, y) }
}

@MainActor final class PressingTests: XCTestCase {
  private let out = URL(fileURLWithPath: "/tmp/out"), app = XCUIApplication(bundleIdentifier: "host.exp.Exponent")
  private var page = "", shots: [String: CGFloat] = [:]
  private func log(_ line: String) {
    let file = out.appending(path: "typed.txt"), before = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    try? (before + "\(page): \(line)\n").write(to: file, atomically: true, encoding: .utf8)
  }
  private func shoot(_ name: String, _ y: CGFloat? = nil) {
    shots[name] = y ?? 0
    try? XCUIScreen.main.screenshot().pngRepresentation.write(to: out.appending(path: "\(page)/react-native.\(name).png"))
  }
  private func wait(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds)) }
  private func read<T: Decodable>(_ type: T.Type) throws -> T { try JSONDecoder().decode(type, from: Data(contentsOf: out.appending(path: "\(page).json"))) }
  /// Opens a page in Expo Go, and returns once it is shown.
  private func open(_ name: String) async throws {
    page = name; shots = [:]; continueAfterFailure = true
    XCUIDevice.shared.orientation = .portrait
    var asked = URLRequest(url: URL(string: "http://127.0.0.1:9099/open/\(name)")!)
    asked.timeoutInterval = 150
    let how = String(decoding: try await URLSession.shared.data(for: asked).0, as: UTF8.self)
    if how != "shown" { log(how) }
    try await wait(2.5)
    shoot("begins")
    try? app.debugDescription.write(to: out.appending(path: "\(name)/tree.txt"), atomically: true, encoding: .utf8)
  }
  private func all() throws -> [One] {
    func under(_ one: any XCUIElementSnapshot) -> [One] { [One(label: one.label, value: "\(one.value ?? "")", frame: one.frame)] + one.children.flatMap(under) }
    return under(try app.snapshot())
  }
  private func of(_ all: [One], _ name: String) -> One? { all.filter { $0.says(name) && $0.frame.width > 0 && $0.frame.height > 0 }.min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height } }
  private func tick(_ all: [One], _ name: String) -> One? { all.first { $0.isTick && $0.label == name } }
  private func list(_ all: [One], _ name: String) -> One? { all.first { $0.label == name && !$0.value.isEmpty && !$0.isTick } }
  private func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)) }
  private func touch(_ one: One) { at(one.frame.midX, one.frame.midY).tap() }
  private func pull(_ by: CGFloat, from: CGFloat) { at(12, from).press(forDuration: 0.05, thenDragTo: at(12, from + by), withVelocity: .slow, thenHoldForDuration: 0.4) }

  // -- The menus --
  private func isOpen(_ told: Menus, _ all: [One], _ name: String) -> Bool { told.items[name]!.contains { of(all, $0) != nil } }
  private func differs(_ told: Menus, _ all: [One], _ open: [String: Bool], _ ticks: [String: Bool]) -> [String] {
    open.sorted { $0.key < $1.key }.compactMap { name, isOpenThere in isOpen(told, all, name) == isOpenThere ? nil : "\(name) is \(isOpenThere ? "closed and not open" : "open and not closed")" }
      + ticks.sorted { $0.key < $1.key }.compactMap { name, isOn in tick(all, name).flatMap { $0.has("checked") == isOn ? nil : "\(name) is \(isOn ? "off" : "on")" } }
  }
  /// How far what is in the open menus lies from where the page has it, held against their titles.
  private func away(_ all: [One], _ turn: MenuTurn) -> (gaps: [Gap], missing: [String]) {
    var gaps: [Gap] = [], missing: [String] = []
    for (name, items) in turn.lies.sorted(by: { $0.key < $1.key }) {
      guard let title = of(all, name) else { continue }
      for (item, far) in items.sorted(by: { $0.key < $1.key }) {
        guard let one = of(all, item) else { missing.append(item); continue }
        gaps.append(Gap(item: item, x: one.frame.midX - title.frame.midX - far.x, y: one.frame.midY - title.frame.midY - far.y))
      }
    }
    return (gaps, missing)
  }
  /// Moves the page until that can be touched.
  private func bring(_ name: String) async throws -> (all: [One], one: One?) {
    for _ in 0..<9 {
      let now = try all()
      guard let one = of(now, name) else { return (now, nil) }
      if one.frame.midY > 90, one.frame.midY < 560 { return (now, one) }
      pull(max(-380, min(380, 300 - one.frame.midY)), from: one.frame.midY < 90 ? 260 : 620)
      try await wait(0.6)
    }
    let now = try all()
    return (now, of(now, name))
  }
  func testMenus() async throws {
    try await open("menus")
    let told = try read(Menus.self), first = differs(told, try all(), told.open, told.ticks)
    log("begins: \(first.isEmpty ? "as on the page" : first.joined(separator: "; "))")
    var same = 0, before: [String: CGPoint] = [:], taken: Set<String> = []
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
      guard let middle else { log("\(turn.at): there is NO SUCH THING"); continue }
      if turn.what == "scroll" { pull(-120, from: 640) } else { at(middle.x, middle.y).tap() }
      try await wait(0.9)
      let now = try all(), (far, missing) = away(now, turn), lower = far.filter { abs($0.y) > 3 }.map { "\($0.item) stands \(String(format: "%.1f", $0.y)) lower" }, wrong = differs(told, now, turn.open, turn.ticks) + lower
      if wrong.isEmpty { same += 1 }
      if turn.what == "press", turn.open[turn.at] == true, taken.insert(turn.at).inserted { shoot("open\((told.shown.firstIndex(of: turn.at) ?? 98) + 1)", of(now, turn.at)?.frame.midY) }
      if turn.what == "scroll" { shoot("moved", of(now, turn.at)?.frame.midY) }
      log("\(turn.what) \(turn.at): \(wrong.isEmpty ? "as on the page" : "OTHER: \(wrong.joined(separator: "; "))")\(far.isEmpty ? "" : " [\(far.map(\.said).joined(separator: " | "))]")\(missing.isEmpty ? "" : " {not there: \(missing.joined(separator: ", "))}")")
    }
    shoot("ends")
    try? JSONEncoder().encode(shots).write(to: out.appending(path: "menus/react-native.shots.json"))
    log("\(same) of \(told.turns.count) turns leave what the page has")
  }

  // -- The lists --
  private func differs(_ all: [One], _ lists: [String: String], _ ticks: [String: Bool]) -> [String] {
    lists.sorted { $0.key < $1.key }.compactMap { name, chosen -> String? in
      guard let one = list(all, name) else { return "\(name) has NO LIST" }
      return one.has(chosen) ? nil : "\(name) has «\(one.value)» and not «\(chosen)»"
    } + ticks.sorted { $0.key < $1.key }.compactMap { name, isOn -> String? in
      guard let one = tick(all, name) else { return "\(name) has NO BOX" }
      return one.has("checked") == isOn ? nil : "\(name) is \(isOn ? "off" : "on")"
    }
  }
  /// The list that opens lies over the page, so what it offers comes after what the page has.
  private func offered(_ all: [One], _ offer: String, by list: One) -> One? { all.last { $0.says(offer) && $0.frame.height > 0 && $0.frame != list.frame } }
  func testLists() async throws {
    try await open("lists")
    at(6, 300).tap(); try await wait(2)
    let told = try read(Lists.self), first = differs(try all(), told.lists, told.ticks)
    log("begins: \(first.isEmpty ? "as on the page" : first.joined(separator: "; "))")
    var same = 0, opened: Set<String> = []
    for turn in told.turns {
      let now = try all()
      var note = ""
      if turn.what == "choose" {
        guard let one = list(now, turn.at) else { log("\(turn.at): there is NO LIST"); continue }
        touch(one); try await wait(1.2)
        let offer = offered(try all(), turn.offer, by: one)
        if opened.insert(turn.at).inserted { shoot("open\(opened.count)"); if opened.count == 1 { try? app.debugDescription.write(to: out.appending(path: "lists/tree-open.txt"), atomically: true, encoding: .utf8) } }
        note = offer == nil ? " (nothing opened)" : " (it opened)"
        if let offer { touch(offer); try await wait(1.2) }
      } else if turn.what == "touch" {
        guard let one = tick(now, turn.at) else { log("\(turn.at): there is NO BOX"); continue }
        touch(one); try await wait(0.6)
      } else if turn.what == "bar" {
        guard let one = of(now, turn.at) else { log("\(turn.at): there is NO BAR"); continue }
        at(195, one.frame.midY).tap(); try await wait(0.6); shoot("bar")
      } else {
        guard let title = of(now, told.title) else { log("there is NO HEADING"); continue }
        at(told.sign.x, title.frame.minY + told.sign.y - told.above).tap(); try await wait(2)
      }
      let wrong = differs(try all(), turn.lists, turn.ticks) + (app.keyboards.firstMatch.exists == turn.writes.isEmpty ? [turn.writes.isEmpty ? "somebody writes" : "nobody writes in \(turn.writes)"] : [])
      if wrong.isEmpty { same += 1 }
      log("\(turn.what) \(turn.at)\(turn.offer.isEmpty ? "" : " → \(turn.offer)"): \(wrong.isEmpty ? "as on the page" : "OTHER: \(wrong.joined(separator: "; "))")\(note)")
    }
    shoot("ends")
    log("\(same) of \(told.turns.count) turns leave what the page has")
    // A touch beside the field takes the keyboard away, and nothing of the page hears of it.
    at(12, 300).tap(); try await wait(1.5)
    for _ in 0..<2 { pull(320, from: 260); try await wait(0.6) }
    try await lie(told.turns.last!.lists, told.turns.last!.ticks, choosing: "바게트", of: "빵")
  }
  /// The same page with a list that does not say how else the screen can lie.
  func testListsWithout() async throws {
    try await open("lists-was")
    let told = try read(Lists.self)
    try await lie(told.lists, told.ticks, choosing: "크루아상", of: "빵")
  }
  /// Somebody lays the phone on its side, opens a list there, and takes the phone up again.
  private func lie(_ lists: [String: String], _ ticks: [String: Bool], choosing offer: String, of name: String) async throws {
    func size() -> String { let it = app.windows.firstMatch.frame.size; return "\(Int(it.width)) by \(Int(it.height))" }
    log("upright: the screen is \(size())")
    XCUIDevice.shared.orientation = .landscapeLeft; try await wait(3)
    shoot("lying"); log("on its side: the screen is \(size())")
    guard let one = list(try all(), name), one.frame.midY > 20, one.frame.midY < 370 else { log("on its side there is NO LIST of \(name) to touch"); return }
    touch(one); try await wait(2)
    shoot("lying-open"); log("with a list open: the screen is \(size())")
    if let it = offered(try all(), offer, by: one) { touch(it); try await wait(2) } else { log("nothing opened there") }
    shoot("lying-chosen"); log("with the list closed: the screen is \(size())")
    XCUIDevice.shared.orientation = .portrait; try await wait(3)
    let wrong = differs(try all(), lists.merging([name: offer]) { $1 }, ticks)
    shoot("again"); log("turned and back: \(wrong.isEmpty ? "as somebody left it" : "OTHER: \(wrong.joined(separator: "; "))")")
  }
}
