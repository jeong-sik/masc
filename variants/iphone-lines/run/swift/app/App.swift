import SwiftUI

@main struct TypingApp: App {
  var body: some Scene {
    WindowGroup {
      let page = ProcessInfo.processInfo.environment["PAGE"] ?? "none"
      if page == "measures" { Measures() } else { Pages(name: page) }
    }
  }
}

/// What a field says of its lines, without any help from the code of a design.
struct Measures: View {
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 4) {
        ForEach(["", "a", "빵", "빵\n빵"], id: \.self) { text in
          Four(text: text, face: "system", more: 0)
          Four(text: text, face: "system", more: 6)
          Four(text: text, face: "Georgia", more: 0)
          Four(text: text, face: "Georgia", more: 6)
        }
      }
    }
  }
}
struct Four: View {
  var text: String, face: String, more: CGFloat
  private var font: Font { face == "system" ? .system(size: 16) : .custom(face, fixedSize: 16) }
  private var of: String { "\(face), \(more) between, «\(text.replacingOccurrences(of: "\n", with: "/"))»" }
  var body: some View {
    Told(name: "Text, \(of)") { Text(text).font(font).lineSpacing(more) }
    Told(name: "TextField of one line, \(of)") { TextField("", text: .constant(text)).font(font).lineSpacing(more).textFieldStyle(.plain) }
    Told(name: "TextField of many, \(of)") { TextField("", text: .constant(text), axis: .vertical).font(font).lineSpacing(more).textFieldStyle(.plain) }
    Told(name: "SecureField, \(of)") { SecureField("", text: .constant(text)).font(font).lineSpacing(more).textFieldStyle(.plain) }
  }
}
struct Told: Layout {
  var name: String
  func say(_ words: LayoutSubview) -> CGSize {
    let room = ProposedViewSize(width: 200, height: nil), it = words.dimensions(in: room)
    note("\(name): \(it.height) high, its first baseline at \(it[.firstTextBaseline]), its last at \(it[.lastTextBaseline])")
    return CGSize(width: it.width, height: it.height)
  }
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { say(subviews[0]) }
  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) { subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: 200, height: nil)) }
}
@MainActor private var noted: Set<String> = []
func note(_ line: String) {
  MainActor.assumeIsolated {
    guard noted.insert(line).inserted else { return }
    try? (noted.sorted().joined(separator: "\n") + "\n").write(toFile: "/tmp/out/measures.txt", atomically: true, encoding: .utf8)
  }
}
