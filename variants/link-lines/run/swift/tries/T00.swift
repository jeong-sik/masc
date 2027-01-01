// plain whole
import CoreText
import SwiftUI
import UIKit

extension Tries {
  @ViewBuilder static func t00() -> some View {
    Text(whole(links: false)).exact(24)
  }
}
