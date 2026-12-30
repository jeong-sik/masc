import SwiftUI

let brown = Color(red: 0.69, green: 0.42, blue: 0.2), cream = Color(red: 0.93, green: 0.85, blue: 0.72)

struct Row<Content: View>: View {
  var name: String, content: Content
  init(_ name: String, @ViewBuilder content: () -> Content) { self.name = name; self.content = content() }
  var body: some View { VStack(alignment: .leading, spacing: 2) { Text(verbatim: name).font(.system(size: 10)); content.frame(width: 340, height: 16, alignment: .leading) } }
}
/// The part that shows how far it is, from the left.
struct Value: View { var body: some View { HStack(spacing: 0) { brown.frame(width: 120); Spacer(minLength: 0) } } }

struct Bars: View {
  @State private var at = 60.0
  @State private var words = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Row("a: as it is written") {
        VStack(alignment: .leading, spacing: 0) { Color.clear.part(width: 0.35).background(brown) }
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(cream)
          .frame(height: 16, alignment: .topLeading).frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
          .background(cream, in: Capsule(style: .circular)).clipShape(Capsule(style: .circular))
      }
      Row("b: a colour, a ground, Capsule") { Value().background(cream).clipShape(Capsule(style: .circular)) }
      Row("c: RoundedRectangle 8") { Value().background(cream).clipShape(RoundedRectangle(cornerRadius: 8, style: .circular)) }
      Row("d: compositingGroup") { Value().background(cream).compositingGroup().clipShape(Capsule(style: .circular)) }
      Row("e: mask") { Value().background(cream).mask { Capsule(style: .circular) } }
      Row("f: Rectangle().fill") { HStack(spacing: 0) { Rectangle().fill(brown).frame(width: 120); Spacer(minLength: 0) }.background(cream).clipShape(Capsule(style: .circular)) }
      Row("g: no ground") { Value().clipShape(Capsule(style: .circular)) }
      Row("h: drawingGroup") { Value().background(cream).drawingGroup().clipShape(Capsule(style: .circular)) }
      Row("i: geometryGroup") { Value().background(cream).geometryGroup().clipShape(Capsule(style: .circular)) }
      Row("j: from 100 to 160") { HStack(spacing: 0) { Spacer().frame(width: 100); brown.frame(width: 60); Spacer(minLength: 0) }.background(cream).clipShape(Capsule(style: .circular)) }
      Row("k: a gradient") { HStack(spacing: 0) { LinearGradient(colors: [brown, .black], startPoint: .leading, endPoint: .trailing).frame(width: 120); Spacer(minLength: 0) }.background(cream).clipShape(Capsule(style: .circular)) }
      Row("l: four corners apart") { Value().background(cream).clipShape(UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: 8, bottomTrailingRadius: 8, topTrailingRadius: 7.9, style: .circular)) }
      Row("m: the ground in a shape, then the value alone cut") { Value().background(cream, in: Capsule(style: .circular)).clipShape(Capsule(style: .circular)) }
      Row("n: words beside it") { HStack(spacing: 0) { brown.frame(width: 120); Text(verbatim: "35%").font(.system(size: 10)); Spacer(minLength: 0) }.background(cream).clipShape(Capsule(style: .circular)) }
      Row("o: cut with a larger radius") { Value().background(cream).clipShape(RoundedRectangle(cornerRadius: 5, style: .circular)) }
      Row("p: a slider in 16") { Slider(value: $at, in: 0...100) { Text(verbatim: "p") }.tint(brown).frame(height: 16).border(.red, width: 0.5) }
      Row("q: a slider") { Slider(value: $at, in: 0...100) { Text(verbatim: "q") } }
      HStack(alignment: .firstTextBaseline, spacing: 6) { Circle().fill(brown).frame(width: 5, height: 5).offset(y: -3); Text(verbatim: "a dot over the line").font(.system(size: 16)) }
      TextField(text: $words, prompt: Text(verbatim: "from the top"), axis: .vertical) { Text(verbatim: "r") }.padding(8).frame(height: 60, alignment: .topLeading).frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading).border(brown)
      TextField(text: $words, prompt: Text(verbatim: "in the middle"), axis: .vertical) { Text(verbatim: "s") }.padding(8).frame(height: 60).border(brown)
      Rectangle().fill(cream).frame(width: 120, height: 30).overlay(alignment: .topLeading) { Color.clear.overlay { RoundedRectangle(cornerRadius: 7, style: .circular).strokeBorder(brown, lineWidth: 2) }.padding(-7) }.padding(8)
    }
    .padding(12)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(Color.white)
  }
}
