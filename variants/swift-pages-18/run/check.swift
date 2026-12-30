// Draws the content of a screen at three widths, and writes where every view came to lie.
import AppKit
import SwiftUI

extension Bundle { static let design = Bundle(path: CommandLine.arguments[1])! }

@MainActor final class Told { static var boxes: [String: CGRect] = [:]; static var loose: Set<String> = [] }
extension View {
  /// `loose` is one that is only as wide as what it holds, where nobody sees that.
  func tells(_ mark: String, loose: Bool = false) -> some View { background(GeometryReader { g in let _ = (Told.boxes[mark] = g.frame(in: .named("screen")), loose ? _ = Told.loose.insert(mark) : ()); Color.clear }) }
}

@MainActor func check() {
  setvbuf(stdout, nil, _IOLBF, 0)
  Faces.load()
  let out = CommandLine.arguments[2]
  var all: [String: [String: [CGFloat]]] = [:]
  for width in [360, 390, 430] as [CGFloat] {
    Told.boxes = [:]
    let from = Date(), renderer = ImageRenderer(content: content(width).frame(width: width).fixedSize(horizontal: false, vertical: true).coordinateSpace(name: "screen").background(ground))
    renderer.proposedSize = ProposedViewSize(width: width, height: nil)
    renderer.scale = 2
    guard let image = renderer.cgImage else { print("no picture at \(width)"); continue }
    all["\(Int(width))"] = Dictionary(uniqueKeysWithValues: Told.boxes.map { mark, at in (mark, [at.minX, at.minY, at.width, at.height, Told.loose.contains(mark) ? 1 : 0]) })
    print("\(Int(width)): \(image.width)x\(image.height) \(Told.boxes.count) boxes in \(Int(-from.timeIntervalSinceNow * 1000)) ms")
    try! NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/is.\(Int(width)).png"))
  }
  try! JSONEncoder().encode(all).write(to: URL(fileURLWithPath: "\(out)/is.json"))
}
