// Taps fields of the pages in two apps, and says whether somebody sees them above the keyboard.
import XCTest

@MainActor final class TypingTests: XCTestCase {
  private let out = URL(fileURLWithPath: "/tmp/out"), steps: [(page: String, nth: Int?, off: CGFloat)] = [("typing-short", 0, 0), ("typing-short", 1, 0), ("typing-short", 2, 0), ("typing-long", 0, 0), ("typing-long", nil, 0), ("typing-bar", 0, 0), ("typing-bar", nil, 0), ("typing-chat", 0, 0), ("typing-short", 0, -20), ("typing-short", 2, 30), ("typing-chat", 0, -20)]
  private func log(_ line: String) {
    let file = out.appending(path: "typed.txt"), before = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    try? (before + line + "\n").write(to: file, atomically: true, encoding: .utf8)
  }
  private func shoot(_ page: String, _ name: String) { try? XCUIScreen.main.screenshot().pngRepresentation.write(to: out.appending(path: "\(page)/\(name).png")) }
  private func ask(_ path: String) async throws -> String {
    var asked = URLRequest(url: URL(string: "http://127.0.0.1:9099/\(path)")!)
    asked.timeoutInterval = 150
    return String(decoding: try await URLSession.shared.data(for: asked).0, as: UTF8.self)
  }

  /// What there is to write in on the screen, from above to below.
  private func fields(_ app: XCUIApplication) throws -> [CGRect] {
    var found: [CGRect] = []
    let high = XCUIScreen.main.screenshot().image.size.height
    func look(_ one: XCUIElementSnapshot) {
      if [.textField, .secureTextField, .textView].contains(one.elementType), one.frame.height > 0, one.frame.minY >= 0, one.frame.maxY <= high { found.append(one.frame); return }
      one.children.forEach(look)
    }
    look(try app.snapshot())
    return found.sorted { $0.minY < $1.minY }
  }

  private func tapAll(_ kind: String, open: (String) async throws -> XCUIApplication) async throws {
    for (page, nth, off) in steps {
      let place = (nth.map { "\($0 + 1)" } ?? "end") + (off != 0 ? ".edge" : ""), called = "\(kind), \(page), field \(nth.map { "\($0 + 1)" } ?? "at the end")\(off != 0 ? ", touched \(Int(abs(off))) \(off < 0 ? "above" : "below") its middle" : "")"
      do {
        let app = try await open(page)
        try await Task.sleep(for: .seconds(2))
        if nth == nil { for _ in 0..<4 { app.swipeUp(velocity: .fast) }; try await Task.sleep(for: .seconds(1.5)) }
        let all = try fields(app)
        guard let field = nth.map({ $0 < all.count ? all[$0] : nil }) ?? all.last else { shoot(page, "\(kind).\(place).none"); log("\(called): there is none on the screen, of \(all.count)"); continue }
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: field.midX, dy: field.midY + off)).tap()
        let keys = app.keyboards.firstMatch
        guard keys.waitForExistence(timeout: 10) else { shoot(page, "\(kind).\(place).no-keyboard"); log("\(called): NO KEYBOARD"); continue }
        try await Task.sleep(for: .seconds(2.5))
        shoot(page, "\(kind).\(place)")
        let told = (try? String(contentsOf: out.appending(path: "keys.txt"), encoding: .utf8)).flatMap(Double.init).map { CGFloat($0) }, top = min(keys.frame.minY, told ?? .infinity), focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch
        guard focused.exists else { log("\(called): was at \(Int(field.minY)) to \(Int(field.maxY)), keyboard from \(Int(top)): NOTHING HAS THE KEYBOARD"); continue }
        let it = focused.frame, seen = max(0, min(it.maxY, top) - max(it.minY, 0)) / it.height
        log("\(called): was at \(Int(field.minY)) to \(Int(field.maxY)), is at \(Int(it.minY)) to \(Int(it.maxY)), keyboard from \(Int(top)): \(seen >= 0.99 ? "seen" : seen > 0 ? "\(Int(seen * 100))% SEEN" : "HIDDEN")")
      } catch { log("\(called): stopped: \(error)") }
    }
  }

  func testSwiftUI() async throws {
    continueAfterFailure = true
    try await tapAll("swiftui") { page in let app = XCUIApplication(); app.launchEnvironment["PAGE"] = page; app.launch(); return app }
  }
  func testReactNative() async throws {
    continueAfterFailure = true
    try await tapAll("react-native") { page in
      let how = try await self.ask("open/\(page)")
      if how != "shown" { self.log("\(page): \(how)") }
      return XCUIApplication(bundleIdentifier: "host.exp.Exponent")
    }
  }
}
