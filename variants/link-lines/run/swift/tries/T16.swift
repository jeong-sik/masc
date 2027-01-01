// design, plain
import CoreText
import SwiftUI
import UIKit

extension Tries {
  @ViewBuilder static func t16() -> some View {
    Text(of: Text(words[0]), Text(words[1]), Text(words[2]), Text(words[3]), Text(words[4])).set(Face.system(.regular), 16, line: 24)
  }
}
