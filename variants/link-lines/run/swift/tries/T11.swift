// links whole, drawn by us
import CoreText
import SwiftUI
import UIKit

extension Tries {
  @ViewBuilder static func t11() -> some View {
    Text(whole()).exact(24).textRenderer(Same())
  }
}
