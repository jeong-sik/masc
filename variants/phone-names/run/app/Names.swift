// Fields that are given their name in several ways, to see which of them a screen reader hears.
import SwiftUI

@main struct NamesApp: App {
  var body: some Scene { WindowGroup { Names() } }
}

struct Names: View {
  @State private var empty = ""
  @State private var full = "bread"
  @State private var share = 0.5
  @State private var isOn = false
  private let none = Text(verbatim: "")

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 8) {
        Group {
          TextField(text: $empty, prompt: none) { Text(verbatim: "Ale") }.textFieldStyle(.plain).accessibilityIdentifier("label, empty prompt, empty")
          TextField(text: $full, prompt: none) { Text(verbatim: "Bun") }.textFieldStyle(.plain).accessibilityIdentifier("label, empty prompt, full")
          TextField(text: $empty) { Text(verbatim: "Cod") }.textFieldStyle(.plain).accessibilityIdentifier("label, no prompt, empty")
          TextField(text: $full) { Text(verbatim: "Dip") }.textFieldStyle(.plain).accessibilityIdentifier("label, no prompt, full")
          TextField(text: $empty, prompt: Text(verbatim: "hint")) { Text(verbatim: "Egg") }.textFieldStyle(.plain).accessibilityIdentifier("label, prompt, empty")
          TextField(text: $full, prompt: Text(verbatim: "hint")) { Text(verbatim: "Fig") }.textFieldStyle(.plain).accessibilityIdentifier("label, prompt, full")
        }
        Group {
          TextField(text: $empty, prompt: none) { Text(verbatim: "Gin") }.textFieldStyle(.plain).accessibilityLabel(Text(verbatim: "Gin said")).accessibilityIdentifier("said, empty prompt, empty")
          TextField(text: $full, prompt: none) {}.textFieldStyle(.plain).accessibilityLabel(Text(verbatim: "Ham said")).accessibilityIdentifier("said, empty prompt, full")
          TextField(text: $empty, prompt: none) {}.accessibilityLabel(Text(verbatim: "Ice said")).textFieldStyle(.plain).accessibilityHint(Text(verbatim: "hint")).accessibilityIdentifier("said with a hint, empty")
        }
        Group {
          TextField(text: $empty, prompt: none, axis: .vertical) { Text(verbatim: "Jam") }.textFieldStyle(.plain).accessibilityIdentifier("tall, label, empty")
          TextField(text: $full, prompt: none, axis: .vertical) { Text(verbatim: "Kiwi") }.textFieldStyle(.plain).accessibilityIdentifier("tall, label, full")
          TextField(text: $empty, prompt: none, axis: .vertical) {}.textFieldStyle(.plain).accessibilityLabel(Text(verbatim: "Leek said")).accessibilityIdentifier("tall, said, empty")
          TextField(text: $full, prompt: none, axis: .vertical) {}.textFieldStyle(.plain).accessibilityLabel(Text(verbatim: "Mint said")).accessibilityIdentifier("tall, said, full")
        }
        Slider(value: $share) { Text(verbatim: "Nut") }.accessibilityIdentifier("slider, label")
        Slider(value: $share).accessibilityLabel(Text(verbatim: "Oat said")).accessibilityIdentifier("slider, said")
        Toggle(isOn: $isOn) { Text(verbatim: "Pie") }.accessibilityIdentifier("toggle, label")
      }.padding()
    }
  }
}
