// The Dart of what a BoxDecoration of Flutter does not draw. It goes with the
// screens that show something of that.

export const DECORATIONS = `// What the design wears that a BoxDecoration does not draw.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// Several decorations, one on the other. The first lies lowest, and has the shape that something is cut to.
class Layers extends Decoration {
  const Layers(this.all);

  final List<Decoration> all;

  @override
  EdgeInsetsGeometry get padding => all.fold<EdgeInsetsGeometry>(
    EdgeInsets.zero,
    (sum, one) => sum.add(one.padding),
  );

  @override
  bool get isComplex => all.any((one) => one.isComplex);

  @override
  Path getClipPath(Rect rect, TextDirection textDirection) =>
      all.first.getClipPath(rect, textDirection);

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _LayersPainter(all, onChanged);
}

class _LayersPainter extends BoxPainter {
  _LayersPainter(List<Decoration> all, super.onChanged)
    : _painters = [
        for (final one in all) one.createBoxPainter(onChanged ?? () {}),
      ];

  final List<BoxPainter> _painters;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    for (final one in _painters) {
      one.paint(canvas, offset, configuration);
    }
  }

  @override
  void dispose() {
    for (final one in _painters) {
      one.dispose();
    }
    super.dispose();
  }
}

/// Something that is drawn in a box with these corners.
abstract class _Shaped extends Decoration {
  const _Shaped(this.borderRadius);

  final BorderRadius? borderRadius;

  void draw(Canvas canvas, RRect shape);

  RRect shapeOf(Rect rect) => (borderRadius ?? BorderRadius.zero).toRRect(rect);

  @override
  Path getClipPath(Rect rect, TextDirection textDirection) =>
      Path()..addRRect(shapeOf(rect));

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _ShapedPainter(this);
}

class _ShapedPainter extends BoxPainter {
  const _ShapedPainter(this.of);

  final _Shaped of;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    canvas.save();
    of.draw(canvas, of.shapeOf(offset & configuration.size!));
    canvas.restore();
  }
}

/// So far from what throws it something of a shadow can be seen.
double _reachOf(BoxShadow shade) =>
    shade.offset.distance + shade.spreadRadius.abs() + 2 * shade.blurRadius + 2;

/// Shadows of something that can be seen through. They fall beside it only.
class Falls extends _Shaped {
  const Falls(this.shades, {BorderRadius? borderRadius}) : super(borderRadius);

  final List<BoxShadow> shades;

  @override
  void draw(Canvas canvas, RRect shape) {
    final far = shades.map(_reachOf).reduce(math.max);
    canvas.clipPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(shape.outerRect.inflate(far))
        ..addRRect(shape),
    );
    for (final one in shades) {
      canvas.drawRRect(
        shape.shift(one.offset).inflate(one.spreadRadius),
        one.toPaint(),
      );
    }
  }
}

/// A shadow that falls into something from its edges.
class InnerShade extends _Shaped {
  const InnerShade(this.shade, {BorderRadius? borderRadius})
    : super(borderRadius);

  final BoxShadow shade;

  @override
  void draw(Canvas canvas, RRect shape) {
    canvas.clipRRect(shape);
    canvas.drawPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(shape.outerRect.inflate(_reachOf(shade)))
        ..addRRect(shape.shift(shade.offset).deflate(shade.spreadRadius)),
      shade.toPaint(),
    );
  }
}

/// Lines of dashes around something, as long as those of a browser.
class Dashes extends _Shaped {
  const Dashes(this.border, {BorderRadius? borderRadius}) : super(borderRadius);

  final Border border;

  @override
  EdgeInsetsGeometry get padding => border.dimensions;

  @override
  void draw(Canvas canvas, RRect shape) {
    final Rect(:left, :top, :right, :bottom) = shape.outerRect;
    if (borderRadius != null && border.isUniform) {
      final path = Path()..addRRect(shape.deflate(border.top.width / 2));
      for (final metric in path.computeMetrics()) {
        final (dash, gap) = _dashOf(border.top);
        final many = math.max(2, (metric.length / (dash + gap)).round());
        for (var i = 0; i < many; i++) {
          final from = metric.length * i / many;
          canvas.drawPath(
            metric.extractPath(from, from + dash),
            _inkOf(border.top),
          );
        }
      }
      return;
    }
    void line(BorderSide side, Offset from, Offset to) {
      if (side.style == BorderStyle.none || side.width == 0) return;
      final (dash, gap) = _dashOf(side);
      final way = to - from;
      // A whole dash stands at each end.
      final many = math.max(2, ((way.distance + gap) / (dash + gap)).round());
      final step = way / way.distance;
      final next = (way.distance - dash) / (many - 1);
      for (var i = 0; i < many; i++) {
        canvas.drawLine(
          from + step * (next * i),
          from + step * (next * i + dash),
          _inkOf(side),
        );
      }
    }

    double half(BorderSide side) => side.width / 2;
    line(
      border.top,
      Offset(left, top + half(border.top)),
      Offset(right, top + half(border.top)),
    );
    line(
      border.right,
      Offset(right - half(border.right), top),
      Offset(right - half(border.right), bottom),
    );
    line(
      border.bottom,
      Offset(left, bottom - half(border.bottom)),
      Offset(right, bottom - half(border.bottom)),
    );
    line(
      border.left,
      Offset(left + half(border.left), top),
      Offset(left + half(border.left), bottom),
    );
  }

  static (double, double) _dashOf(BorderSide side) => side.width < 3
      ? (3 * side.width, 2 * side.width)
      : (2 * side.width, side.width);

  static Paint _inkOf(BorderSide side) => Paint()
    ..color = side.color
    ..style = PaintingStyle.stroke
    ..strokeWidth = side.width;
}

/// Lines around something with round corners that are not all alike. A [Border] has one colour there. Where two
/// colours meet, a line from the outer corner through the inner one divides them, as in a browser.
class Edges extends _Shaped {
  const Edges(this.border, {BorderRadius? borderRadius}) : super(borderRadius);

  final Border border;

  @override
  EdgeInsetsGeometry get padding => border.dimensions;

  @override
  void draw(Canvas canvas, RRect shape) {
    // Corners that have no room beside each other get smaller together.
    final outer = shape.scaleRadii();
    final box = outer.outerRect;
    final sides = [border.top, border.right, border.bottom, border.left];
    final [top, right, bottom, left] = [for (final one in sides) one.width];
    final corners = [
      (box.topLeft, Offset(left, top), outer.tlRadius),
      (box.topRight, Offset(-right, top), outer.trRadius),
      (box.bottomRight, Offset(-right, -bottom), outer.brRadius),
      (box.bottomLeft, Offset(left, -bottom), outer.blRadius),
    ];
    final inside = [
      for (final (_, way, radius) in corners)
        Radius.elliptical(
          math.max(0, radius.x - way.dx.abs()),
          math.max(0, radius.y - way.dy.abs()),
        ),
    ];
    final inner = RRect.fromRectAndCorners(
      border.dimensions.resolve(null).deflateRect(box),
      topLeft: inside[0],
      topRight: inside[1],
      bottomRight: inside[2],
      bottomLeft: inside[3],
    );
    final colors = {
      for (final one in sides)
        if (one.width > 0) one.color,
    };
    for (final color in colors) {
      final its = Path();
      for (var i = 0; i < sides.length; i++) {
        if (sides[i].width == 0 || sides[i].color != color) continue;
        final next = (i + 1) % 4;
        final beside = sides[(i + 3) % 4].width + sides[next].width;
        final most =
            (i.isEven ? box.width : box.height) / math.max(beside, 0.01);
        Offset at(int corner, {bool isOutside = false}) {
          final (place, way, radius) = corners[corner];
          if (isOutside) return place - way;
          // It goes as far in as the curve of its corner does.
          final deep = (i.isEven ? radius.y : radius.x) / sides[i].width;
          return place + way * math.min(most, math.max(1, deep));
        }

        its.addPolygon([
          at(i, isOutside: true),
          at(i),
          at(next),
          at(next, isOutside: true),
        ], true);
      }
      canvas.save();
      canvas.clipPath(its);
      canvas.drawDRRect(outer, inner, Paint()..color = color);
      canvas.restore();
    }
  }
}

/// Some colours or a picture again and again. One piece is so large, or such a part of the whole ([wide], [high]), or
/// else as large as the whole.
class Tiles extends Decoration {
  const Tiles(
    this.piece, {
    this.width,
    this.height,
    this.wide = 1,
    this.high = 1,
    this.x = 0,
    this.y = 0,
    this.across = true,
    this.down = true,
    this.borderRadius,
  });

  final BoxDecoration piece;
  final double? width;
  final double? height;
  final double wide;
  final double high;

  /// Where the first of them begins.
  final double x;
  final double y;

  /// Whether they come again to the right, and downwards.
  final bool across;
  final bool down;
  final BorderRadius? borderRadius;

  @override
  Path getClipPath(Rect rect, TextDirection textDirection) =>
      Path()..addRRect((borderRadius ?? BorderRadius.zero).toRRect(rect));

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _TilesPainter(this, piece.createBoxPainter(onChanged ?? () {}));
}

class _TilesPainter extends BoxPainter {
  const _TilesPainter(this.how, this.piece);

  final Tiles how;
  final BoxPainter piece;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final whole = configuration.size!;
    final one = Size(
      how.width ?? how.wide * whole.width,
      how.height ?? how.high * whole.height,
    );
    if (one.width < 0.5 || one.height < 0.5) return;
    // The first of them begins at the edge, or before it.
    final left = how.across
        ? how.x - (how.x / one.width).ceil() * one.width
        : how.x;
    final top = how.down
        ? how.y - (how.y / one.height).ceil() * one.height
        : how.y;
    final columns = how.across ? ((whole.width - left) / one.width).ceil() : 1;
    final rows = how.down ? ((whole.height - top) / one.height).ceil() : 1;
    final same = configuration.copyWith(size: one);
    canvas.save();
    canvas.clipRRect(
      (how.borderRadius ?? BorderRadius.zero).toRRect(offset & whole),
    );
    canvas.translate(offset.dx + left, offset.dy + top);
    for (var j = 0; j < rows; j++) {
      for (var i = 0; i < columns; i++) {
        canvas.save();
        canvas.translate(i * one.width, j * one.height);
        piece.paint(canvas, Offset.zero, same);
        canvas.restore();
      }
    }
    canvas.restore();
  }

  @override
  void dispose() {
    piece.dispose();
    super.dispose();
  }
}

List<Color> _faded(List<Color> colors, double opacity) => [
  for (final one in colors) one.withValues(alpha: opacity),
];
List<Color> _scaled(List<Color> colors, double factor) => [
  for (final one in colors) Color.lerp(null, one, factor)!,
];

/// Colours along an angle: up at 0, and to the right at 90. With [every] they begin again after so much.
class Slope extends Gradient {
  const Slope(
    this.angle, {
    required super.colors,
    required super.stops,
    this.every,
  });

  final double angle;
  final double? every;

  @override
  Shader createShader(Rect rect, {TextDirection? textDirection}) {
    final turn = angle * math.pi / 180;
    final way = Offset(math.sin(turn), -math.cos(turn));
    // So long that the corners of the box have the first and the last of the colours.
    final length = rect.width * way.dx.abs() + rect.height * way.dy.abs();
    final from = rect.center - way * (length / 2);
    final every = this.every;
    return ui.Gradient.linear(
      from,
      from + way * (every ?? length),
      colors,
      stops,
      every == null ? TileMode.clamp : TileMode.repeated,
    );
  }

  @override
  Slope scale(double factor) =>
      Slope(angle, colors: _scaled(colors, factor), stops: stops, every: every);

  @override
  Slope withOpacity(double opacity) =>
      Slope(angle, colors: _faded(colors, opacity), stops: stops, every: every);
}

/// Colours outwards from a point, which is told as parts of the width and of the height, to the farthest corner.
class Glow extends Gradient {
  const Glow({
    required this.x,
    required this.y,
    this.isCircle = false,
    required super.colors,
    required super.stops,
  });

  final double x;
  final double y;
  final bool isCircle;

  @override
  Shader createShader(Rect rect, {TextDirection? textDirection}) {
    final centre = Offset(
      rect.left + rect.width * x,
      rect.top + rect.height * y,
    );
    final across = math.max(centre.dx - rect.left, rect.right - centre.dx);
    final down = math.max(centre.dy - rect.top, rect.bottom - centre.dy);
    if (isCircle || across <= 0) {
      return ui.Gradient.radial(
        centre,
        math.max(0.01, Offset(across, down).distance),
        colors,
        stops,
      );
    }
    // One that is no circle has the shape of the box around it.
    final flat = Matrix4.translationValues(centre.dx, centre.dy, 0)
      ..multiply(Matrix4.diagonal3Values(1, down / across, 1))
      ..multiply(Matrix4.translationValues(-centre.dx, -centre.dy, 0));
    return ui.Gradient.radial(
      centre,
      across * math.sqrt2,
      colors,
      stops,
      TileMode.clamp,
      flat.storage,
    );
  }

  @override
  Glow scale(double factor) => Glow(
    x: x,
    y: y,
    isCircle: isCircle,
    colors: _scaled(colors, factor),
    stops: stops,
  );

  @override
  Glow withOpacity(double opacity) => Glow(
    x: x,
    y: y,
    isCircle: isCircle,
    colors: _faded(colors, opacity),
    stops: stops,
  );
}
`
