// Draws the content of a screen at three widths, and writes where every view came to lie.
import AppKit
import SwiftUI

extension Bundle { static let design = Bundle(path: CommandLine.arguments[1])! }

@MainActor final class Told { static var boxes: [String: CGRect] = [:] }
extension View {
  func tells(_ mark: String) -> some View { background(GeometryReader { g in let _ = Told.boxes[mark] = g.frame(in: .named("screen")); Color.clear }) }
}

@MainActor func check() {
  setvbuf(stdout, nil, _IOLBF, 0)
  Faces.load()
  let out = CommandLine.arguments[2]
  var all: [String: [String: [CGFloat]]] = [:]
  for width in [360, 390, 430] as [CGFloat] {
    Told.boxes = [:]
    let from = Date(), renderer = ImageRenderer(content: content(width).frame(width: width).coordinateSpace(name: "screen").background(.white))
    renderer.proposedSize = ProposedViewSize(width: width, height: nil)
    renderer.scale = 2
    guard let image = renderer.cgImage else { print("no picture at \(width)"); continue }
    all["\(Int(width))"] = Told.boxes.mapValues { [$0.minX, $0.minY, $0.width, $0.height] }
    print("\(Int(width)): \(image.width)x\(image.height) \(Told.boxes.count) boxes in \(Int(-from.timeIntervalSinceNow * 1000)) ms")
    try! NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/is.\(Int(width)).png"))
  }
  try! JSONEncoder().encode(all).write(to: URL(fileURLWithPath: "\(out)/is.json"))
}
