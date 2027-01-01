// our own attribute
import CoreText
import SwiftUI
import UIKit

extension Tries {
  @ViewBuilder static func t15() -> some View {
    Text("\(Text(words[0]))\(Text(words[1]).foregroundStyle(.brown).customAttribute(LeadsTo(address: "/1")))\(Text(words[2]))\(Text(words[3]).foregroundStyle(.brown).customAttribute(LeadsTo(address: "/3")))\(Text(words[4]))").exact(24)
  }
}
