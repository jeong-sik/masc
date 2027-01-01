// A Swift file that goes with every screen: the layouts that SwiftUI has not.
// Rows and columns are written as HStack and VStack wherever these do the same.

export const LAYOUTS = String.raw`// How the screens of a design are laid out where SwiftUI has no layout for it.
import SwiftUI

/// So far, in points or as a part of a side and so many points more.
enum Far {
  case points(CGFloat), part(CGFloat, and: CGFloat = 0)
  func callAsFunction(_ side: CGFloat) -> CGFloat { switch self { case .points(let points): points; case .part(let part, let and): side * part + and } }
}

/// A part of a side, from 0 to 1, and so many points more or less than that.
struct Share: ExpressibleByFloatLiteral, ExpressibleByIntegerLiteral {
  var of: CGFloat, and: CGFloat
  init(_ of: CGFloat, and: CGFloat = 0) { (self.of, self.and) = (of, and) }
  init(floatLiteral value: Double) { self.init(value) }
  init(integerLiteral value: Int) { self.init(CGFloat(value)) }
  /// How much of all there is something has, and no more than that.
  init(_ done: Double, of all: Double) { self.init(min(max(done / all, 0), 1)) }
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
  enum Track { case fixed(CGFloat), part(CGFloat), share(CGFloat, least: CGFloat = 0), content, auto, least(CGFloat) }
  struct Cell { var column = 0, row = 0, across = 1, down = 1, x = Across.stretch, y = Across.stretch }
  struct Key: LayoutValueKey { static let defaultValue = Cell() }

  var columns: [Track]
  /// Without them each row is as high as what stands in it.
  var rows: [Track] = []
  /// Whether the rows take all of the height that they are offered, and how much they take at least. What is left goes to those that share it,
  /// or else to all that are not fixed.
  var fills = false
  var least: CGFloat = 0
  var gapX: CGFloat = 0
  var gapY: CGFloat = 0

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let widths = widths(subviews, room: proposal.width), heights = heights(subviews, widths, room: proposal.height)
    return CGSize(width: long(widths, gapX), height: long(heights, gapY))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let widths = widths(subviews, room: bounds.width), heights = heights(subviews, widths, room: bounds.height)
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
      case .content, .auto, .least: natural(index)
      }
    }
    guard let room else { return widths }
    let left = room - long(widths, gapX), shares = shares(columns), all = shares.reduce(0, +)
    if all > 0 { for index in widths.indices { widths[index] += max(0, left) * shares[index] / max(all, 1) } }
    let soft = columns.indices.filter { if case .auto = columns[$0] { true } else { false } }
    if !soft.isEmpty, all == 0 || left < 0 { let whole = soft.map { widths[$0] }.reduce(0, +); for index in soft { widths[index] += left > 0 ? left / CGFloat(soft.count) : whole > 0 ? left * widths[index] / whole : 0 } }
    return widths
  }

  private func shares(_ tracks: [Track]) -> [CGFloat] { tracks.map { if case .share(let share, _) = $0 { share } else { 0 } } }

  private func heights(_ subviews: Subviews, _ widths: [CGFloat], room: CGFloat?) -> [CGFloat] {
    let many = subviews.map { $0[Key.self].row + $0[Key.self].down }.max() ?? 0, tracks = rows + Array(repeating: .content, count: max(0, many - rows.count))
    var heights = tracks.map { track -> CGFloat in
      switch track {
      case .fixed(let height): height
      case .share(_, let least), .least(let least): least
      default: 0
      }
    }
    for view in subviews.sorted(by: { $0[Key.self].down < $1[Key.self].down }) {
      let cell = view[Key.self]
      guard let last = (cell.row..<cell.row + cell.down).last(where: { if case .fixed = tracks[$0] { false } else { true } }) else { continue }
      let height = view.sizeThatFits(ProposedViewSize(width: span(widths, cell.column, cell.across, gapX), height: nil)).height
      heights[last] += max(0, height - span(heights, cell.row, cell.down, gapY))
    }
    let shares = shares(tracks), sharing = tracks.indices.filter { shares[$0] > 0 }, one = sharing.map { heights[$0] / shares[$0] }.max() ?? 0
    var even = heights
    for row in sharing { even[row] = one * shares[row] }
    // Rows that share are as high for their shares as the one that needs most, unless the grid says how high all of them are.
    let offered = fills ? room.flatMap { $0.isFinite ? $0 : nil } : nil, whole = max(offered ?? long(even, gapY), least)
    if sharing.isEmpty {
      let soft = tracks.indices.filter { if case .fixed = tracks[$0] { false } else { true } }, left = whole - long(heights, gapY)
      if left > 0 { for row in soft { heights[row] += left / CGFloat(soft.count) } }
      return heights
    }
    if offered == nil, whole <= long(even, gapY) { return even }
    // One that needs more than its part takes that, and the others share the rest.
    var open = sharing
    while !open.isEmpty {
      let taken = tracks.indices.filter { !open.contains($0) }.reduce(gapY * CGFloat(tracks.count - 1)) { $0 + heights[$1] }
      let part = max(0, whole - taken) / max(1, open.reduce(0) { $0 + shares[$1] }), large = open.filter { heights[$0] > part * shares[$0] }
      if large.isEmpty { for row in open { heights[row] = part * shares[row] }; break }
      open.removeAll(where: large.contains)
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

/// As wide as what it holds, as far as there is room, no wider than \`most\` and no narrower than \`least\`. What it holds can fill that. One that \`fills\` takes all of the room.
struct Fit: Layout {
  var least: CGFloat?, most: CGFloat?, fills = false
  private func offered(_ proposal: ProposedViewSize, _ view: LayoutSubview) -> ProposedViewSize {
    let own = fills ? proposal.width : nil
    return ProposedViewSize(width: max(least ?? 0, min(own ?? view.sizeThatFits(ProposedViewSize(width: nil, height: proposal.height)).width, proposal.width ?? .infinity, most ?? .infinity)), height: proposal.height)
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

/// Stands so far from the edges of what it is laid over, in points or in parts of a side. Between two edges it takes all of the room,
/// or the part of the whole side that it is told.
struct Pinned: Layout {
  var top: Far?, right: Far?, bottom: Far?, left: Far?, width: Share?, height: Share?
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions(by: .zero) }
  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let up = top?(bounds.height), down = bottom?(bounds.height), before = left?(bounds.width), after = right?(bounds.width)
    for view in subviews {
      let room = CGSize(width: max(0, bounds.width - (before ?? 0) - (after ?? 0)), height: max(0, bounds.height - (up ?? 0) - (down ?? 0)))
      let offered = ProposedViewSize(width: width.flatMap { $0(bounds.width) } ?? room.width, height: height.flatMap { $0(bounds.height) } ?? (up != nil && down != nil ? room.height : nil)), size = view.sizeThatFits(offered)
      let x = before.map { bounds.minX + $0 } ?? after.map { bounds.maxX - $0 - size.width } ?? bounds.minX, y = up.map { bounds.minY + $0 } ?? down.map { bounds.maxY - $0 - size.height } ?? bounds.minY
      view.place(at: CGPoint(x: x, y: y), proposal: offered)
    }
  }
}
`.replaceAll('\\`', '`')
