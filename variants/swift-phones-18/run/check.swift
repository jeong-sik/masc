// Shows the content of a screen on a phone at three widths, and writes how it looks and where every view came to lie.
import SwiftUI
import UIKit

extension Bundle { static let design = Bundle.main }

/// What one drawing tells. A drawing that was taken away lays itself out once more, so each has its own.
@MainActor final class Told {
  var boxes: [String: CGRect] = [:], loose: Set<String> = []
  func note(_ mark: String, _ at: CGRect, _ isLoose: Bool) { boxes[mark] = at; if isLoose { loose.insert(mark) } }
}
private struct ToldKey: EnvironmentKey { static let defaultValue: Told? = nil }
extension EnvironmentValues { var told: Told? { get { self[ToldKey.self] } set { self[ToldKey.self] = newValue } } }
struct Tells: ViewModifier {
  var mark: String, loose: Bool
  @Environment(\.told) var told
  func body(content: Content) -> some View { content.background(GeometryReader { g in let _ = told?.note(mark, g.frame(in: .named("screen")), loose); Color.clear }) }
}
extension View {
  /// `loose` is one that is only as wide as what it holds, where nobody sees that.
  func tells(_ mark: String, loose: Bool = false) -> some View { modifier(Tells(mark: mark, loose: loose)) }
}

@MainActor func draw(in root: UIViewController) async {
  Faces.load()
  let out = NSHomeDirectory() + "/Documents", part: CGFloat = 800
  var all: [String: [String: [CGFloat]]] = [:]
  for width in [360, 390, 430] as [CGFloat] {
    let told = Told(), from = Date(), host = UIHostingController(rootView: content(width).frame(width: width).fixedSize(horizontal: false, vertical: true).coordinateSpace(name: "screen").background(ground).environment(\.told, told))
    host.safeAreaRegions = []
    let high = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height, box = UIView(frame: CGRect(x: 0, y: 0, width: width, height: part))
    box.clipsToBounds = true
    root.addChild(host); root.view.addSubview(box); box.addSubview(host.view); host.didMove(toParent: root)
    host.view.frame = CGRect(x: 0, y: 0, width: width, height: high)
    host.view.layoutIfNeeded()
    try? await Task.sleep(for: .milliseconds(700))
    all["\(Int(width))"] = Dictionary(uniqueKeysWithValues: told.boxes.map { mark, at in (mark, [at.minX, at.minY, at.width, at.height, told.loose.contains(mark) ? 1 : 0]) })
    // The system draws no more of a view at once than a few screens.
    let format = UIGraphicsImageRendererFormat(); format.scale = 2; format.opaque = true
    let picture = UIGraphicsImageRenderer(size: CGSize(width: width, height: high), format: format).image { _ in
      for y in stride(from: 0, to: high, by: part) {
        host.view.frame.origin.y = -y
        box.drawHierarchy(in: CGRect(x: 0, y: y, width: width, height: part), afterScreenUpdates: true)
      }
    }
    try! picture.pngData()!.write(to: URL(fileURLWithPath: "\(out)/is.\(Int(width)).png"))
    print("\(Int(width)): \(high) high, \(told.boxes.count) boxes in \(Int(-from.timeIntervalSinceNow * 1000)) ms")
    host.willMove(toParent: nil); box.removeFromSuperview(); host.removeFromParent()
  }
  try! JSONEncoder().encode(all).write(to: URL(fileURLWithPath: "\(out)/is.json"))
}

final class Delegate: NSObject, UIApplicationDelegate {
  var window: UIWindow?
  func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    let window = UIWindow(frame: UIScreen.main.bounds), root = UIViewController()
    window.rootViewController = root; window.makeKeyAndVisible(); self.window = window
    Task { @MainActor in try? await Task.sleep(for: .seconds(1)); await draw(in: root); exit(0) }
    return true
  }
}
@MainActor func check() {
  setvbuf(stdout, nil, _IOLBF, 0)
  print("iOS \(UIDevice.current.systemVersion)")
  _ = UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(Delegate.self))
}
