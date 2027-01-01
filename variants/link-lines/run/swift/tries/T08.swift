// plain whole, lineSpacing
import CoreText
import SwiftUI
import UIKit

extension Tries {
  @ViewBuilder static func t08() -> some View {
    Text(whole(links: false)).lineSpacing(24 - 19.1)
  }
}
