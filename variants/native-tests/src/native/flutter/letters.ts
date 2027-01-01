// The Dart that sets the words of a design as a browser does. It goes with
// every screen, beside design_views.dart.
import { type Dart, made, quoted, written } from './code.ts'

/** `ko`, `zh-Hant` or `en-US`, as Flutter has them. */
function localeOf(lang: string): Dart | undefined {
  const [language = '', ...more] = lang.split('-'), script = more.find(one => /^[A-Za-z]{4}$/.test(one)), country = more.find(one => /^(?:[A-Za-z]{2}|\d{3})$/.test(one))
  if (!/^[A-Za-z]{2,3}$/.test(language)) return undefined
  if (script) return made('Locale.fromSubtags', { languageCode: quoted(language.toLowerCase()), scriptCode: quoted(script[0]!.toUpperCase() + script.slice(1).toLowerCase()), countryCode: country !== undefined && quoted(country.toUpperCase()) })
  return made('Locale', {}, [quoted(language.toLowerCase()), ...(country ? [quoted(country.toUpperCase())] : [])])
}
function languageOf(lang: string): string {
  const locale = localeOf(lang)
  return locale === undefined ? 'const Locale? _language = null;' : written(locale, { before: 'const _language = ', after: ';', isConst: true }).join('\n')
}
/** `lang` is the language of the page, by which a phone chooses among the letters of a font. */
export const lettersFor = (pack: string, lang: string): string => `// The words of the design, set as a browser sets them. This file goes with every screen of it.
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import 'design_views.dart';

/// The language of the design.
${languageOf(lang)}

/// The package that the fonts of the design are in.
const _package = ${quoted(pack)};

/// One font of the design, or that of the phone where it has no file. [above] and [below] are how far its lines reach
/// from the feet of letters of one px, and [others] are asked for the letters that it does not have.
class Face {
  const Face(
    this.family, {
    this.weight = 400,
    this.above = 0,
    this.below = 0,
    this.others = const [],
  });

  final String? family;
  final int weight;
  final double above;
  final double below;
  final List<String> others;

  /// How much higher a browser draws letters of this size in a line of that height. Both draw them at a whole px.
  /// Flutter takes the one that is next, for a line that is [whole] px high, and a browser has whole px above and below
  /// them before it shares out the rest.
  double lift(double size, double line, double whole) {
    if (family == null) return 0;
    final up = (above * size).roundToDouble();
    final down = (below * size).roundToDouble();
    final here = ((whole + (above - below) * size) / 2).roundToDouble();
    return here - up - ((line - up - down) / 2).floorToDouble();
  }
}

/// A number that a text shows, without a point where it needs none.
String plain(double number) =>
    number == number.truncateToDouble() ? number.toStringAsFixed(0) : '$number';

/// How letters look. Those of a line stand in the middle of its height.
TextStyle lettering(
  Face face,
  double size,
  double line,
  Color ink, {
  double tracking = 0,
  TextDecoration lined = TextDecoration.none,
  Color? linedInk,
  bool even = false,
  bool italic = false,
}) {
  final family = face.family;
  return TextStyle(
    inherit: false,
    color: ink,
    fontFamily: family,
    fontFamilyFallback: face.others.isEmpty ? null : face.others,
    package: family == null ? null : _package,
    // Each file of the design has one weight and looks like that by itself.
    fontWeight: family == null ? FontWeight(face.weight) : null,
    fontStyle: italic ? FontStyle.italic : FontStyle.normal,
    fontSize: size,
    letterSpacing: tracking,
    textBaseline: TextBaseline.alphabetic,
    height: line / size,
    leadingDistribution: TextLeadingDistribution.even,
    locale: _language,
    fontFeatures: even ? const [FontFeature.tabularFigures()] : null,
    decoration: lined,
    decorationColor: linedInk,
  );
}

/// Some words among others, with what is different about them.
class Run {
  const Run(
    this.text, {
    this.face,
    this.size,
    this.ink,
    this.tracking,
    this.lined,
    this.linedInk,
    this.even,
    this.italic,
    this.ground,
    this.raised = 0,
    this.onTap,
  });

  final String text;
  final Face? face;
  final double? size;
  final Color? ink;
  final double? tracking;
  final TextDecoration? lined;
  final Color? linedInk;
  final bool? even;
  final bool? italic;

  /// The colour behind them.
  final Color? ground;

  /// How far they stand above the line of the others.
  final double raised;

  /// What a press on them does. They are a link then.
  final VoidCallback? onTap;
}

/// Hears a press on each link among some words. Flutter leaves it to whoever makes what hears one to let go of it again.
class _Links extends StatefulWidget {
  const _Links(this.runs, {required this.builder});

  final List<Run> runs;
  final Widget Function(BuildContext context, Map<int, GestureRecognizer> taps)
  builder;

  @override
  State<_Links> createState() => _LinksState();
}

class _LinksState extends State<_Links> {
  final _taps = <int, TapGestureRecognizer>{};

  @override
  void dispose() {
    for (final tap in _taps.values) {
      tap.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, {
    for (final (i, run) in widget.runs.indexed)
      if (run.onTap != null)
        i: _taps[i] ??= TapGestureRecognizer()
          ..onTap = () => widget.runs[i].onTap?.call(),
  });
}

const _wholes =
    r'\\p{Script=Hangul}\\p{Script=Han}\\p{Script=Hiragana}\\p{Script=Katakana}';

/// Where Flutter ends a line inside of a word of Korean, Chinese or Japanese.
final _inside = RegExp(
  '(?<=[$_wholes])(?=[\\\\p{L}\\\\p{N}])|(?<=[\\\\p{L}\\\\p{N}])(?=[$_wholes])',
  unicode: true,
);

/// Between two letters it keeps them in one line. Nobody sees it.
const _joiner = '\\u{2060}';

/// Words the way the design sets them. [even] gives all digits the same width, [straight] words never go on in a new
/// line, [balanced] lines are about as long as each other, and without [byWord] a line can end after any letter of
/// Korean, Chinese or Japanese. A [heading] is one for whoever hears it as well.
class Words extends StatelessWidget {
  const Words(
    String this.text,
    this.face, {
    super.key,
    required this.size,
    required this.line,
    required this.ink,
    this.tracking = 0,
    this.lined = TextDecoration.none,
    this.linedInk,
    this.even = false,
    this.italic = false,
    this.align = TextAlign.start,
    this.rows,
    this.straight = false,
    this.balanced = false,
    this.byWord = true,
    this.heading = false,
  }) : runs = const [];

  /// Words of which some look different.
  const Words.of(
    this.runs,
    this.face, {
    super.key,
    required this.size,
    required this.line,
    required this.ink,
    this.tracking = 0,
    this.lined = TextDecoration.none,
    this.linedInk,
    this.even = false,
    this.italic = false,
    this.align = TextAlign.start,
    this.rows,
    this.straight = false,
    this.balanced = false,
    this.byWord = true,
    this.heading = false,
  }) : text = null;

  final String? text;
  final List<Run> runs;
  final Face face;
  final double size;
  final double line;
  final Color ink;
  final double tracking;
  final TextDecoration lined;
  final Color? linedInk;
  final bool even;
  final bool italic;
  final TextAlign align;

  /// No more lines than this. The last of them says that there is more.
  final int? rows;
  final bool straight;
  final bool balanced;
  final bool byWord;
  final bool heading;

  TextStyle _styleOf(Run run) => lettering(
    run.face ?? face,
    run.size ?? size,
    line,
    run.ink ?? ink,
    tracking: run.tracking ?? tracking,
    lined: run.lined ?? lined,
    linedInk: run.linedInk ?? linedInk,
    even: run.even ?? even,
    italic: run.italic ?? italic,
  ).copyWith(backgroundColor: run.ground);

  @override
  Widget build(BuildContext context) {
    final text = this.text;
    final runs = text == null ? this.runs : [Run(text)];
    return runs.any((run) => run.onTap != null)
        ? _Links(runs, builder: (context, taps) => _shown(context, runs, taps))
        : _shown(context, runs, const {});
  }

  Widget _shown(
    BuildContext context,
    List<Run> runs,
    Map<int, GestureRecognizer> taps,
  ) {
    final all = runs.map((run) => run.text).join();
    final joints = byWord && !straight
        ? {for (final found in _inside.allMatches(all)) found.start}
        : const <int>{};
    // The largest letters say where the line is that all of them stand on.
    var tallest = _styleOf(runs.first);
    var leads = runs.first.face ?? face;
    var from = 0;
    final spans = <InlineSpan>[];
    for (final (i, run) in runs.indexed) {
      final style = _styleOf(run);
      if (style.fontSize! > tallest.fontSize!) {
        tallest = style;
        leads = run.face ?? face;
      }
      final cuts = [
        for (var i = 0; i < run.text.length; i++)
          if (joints.contains(from + i)) i,
        run.text.length,
      ];
      from += run.text.length;
      var last = 0;
      final pieces = <String>[];
      for (final cut in cuts) {
        pieces.add(run.text.substring(last, cut));
        last = cut;
      }
      if (run.raised != 0) {
        final words = Text(
          run.text,
          style: style,
          textScaler: TextScaler.noScaling,
        );
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: Transform.translate(
              offset: Offset(0, -run.raised),
              child: run.onTap == null
                  ? words
                  : Press(onTap: run.onTap, isLink: true, child: words),
            ),
          ),
        );
      } else if (style.letterSpacing == 0 || taps[i] != null) {
        // A link stays in one piece, so that it is one for whoever hears it. What nobody sees has a part of its room there.
        final joined = pieces.join(_joiner);
        final share = run.text.length / math.max(1, joined.length);
        spans.add(
          TextSpan(
            text: joined,
            style: style.copyWith(letterSpacing: style.letterSpacing! * share),
            semanticsLabel: run.text,
            recognizer: taps[i],
          ),
        );
      } else {
        // What nobody sees gets no room between it and the next letter.
        spans.add(
          TextSpan(
            style: style,
            children: [
              for (final (i, piece) in pieces.indexed) ...[
                if (i > 0)
                  const TextSpan(
                    text: _joiner,
                    semanticsLabel: '',
                    style: TextStyle(letterSpacing: 0),
                  ),
                TextSpan(text: piece),
              ],
            ],
          ),
        );
      }
    }
    final rows = this.rows;
    final scaler = MediaQuery.textScalerOf(context);
    final high = scaler.scale(size) / size * line;
    // Flutter gives a line no height with a fraction.
    final whole = math.max(1.0, high.roundToDouble());
    final large = scaler.scale(tallest.fontSize!);
    Widget shown = Text.rich(
      TextSpan(children: spans),
      style: lettering(face, size, line, ink),
      strutStyle: StrutStyle.fromTextStyle(
        tallest,
        height: whole / large,
        forceStrutHeight: true,
      ),
      textAlign: align,
      softWrap: !straight,
      overflow: rows == null ? TextOverflow.visible : TextOverflow.ellipsis,
      maxLines: rows,
      // Nobody could hear of a link in words that are read as a whole.
      semanticsLabel: joints.isEmpty || taps.isNotEmpty ? null : all,
    );
    final how = (
      align: align,
      share: high / whole,
      lift: leads.lift(large, high, whole),
      straight: straight,
    );
    shown = _Kept(how, child: shown);
    if (balanced) shown = _Balanced(align: align, line: high, child: shown);
    return heading ? Semantics(header: true, child: shown) : shown;
  }
}

/// Where lines stand in more room than they need.
double _placed(TextAlign align, double room) => switch (align) {
  TextAlign.center => room / 2,
  TextAlign.end || TextAlign.right => room,
  _ => 0,
};

/// How words are kept: [share] is how high they are in the design for what they are here, and [lift] how much higher
/// their letters stand there.
typedef _Keep = ({TextAlign align, double share, double lift, bool straight});

/// Keeps words to the lines and to the places that they have in the design. Flutter makes their letters a hair wider
/// than a browser does, and has a height of its own for their lines and a place of its own for them in those.
class _Kept extends SingleChildRenderObjectWidget {
  const _Kept(this.how, {super.child});

  final _Keep how;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderKept(how);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderKept).how = how;
  }
}

class _RenderKept extends RenderFitted<_Keep> {
  _RenderKept(super.how);

  /// More than a line of a phone is ever wider here.
  static const _hair = 0.5;

  @override
  BoxConstraints roomIn(BoxConstraints constraints) => BoxConstraints(
    minWidth: constraints.minWidth,
    maxWidth: constraints.maxWidth + _hair,
  );

  @override
  Size sizeOf(Size held, BoxConstraints constraints) =>
      constraints.constrain(Size(held.width, held.height * how.share));

  @override
  Offset placeOf(Size held, Size size) => Offset(
    _placed(how.align, size.width - held.width),
    held.height * (how.share - 1) / 2 - how.lift,
  );

  /// Flutter tells where they would stand, and draws them at the whole px next to that.
  @override
  double drawnAt(double line) => line.roundToDouble();

  /// One line needs all of its width, also where somebody asks for the least.
  @override
  double computeMinIntrinsicWidth(double height) => how.straight
      ? computeMaxIntrinsicWidth(height)
      : super.computeMinIntrinsicWidth(height);

  @override
  double computeMinIntrinsicHeight(double width) =>
      super.computeMinIntrinsicHeight(width + _hair) * how.share;

  @override
  double computeMaxIntrinsicHeight(double width) =>
      super.computeMaxIntrinsicHeight(width + _hair) * how.share;
}

/// Has no line much shorter than the others.
class _Balanced extends SingleChildRenderObjectWidget {
  const _Balanced({required this.align, required this.line, super.child});

  final TextAlign align;
  final double line;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderBalanced((align: align, line: line));

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderBalanced).how = (align: align, line: line);
  }
}

class _RenderBalanced extends RenderFitted<({TextAlign align, double line})> {
  _RenderBalanced(super.how);

  /// A browser leaves more lines than this as they are.
  static const _most = 6;

  int _linesIn(double height) => (height / how.line).round();

  @override
  BoxConstraints roomIn(BoxConstraints constraints) {
    final child = this.child;
    if (child == null || !constraints.hasBoundedWidth) return constraints;
    double highIn(double width) =>
        child.getDryLayout(BoxConstraints(maxWidth: width)).height;
    final high = highIn(constraints.maxWidth);
    if (_linesIn(high) < 2 || _linesIn(high) > _most) return constraints;
    var least = child.getMinIntrinsicWidth(double.infinity);
    var most = constraints.maxWidth;
    // The narrowest that needs no more lines.
    while (most - least > 0.5) {
      final width = (least + most) / 2;
      if (highIn(width) > high + 0.5) {
        least = width;
      } else {
        most = width;
      }
    }
    return BoxConstraints(
      minHeight: constraints.minHeight,
      maxWidth: most,
      maxHeight: constraints.maxHeight,
    );
  }

  @override
  Size sizeOf(Size held, BoxConstraints constraints) => constraints.constrain(
    _linesIn(held.height) > 1 && constraints.hasBoundedWidth
        ? Size(constraints.maxWidth, held.height)
        : held,
  );

  @override
  Offset placeOf(Size held, Size size) =>
      Offset(_placed(how.align, size.width - held.width), 0);
}
`
