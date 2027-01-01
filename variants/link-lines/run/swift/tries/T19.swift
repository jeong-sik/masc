// design, links, close
import CoreText
import SwiftUI
import UIKit

extension Tries {
  @ViewBuilder static func t19() -> some View {
    Text(of: Text(words[0]), Text(words[1], to: "/1", ink: .brown), Text(words[2]), Text(words[3], to: "/3", ink: .brown), Text(words[4])).set(Face.system(.regular), 16, line: 18)
  }
}
