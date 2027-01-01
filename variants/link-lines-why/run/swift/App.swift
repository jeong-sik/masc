import CoreText
import SwiftUI
import UIKit

let words = ["주문하시면 ", "이용약관", "과 ", "개인정보 처리방침", "에 동의하신 것으로 보고, 굽는 시간은 가게 사정에 따라 달라질 수 있습니다."]
func tell(_ line: String) {
  let file = URL(fileURLWithPath: "/tmp/out/lines.txt"), before = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
  try? (before + line + "\n").write(to: file, atomically: true, encoding: .utf8)
}
struct Same: TextRenderer {
  func draw(layout: Text.Layout, in context: inout GraphicsContext) { for line in layout { context.draw(line) } }
}
/// One way to set the sentence.
struct Way {
  /// A link of the system, the font of a file, each run dressed as in a design, a font for all of them, Korean around it, somebody who reads where its letters are.
  var link = false, file = false, runs = false, whole = false, korean = false, reads = false
  var name: String { [link ? "link" : "-", file ? "file" : "-", runs ? "runs" : "-", whole ? "whole" : "-", korean ? "ko" : "-", reads ? "reads" : "-"].joined(separator: " ") }
  var face: Face { file ? Faces.notoSansKR : .system(.regular) }
  func piece(_ i: Int) -> Text {
    let leads = i % 2 == 1
    var text = Text(verbatim: words[i])
    if leads, link {
      var all = AttributedString(words[i])
      all.link = URL(string: "/\(i)")
      all.foregroundColor = .brown
      text = Text(all)
    }
    return runs ? text.run(face, 16, ink: leads ? .brown : .black, lined: leads ? .under() : nil) : text.font(face.font(16))
  }
  var text: Text { (1..<words.count).reduce(piece(0)) { Text("\($0)\(piece($1))") } }
}
struct Row: View {
  let name: String, korean: Bool, shown: AnyView
  init(_ name: String, korean: Bool = false, _ shown: some View) { self.name = name; self.korean = korean; self.shown = AnyView(shown) }
  init(_ way: Way) {
    let text = way.whole ? way.text.font(way.face.font(16)) : way.text
    var all = AnyView(EmptyView())
    if #available(iOS 26, *) { all = AnyView(text.lineHeight(.exact(points: 24))) }
    self.init(way.name, korean: way.korean, way.reads ? AnyView(all.overlayPreferenceValue(Text.LayoutKey.self) { some in Color.clear.opacity(some.isEmpty ? 0 : 0.5).allowsHitTesting(false) }) : all)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 1) {
      Text(verbatim: name).font(.system(size: 9)).foregroundStyle(.gray)
      shown.environment(\.locale, Locale(identifier: korean ? "ko_KR" : "en_US")).frame(width: 308, alignment: .leading).background(.yellow.opacity(0.25))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tell("\(name) | \(String(format: "%.1f", $0))") }
    }
  }
}
extension View {
  /// As the code of a design had it.
  func opens() -> some View { environment(\.openURL, OpenURLAction { _ in .handled }) }
  func read() -> some View { overlayPreferenceValue(Text.LayoutKey.self) { some in Color.clear.opacity(some.isEmpty ? 0 : 0.5).allowsHitTesting(false) } }
}
@MainActor func rows() -> [Row] {
  let was = Way(link: true, file: true, runs: true), none = Way(file: true, runs: true), noto = Faces.notoSansKR
  var all = [
    Row("design, no link", none.text.set(noto, 16, line: 24)),
    Row("design, link", was.text.set(noto, 16, line: 24)),
    Row("design, link, opens by us", was.text.set(noto, 16, line: 24).opens()),
    Row("design, link, opens by us, ko", korean: true, was.text.set(noto, 16, line: 24).opens()),
    Row("design, link, opens by us, read", was.text.set(noto, 16, line: 24).opens().read()),
    Row("design, no link, read", none.text.set(noto, 16, line: 24).read()),
  ]
  if #available(iOS 26, *) {
    all += [
      Row("link, opens by us", was.text.lineHeight(.exact(points: 24)).opens()),
      Row("link, drawn by us", was.text.lineHeight(.exact(points: 24)).textRenderer(Same())),
      Row("no link, drawn by us", none.text.lineHeight(.exact(points: 24)).textRenderer(Same())),
      Row("link, typeset in Korean", was.text.lineHeight(.exact(points: 24)).typesettingLanguage(.init(languageCode: .korean))),
      Row("link, line by multiple", was.text.lineHeight(.multiple(factor: 1.5))),
    ]
  }
  for n in 0..<64 { all.append(Row(Way(link: n & 32 != 0, file: n & 16 != 0, runs: n & 8 != 0, whole: n & 4 != 0, korean: n & 2 != 0, reads: n & 1 != 0))) }
  return all
}
@main struct LinesApp: App {
  private let from = Int(ProcessInfo.processInfo.environment["FROM"] ?? "0") ?? 0
  var body: some Scene {
    WindowGroup {
      ScrollView { VStack(alignment: .leading, spacing: 5) { ForEach(Array(rows().enumerated().dropFirst(from)), id: \.offset) { $1 } }.frame(maxWidth: .infinity, alignment: .topLeading).padding(.leading, 20) }
    }
  }
}
