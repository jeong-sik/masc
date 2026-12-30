// Shows the content of a screen on a phone at three widths, and writes how it looks and where every view came to lie.
import SwiftUI
import UIKit

extension Bundle { static let design = Bundle.main }

@MainActor final class Told { static var boxes: [String: CGRect] = [:]; static var loose: Set<String> = [] }
extension View {
  /// `loose` is one that is only as wide as what it holds, where nobody sees that.
  func tells(_ mark: String, loose: Bool = false) -> some View { background(GeometryReader { g in let _ = (Told.boxes[mark] = g.frame(in: .named("screen")), loose ? _ = Told.loose.insert(mark) : ()); Color.clear }) }
}

@MainActor func draw(in root: UIViewController) async {
  Faces.load()
  let out = NSHomeDirectory() + "/Documents", part: CGFloat = 800
  var all: [String: [String: [CGFloat]]] = [:]
  for width in [360, 390, 430] as [CGFloat] {
    Told.boxes = [:]
    let from = Date(), host = UIHostingController(rootView: content(width).frame(width: width).fixedSize(horizontal: false, vertical: true).coordinateSpace(name: "screen").background(ground))
    host.safeAreaRegions = []
    let high = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height, box = UIView(frame: CGRect(x: 0, y: 0, width: width, height: part))
    box.clipsToBounds = true
    root.addChild(host); root.view.addSubview(box); box.addSubview(host.view); host.didMove(toParent: root)
    host.view.frame = CGRect(x: 0, y: 0, width: width, height: high)
    host.view.layoutIfNeeded()
    try? await Task.sleep(for: .milliseconds(700))
    all["\(Int(width))"] = Dictionary(uniqueKeysWithValues: Told.boxes.map { mark, at in (mark, [at.minX, at.minY, at.width, at.height, Told.loose.contains(mark) ? 1 : 0]) })
    // The system draws no more of a view at once than a few screens.
    let format = UIGraphicsImageRendererFormat(); format.scale = 2; format.opaque = true
    let picture = UIGraphicsImageRenderer(size: CGSize(width: width, height: high), format: format).image { _ in
      for y in stride(from: 0, to: high, by: part) {
        host.view.frame.origin.y = -y
        box.drawHierarchy(in: CGRect(x: 0, y: y, width: width, height: part), afterScreenUpdates: true)
      }
    }
    try! picture.pngData()!.write(to: URL(fileURLWithPath: "\(out)/is.\(Int(width)).png"))
    print("\(Int(width)): \(high) high, \(Told.boxes.count) boxes in \(Int(-from.timeIntervalSinceNow * 1000)) ms")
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
