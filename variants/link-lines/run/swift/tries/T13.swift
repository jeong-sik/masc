// links whole, paragraph style
import CoreText
import SwiftUI
import UIKit

private let closely: NSParagraphStyle = { let one = NSMutableParagraphStyle(); one.minimumLineHeight = 24; one.maximumLineHeight = 24; one.lineBreakStrategy = []; return one }()
extension Tries {
  @ViewBuilder static func t13() -> some View {
    Text(whole { $0.mergeAttributes(AttributeContainer([.paragraphStyle: closely])) }).exact(24)
  }
}
