// A Swift file that goes with every screen: words, grounds and edges as a design
// has them, and what else SwiftUI has no view for.

export const VIEWS = String.raw`// What the screens of a design show and SwiftUI has no view for.
import CoreText
import SwiftUI

// MARK: - Words

/// A font of the design, by its file. Nothing else in the app can take one of the same name for it. What it holds never changes, so any thread can read it.
struct Face: @unchecked Sendable {
  private var letters: CTFontDescriptor?, others: [CTFontDescriptor] = []
  private var weight: Font.Weight = .regular

  init(file: String) {
    let url = Bundle.design.url(forResource: file, withExtension: nil), all = url.flatMap { CTFontManagerCreateFontDescriptorsFromURL($0 as CFURL) }
    letters = (all as? [CTFontDescriptor])?.first
  }
  private init(weight: Font.Weight) { self.weight = weight }
  static func system(_ weight: Font.Weight) -> Face { Face(weight: weight) }

  /// The other one draws the letters that this one does not have.
  func or(_ other: Face) -> Face {
    var both = self
    both.others += [other.letters].compactMap { $0 } + other.others
    return both
  }

  func made(_ size: CGFloat) -> CTFont? {
    letters.map { CTFontCreateWithFontDescriptor(others.isEmpty ? $0 : CTFontDescriptorCreateCopyWithAttributes($0, [kCTFontCascadeListAttribute: others] as CFDictionary), size, nil) }
  }
  func font(_ size: CGFloat) -> Font { made(size).map { Font($0) } ?? .system(size: size, weight: weight) }
}

extension String {
  /// How much of all there is something has, in hundredths.
  init(share done: Double, of all: Double) { self = "\(Int((Swift.min(Swift.max(done / all, 0), 1) * 100).rounded()))%" }
  /// A whole number without a point.
  init(plain number: Double) { self = Int(exactly: number).map { "\($0)" } ?? "\(number)" }
}

/// A line under words or through them, in their colour or in its own.
enum Lined { case under(Color? = nil), through(Color? = nil) }

/// Sets lines that are each \`line\` high, with their letters where a browser has them.
struct Lines: ViewModifier {
  /// Words that somebody types stand in a field, which can hold one line or \`many\`.
  enum Typed { case one, many }
  var face: Face, size: CGFloat, line: CGFloat, balanced = false, typed: Typed? = nil
  func body(content: Content) -> some View {
    // A browser has whole points over and under the baseline, and shares what a line has beside them.
    let font = face.made(size), over = (font.map(CTFontGetAscent) ?? size * 0.95).rounded(), under = (font.map(CTFontGetDescent) ?? size * 0.24).rounded()
    let baseline = over + ((line - over - under) / 2).rounded(.down)
    if #available(iOS 26, macOS 26, tvOS 26, watchOS 26, visionOS 26, *), typed == nil {
      // However high such a line is, its baseline is as far down as its letters are large. In a field it is not.
      let rows = Rows(line: line, down: baseline - size, balanced: balanced), lines = content.lineHeight(.exact(points: line)), out = size + under - line
      // What letters have below the last line is cut off, unless there is room to draw it.
      if out > 0 { rows { lines.textRenderer(Drawn(below: out)) } } else { rows { lines } }
    } else if line < over + under {
      // No setting there brings lines closer than the font has them, so each is drawn that much higher.
      let own = over + under, rows = Rows(line: line, down: baseline - over, apart: own, balanced: balanced)
      rows { content.textRenderer(Drawn(closer: own - line)) }
    } else {
      // A field has its letters where its system wants them, and says where that is. iOS 18 moves the one line of a field by what it keeps between lines.
      let more = line - over - under, rows = Rows(line: line, down: baseline - over, baseline: typed == nil ? nil : baseline, between: more, balanced: balanced)
      rows { content.lineSpacing(typed == .one ? 0 : more) }
    }
  }
}
/// Lines that are drawn closer to each other than they stand, or with room for letters \`below\` the last of them.
private struct Drawn: TextRenderer {
  var closer: CGFloat = 0, below: CGFloat = 0
  var displayPadding: EdgeInsets { EdgeInsets(top: 0, leading: 0, bottom: below, trailing: 0) }
  func draw(layout: Text.Layout, in context: inout GraphicsContext) {
    for line in layout { context.draw(line); context.translateBy(x: 0, y: -closer) }
  }
}
/// Words that take as many times the height of a line as they have lines. The system goes up to the next pixel for each piece of text.
private struct Rows: Layout {
  var line: CGFloat, down: CGFloat, baseline: CGFloat? = nil, apart: CGFloat? = nil, between: CGFloat = 0, balanced = false
  /// The room for the words in each room that was asked about.
  func makeCache(subviews: Subviews) -> [CGFloat: CGFloat] { [:] }
  /// Lines are about as long as each other in the least room that needs no more of them.
  private func room(_ words: LayoutSubview, in given: CGFloat?, _ cache: inout [CGFloat: CGFloat]) -> ProposedViewSize {
    guard balanced, let given, given.isFinite else { return ProposedViewSize(width: given, height: nil) }
    func high(_ width: CGFloat) -> CGFloat { words.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
    if cache[given] == nil {
      let own = high(given)
      var less: CGFloat = 0, least = given
      while least - less > 0.5 { let half = (less + least) / 2; if high(half) > own { less = half } else { least = half } }
      cache[given] = least
    }
    return ProposedViewSize(width: cache[given], height: nil)
  }
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGFloat: CGFloat]) -> CGSize {
    guard let words = subviews.first else { return .zero }
    let size = words.sizeThatFits(room(words, in: proposal.width, &cache))
    return CGSize(width: size.width, height: ((size.height + between) / (apart ?? line)).rounded() * line)
  }
  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGFloat: CGFloat]) {
    guard let words = subviews.first else { return }
    let room = room(words, in: proposal.width, &cache), own = words.dimensions(in: room)[.firstTextBaseline]
    // A field for many lines says next to nothing while nobody wrote in it. Its first line begins at its top.
    let y = baseline.flatMap { own > 1 ? $0 - own : nil } ?? down
    words.place(at: CGPoint(x: bounds.minX, y: bounds.minY + y), proposal: room)
  }
}

extension Text {
  func set(_ face: Face, _ size: CGFloat, tracking: CGFloat = 0, ink: Color, lined: Lined? = nil, even: Bool = false, italic: Bool = false, line: CGFloat, balanced: Bool = false) -> some View {
    run(face, size, tracking: tracking, ink: ink, lined: lined, even: even, italic: italic).set(face, size, line: line, balanced: balanced)
  }
  func set(_ face: Face, _ size: CGFloat, line: CGFloat, balanced: Bool = false) -> some View { modifier(Lines(face: face, size: size, line: line, balanced: balanced)) }
  /// Some words among others that are set in another way.
  func run(_ face: Face, _ size: CGFloat, tracking: CGFloat = 0, ink: Color, lined: Lined? = nil, even: Bool = false, italic: Bool = false, raised: CGFloat = 0) -> Text {
    let text = font(even ? face.font(size).monospacedDigit() : face.font(size)).tracking(tracking).foregroundStyle(ink).italic(italic).baselineOffset(raised)
    return switch lined { case .under(let ink): text.underline(color: ink); case .through(let ink): text.strikethrough(color: ink); case nil: text }
  }
  /// Words with a colour behind them.
  init(_ words: String, on ground: Color) {
    var all = AttributedString(words)
    all.backgroundColor = ground
    self.init(all)
  }
  /// Words that lead to that address of the page. \`onLink\` says what a press on them does. Among words with a link of its own, SwiftUI sets lines closer than it is told to.
  init(_ words: String, to address: String, on ground: Color? = nil) {
    self = (ground.map { Text(words, on: $0) } ?? Text(verbatim: words)).customAttribute(Leads(to: address, words: words))
  }
  /// Words that are set in more than one way, one after the other.
  init(of runs: Text...) { self = runs.dropFirst().reduce(runs[0]) { Text("\($0)\($1)") } }
}
extension View {
  func set(_ face: Face, _ size: CGFloat, line: CGFloat, ink: Color, typed: Lines.Typed) -> some View { font(face.font(size)).foregroundStyle(ink).modifier(Lines(face: face, size: size, line: line, typed: typed)) }
  /// Words in a field that nobody wrote in yet. iOS 26 draws a prompt in the font of the system, whatever font that is given.
  func hint(_ words: some View, shows: Bool, many: Bool = false) -> some View {
    overlay(alignment: .topLeading) {
      if shows { words.lineLimit(many ? nil : 1).fixedSize(horizontal: false, vertical: true).allowsHitTesting(false).accessibilityHidden(true) }
    }
  }
  /// What a press on a link among these words does, with the address that it has on the page.
  func onLink(_ act: @escaping (_ to: String) -> Void) -> some View {
    overlayPreferenceValue(Text.LayoutKey.self) { texts in Links(texts: texts, act: act) }
  }
  /// Whoever touches the box around a field writes in it. \`edge\` is how far that box goes on below the line.
  func focusesOnTap(edge: CGFloat = 0) -> some View { modifier(FocusesOnTap(edge: edge)) }
}
/// Where words lead.
private struct Leads: TextAttribute, Equatable { var to: String, words: String }
/// A place to press over every link among words. One that goes on in the next line has another there, which a screen reader leaves out.
private struct Links: View {
  struct Place { var lead: Leads, at: CGRect, goesOn: Bool }
  var texts: Text.LayoutKey.Value, act: (_ to: String) -> Void
  var body: some View {
    GeometryReader { room in
      ForEach(Array(places(in: room).enumerated()), id: \.offset) { _, place in
        Button { act(place.lead.to) } label: { Color.clear.contentShape(Rectangle()) }
          .buttonStyle(.plain)
          .accessibilityLabel(Text(verbatim: place.lead.words)).accessibilityRemoveTraits(.isButton).accessibilityAddTraits(.isLink)
          .accessibilityHidden(place.goesOn)
          .frame(width: place.at.width, height: place.at.height).offset(x: place.at.minX, y: place.at.minY)
      }
    }
  }
  /// Every line has the same share of the height, wherever its letters are in it.
  private func places(in room: GeometryProxy) -> [Place] {
    var all: [Place] = [], last: Leads?
    for text in texts {
      let left = room[text.origin].x, high = room.size.height / CGFloat(max(text.layout.count, 1))
      for (row, line) in text.layout.enumerated() {
        for (i, run) in line.enumerated() {
          let lead = run[Leads.self], its = run.typographicBounds.rect
          if let lead {
            let at = CGRect(x: left + its.minX, y: high * CGFloat(row), width: its.width, height: high)
            // What is set in two fonts is two runs of one link.
            if lead == last, i > 0 { all[all.count - 1].at = all[all.count - 1].at.union(at) } else { all.append(Place(lead: lead, at: at, goesOn: lead == last)) }
          }
          last = lead
        }
      }
    }
    return all
  }
}
struct FocusesOnTap: ViewModifier {
  var edge: CGFloat
  @FocusState private var isFocused: Bool
  func body(content: Content) -> some View { content.focused($isFocused).contentShape(Rectangle()).onTapGesture { isFocused = true }.focusedValue(\.fieldEdge, edge) }
}
extension FocusedValues {
  /// Of the field that somebody writes in. The page keeps so much room free above the keyboard.
  @Entry var fieldEdge: CGFloat?
}

// MARK: - What somebody presses and ticks

/// A button as the design has it. The plain one of the system makes what is off paler than that.
struct AsDrawn: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// A list that opens where somebody touches it. \`label\` is how it looks while it is closed, with what is chosen.
struct Choice<Label: View>: View {
  @Binding private var chosen: String
  private let offers: [String], label: Label
  init(_ chosen: Binding<String>, among offers: [String], @ViewBuilder label: () -> Label) {
    _chosen = chosen
    (self.offers, self.label) = (offers, label())
  }
  var body: some View {
    Menu {
      Picker(selection: $chosen) { ForEach(offers.indices, id: \.self) { Text(verbatim: offers[$0]).tag(offers[$0]) } } label: { EmptyView() }.pickerStyle(.inline)
    } label: { label.contentShape(Rectangle()) }
    .menuOrder(.fixed)
    .menuStyle(.button)
    .buttonStyle(AsDrawn())
  }
}

/// A box to tick as a browser draws it, or a round one of several. One that is off is grey, and shows what is behind it.
struct Tick: ToggleStyle {
  var isRound = false, side: CGFloat = 13, tint = Color(red: 0, green: 117 / 255, blue: 1)
  @Environment(\.isEnabled) private var isEnabled
  func makeBody(configuration: Configuration) -> some View {
    let isOn = configuration.isOn, grey = Color(white: 118 / 255).opacity(isEnabled ? 1 : 0.3), ink = isOn && isEnabled ? tint : grey
    Canvas { context, _ in
      func room(_ inset: CGFloat) -> CGRect { CGRect(x: inset, y: inset, width: side - 2 * inset, height: side - 2 * inset) }
      func box(_ inset: CGFloat) -> Path { isRound ? Path(ellipseIn: room(inset)) : Path(roundedRect: room(inset), cornerRadius: 2) }
      context.fill(box(0.2), with: .color(isEnabled ? .white : Color(white: 245 / 255).opacity(0.68)))
      if isOn && !isRound {
        context.fill(box(0), with: .color(ink))
        let hook = Path { $0.addLines([CGPoint(x: 0.2 * side, y: 0.5 * side), CGPoint(x: 0.4 * side, y: 0.7 * side), CGPoint(x: 0.8 * side, y: 0.2 * side)]) }
        context.stroke(hook, with: .color(.white.opacity(isEnabled ? 1 : 0.6)), lineWidth: 0.16 * side)
      } else {
        context.stroke(box(0.5), with: .color(ink), lineWidth: 1)
        if isOn { context.fill(box(0.2 * side), with: .color(ink)) }
      }
    }
    .frame(width: side, height: side)
    // A finger needs more room than it takes.
    .contentShape(Rectangle().inset(by: (side - 44) / 2))
    .onTapGesture { configuration.isOn = isRound || !isOn }
    .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
  }
}

extension Binding<String> {
  /// Whether it is this one. It becomes this one when that goes on.
  func equals(_ name: String) -> Binding<Bool> { Binding<Bool>(get: { wrappedValue == name }, set: { if $0 { wrappedValue = name } }) }
}

// MARK: - What opens and closes

/// A title that shows what lies below it, and hides that again.
struct Folds<Title: View, Rest: View>: View {
  @State private var isOpen: Bool
  private let spacing: CGFloat, title: Title, rest: Rest
  init(isOpen: Bool = false, spacing: CGFloat = 0, @ViewBuilder _ title: () -> Title, @ViewBuilder rest: () -> Rest) {
    _isOpen = State(initialValue: isOpen)
    (self.spacing, self.title, self.rest) = (spacing, title(), rest())
  }
  var body: some View {
    VStack(alignment: .leading, spacing: spacing) {
      Button { isOpen.toggle() } label: { title.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }.buttonStyle(.plain)
      if isOpen { rest }
    }
  }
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

/// The edges of a box with round corners that are not all alike. Where two colours meet, a line from the outer corner through the inner one divides them, as in a browser.
struct Edges: View {
  private let lines: [(Color, CGFloat)?], corners: RectangleCornerRadii
  init(top: (Color, CGFloat)? = nil, trailing: (Color, CGFloat)? = nil, bottom: (Color, CGFloat)? = nil, leading: (Color, CGFloat)? = nil, corners: RectangleCornerRadii) {
    (self.lines, self.corners) = ([top, trailing, bottom, leading], corners)
  }
  var body: some View {
    Canvas { context, size in
      let widths = lines.map { $0?.1 ?? 0 }, (top, trailing, bottom, leading) = (widths[0], widths[1], widths[2], widths[3])
      let ways = [CGSize(width: leading, height: top), CGSize(width: trailing, height: top), CGSize(width: trailing, height: bottom), CGSize(width: leading, height: bottom)]
      // Corners that have no room beside each other get smaller together.
      let radii = [corners.topLeading, corners.topTrailing, corners.bottomTrailing, corners.bottomLeading]
      let fits = min(1, size.width / max(radii[0] + radii[1], radii[2] + radii[3], 1), size.height / max(radii[1] + radii[2], radii[3] + radii[0], 1))
      let outer = radii.map { CGSize(width: $0 * fits, height: $0 * fits) }
      let inner = zip(outer, ways).map { CGSize(width: max(0, $0.width - $1.width), height: max(0, $0.height - $1.height)) }
      var ring = box(CGRect(origin: .zero, size: size), outer)
      ring.addPath(box(CGRect(x: leading, y: top, width: max(0, size.width - leading - trailing), height: max(0, size.height - top - bottom)), inner))
      func point(_ corner: Int, _ along: CGFloat) -> CGPoint {
        let isRight = corner == 1 || corner == 2, isLow = corner > 1, x = ways[corner].width * along, y = ways[corner].height * along
        return CGPoint(x: isRight ? size.width - x : x, y: isLow ? size.height - y : y)
      }
      for colour in Set(lines.compactMap { $0?.0 }) {
        var part = context, its = Path()
        for side in 0..<4 where lines[side]?.0 == colour && widths[side] > 0 {
          let next = (side + 1) % 4, isLevel = side % 2 == 0
          let most = (isLevel ? size.width : size.height) / max(widths[(side + 3) % 4] + widths[next], 0.01)
          // It goes as far in as the curve of its corner does.
          func far(_ corner: Int) -> CGFloat { min(most, max(1, (isLevel ? outer[corner].height : outer[corner].width) / widths[side])) }
          its.addLines([point(side, -1), point(side, far(side)), point(next, far(next)), point(next, -1)])
          its.closeSubpath()
        }
        part.clip(to: its)
        part.fill(ring, with: .color(colour), style: FillStyle(eoFill: true))
      }
    }
    .allowsHitTesting(false)
  }
  /// A box whose corners can be wider than they are high, from the top leading one on.
  private func box(_ box: CGRect, _ corners: [CGSize]) -> Path {
    let turns: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(box.minX, box.minY, 1, 1), (box.maxX, box.minY, -1, 1), (box.maxX, box.maxY, -1, -1), (box.minX, box.maxY, 1, -1)]
    // What is left between the corner and the handle of a curve that is a quarter of an ellipse.
    let left: CGFloat = 0.4477
    var path = Path()
    for (i, (x, y, right, down)) in turns.enumerated() {
      let across = corners[i].width * right, high = corners[i].height * down
      let beside = CGPoint(x: x + across, y: y), below = CGPoint(x: x, y: y + high), isDown = i % 2 == 1
      let nearBeside = CGPoint(x: x + across * left, y: y), nearBelow = CGPoint(x: x, y: y + high * left)
      if i == 0 { path.move(to: below) } else { path.addLine(to: isDown ? beside : below) }
      path.addCurve(to: isDown ? below : beside, control1: isDown ? nearBeside : nearBelow, control2: isDown ? nearBelow : nearBeside)
    }
    path.closeSubpath()
    return path
  }
}
extension RectangleCornerRadii {
  static func all(_ radius: CGFloat) -> Self { Self(topLeading: radius, bottomLeading: radius, bottomTrailing: radius, topTrailing: radius) }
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

/// A gradient that goes out from a point as far as the corner that is farthest away, as an ellipse or as a circle. \`x\` and \`y\` are from 0 to 1.
struct Glow: View {
  var x: CGFloat, y: CGFloat, circle: Bool, stops: [(Color, CGFloat)]
  init(x: CGFloat, y: CGFloat, circle: Bool = false, _ stops: [(Color, CGFloat)]) { (self.x, self.y, self.circle, self.stops) = (x, y, circle, stops) }
  var body: some View {
    GeometryReader { room in
      let across = max(x, 1 - x) * room.size.width, down = max(y, 1 - y) * room.size.height, corner = (across * across + down * down).squareRoot()
      let far = circle ? CGSize(width: corner, height: corner) : CGSize(width: across * 2.squareRoot(), height: down * 2.squareRoot())
      EllipticalGradient(gradient: gradient(stops), center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5)
        .frame(width: far.width * 2, height: far.height * 2)
        .position(x: x * room.size.width, y: y * room.size.height)
    }
    .clipped()
  }
}

/// The same piece again to the side and below, so large each time. One of them begins at \`x\` and \`y\`.
struct Tiles<Piece: View>: View {
  private let width: Far, height: Far, x: CGFloat, y: CGFloat, across: Bool, down: Bool, piece: Piece
  init(width: Far, height: Far, x: CGFloat = 0, y: CGFloat = 0, across: Bool = true, down: Bool = true, @ViewBuilder piece: () -> Piece) {
    (self.width, self.height, self.x, self.y, self.across, self.down, self.piece) = (width, height, x, y, across, down, piece())
  }
  var body: some View {
    GeometryReader { room in
      let size = CGSize(width: width(room.size.width), height: height(room.size.height))
      Canvas { context, all in
        guard let one = context.resolveSymbol(id: 0), size.width > 0, size.height > 0 else { return }
        for left in begins(x, size.width, all.width, across) { for top in begins(y, size.height, all.height, down) { context.draw(one, in: CGRect(origin: CGPoint(x: left, y: top), size: size)) } }
      } symbols: { piece.frame(width: size.width, height: size.height).tag(0) }
    }
    .clipped()
  }
  private func begins(_ first: CGFloat, _ every: CGFloat, _ room: CGFloat, _ goes: Bool) -> [CGFloat] { goes ? Array(stride(from: first - (first / every).rounded(.up) * every, to: room, by: every)) : [first] }
}
private func gradient(_ stops: [(Color, CGFloat)]) -> Gradient { Gradient(stops: stops.map { Gradient.Stop(color: $0, location: $1) }) }
`.replaceAll('\\`', '`')
