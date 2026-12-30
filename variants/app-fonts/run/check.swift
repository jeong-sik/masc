// Every file as an app takes it: registered, found by its name, as tall as it says, and with letters.
import CoreText
import Foundation

struct Made: Decodable { let family: String; let weight: Int; let file: String; let postscript: String; let tall: Double; let made: Bool }
let folder = CommandLine.arguments[1], all = try! JSONDecoder().decode([Made].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
var bad = 0, good = 0, seen = Set<String>()
func tell(_ one: Made, _ what: String) { bad += 1; print("  \(one.family) \(one.weight) \(one.file): \(what)") }
for one in all where seen.insert(one.file).inserted {
  let url = URL(fileURLWithPath: "\(folder)/\(one.file)") as CFURL
  var problem: Unmanaged<CFError>?
  guard CTFontManagerRegisterFontsForURL(url, .process, &problem) else { tell(one, "not registered: \(problem.map { "\($0.takeRetainedValue())" } ?? "?")"); continue }
  let font = CTFontCreateWithName(one.postscript as CFString, 100, nil), name = CTFontCopyPostScriptName(font) as String
  if name != one.postscript { tell(one, "found as \(name)"); continue }
  let tall = Double(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)) / 100
  if abs(tall - one.tall) > 0.02 { tell(one, "is \(tall) tall and says \(one.tall)"); continue }
  var letters = Array("Ae4".utf16), glyphs = [CGGlyph](repeating: 0, count: 3), widths = [CGSize](repeating: .zero, count: 3)
  let has = CTFontGetGlyphsForCharacters(font, &letters, &glyphs, 3); CTFontGetAdvancesForGlyphs(font, .horizontal, &glyphs, &widths, 3)
  if !has || widths.contains(where: { $0.width <= 0 }) || CTFontCreatePathForGlyph(font, glyphs[0], nil) == nil { tell(one, "lacks a letter: \(glyphs) \(widths.map(\.width))"); continue }
  good += 1
}
print("\(good) files are good, \(bad) are not")
