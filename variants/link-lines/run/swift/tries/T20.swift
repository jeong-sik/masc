// links whole, selectable
import CoreText
import SwiftUI
import UIKit

extension Tries {
  @ViewBuilder static func t20() -> some View {
    Text(whole()).exact(24).textSelection(.enabled)
  }
}
