// Where SwiftUI puts the letters of a line, found by the ink itself.
import AppKit
import SwiftUI

@MainActor func render(_ view: some View, scale: CGFloat) -> (CGSize, [CGFloat]) {
  final class Seen { var size = CGSize.zero }
  let seen = Seen(), pad: CGFloat = 80
  let r = ImageRenderer(content: view.background(GeometryReader { g in let _ = seen.size = g.size; Color.clear }).padding(pad).background(.white))
  r.scale = scale
  guard let image = r.cgImage else { return (.zero, []) }
  let w = image.width, h = image.height
  var bytes = [UInt8](repeating: 255, count: w * h)
  let gray = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
  gray.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
  var ends: [CGFloat] = [], inked = false
  for y in 0..<h {
    let dark = bytes[(y * w)..<((y + 1) * w)].contains { $0 < 128 }
    if inked && !dark { ends.append(CGFloat(y) / scale - pad) }
    inked = dark
  }
  return (seen.size, ends)
}
func f(_ n: CGFloat) -> String { String(format: "%.2f", n) }
struct Kept: Decodable { let weight: String, italic: Bool, file: String }

MainActor.assumeIsolated {
  setvbuf(stdout, nil, _IOLBF, 0)
  let folder = URL(fileURLWithPath: CommandLine.arguments[1])
  let kept = try! JSONDecoder().decode([String: [Kept]].self, from: Data(contentsOf: folder.appendingPathComponent("fonts.json")))
  for (family, files) in kept.sorted(by: { $0.key < $1.key }) { for file in files where !file.italic {
    let url = folder.appendingPathComponent(file.file)
    CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    let made = (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as! [CTFontDescriptor])[0], name = CTFontDescriptorCopyAttribute(made, kCTFontNameAttribute) as! String, varies = file.weight.contains(" ")
    let face = Face(name, wght: varies ? 600 : nil), font = face.made(100)!
    print("\n== \(family) \(file.weight) \(name)  above \(f(CTFontGetAscent(font))) below \(f(CTFontGetDescent(font))) between \(f(CTFontGetLeading(font)))")
    for (size, line) in [(47, 47), (47, 52.64), (47, 82.25), (16, 22.4)] as [(CGFloat, CGFloat)] {
      let own = face.made(size)!, above = CTFontGetAscent(own), below = CTFontGetDescent(own), wanted = line / 2 + (above - below) / 2
      for hangul in [false, true] {
        func one(_ i: Int) -> Text { let h = Text("H").foregroundStyle(.black), more = hangul ? "한" : ""; return Text("\(h)\(Text(more).foregroundStyle(.white))") }
        let text = Text("\(one(0))\n\(one(1))\n\(one(2))").font(face.font(size))
        let natural = render(text, scale: 1).0.height / 3, more = line - natural
        let exact = render(text.lineHeight(.exact(points: line)), scale: 4), spaced = render(text.lineSpacing(more).padding(.vertical, more / 2), scale: 4), kit = render(text.set(face, size, line: line), scale: 4)
        print("  \(f(size))/\(f(line)) \(hangul ? "한" : "  ") natural \(f(natural)) | wanted \(f(line * 3)): \(f(wanted)) \(f(wanted + line * 2)) | exact \(f(exact.0.height)): \(exact.1.map(f).joined(separator: " ")) | spaced \(f(spaced.0.height)): \(spaced.1.map(f).joined(separator: " ")) | kit \(f(kit.0.height)): \(kit.1.map(f).joined(separator: " "))")
      }
    }
  } }
}
