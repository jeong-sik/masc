// links whole, lineSpacing
import CoreText
import SwiftUI
import UIKit

extension Tries {
  @ViewBuilder static func t07() -> some View {
    Text(whole()).lineSpacing(24 - 19.1)
  }
}
