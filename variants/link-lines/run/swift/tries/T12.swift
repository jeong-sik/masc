// links several, drawn by us
import CoreText
import SwiftUI
import UIKit

extension Tries {
  @ViewBuilder static func t12() -> some View {
    several().exact(24).textRenderer(Same())
  }
}
