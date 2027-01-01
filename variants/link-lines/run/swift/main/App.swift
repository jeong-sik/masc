import SwiftUI

func tell(_ line: String) {
  let file = URL(fileURLWithPath: "/tmp/out/lines.txt"), before = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
  let os = ProcessInfo.processInfo.operatingSystemVersion
  try? (before + "\(os.majorVersion).\(os.minorVersion) " + line + "\n").write(to: file, atomically: true, encoding: .utf8)
}
func short(_ n: CGFloat) -> String { String(format: "%.1f", n) }
struct Row: View {
  let name: String, shown: AnyView
  var body: some View {
    VStack(alignment: .leading, spacing: 1) {
      Text(verbatim: name).font(.system(size: 9)).foregroundStyle(.gray)
      shown.font(.system(size: 16)).frame(width: 308, alignment: .leading).background(.yellow.opacity(0.25))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { tell("\(name) | \(short($0.width)) x \(short($0.height))") }
        .overlayPreferenceValue(Text.LayoutKey.self) { all in
          GeometryReader { room in
            Color.clear.onAppear {
              if all.isEmpty { tell("\(name) | no layout") }
              for (n, one) in all.enumerated() {
                let from = room[one.origin]
                for line in one.layout {
                  let box = line.typographicBounds.rect, count = line.reduce(0) { $0 + $1.characterIndices.count }
                  tell("\(name) | \(n) at \(short(from.y + line.origin.y)) from \(short(from.y + box.minY)) to \(short(from.y + box.maxY)) wide \(short(box.width)) runs \(line.count) letters \(count)")
                  for run in line { if let own = run[LeadsTo.self] { let at = run.typographicBounds.rect; tell("\(name) |   \(own.address) from \(short(from.x + at.minX)), \(short(from.y + at.minY)) to \(short(from.x + at.maxX)), \(short(from.y + at.maxY))") } }
                }
              }
            }
          }
        }
    }
  }
}
@main struct LinesApp: App {
  private let from = Int(ProcessInfo.processInfo.environment["FROM"] ?? "0") ?? 0
  var body: some Scene {
    WindowGroup {
      VStack(alignment: .leading, spacing: 5) { ForEach(Array(tries.enumerated().dropFirst(from).prefix(7)), id: \.offset) { Row(name: $1.name, shown: $1.view) } }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(.leading, 20)
        .environment(\.locale, Locale(identifier: "ko_KR"))
    }
  }
}
