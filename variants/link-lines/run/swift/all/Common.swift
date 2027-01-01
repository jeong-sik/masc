import CoreText
import SwiftUI
import UIKit

extension Bundle { static let design = Bundle.main }
let words = ["주문하시면 ", "이용약관", "과 ", "개인정보 처리방침", "에 동의하신 것으로 보고, 굽는 시간은 가게 사정에 따라 달라질 수 있습니다."]
typealias More = (inout AttributedString) -> Void
func piece(_ i: Int, links: Bool = true, _ more: More = { _ in }) -> AttributedString {
  var all = AttributedString(words[i])
  if links && i % 2 == 1 { all.link = URL(string: "/\(i)"); all.foregroundColor = .brown }
  more(&all)
  return all
}
func whole(links: Bool = true, _ more: More = { _ in }) -> AttributedString {
  var all = AttributedString()
  for i in words.indices { all += piece(i, links: links, more) }
  return all
}
func several(links: Bool = true, _ more: More = { _ in }) -> Text {
  let all = words.indices.map { Text(piece($0, links: links, more)) }
  return all.dropFirst().reduce(all[0]) { Text("\($0)\($1)") }
}
extension View {
  @ViewBuilder func exact(_ line: CGFloat) -> some View { if #available(iOS 26, *) { lineHeight(.exact(points: line)) } else { lineSpacing(line - 19) } }
}
struct LeadsTo: TextAttribute { let address: String }
struct Same: TextRenderer {
  func draw(layout: Text.Layout, in context: inout GraphicsContext) { for line in layout { context.draw(line) } }
}
@MainActor enum Tries {}
