// links whole, in Korean
import CoreText
import SwiftUI
import UIKit

extension Tries {
  @ViewBuilder static func t09() -> some View {
    Text(whole { $0.languageIdentifier = "ko" }).exact(24)
  }
}
