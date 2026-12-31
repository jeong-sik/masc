import SwiftUI

@main struct TypingApp: App {
  var body: some Scene {
    WindowGroup {
      let page = ProcessInfo.processInfo.environment["PAGE"] ?? "none"
      if page == "ways" { Ways() } else { Pages(name: page) }
    }
  }
}
/// What the system itself draws behind words that have a colour behind them, without any help from the code of a design. The grey is the room of the words.
struct Ways: View {
  private func words(_ face: String) -> Text {
    var some = AttributedString("칠한 글이 줄 끝을 넘어가면 다음 줄에서 이어져요"); some.backgroundColor = Color.orange.opacity(0.4)
    let font: Font = face == "system" ? .system(size: 20) : .custom(face, fixedSize: 20)
    return Text("앞의 글 \(Text(some).font(font)) 뒤의 글 gy").font(font)
  }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        ForEach(["system", "Georgia"], id: \.self) { face in
          ForEach([CGFloat(24), 34, 44], id: \.self) { line in
            Text(verbatim: "\(face), \(Int(line))").font(.system(size: 11))
            if #available(iOS 26, *) { words(face).lineHeight(.exact(points: line)).background(Color.gray.opacity(0.2)) }
            words(face).lineSpacing(line - 24).background(Color.gray.opacity(0.2))
          }
        }
      }
      .padding(16)
    }
  }
}
