// links several, attribute
import CoreText
import SwiftUI
import UIKit

extension Tries {
  @ViewBuilder static func t06() -> some View {
    if #available(iOS 26, *) { several { $0.lineHeight = .exact(points: 24) } }
  }
}
