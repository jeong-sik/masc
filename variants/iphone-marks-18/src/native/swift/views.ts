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
  /// How far its letters go over the line that they stand on, and under it. A browser has whole points of both.
  func reach(_ size: CGFloat) -> (over: CGFloat, under: CGFloat) {
    let font = made(size)
    return ((font.map(CTFontGetAscent) ?? size * 0.95).rounded(), (font.map(CTFontGetDescent) ?? size * 0.24).rounded())
  }
}

extension String {
  /// How much of all there is something has, in hundredths.
  init(share done: Double, of all: Double) { self = "\(Int((Swift.min(Swift.max(done / all, 0), 1) * 100).rounded()))%" }
  /// A whole number without a point.
  init(plain number: Double) { self = Int(exactly: number).map { "\($0)" } ?? "\(number)" }
}

/// A line under words or through them, in their colour or in its own.
enum Lined { case under(Color? = nil), through(Color? = nil) }

/// Sets lines that are each \`line\` high, with their letters where a browser has them. Some of the words are \`marked\` with a colour behind them.
struct Lines: ViewModifier {
  /// Words that somebody types stand in a field, which can hold one line or \`many\`.
  enum Typed { case one, many }
  var face: Face, size: CGFloat, line: CGFloat, balanced = false, marked = false, typed: Typed? = nil
  func body(content: Content) -> some View {
    // A browser shares what a line has beside its letters.
    let (over, under) = face.reach(size), baseline = over + ((line - over - under) / 2).rounded(.down)
    if #available(iOS 26, macOS 26, tvOS 26, watchOS 26, visionOS 26, *), typed == nil {
      // However high such a line is, its baseline is as far down as its letters are large. In a field it is not.
      let rows = Rows(line: line, down: baseline - size, balanced: balanced), lines = content.lineHeight(.exact(points: line)), out = size + under - line
      // What letters have below the last line is cut off, unless there is room to draw it. A colour behind the first line goes on above it.
      if marked || out > 0 { rows { lines.textRenderer(Drawn(above: marked ? max(over - size, 0) : 0, below: max(out, 0))) } } else { rows { lines } }
    } else if line < over + under {
      // No setting there brings lines closer than the font has them, so each is drawn that much higher.
      let own = over + under, rows = Rows(line: line, down: baseline - over, apart: own, balanced: balanced)
      rows { content.textRenderer(Drawn(closer: own - line)) }
    } else {
      // A field has its letters where its system wants them, and says where that is. iOS 18 moves the one line of a field by what it keeps between lines.
      let more = line - over - under, rows = Rows(line: line, down: baseline - over, baseline: typed == nil ? nil : baseline, between: more, balanced: balanced)
      if marked { rows { content.lineSpacing(more).textRenderer(Drawn()) } } else { rows { content.lineSpacing(typed == .one ? 0 : more) } }
    }
  }
}
/// A colour behind some words of a line, as high as their letters.
private struct Mark: TextAttribute { var ink: Color, over: CGFloat, under: CGFloat }
/// Lines with the colours behind their words. They can be drawn closer to each other than they stand, and with room \`above\` the first of them and \`below\` the last.
private struct Drawn: TextRenderer {
  var closer: CGFloat = 0, above: CGFloat = 0, below: CGFloat = 0
  var displayPadding: EdgeInsets { EdgeInsets(top: above, leading: 0, bottom: below, trailing: 0) }
  func draw(layout: Text.Layout, in context: inout GraphicsContext) {
    for line in layout {
      for (ink, room) in marks(in: line) { context.fill(Path(room), with: .color(ink)) }
      context.draw(line)
      context.translateBy(x: 0, y: -closer)
    }
  }
  /// Letters of another font are a piece of their own. Those that go on in the same colour are drawn as one, so that no line shows between them.
  private func marks(in line: Text.Layout.Line) -> [(ink: Color, room: CGRect)] {
    line.reduce(into: []) { all, piece in
      guard let mark = piece[Mark.self] else { return }
      let at = piece.typographicBounds, room = CGRect(x: at.origin.x, y: at.origin.y - mark.over, width: at.width, height: mark.over + mark.under)
      if let last = all.last, last.ink == mark.ink, abs(last.room.maxX - room.minX) < 0.5 { all[all.count - 1].room = last.room.union(room) } else { all.append((mark.ink, room)) }
    }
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
  func set(_ face: Face, _ size: CGFloat, line: CGFloat, balanced: Bool = false, marked: Bool = false) -> some View { modifier(Lines(face: face, size: size, line: line, balanced: balanced, marked: marked)) }
  /// Some words among others that are set in another way. A \`mark\` is a colour behind them.
  func run(_ face: Face, _ size: CGFloat, tracking: CGFloat = 0, ink: Color, lined: Lined? = nil, even: Bool = false, italic: Bool = false, raised: CGFloat = 0, mark: Color? = nil) -> Text {
    let text = font(even ? face.font(size).monospacedDigit() : face.font(size)).tracking(tracking).foregroundStyle(ink).italic(italic).baselineOffset(raised)
    let words = switch lined { case .under(let ink): text.underline(color: ink); case .through(let ink): text.strikethrough(color: ink); case nil: text }
    guard let mark else { return words }
    let (over, under) = face.reach(size)
    return words.customAttribute(Mark(ink: mark, over: over, under: under))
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
  /// Whoever touches the box around a field writes in it. \`edge\` is how far that box goes on below the line.
  func focusesOnTap(edge: CGFloat = 0) -> some View { modifier(FocusesOnTap(edge: edge)) }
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
