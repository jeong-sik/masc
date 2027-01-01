// links whole, attribute
import CoreText
import SwiftUI
import UIKit

extension Tries {
  @ViewBuilder static func t04() -> some View {
    if #available(iOS 26, *) { Text(whole { $0.lineHeight = .exact(points: 24) }) }
  }
}
