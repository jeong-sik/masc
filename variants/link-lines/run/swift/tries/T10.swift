// links whole, typeset in Korean
import CoreText
import SwiftUI
import UIKit

extension Tries {
  @ViewBuilder static func t10() -> some View {
    Text(whole()).exact(24).typesettingLanguage(.init(languageCode: .korean))
  }
}
