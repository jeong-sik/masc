// The Dart that goes with every screen: what a browser does and Flutter has no
// widget for. Each of them says in a layout of its own what CSS says in a line.

export const VIEWS = `// How the screens of a design are laid out where Flutter has no widget for it. This file goes with every screen of it.
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// How much of all there is something has, and no more than that.
double share(num done, num all) => (done / all).clamp(0, 1).toDouble();

/// The same for whoever hears it.
String percent(double part) => '\${(part * 100).round()}%';

// -- A screen --

/// A whole screen on the ground of the design. [under] and [over] stay where they are while the page moves.
class Screen extends StatelessWidget {
  const Screen({
    super.key,
    required this.ground,
    this.ends,
    this.isDark = false,
    this.under = const [],
    this.over = const [],
    this.risesWithKeyboard = false,
    required this.child,
  });

  final Color ground;

  /// The colour that the page ends in, which goes on in the room below it.
  final Color? ends;

  /// Whether the clock and the signs beside it have to be light on this ground.
  final bool isDark;
  final List<Widget> under;
  final List<Widget> over;

  /// Whether [under] and [over] come up with the keyboard: somebody writes in
  /// them.
  final bool risesWithKeyboard;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ends = this.ends;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final page = SafeArea(child: child);
    Widget staying(List<Widget> all) => Positioned.fill(
      bottom: risesWithKeyboard ? keyboard : 0,
      child: SafeArea(
        child: Stack(clipBehavior: Clip.none, children: all),
      ),
    );
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: ColoredBox(
        color: ground,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (ends != null)
              FractionallySizedBox(
                alignment: Alignment.bottomCenter,
                heightFactor: 0.5,
                child: ColoredBox(color: ends),
              ),
            if (under.isNotEmpty) staying(under),
            Padding(
              padding: EdgeInsets.only(bottom: keyboard),
              child: SingleChildScrollView(
                child: ends == null
                    ? page
                    : ColoredBox(color: ground, child: page),
              ),
            ),
            // What moves up ends below the clock, as it ends below the bar of a
            // browser.
            Positioned(
              top: 0,
              right: 0,
              left: 0,
              height: MediaQuery.paddingOf(context).top,
              child: ColoredBox(color: ground),
            ),
            if (over.isNotEmpty) staying(over),
          ],
        ),
      ),
    );
  }
}

/// Something to press. Without [onTap] it does nothing yet.
class Press extends StatelessWidget {
  const Press({
    super.key,
    this.onTap,
    this.isLink = false,
    this.isEnabled = true,
    this.label,
    required this.child,
  });

  final VoidCallback? onTap;
  final bool isLink;

  /// Whether anybody can press it.
  final bool isEnabled;

  /// What it is called for whoever does not see it, where its words do not say that.
  final String? label;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    button: !isLink,
    link: isLink,
    enabled: isEnabled,
    label: label,
    excludeSemantics: label != null,
    onTap: label == null || !isEnabled ? null : onTap,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: isEnabled ? onTap : null,
      child: child,
    ),
  );
}

/// What opens and closes something with a press.
class Opens extends StatelessWidget {
  const Opens({
    super.key,
    required this.isOpen,
    required this.onTap,
    required this.child,
  });

  final bool isOpen;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    button: true,
    expanded: isOpen,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: child,
    ),
  );
}

/// Lets [over] stand on [child] while [controller] shows it, and over all else on the screen. No box of Flutter hears
/// of a finger beyond its own sides.
class Opened extends StatelessWidget {
  const Opened({
    super.key,
    required this.controller,
    required this.over,
    required this.child,
  });

  final OverlayPortalController controller;
  final List<Widget> over;
  final Widget child;

  @override
  Widget build(BuildContext context) => OverlayPortal.overlayChildLayoutBuilder(
    controller: controller,
    overlayChildBuilder: (context, info) {
      final at = MatrixUtils.transformRect(
        info.childPaintTransform,
        Offset.zero & info.childSize,
      );
      return Stack(
        children: [
          for (final one in over) Positioned.fromRect(rect: at, child: one),
        ],
      );
    },
    child: child,
  );
}

/// A part of the screen that its title opens and closes. A title that changes with that is made by [titleBuilder].
class Folds extends StatefulWidget {
  const Folds({
    super.key,
    this.title,
    this.titleBuilder,
    this.isOpen = false,
    this.spacing = 0,
    required this.children,
  }) : assert((title == null) != (titleBuilder == null));

  final Widget? title;
  final Widget Function(bool isOpen)? titleBuilder;
  final bool isOpen;
  final double spacing;
  final List<Widget> children;

  @override
  State<Folds> createState() => _FoldsState();
}

class _FoldsState extends State<Folds> {
  late bool _isOpen = widget.isOpen;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    spacing: widget.spacing,
    children: [
      Opens(
        isOpen: _isOpen,
        onTap: () => setState(() => _isOpen = !_isOpen),
        child: widget.titleBuilder?.call(_isOpen) ?? widget.title!,
      ),
      if (_isOpen) ...widget.children,
    ],
  );
}

/// A box to tick, or a round one of several, as a browser draws them.
class Tick extends StatelessWidget {
  const Tick({
    super.key,
    required this.isOn,
    required this.onChanged,
    this.isRound = false,
    this.isEnabled = true,
    this.tint = const Color(0xFF0075FF),
    this.label,
  });

  final bool isOn;
  final ValueChanged<bool> onChanged;
  final bool isRound;

  /// Whether anybody can tick it. One that is off is grey, and shows what is behind it.
  final bool isEnabled;
  final Color tint;
  final String? label;

  @override
  Widget build(BuildContext context) => _Near(
    child: Semantics(
      container: true,
      enabled: isEnabled,
      checked: isOn,
      inMutuallyExclusiveGroup: isRound,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: isEnabled ? () => onChanged(isRound || !isOn) : null,
        child: CustomPaint(
          size: const Size.square(13),
          painter: _TickPainter(
            isOn: isOn,
            isRound: isRound,
            isEnabled: isEnabled,
            tint: tint,
          ),
        ),
      ),
    ),
  );
}

/// Something too small for a finger, which hears a touch beside it as well. What it stands in ends that.
class _Near extends SingleChildRenderObjectWidget {
  const _Near({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderNear();
}

class _RenderNear extends RenderProxyBox {
  static const _finger = Size.square(44);

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (super.hitTest(result, position: position)) return true;
    final middle = size.center(Offset.zero);
    final near = (middle - _finger.center(Offset.zero)) & _finger;
    return near.contains(position) &&
        result.addWithRawTransform(
          transform: MatrixUtils.forceToPoint(middle),
          position: middle,
          hitTest: (result, at) => child!.hitTest(result, position: at),
        );
  }
}

class _TickPainter extends CustomPainter {
  const _TickPainter({
    required this.isOn,
    required this.isRound,
    required this.isEnabled,
    required this.tint,
  });

  final bool isOn;
  final bool isRound;
  final bool isEnabled;
  final Color tint;

  @override
  void paint(Canvas canvas, Size size) {
    final side = size.shortestSide;
    canvas.translate((size.width - side) / 2, (size.height - side) / 2);
    RRect box(double inset) => RRect.fromRectAndRadius(
      Rect.fromLTWH(inset, inset, side - 2 * inset, side - 2 * inset),
      Radius.circular(isRound ? side / 2 : 2),
    );
    final ink = !isEnabled
        ? const Color(0x4D767676)
        : isOn
        ? tint
        : const Color(0xFF767676);
    final full = Paint()..color = ink;
    Paint line(Color color, double width) => Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width;
    final ground = isEnabled
        ? const Color(0xFFFFFFFF)
        : const Color(0xADF5F5F5);
    canvas.drawRRect(box(0.2), Paint()..color = ground);
    if (isOn && !isRound) {
      final hook = Path()
        ..moveTo(0.2 * side, 0.5 * side)
        ..lineTo(0.4 * side, 0.7 * side)
        ..lineTo(0.8 * side, 0.2 * side);
      canvas.drawRRect(box(0), full);
      canvas.drawPath(
        hook,
        line(Color(isEnabled ? 0xFFFFFFFF : 0x99FFFFFF), 0.16 * side),
      );
    } else {
      canvas.drawRRect(box(0.5), line(ink, 1));
      if (isOn) canvas.drawRRect(box(0.2 * side), full);
    }
  }

  @override
  bool shouldRepaint(_TickPainter oldDelegate) =>
      oldDelegate.isOn != isOn ||
      oldDelegate.isRound != isRound ||
      oldDelegate.isEnabled != isEnabled ||
      oldDelegate.tint != tint;
}

/// Turned, larger or smaller, and moved from where it stands.
class Turned extends StatelessWidget {
  const Turned({
    super.key,
    this.degrees = 0,
    this.scale = 1,
    this.x = 0,
    this.y = 0,
    this.about = Alignment.center,
    required this.child,
  });

  final double degrees;
  final double scale;
  final double x;
  final double y;

  /// The point that stays where it is.
  final Alignment about;
  final Widget child;

  @override
  Widget build(BuildContext context) => Transform(
    alignment: about,
    transform: Matrix4.translationValues(x, y, 0)
      ..multiply(Matrix4.rotationZ(degrees * math.pi / 180))
      ..multiply(Matrix4.diagonal3Values(scale, scale, 1)),
    child: child,
  );
}

// -- Where things stand --

/// A box that says by itself what room its child has, and how large it is around that.
abstract class RenderFitted<T> extends RenderShiftedBox {
  RenderFitted(this._how) : super(null);

  /// What its widget asks for.
  T get how => _how;
  T _how;
  set how(T value) {
    if (_how == value) return;
    _how = value;
    markNeedsLayout();
  }

  BoxConstraints roomIn(BoxConstraints constraints);
  Size sizeOf(Size held, BoxConstraints constraints) =>
      constraints.constrain(held);
  Offset placeOf(Size held, Size size) => Offset.zero;

  /// Where the letters stand that it says stand at [line].
  double drawnAt(double line) => line;

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) => sizeOf(
    child?.getDryLayout(roomIn(constraints)) ?? Size.zero,
    constraints,
  );

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    final child = this.child;
    if (child == null) return null;
    final room = roomIn(constraints);
    final line = child.getDryBaseline(room, baseline);
    if (line == null) return null;
    final held = child.getDryLayout(room);
    return drawnAt(line) + placeOf(held, sizeOf(held, constraints)).dy;
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) {
    final child = this.child;
    final line = child?.getDistanceToActualBaseline(baseline);
    if (child == null || line == null) return null;
    return drawnAt(line) + (child.parentData! as BoxParentData).offset.dy;
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = sizeOf(Size.zero, constraints);
      return;
    }
    child.layout(roomIn(constraints), parentUsesSize: true);
    size = sizeOf(child.size, constraints);
    (child.parentData! as BoxParentData).offset = placeOf(child.size, size);
  }
}

/// Takes more room than its place has, or less, as with a margin below zero.
class Closer extends SingleChildRenderObjectWidget {
  const Closer({super.key, required this.padding, super.child});

  final EdgeInsets padding;

  @override
  RenderCloser createRenderObject(BuildContext context) =>
      RenderCloser(padding);

  @override
  void updateRenderObject(BuildContext context, RenderCloser renderObject) =>
      renderObject.how = padding;
}

class RenderCloser extends RenderFitted<EdgeInsets> {
  RenderCloser(super.how);

  @override
  BoxConstraints roomIn(BoxConstraints constraints) => constraints.deflate(how);

  @override
  Size sizeOf(Size held, BoxConstraints constraints) => constraints.constrain(
    Size(held.width + how.horizontal, held.height + how.vertical),
  );

  @override
  Offset placeOf(Size held, Size size) => how.topLeft;

  @override
  double computeMinIntrinsicWidth(double height) => math.max(
    0.0,
    super.computeMinIntrinsicWidth(math.max(0.0, height - how.vertical)) +
        how.horizontal,
  );

  @override
  double computeMaxIntrinsicWidth(double height) => math.max(
    0.0,
    super.computeMaxIntrinsicWidth(math.max(0.0, height - how.vertical)) +
        how.horizontal,
  );

  @override
  double computeMinIntrinsicHeight(double width) => math.max(
    0.0,
    super.computeMinIntrinsicHeight(math.max(0.0, width - how.horizontal)) +
        how.vertical,
  );

  @override
  double computeMaxIntrinsicHeight(double width) => math.max(
    0.0,
    super.computeMaxIntrinsicHeight(math.max(0.0, width - how.horizontal)) +
        how.vertical,
  );
}

/// Takes a part of a side, and so much more than that.
class Part extends SingleChildRenderObjectWidget {
  const Part({
    super.key,
    this.width,
    this.height,
    this.moreWidth = 0,
    this.moreHeight = 0,
    super.child,
  });

  final double? width;
  final double? height;
  final double moreWidth;
  final double moreHeight;

  PartHow get _how => (
    width: width,
    height: height,
    moreWidth: moreWidth,
    moreHeight: moreHeight,
  );

  @override
  RenderPart createRenderObject(BuildContext context) => RenderPart(_how);

  @override
  void updateRenderObject(BuildContext context, RenderPart renderObject) =>
      renderObject.how = _how;
}

typedef PartHow = ({
  double? width,
  double? height,
  double moreWidth,
  double moreHeight,
});

class RenderPart extends RenderFitted<PartHow> {
  RenderPart(super.how);

  @override
  BoxConstraints roomIn(BoxConstraints constraints) {
    double? told(double? part, double more, double whole) =>
        part == null || !whole.isFinite
        ? null
        : math.max(0.0, whole * part + more);
    final wide = told(how.width, how.moreWidth, constraints.maxWidth);
    final high = told(how.height, how.moreHeight, constraints.maxHeight);
    return BoxConstraints(
      minWidth: wide ?? constraints.minWidth,
      maxWidth: wide ?? constraints.maxWidth,
      minHeight: high ?? constraints.minHeight,
      maxHeight: high ?? constraints.maxHeight,
    );
  }
}

/// Parts of the box around something: how far it stands from a side of that, or how large it is.
class Parts {
  const Parts({
    this.left = 0,
    this.top = 0,
    this.right = 0,
    this.bottom = 0,
    this.width = 0,
    this.height = 0,
  });

  final double left;
  final double top;
  final double right;
  final double bottom;
  final double width;
  final double height;
}

/// Something that stands so far from the sides of the box around it. Between two sides it fills the room there. What
/// [parts] says is added to that.
class Pinned extends SingleChildRenderObjectWidget {
  const Pinned({
    super.key,
    this.left,
    this.top,
    this.right,
    this.bottom,
    this.width,
    this.height,
    this.parts = const Parts(),
    super.child,
  });

  final double? left;
  final double? top;
  final double? right;
  final double? bottom;
  final double? width;
  final double? height;
  final Parts parts;

  PinnedHow get _how => (
    left: (left, parts.left),
    top: (top, parts.top),
    right: (right, parts.right),
    bottom: (bottom, parts.bottom),
    width: (width, parts.width),
    height: (height, parts.height),
  );

  @override
  RenderPinned createRenderObject(BuildContext context) => RenderPinned(_how);

  @override
  void updateRenderObject(BuildContext context, RenderPinned renderObject) =>
      renderObject.how = _how;
}

/// So far, and such a part of a side.
typedef Far = (double? fixed, double part);
typedef PinnedHow = ({
  Far left,
  Far top,
  Far right,
  Far bottom,
  Far width,
  Far height,
});

class RenderPinned extends RenderFitted<PinnedHow> {
  RenderPinned(super.how);

  static double? _told(Far far, double whole) => switch (far) {
    (null, 0) => null,
    (final fixed, final part) => (fixed ?? 0) + part * whole,
  };

  @override
  BoxConstraints roomIn(BoxConstraints constraints) {
    final Size(width: across, height: down) = constraints.biggest;
    final left = _told(how.left, across);
    final right = _told(how.right, across);
    final top = _told(how.top, down);
    final bottom = _told(how.bottom, down);
    final wide =
        _told(how.width, across) ??
        (left != null && right != null ? across - left - right : null);
    final high =
        _told(how.height, down) ??
        (top != null && bottom != null ? down - top - bottom : null);
    // However little is left beside it, it has room for its longest word.
    final room =
        wide ??
        math.max(
          across - (left ?? 0) - (right ?? 0),
          child?.getMinIntrinsicWidth(double.infinity) ?? 0.0,
        );
    return BoxConstraints(
      minWidth: math.max(0.0, wide ?? 0.0),
      maxWidth: math.max(0.0, room),
      minHeight: math.max(0.0, high ?? 0.0),
      maxHeight: math.max(0.0, high ?? double.infinity),
    );
  }

  @override
  Size sizeOf(Size held, BoxConstraints constraints) => constraints.biggest;

  /// What it holds can lie beyond its own sides.
  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!hitTestChildren(result, position: position)) return false;
    result.add(BoxHitTestEntry(this, position));
    return true;
  }

  @override
  Offset placeOf(Size held, Size size) => Offset(
    _told(how.left, size.width) ??
        size.width - (_told(how.right, size.width) ?? 0) - held.width,
    _told(how.top, size.height) ??
        size.height - (_told(how.bottom, size.height) ?? 0) - held.height,
  );
}
`
