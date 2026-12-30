// The Swift file that goes with every screen: what SwiftUI has no view for.
// Rows and columns are written as HStack and VStack wherever these do the same.

export const KIT = String.raw`// What the screens of this design need and SwiftUI does not have.
// Nothing in here belongs to one design, so one copy of it is enough for an app.
import CoreText
import SwiftUI

/// A part of a side, from 0 to 1, and so many points more or less than that.
struct Share: ExpressibleByFloatLiteral, ExpressibleByIntegerLiteral {
  var of: CGFloat, and: CGFloat
  init(_ of: CGFloat, and: CGFloat = 0) { (self.of, self.and) = (of, and) }
  init(floatLiteral value: Double) { self.init(value) }
  init(integerLiteral value: Int) { self.init(CGFloat(value)) }
  func callAsFunction(_ side: CGFloat) -> CGFloat? { side.isFinite ? max(0, side * of + and) : nil }
}

// MARK: - Rows that share their room

/// How something sits across its row, or in its cell.
enum Across { case start, center, end, stretch, baseline }

/// A row that shares its room as CSS flexbox does. An HStack offers each view the same,
/// and has no way to go on in the next line.
struct Flex: Layout {
  enum Along { case start, center, end, between, around, evenly }
  /// What a view has before the room is shared, or its part of all the room, and its share of what is left.
  struct Item { var grow: CGFloat = 0; var basis: CGFloat?; var part: Share?; var across: Across? }
  struct Key: LayoutValueKey { static let defaultValue = Item() }
  struct Line { var views: [(index: Int, x: CGFloat, width: CGFloat, size: CGSize, baseline: CGFloat)] = []; var y: CGFloat = 0; var width: CGFloat = 0; var height: CGFloat = 0; var baseline: CGFloat = 0 }

  var gap: CGFloat = 0
  /// So far apart are the lines, where there can be more than one.
  var wraps: CGFloat?
  var along: Along = .start
  var across: Across = .stretch

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let lines = lines(subviews, room: proposal.width), widest = lines.map(\.width).max() ?? 0, last = lines.last
    let takesAll = lines.count > 1 || subviews.contains { $0[Key.self].grow > 0 || $0[Key.self].part != nil } || [.between, .around, .evenly].contains(along)
    return CGSize(width: takesAll ? proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? widest : widest, height: last.map { $0.y + $0.height } ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let lines = lines(subviews, room: bounds.width)
    for line in lines {
      // One line is as high as the row.
      let height = lines.count == 1 ? bounds.height : line.height, left = max(0, bounds.width - line.width), count = CGFloat(line.views.count)
      let (first, between): (CGFloat, CGFloat) = switch along {
      case .start: (0, 0)
      case .center: (left / 2, 0)
      case .end: (left, 0)
      case .between: (0, count > 1 ? left / (count - 1) : 0)
      case .around: (left / count / 2, left / count)
      case .evenly: (left / (count + 1), left / (count + 1))
      }
      for (place, view) in line.views.enumerated() {
        let sits = subviews[view.index][Key.self].across ?? across
        let down: CGFloat = switch sits {
        case .start, .stretch: 0
        case .center: (height - view.size.height) / 2
        case .end: height - view.size.height
        case .baseline: line.baseline - view.baseline
        }
        let at = CGPoint(x: bounds.minX + first + view.x + between * CGFloat(place), y: bounds.minY + line.y + down)
        subviews[view.index].place(at: at, proposal: ProposedViewSize(width: view.width, height: sits == .stretch ? height : view.size.height))
      }
    }
  }

  private func lines(_ subviews: Subviews, room: CGFloat?) -> [Line] {
    let room = room ?? .infinity, items = subviews.map { $0[Key.self] }
    let bases = subviews.indices.map { index in items[index].part.flatMap { $0(room) } ?? items[index].basis ?? subviews[index].sizeThatFits(.unspecified).width }
    var rows: [[Int]] = [], used: CGFloat = 0
    for index in subviews.indices {
      if rows.isEmpty || (wraps != nil && used + gap + bases[index] > room + 0.01) { rows.append([index]); used = bases[index] }
      else { rows[rows.count - 1].append(index); used += gap + bases[index] }
    }
    var y: CGFloat = 0
    return rows.map { row in
      var line = Line(), x: CGFloat = 0
      line.y = y
      let widths = shared(row, bases: bases, items: items, room: room - gap * CGFloat(row.count - 1), subviews)
      for (index, width) in zip(row, widths) {
        let size = subviews[index].dimensions(in: ProposedViewSize(width: width, height: nil))
        line.views.append((index, x, width, CGSize(width: size.width, height: size.height), size[VerticalAlignment.firstTextBaseline]))
        x += width + gap
      }
      line.width = x - gap
      let level = line.views.filter { (items[$0.index].across ?? across) == .baseline }
      line.baseline = level.map(\.baseline).max() ?? 0
      line.height = max(line.views.map(\.size.height).max() ?? 0, line.baseline + (level.map { $0.size.height - $0.baseline }.max() ?? 0))
      y += line.height + (wraps ?? 0)
      return line
    }
  }

  /// What is left goes to those that grow, and what is missing is taken from all by how large they are.
  private func shared(_ row: [Int], bases: [CGFloat], items: [Item], room: CGFloat, _ subviews: Subviews) -> [CGFloat] {
    let natural = row.map { bases[$0] }, left = room - natural.reduce(0, +)
    guard room.isFinite, left != 0 else { return natural }
    if left > 0 {
      let shares = row.map { items[$0].grow }, all = shares.reduce(0, +)
      return all == 0 ? natural : zip(natural, shares).map { $0 + left * $1 / max(all, 1) }
    }
    let least = row.map { subviews[$0].sizeThatFits(.zero).width }
    var widths = natural, held = Set<Int>()
    while true {
      let free = widths.indices.filter { !held.contains($0) }, missing = widths.reduce(0, +) - room, all = free.map { natural[$0] }.reduce(0, +)
      guard missing > 0.01, all > 0 else { return widths }
      let next = free.map { widths[$0] - missing * natural[$0] / all }, short = zip(free, next).filter { $1 < min(least[$0], natural[$0]) }
      if short.isEmpty { for (index, width) in zip(free, next) { widths[index] = width }; return widths }
      for (index, _) in short { widths[index] = min(least[index], natural[index]); held.insert(index) }
    }
  }
}

extension View {
  /// Its share of what a \`Flex\` has left. \`from\` is what it has before that, and nil for as much as it holds.
  func grows(_ share: CGFloat = 1, from basis: CGFloat? = 0, across: Across? = nil) -> some View { layoutValue(key: Flex.Key.self, value: .init(grow: share, basis: basis, across: across)) }
  func grows(_ share: CGFloat = 1, part: CGFloat, and more: CGFloat = 0, across: Across? = nil) -> some View { layoutValue(key: Flex.Key.self, value: .init(grow: share, part: Share(part, and: more), across: across)) }
  /// Its part of all the room of a \`Flex\`.
  func takes(_ part: CGFloat, and more: CGFloat = 0, across: Across? = nil) -> some View { layoutValue(key: Flex.Key.self, value: .init(part: Share(part, and: more), across: across)) }
  /// By what it sits in a \`Flex\` where that is not what the others do.
  func sits(_ across: Across) -> some View { layoutValue(key: Flex.Key.self, value: .init(across: across)) }
}

// MARK: - Grids

/// Columns that share their room, with cells that can reach over several of them.
struct Tracks: Layout {
  enum Track { case fixed(CGFloat), part(CGFloat), share(CGFloat), content, auto }
  struct Cell { var column = 0, row = 0, across = 1, down = 1, x = Across.stretch, y = Across.stretch }
  struct Key: LayoutValueKey { static let defaultValue = Cell() }

  var columns: [Track]
  var gapX: CGFloat = 0
  var gapY: CGFloat = 0

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let widths = widths(subviews, room: proposal.width), heights = heights(subviews, widths)
    return CGSize(width: long(widths, gapX), height: long(heights, gapY))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let widths = widths(subviews, room: bounds.width), heights = heights(subviews, widths)
    for view in subviews {
      let cell = view[Key.self], width = span(widths, cell.column, cell.across, gapX), height = span(heights, cell.row, cell.down, gapY)
      let size = view.sizeThatFits(ProposedViewSize(width: width, height: cell.y == .stretch ? height : nil))
      func aside(_ sits: Across, _ room: CGFloat, _ takes: CGFloat) -> CGFloat { switch sits { case .center: (room - takes) / 2; case .end: room - takes; default: 0 } }
      let x = widths[..<min(cell.column, widths.count)].reduce(0) { $0 + $1 + gapX }, y = heights[..<min(cell.row, heights.count)].reduce(0) { $0 + $1 + gapY }
      view.place(at: CGPoint(x: bounds.minX + x + aside(cell.x, width, size.width), y: bounds.minY + y + aside(cell.y, height, size.height)), proposal: ProposedViewSize(width: width, height: cell.y == .stretch ? height : size.height))
    }
  }

  private func long(_ sizes: [CGFloat], _ gap: CGFloat) -> CGFloat { sizes.reduce(0, +) + gap * CGFloat(max(0, sizes.count - 1)) }
  private func span(_ sizes: [CGFloat], _ from: Int, _ many: Int, _ gap: CGFloat) -> CGFloat { long(Array(sizes.dropFirst(from).prefix(many)), gap) }

  private func widths(_ subviews: Subviews, room: CGFloat?) -> [CGFloat] {
    let room = room.flatMap { $0.isFinite ? $0 : nil }
    func natural(_ column: Int) -> CGFloat { subviews.filter { $0[Key.self].column == column && $0[Key.self].across == 1 }.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0 }
    var widths = columns.enumerated().map { index, track -> CGFloat in
      switch track {
      case .fixed(let width): width
      case .part(let share): (room ?? 0) * share
      case .share: room == nil ? natural(index) : 0
      case .content, .auto: natural(index)
      }
    }
    guard let room else { return widths }
    let left = room - long(widths, gapX), shares = columns.map { if case .share(let share) = $0 { share } else { CGFloat(0) } }, all = shares.reduce(0, +)
    if all > 0 { for index in widths.indices { widths[index] += max(0, left) * shares[index] / max(all, 1) } }
    let soft = columns.indices.filter { if case .auto = columns[$0] { true } else { false } }
    if !soft.isEmpty, all == 0 || left < 0 { let whole = soft.map { widths[$0] }.reduce(0, +); for index in soft { widths[index] += left > 0 ? left / CGFloat(soft.count) : whole > 0 ? left * widths[index] / whole : 0 } }
    return widths
  }

  private func heights(_ subviews: Subviews, _ widths: [CGFloat]) -> [CGFloat] {
    var heights = Array(repeating: CGFloat(0), count: subviews.map { $0[Key.self].row + $0[Key.self].down }.max() ?? 0)
    for view in subviews.sorted(by: { $0[Key.self].down < $1[Key.self].down }) {
      let cell = view[Key.self], height = view.sizeThatFits(ProposedViewSize(width: span(widths, cell.column, cell.across, gapX), height: nil)).height
      let missing = height - span(heights, cell.row, cell.down, gapY)
      if missing > 0 { heights[cell.row + cell.down - 1] += missing }
    }
    return heights
  }
}

extension View {
  /// The cell of a \`Tracks\` that it stands in.
  func cell(_ column: Int, _ row: Int, across: Int = 1, down: Int = 1, x: Across = .stretch, y: Across = .stretch) -> some View {
    layoutValue(key: Tracks.Key.self, value: .init(column: column, row: row, across: across, down: down, x: x, y: y))
  }
}

// MARK: - Things that take a part of what holds them, or stand at its edges

/// As wide as what it holds, as far as there is room, and no wider than \`most\`. What it holds can fill that.
struct Fit: Layout {
  var most: CGFloat?
  private func offered(_ proposal: ProposedViewSize, _ view: LayoutSubview) -> ProposedViewSize {
    ProposedViewSize(width: min(view.sizeThatFits(ProposedViewSize(width: nil, height: proposal.height)).width, proposal.width ?? .infinity, most ?? .infinity), height: proposal.height)
  }
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { subviews.first.map { $0.sizeThatFits(offered(proposal, $0)) } ?? .zero }
  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) { subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
}

/// Takes a part of the room that it is offered.
struct Part: Layout {
  var width: Share?, height: Share?
  private func taken(_ proposal: ProposedViewSize) -> ProposedViewSize {
    func of(_ part: Share?, _ side: CGFloat?) -> CGFloat? { part.flatMap { part in side.flatMap { part($0) } } ?? side }
    return ProposedViewSize(width: of(width, proposal.width), height: of(height, proposal.height))
  }
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let room = taken(proposal), size = subviews.first?.sizeThatFits(room) ?? .zero
    return CGSize(width: width == nil ? size.width : room.width ?? size.width, height: height == nil ? size.height : room.height ?? size.height)
  }
  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) { subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
}
extension View {
  func part(width: Share? = nil, height: Share? = nil) -> some View { Part(width: width, height: height) { frame(maxWidth: width == nil ? nil : .infinity, maxHeight: height == nil ? nil : .infinity) } }
}

/// Stands so far from the edges of what it is laid over, in points or in parts of a side. Between two edges it takes all of the room.
struct Pinned: Layout {
  enum Edge { case points(CGFloat), part(CGFloat) }
  var top: Edge?, right: Edge?, bottom: Edge?, left: Edge?
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions(by: .zero) }
  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    func far(_ edge: Edge?, _ side: CGFloat) -> CGFloat? { switch edge { case .points(let points): points; case .part(let part): side * part; case nil: nil } }
    let up = far(top, bounds.height), down = far(bottom, bounds.height), before = far(left, bounds.width), after = far(right, bounds.width)
    for view in subviews {
      let room = CGSize(width: max(0, bounds.width - (before ?? 0) - (after ?? 0)), height: max(0, bounds.height - (up ?? 0) - (down ?? 0)))
      let offered = ProposedViewSize(width: room.width, height: up != nil && down != nil ? room.height : nil), size = view.sizeThatFits(offered)
      let x = before.map { bounds.minX + $0 } ?? after.map { bounds.maxX - $0 - size.width } ?? bounds.minX, y = up.map { bounds.minY + $0 } ?? down.map { bounds.maxY - $0 - size.height } ?? bounds.minY
      view.place(at: CGPoint(x: x, y: y), proposal: offered)
    }
  }
}

// MARK: - Words

/// A font of the design. One font draws its letters larger than another at the same size, and higher in the line. \`scale\`
/// brings them to the size that the design means, and \`middle\` is how far above the baseline their middle stands then.
struct Face {
  var name: String?
  var weight: Font.Weight = .regular
  var scale: CGFloat = 1
  var middle: CGFloat?

  init(_ name: String, scale: CGFloat = 1, middle: CGFloat? = nil) { (self.name, self.scale, self.middle) = (name, scale, middle) }
  private init(weight: Font.Weight) { self.weight = weight }
  static func system(_ weight: Font.Weight) -> Face { Face(weight: weight) }

  func made(_ size: CGFloat) -> CTFont? { name.map { CTFontCreateWithName($0 as CFString, size * scale, nil) } }
  func font(_ size: CGFloat) -> Font { made(size).map { Font($0) } ?? .system(size: size, weight: weight) }
}

enum Lined { case under, through }

/// Sets lines that are each \`line\` high, with their letters where a browser has them.
struct Lines: ViewModifier {
  var face: Face, size: CGFloat, line: CGFloat
  func body(content: Content) -> some View {
    let font = face.made(size), over = (font.map(CTFontGetAscent) ?? size * 0.95).rounded(), under = (font.map(CTFontGetDescent) ?? size * 0.24).rounded()
    // A browser has whole points over and under the baseline, and shares what a line has beside them.
    let above = face.middle.map { ((0.6 + $0) * size).rounded() } ?? over, below = face.middle.map { ((0.6 - $0) * size).rounded() } ?? under
    let baseline = above + ((line - above - below) / 2).rounded(.down)
    if #available(iOS 26, macOS 26, tvOS 26, watchOS 26, visionOS 26, *) {
      // However high such a line is, its baseline is as far down as its letters are large.
      let rows = Rows(line: line, down: baseline - size * face.scale)
      rows { content.lineHeight(.exact(points: line)) }
    } else {
      let more = max(0, line - over - under), rows = Rows(line: line, down: baseline - over, apart: over + under + more, between: more)
      rows { content.lineSpacing(more) }
    }
  }
}
/// Words that take as many times the height of a line as they have lines. The system goes up to the next pixel for each piece of text.
private struct Rows: Layout {
  var line: CGFloat, down: CGFloat, apart: CGFloat? = nil, between: CGFloat = 0
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let size = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
    return CGSize(width: size.width, height: ((size.height + between) / (apart ?? line)).rounded() * line)
  }
  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: CGPoint(x: bounds.minX, y: bounds.minY + down), proposal: ProposedViewSize(width: proposal.width, height: nil))
  }
}

extension Text {
  func set(_ face: Face, _ size: CGFloat, tracking: CGFloat = 0, ink: Color, lined: Lined? = nil, even: Bool = false, italic: Bool = false, line: CGFloat) -> some View {
    run(face, size, tracking: tracking, ink: ink, lined: lined, even: even, italic: italic).set(face, size, line: line)
  }
  func set(_ face: Face, _ size: CGFloat, line: CGFloat) -> some View { modifier(Lines(face: face, size: size, line: line)) }
  /// Some words among others that are set in another way.
  func run(_ face: Face, _ size: CGFloat, tracking: CGFloat = 0, ink: Color, lined: Lined? = nil, even: Bool = false, italic: Bool = false, raised: CGFloat = 0) -> Text {
    let text = font(even ? face.font(size).monospacedDigit() : face.font(size)).tracking(tracking).foregroundStyle(ink).italic(italic).baselineOffset(raised)
    return switch lined { case .under: text.underline(); case .through: text.strikethrough(); case nil: text }
  }
  /// Words that are set in more than one way, one after the other.
  init(of runs: Text...) { self = runs.dropFirst().reduce(runs[0]) { Text("\($0)\($1)") } }
}
extension View {
  func set(_ face: Face, _ size: CGFloat, line: CGFloat, ink: Color) -> some View { font(face.font(size)).foregroundStyle(ink).modifier(Lines(face: face, size: size, line: line)) }
}

// MARK: - Grounds, edges, colours and pictures

extension Image {
  /// A picture that lies in the app as a file. An asset catalog takes neither WebP nor AVIF.
  init(file: String) {
#if canImport(UIKit)
    self.init(uiImage: UIImage(named: file, in: .design, with: nil) ?? UIImage())
#else
    self.init(nsImage: Bundle.design.url(forResource: file, withExtension: nil).flatMap(NSImage.init(contentsOf:)) ?? NSImage())
#endif
  }
}

extension Color {
  /// \`0xRRGGBB\`, as the design writes its colours.
  init(_ hex: UInt32, opacity: Double = 1) { self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, opacity: opacity) }
}

/// A line of dashes along one side.
struct Dashes: View {
  var along: Axis, colour: Color, width: CGFloat
  init(_ along: Axis, _ colour: Color, width: CGFloat) { (self.along, self.colour, self.width) = (along, colour, width) }
  var body: some View {
    Canvas { context, size in
      var line = Path()
      line.move(to: along == .horizontal ? CGPoint(x: 0, y: width / 2) : CGPoint(x: width / 2, y: 0))
      line.addLine(to: along == .horizontal ? CGPoint(x: size.width, y: width / 2) : CGPoint(x: width / 2, y: size.height))
      context.stroke(line, with: .color(colour), style: StrokeStyle(lineWidth: width, dash: [width * 3, width * 3]))
    }
    .frame(width: along == .horizontal ? nil : width, height: along == .horizontal ? width : nil)
  }
}

/// A gradient by its angle, as CSS has it: 0 goes up and 90 to the right. With \`every\` it comes again after so many points.
struct Slope: View {
  var angle: Double, every: CGFloat?, stops: [(Color, CGFloat)]
  init(angle: Double, every: CGFloat? = nil, _ stops: [(Color, CGFloat)]) { (self.angle, self.every, self.stops) = (angle, every, stops) }
  var body: some View {
    Canvas { context, size in
      let turn = angle * .pi / 180, way = CGVector(dx: sin(turn), dy: -cos(turn)), long = abs(size.width * way.dx) + abs(size.height * way.dy)
      let start = CGPoint(x: size.width / 2 - way.dx * long / 2, y: size.height / 2 - way.dy * long / 2), reach = every ?? long
      let end = CGPoint(x: start.x + way.dx * reach, y: start.y + way.dy * reach)
      context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(gradient(stops), startPoint: start, endPoint: end, options: every == nil ? [] : .repeat))
    }
  }
}

/// A gradient that goes out from a point as an ellipse, as far as the corner that is farthest away. \`x\` and \`y\` are from 0 to 1.
struct Glow: View {
  var x: CGFloat, y: CGFloat, stops: [(Color, CGFloat)]
  init(x: CGFloat, y: CGFloat, _ stops: [(Color, CGFloat)]) { (self.x, self.y, self.stops) = (x, y, stops) }
  var body: some View {
    GeometryReader { room in
      let far = CGSize(width: max(x, 1 - x) * room.size.width * 2.squareRoot(), height: max(y, 1 - y) * room.size.height * 2.squareRoot())
      EllipticalGradient(gradient: gradient(stops), center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5)
        .frame(width: far.width * 2, height: far.height * 2)
        .position(x: x * room.size.width, y: y * room.size.height)
    }
    .clipped()
  }
}
private func gradient(_ stops: [(Color, CGFloat)]) -> Gradient { Gradient(stops: stops.map { Gradient.Stop(color: $0, location: $1) }) }
`.replaceAll('\\`', '`')
