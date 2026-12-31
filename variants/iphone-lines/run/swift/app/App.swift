import SwiftUI

@main struct TypingApp: App {
  var body: some Scene {
    WindowGroup {
      let page = ProcessInfo.processInfo.environment["PAGE"] ?? "none"
      if page == "measures" { Measures() } else if page == "clips" { Clips() } else { Pages(name: page) }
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
/// Ways to set lines that are lower than their letters. The yellow is the room that the words take.
struct Clips: View {
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 40) {
        Ways(font: .system(size: 40), line: 40)
        Ways(font: .system(size: 40), line: 46)
        Ways(font: .custom("Georgia", fixedSize: 40), line: 40)
        Ways(font: .system(size: 40), line: 30)
      }
      .padding(16)
    }
  }
}
struct Ways: View {
  var font: Font, line: CGFloat
  private var words: Text { Text("가g\n격y").font(font) }
  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      if #available(iOS 26, *) {
        words.lineHeight(.exact(points: line)).background(Color.yellow)
        words.lineHeight(.exact(points: line)).textRenderer(Spared(below: 14)).background(Color.yellow)
        words.lineHeight(.exact(points: line)).padding(.bottom, 14).background(Color.yellow)
        words.lineHeight(.exact(points: line)).baselineOffset(5).background(Color.yellow)
      }
      words.textRenderer(Nearer(by: 48 - line)).background(Color.yellow)
    }
  }
}
/// Draws the words as they are, in a layer that goes on below them.
struct Spared: TextRenderer {
  var below: CGFloat
  var displayPadding: EdgeInsets { EdgeInsets(top: 0, leading: 0, bottom: below, trailing: 0) }
  func draw(layout: Text.Layout, in context: inout GraphicsContext) { for line in layout { context.draw(line) } }
}
struct Nearer: TextRenderer {
  var by: CGFloat
  func draw(layout: Text.Layout, in context: inout GraphicsContext) {
    for line in layout { context.draw(line); context.translateBy(x: 0, y: -by) }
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
