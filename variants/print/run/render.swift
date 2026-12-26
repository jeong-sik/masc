// Draws the first page of a PDF as Preview does.  cgpdf in.pdf out.png pixels-per-point ; cgpdf in.pdf words
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
let a = CommandLine.arguments, url = URL(fileURLWithPath: a[1])
if a[2] == "words" { print(PDFDocument(url: url)?.string ?? ""); exit(0) }
let page = CGPDFDocument(url as CFURL)!.page(at: 1)!, box = page.getBoxRect(.cropBox), scale = CGFloat(Double(a[3])!)
let w = Int((box.width * scale).rounded()), h = Int((box.height * scale).rounded())
let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
c.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
c.interpolationQuality = .high
c.scaleBy(x: scale, y: scale); c.translateBy(x: -box.minX, y: -box.minY)
c.drawPDFPage(page)
let to = CGImageDestinationCreateWithURL(URL(fileURLWithPath: a[2]) as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(to, c.makeImage()!, nil); CGImageDestinationFinalize(to)
