import SwiftUI
import TouchedDesign

@main struct TryApp: App {
  var body: some Scene { WindowGroup { if CommandLine.arguments.contains("styles") { Styles() } else { TouchedScreen() } } }
}

/// The same button by the two styles, to see what each makes of one that is off.
struct Styles: View {
  struct Same: ButtonStyle { func makeBody(configuration: Configuration) -> some View { configuration.label } }
  private func label(_ name: String) -> some View { Text(name).padding(20).foregroundStyle(.white).background(Color(red: 0.2, green: 0.4, blue: 0.2)) }
  var body: some View {
    VStack(spacing: 20) {
      Button {} label: { label("on by plain") }.buttonStyle(.plain)
      Button {} label: { label("off by plain") }.buttonStyle(.plain).disabled(true)
      Button {} label: { label("on by same") }.buttonStyle(Same())
      Button {} label: { label("off by same") }.buttonStyle(Same()).disabled(true)
    }
  }
}
