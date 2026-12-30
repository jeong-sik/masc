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
setvbuf(stdout, nil, _IOLBF, 0)
let part = CommandLine.arguments[3]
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
@MainActor func fontOf(_ c: Case) -> (used: Font, byName: Font, byFamily: Font) {
  let byName = Font.custom(names[c.file] ?? c.family, fixedSize: c.size), byFamily = Font.custom(c.family, fixedSize: c.size).weight(weight(c.weight))
  return (c.varies ? byFamily : byName, byName, byFamily)
}
func title(_ c: Case) { print("\n== \(c.family) \(c.weight)\(c.varies ? " varies" : "") \(c.size)/\(c.lead)") }
MainActor.assumeIsolated {
  switch part {
  case "names":
    for c in told.cases where c.lead == c.size {
      title(c)
      let made = fontOf(c), words = "가나다라 Hamburg 1234", plain = look(Text("Hg한글").font(made.used))
      print("  natural  chromium \(f(c.natural)) (\(f(c.ascent))+\(f(c.descent)))  swift \(f(plain.height))")
      print("  wide     chromium \(f(c.wide))  swift by name \(f(look(Text(words).font(made.byName)).width))  by family \(f(look(Text(words).font(made.byFamily)).width))")
      print("  apart    chromium \(f(c.apart))  swift \(f(look(Text(words).font(made.used).tracking(c.size * 0.05)).width))")
    }
  case "heights":
    for c in told.cases {
      title(c)
      let font = fontOf(c).used, three = Text("Hg한글\nHg한글\nHg한글").font(font)
      print("  chromium \(f(c.height))  \(all(c.baselines))")
      let exact = lines(three) { AnyView($0.lineHeight(.exact(points: c.lead))) }
      print("  exact    \(f(exact.0.height))  \(all(exact.1.map(\.y)))")
      let multiple = lines(three) { AnyView($0.lineHeight(.multiple(factor: c.lead / c.size))) }
      print("  multiple \(f(multiple.0.height))  \(all(multiple.1.map(\.y)))")
      let more = c.lead - look(Text("Hg한글").font(font)).height
      let spaced = lines(three) { AnyView($0.lineSpacing(more).padding(.vertical, more / 2)) }
      print("  spacing  \(f(spaced.0.height))  \(all(spaced.1.map(\.y)))")
    }
  default:
    for c in told.cases where c.size == 21 && c.lead == 29.4 {
      title(c)
      let font = fontOf(c).used, width = c.size * 14, tale = Text(told.tale).font(font)
      func broken(_ made: (CGSize, [(y: Double, count: Int)])) -> String { "\(made.1.map(\.count)) \(f(made.0.width))x\(f(made.0.height))" }
      print("  chromium  keep-all \(c.keep.map(\.count))  any \(c.any.map(\.count))")
      print("  plain     \(broken(lines(tale, width: width) { $0 }))")
      print("  language  \(broken(lines(tale.typesettingLanguage(.init(languageCode: .korean)), width: width) { $0 }))")
      print("  locale    \(broken(lines(tale, width: width) { AnyView($0.environment(\.locale, Locale(identifier: "ko_KR"))) }))")
      var said = AttributedString(told.tale); said.languageIdentifier = "ko"
      print("  attribute \(broken(lines(Text(said).font(font), width: width) { $0 }))")
      let joined = told.tale.split(separator: " ").map { $0.map(String.init).joined(separator: "\u{2060}") }.joined(separator: " ")
      print("  joined    \(broken(lines(Text(joined).font(font), width: width) { $0 }))")
      print("  exact     \(broken(lines(tale, width: width) { AnyView($0.lineHeight(.exact(points: c.lead))) }))")
    }
  }
}
