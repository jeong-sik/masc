import SwiftUI

/// The same link with its colour said in several ways. Each that is red is right.
struct Colours: View {
  private func link(_ ink: Color? = nil) -> Text {
    var all = AttributedString("link")
    all.link = URL(string: "/terms")
    all.foregroundColor = ink
    return Text(all)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("colours")
      Text("0 alone: \(link())")
      Text("1 foregroundStyle on the link: \(link().foregroundStyle(.red))")
      Text("2 its attribute: \(link(.red))")
      Text("3 its attribute and foregroundStyle: \(link(.red).foregroundStyle(.red))")
      Text("4 tint of the whole: \(link())").tint(.red)
      link().foregroundStyle(.red)
      link(.red).foregroundStyle(.blue)
      Text("7 foregroundStyle and underline: \(link().foregroundStyle(.red).underline(color: .green))")
    }
    .font(.system(size: 20))
    .padding(20)
  }
}
