import SwiftUI

@main struct TypingApp: App {
  var body: some Scene { WindowGroup { Tops() } }
}

/// Letters that rise high or lean over, in lines that are high, as high as they are large, and lower. The yellow is the room that the words take.
struct Tops: View {
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 34) {
        Ways(words: Text("\u{1EA4}\u{01D7}\u{0E17}\u{0E35}\u{0E48}").font(.system(size: 34)), line: 54)
        Ways(words: Text("\u{1EA4}\u{01D7}\u{0E17}\u{0E35}\u{0E48}").font(.system(size: 34)), line: 34)
        Ways(words: Text("\u{1EA4}\u{01D7}g").font(.custom("Georgia", fixedSize: 34)), line: 54)
        Ways(words: Text("jfgf").font(.custom("Georgia-Italic", fixedSize: 40)), line: 60)
        Ways(words: Text("jfgf").font(.custom("Georgia-Italic", fixedSize: 40)), line: 40)
        Ways(words: Text("\u{B9AD}g").font(.system(size: 34)), line: 54)
      }
      .padding(16)
    }
  }
}
/// As the toolkit says it, by its own height of a line, with room below, and with room on every side.
struct Ways: View {
  var words: Text, line: CGFloat
  var body: some View {
    HStack(alignment: .top, spacing: 14) {
      words.background(Color.yellow)
      if #available(iOS 26, *) {
        words.lineHeight(.exact(points: line)).background(Color.yellow)
        words.lineHeight(.exact(points: line)).textRenderer(Spared(top: 0, below: 14)).background(Color.yellow)
        words.lineHeight(.exact(points: line)).textRenderer(Spared(top: 14, below: 14)).background(Color.yellow)
      }
    }
  }
}
struct Spared: TextRenderer {
  var top: CGFloat, below: CGFloat
  var displayPadding: EdgeInsets { EdgeInsets(top: top, leading: 0, bottom: below, trailing: 0) }
  func draw(layout: Text.Layout, in context: inout GraphicsContext) { for line in layout { context.draw(line) } }
}
