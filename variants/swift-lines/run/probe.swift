import AppKit
import CoreText
import SwiftUI

struct Case: Decodable {
  let family: String, weight: Int, varies: Bool, file: String, size: Double, lead: Double
  let height: Double, baselines: [Double], wide: Double, apart: Double, natural: Double, ascent: Double, descent: Double
  let keep: [String], any: [String]
}
struct Cases: Decodable { let tale: String; let cases: [Case] }

final class Seen { var size = CGSize.zero; var lines: [(y: Double, count: Int)] = [] }
struct Lines: TextRenderer {
  let seen: Seen
  func draw(layout: Text.Layout, in context: inout GraphicsContext) {
    seen.lines = layout.map { line in (line.typographicBounds.origin.y, line.reduce(0) { $0 + $1.characterIndices.count }) }
    for line in layout { context.draw(line) }
  }
}

@MainActor func look(_ content: some View, width: CGFloat? = nil) -> CGSize {
  let seen = Seen()
  let r = ImageRenderer(content: content.background(GeometryReader { g in let _ = seen.size = g.size; Color.clear }))
  r.proposedSize = ProposedViewSize(width: width, height: nil)
  _ = r.cgImage
  return seen.size
}
@MainActor func lines(_ text: Text, width: CGFloat? = nil, _ set: (AnyView) -> AnyView) -> (CGSize, [(y: Double, count: Int)]) {
  let seen = Seen()
  let one = set(AnyView(text)).textRenderer(Lines(seen: seen))
  let r = ImageRenderer(content: one.background(GeometryReader { g in let _ = seen.size = g.size; Color.clear }))
  r.proposedSize = ProposedViewSize(width: width, height: nil)
  _ = r.cgImage
  return (seen.size, seen.lines)
}
func f(_ n: Double) -> String { String(format: "%.2f", n) }
func all(_ l: [Double]) -> String { l.map(f).joined(separator: " ") }

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let told = try! JSONDecoder().decode(Cases.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
var names: [String: String] = [:]
for file in Set(told.cases.map(\.file)) {
  let url = folder.appendingPathComponent(file)
  guard CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) else { print("not registered: \(file)"); continue }
  let made = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as! [CTFontDescriptor]
  names[file] = CTFontDescriptorCopyAttribute(made[0], kCTFontNameAttribute) as? String
  print("font", file.prefix(8), made.prefix(12).map { "\(CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) ?? "?" as CFString)" })
}
func weight(_ w: Int) -> Font.Weight {
  switch w { case ..<150: .ultraLight; case ..<250: .thin; case ..<350: .light; case ..<450: .regular; case ..<550: .medium; case ..<650: .semibold; case ..<750: .bold; case ..<850: .heavy; default: .black }
}
MainActor.assumeIsolated {
  for c in told.cases {
    let name = names[c.file] ?? c.family
    let byName = Font.custom(name, fixedSize: c.size), byFamily = Font.custom(c.family, fixedSize: c.size).weight(weight(c.weight))
    let font = c.varies ? byFamily : byName
    print("\n== \(c.family) \(c.weight)\(c.varies ? " varies" : "") \(c.size)/\(c.lead)")
    let plain = look(Text("Hg한글").font(font))
    print("  natural  chromium \(f(c.natural)) (\(f(c.ascent))+\(f(c.descent)))  swift \(f(plain.height))")
    print("  wide     chromium \(f(c.wide)) | apart \(f(c.apart))   swift by name \(f(look(Text("가나다라 Hamburg 1234").font(byName)).width)) by family \(f(look(Text("가나다라 Hamburg 1234").font(byFamily)).width)) | apart \(f(look(Text("가나다라 Hamburg 1234").font(font).tracking(c.size * 0.05)).width))")
    print("  chromium \(f(c.height))  \(all(c.baselines))")
    let three = Text("Hg한글\nHg한글\nHg한글").font(font)
    let exact = lines(three) { AnyView($0.lineHeight(.exact(points: c.lead))) }
    print("  exact    \(f(exact.0.height))  \(all(exact.1.map(\.y)))")
    let multiple = lines(three) { AnyView($0.lineHeight(.multiple(factor: c.lead / c.size))) }
    print("  multiple \(f(multiple.0.height))  \(all(multiple.1.map(\.y)))")
    let more = c.lead - plain.height
    let spaced = lines(three) { AnyView($0.lineSpacing(more).padding(.vertical, more / 2)) }
    print("  spacing  \(f(spaced.0.height))  \(all(spaced.1.map(\.y)))")
    if c.size == 21 && c.lead == 29.4 {
      let width = c.size * 14
      func broken(_ made: (CGSize, [(y: Double, count: Int)])) -> String { "\(made.1.map(\.count)) \(f(made.0.width))x\(f(made.0.height))" }
      print("  breaks   keep-all \(c.keep.map(\.count))  any \(c.any.map(\.count))")
      let tale = Text(told.tale).font(font)
      print("    plain     \(broken(lines(tale, width: width) { $0 }))")
      print("    language  \(broken(lines(tale.typesettingLanguage(.init(languageCode: .korean)), width: width) { $0 }))")
      print("    locale    \(broken(lines(tale, width: width) { AnyView($0.environment(\.locale, Locale(identifier: "ko_KR"))) }))")
      var said = AttributedString(told.tale); said.languageIdentifier = "ko"
      print("    attribute \(broken(lines(Text(said).font(font), width: width) { $0 }))")
      let joined = told.tale.split(separator: " ").map { $0.map(String.init).joined(separator: "\u{2060}") }.joined(separator: " ")
      print("    joined    \(broken(lines(Text(joined).font(font), width: width) { $0 }))")
      print("    exact     \(broken(lines(tale, width: width) { AnyView($0.lineHeight(.exact(points: c.lead))) }))")
    }
  }
}
