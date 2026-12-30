// Where SwiftUI puts the letters of a line, found by the ink itself.
import AppKit
import SwiftUI

final class Seen { var size = CGSize.zero }
@MainActor func render(_ view: some View, scale: CGFloat) -> (CGSize, [CGFloat]) {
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

MainActor.assumeIsolated {
  setvbuf(stdout, nil, _IOLBF, 0)
  var seen = Set<String>()
  for folder in CommandLine.arguments.dropFirst() { for file in (try? FileManager.default.contentsOfDirectory(atPath: folder))?.sorted() ?? [] where seen.insert(file).inserted {
    let url = URL(fileURLWithPath: folder).appendingPathComponent(file)
    CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    let made = (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as! [CTFontDescriptor])[0], name = CTFontDescriptorCopyAttribute(made, kCTFontNameAttribute) as! String
    let face = Face(name), font = face.made(100)!, given = CTFontCopyPostScriptName(font) as String
    print("\n== \(file) \(name)\(given == name ? "" : " BUT GOT \(given)")  above \(f(CTFontGetAscent(font))) below \(f(CTFontGetDescent(font))) between \(f(CTFontGetLeading(font)))")
    for (size, line) in [(47, 40), (47, 52.64), (47, 82.25), (16, 22.4)] as [(CGFloat, CGFloat)] {
      let own = face.made(size)!, above = CTFontGetAscent(own), below = CTFontGetDescent(own), over = above.rounded(), under = below.rounded(), wanted = over + ((line - over - under) / 2).rounded(.down)
      for hangul in [false, true] {
        func one(_ i: Int) -> Text { let h = Text("H").foregroundStyle(.black), more = hangul ? "한" : ""; return Text("\(h)\(Text(more).foregroundStyle(.white))") }
        let text = Text("\(one(0))\n\(one(1))\n\(one(2))").font(face.font(size))
        let natural = render(text, scale: 1).0.height / 3
        let exact = render(text.lineHeight(.exact(points: line)), scale: 4), kit = render(text.set(face, size, line: line), scale: 4)
        print("  \(f(size))/\(f(line)) \(hangul ? "한" : "  ") natural \(f(natural)) | wanted \(f(line * 3)): \(f(wanted)) \(f(wanted + line * 2)) | exact \(f(exact.0.height)): \(exact.1.map(f).joined(separator: " ")) | kit \(f(kit.0.height)): \(kit.1.map(f).joined(separator: " "))")
      }
    }
  } }
}
