// links whole, attribute and modifier
import CoreText
import SwiftUI
import UIKit

extension Tries {
  @ViewBuilder static func t05() -> some View {
    if #available(iOS 26, *) { Text(whole { $0.lineHeight = .exact(points: 24) }).lineHeight(.exact(points: 24)) }
  }
}
