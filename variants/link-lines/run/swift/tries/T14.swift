// links whole, opens by us
import CoreText
import SwiftUI
import UIKit

extension Tries {
  @ViewBuilder static func t14() -> some View {
    Text(whole()).exact(24).environment(\.openURL, OpenURLAction { _ in .handled })
  }
}
