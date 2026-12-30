import SwiftUI

let brown = Color(red: 0.69, green: 0.42, blue: 0.2), cream = Color(red: 0.93, green: 0.85, blue: 0.72)
let pill = Capsule(style: .circular)

struct Row<Content: View>: View {
  var name: String, content: Content
  init(_ name: String, @ViewBuilder content: () -> Content) { self.name = name; self.content = content() }
  var body: some View { VStack(alignment: .leading, spacing: 2) { Text(verbatim: name).font(.system(size: 10)); content.frame(width: 340, height: 16, alignment: .leading) } }
}
extension View {
  func filled() -> some View { frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
  func held() -> some View { frame(height: 16, alignment: .topLeading).frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading) }
}
struct Value: View { var body: some View { VStack(alignment: .leading, spacing: 0) { Color.clear.part(width: 0.35).background(brown) } } }

struct Bars: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Row("a0: as it is written") { Value().filled().background(cream).held().background(cream, in: pill).clipShape(pill) }
      Row("a1: without the ground in a shape") { Value().filled().background(cream).held().clipShape(pill) }
      Row("a2: without the ground inside") { Value().filled().held().background(cream, in: pill).clipShape(pill) }
      Row("a3: the colour itself is the part") { VStack(alignment: .leading, spacing: 0) { brown.part(width: 0.35) }.filled().background(cream).held().background(cream, in: pill).clipShape(pill) }
      Row("a4: a frame of 119 and a background") { VStack(alignment: .leading, spacing: 0) { Color.clear.frame(width: 119).background(brown) }.filled().background(cream).held().background(cream, in: pill).clipShape(pill) }
      Row("a5: no column around it") { Color.clear.part(width: 0.35).background(brown).filled().background(cream).held().background(cream, in: pill).clipShape(pill) }
      Row("a6: RoundedRectangle 8") { Value().filled().background(cream).held().background(cream, in: pill).clipShape(RoundedRectangle(cornerRadius: 8, style: .circular)) }
      Row("a7: compositingGroup") { Value().filled().background(cream).held().background(cream, in: pill).compositingGroup().clipShape(pill) }
      Row("a8: mask") { Value().filled().background(cream).held().background(cream, in: pill).mask { pill } }
      Row("a9: a background that is a shape") { VStack(alignment: .leading, spacing: 0) { Color.clear.part(width: 0.35).background { Rectangle().fill(brown) } }.filled().background(cream).held().background(cream, in: pill).clipShape(pill) }
      Row("a10: background in Rectangle()") { VStack(alignment: .leading, spacing: 0) { Color.clear.part(width: 0.35).background(brown, in: Rectangle()) }.filled().background(cream).held().background(cream, in: pill).clipShape(pill) }
      Row("a11: geometryGroup") { Value().filled().background(cream).held().background(cream, in: pill).geometryGroup().clipShape(pill) }
      Row("a12: clipped() inside") { Value().filled().background(cream).clipped().held().background(cream, in: pill).clipShape(pill) }
      Row("a13: the value alone in it") { Value().filled().held().clipShape(pill) }
      Row("a14: ignoresSafeAreaEdges none") { VStack(alignment: .leading, spacing: 0) { Color.clear.part(width: 0.35).background(brown, ignoresSafeAreaEdges: []) }.filled().background(cream).held().background(cream, in: pill).clipShape(pill) }
      Row("a15: clip, then the ground") { Value().filled().background(cream).held().clipShape(pill).background(cream, in: pill) }
    }
    .padding(12)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(Color.white)
  }
}
