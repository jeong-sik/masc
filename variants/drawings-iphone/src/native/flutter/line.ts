// The Dart of a row that shares its room as CSS does. It goes with the screens
// that have such a row: the others are written with Row and Wrap.

export const LINE = `// A row that shares its room as a browser does, which the Row of Flutter has no word for.
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// A row whose things give way to each other. What is left goes to those that grow, and what is missing is taken from
/// all of them by how large they are. With [runSpacing] they go on in the next line, so far below.
class Line extends MultiChildRenderObjectWidget {
  const Line({
    super.key,
    this.spacing = 0,
    this.runSpacing,
    this.mainAxisSize = MainAxisSize.max,
    this.mainAxisAlignment = MainAxisAlignment.start,
    this.crossAxisAlignment = CrossAxisAlignment.start,
    super.children,
  });

  final double spacing;
  final double? runSpacing;
  final MainAxisSize mainAxisSize;
  final MainAxisAlignment mainAxisAlignment;
  final CrossAxisAlignment crossAxisAlignment;

  LineHow get _how => (
    spacing: spacing,
    runSpacing: runSpacing,
    size: mainAxisSize,
    along: mainAxisAlignment,
    across: crossAxisAlignment,
  );

  @override
  RenderLine createRenderObject(BuildContext context) => RenderLine(_how);

  @override
  void updateRenderObject(BuildContext context, RenderLine renderObject) =>
      renderObject.how = _how;
}

/// What something in a [Line] asks for, where that is not to be as wide as what it holds.
class Flexed extends ParentDataWidget<LineParentData> {
  const Flexed({
    super.key,
    this.grow = 0,
    this.from,
    this.part,
    this.more = 0,
    this.across,
    required super.child,
  });

  /// Its share of what is left.
  final double grow;

  /// How wide it is before that. Without it, and without a [part] of the line, it is as wide as what it holds.
  final double? from;
  final double? part;

  /// So much is added to its [part].
  final double more;

  /// How it stands across the line, where that is not what the others do.
  final CrossAxisAlignment? across;

  @override
  void applyParentData(RenderObject renderObject) {
    final data = renderObject.parentData! as LineParentData;
    final claim = (
      grow: grow,
      from: from,
      part: part,
      more: more,
      across: across,
    );
    if (data.claim == claim) return;
    data.claim = claim;
    renderObject.parent?.markNeedsLayout();
  }

  @override
  Type get debugTypicalAncestorWidgetClass => Line;
}

typedef LineHow = ({
  double spacing,
  double? runSpacing,
  MainAxisSize size,
  MainAxisAlignment along,
  CrossAxisAlignment across,
});
typedef Claim = ({
  double grow,
  double? from,
  double? part,
  double more,
  CrossAxisAlignment? across,
});

class LineParentData extends ContainerBoxParentData<RenderBox> {
  Claim claim = (grow: 0, from: null, part: null, more: 0, across: null);
}

/// Something in a line, with how wide it would like to be and how wide it comes out.
class _Piece {
  _Piece(this.box, this.claim, this.base) : width = base;

  final RenderBox box;
  final Claim claim;
  final double base;
  double width;
  double height = 0;

  /// How far the line that its letters stand on is from its top.
  double line = 0;
}

class RenderLine extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, LineParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, LineParentData> {
  RenderLine(this._how);

  LineHow get how => _how;
  LineHow _how;
  set how(LineHow value) {
    if (_how == value) return;
    _how = value;
    markNeedsLayout();
  }

  /// So little is no reason to go on in the next line.
  static const _near = 0.01;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! LineParentData) {
      child.parentData = LineParentData();
    }
  }

  double _baseOf(RenderBox box, Claim claim, double room) {
    final part = claim.part;
    if (part != null && room.isFinite) {
      return math.max(0.0, room * part + claim.more);
    }
    return claim.from ?? box.getMaxIntrinsicWidth(double.infinity);
  }

  /// What stands in each line where there is so much room, and how wide.
  List<List<_Piece>> _rowsIn(double room) {
    final rows = <List<_Piece>>[];
    var used = 0.0;
    for (final box in getChildrenAsList()) {
      final claim = (box.parentData! as LineParentData).claim;
      final piece = _Piece(box, claim, _baseOf(box, claim, room));
      final next = used + how.spacing + piece.base;
      if (rows.isEmpty || (how.runSpacing != null && next > room + _near)) {
        rows.add([piece]);
        used = piece.base;
      } else {
        rows.last.add(piece);
        used = next;
      }
    }
    if (room.isFinite) {
      for (final row in rows) {
        _share(row, room - how.spacing * (row.length - 1));
      }
    }
    return rows;
  }

  void _share(List<_Piece> row, double room) {
    final left = room - row.fold(0.0, (sum, one) => sum + one.base);
    if (left >= 0) {
      final all = row.fold(0.0, (sum, one) => sum + one.claim.grow);
      for (final one in row) {
        one.width += left * one.claim.grow / math.max(all, 1.0);
      }
      return;
    }
    // Nothing gets narrower than its longest word. What one keeps for that the others have to give.
    final least = {
      for (final one in row)
        one: math.min(one.base, one.box.getMinIntrinsicWidth(double.infinity)),
    };
    final open = [...row];
    while (open.isNotEmpty) {
      final missing = row.fold(-room, (sum, one) => sum + one.width);
      final all = open.fold(0.0, (sum, one) => sum + one.base);
      if (missing <= _near || all <= 0) return;
      double given(_Piece one) => one.width - missing * one.base / all;
      final short = open.where((one) => given(one) < least[one]!).toSet();
      if (short.isEmpty) {
        for (final one in open) {
          one.width = given(one);
        }
        return;
      }
      for (final one in short) {
        one.width = least[one]!;
      }
      open.removeWhere(short.contains);
    }
  }

  /// How far the first stands from the start, and what is between two of them beside the spacing.
  (double, double) _spread(double left, int many) => switch (how.along) {
    MainAxisAlignment.start => (0, 0),
    MainAxisAlignment.center => (left / 2, 0),
    MainAxisAlignment.end => (left, 0),
    MainAxisAlignment.spaceBetween => (0, many > 1 ? left / (many - 1) : 0),
    MainAxisAlignment.spaceAround => (left / many / 2, left / many),
    MainAxisAlignment.spaceEvenly => (left / (many + 1), left / (many + 1)),
  };

  CrossAxisAlignment _acrossOf(_Piece one) => one.claim.across ?? how.across;

  /// Lays all of them out, and says where each of them stands.
  ({Size size, List<(_Piece, Offset)> placed}) _lay(
    BoxConstraints constraints,
    ChildLayouter layout,
    ChildBaselineGetter lineOf,
  ) {
    final room = constraints.maxWidth;
    final rows = _rowsIn(room);
    final heights = <double>[];
    final lines = <double>[];
    for (final row in rows) {
      var high = 0.0;
      var above = 0.0;
      var below = 0.0;
      for (final one in row) {
        // One that is as high as the line is laid out once that is known.
        if (_acrossOf(one) == CrossAxisAlignment.stretch) {
          one.height = one.box.getMaxIntrinsicHeight(one.width);
        } else {
          final own = BoxConstraints(minWidth: one.width, maxWidth: one.width);
          one.height = layout(one.box, own).height;
          if (_acrossOf(one) == CrossAxisAlignment.baseline) {
            one.line =
                lineOf(one.box, own, TextBaseline.alphabetic) ?? one.height;
            above = math.max(above, one.line);
            below = math.max(below, one.height - one.line);
          }
        }
        high = math.max(high, one.height);
      }
      heights.add(math.max(high, above + below));
      lines.add(above);
    }
    // One line alone is as high as all of it.
    if (rows.length == 1) heights[0] = constraints.constrainHeight(heights[0]);
    double longOf(List<_Piece> row) =>
        row.fold(how.spacing * (row.length - 1), (sum, one) => sum + one.width);
    final widest = rows.fold(0.0, (most, row) => math.max(most, longOf(row)));
    final isWhole =
        room.isFinite && (how.size == MainAxisSize.max || rows.length > 1);
    final between = how.runSpacing ?? 0.0;
    final size = constraints.constrain(
      Size(
        isWhole ? room : widest,
        heights.fold(
          between * math.max(rows.length - 1, 0),
          (sum, one) => sum + one,
        ),
      ),
    );
    final placed = <(_Piece, Offset)>[];
    var y = 0.0;
    for (final (i, row) in rows.indexed) {
      final (first, more) = _spread(
        math.max(0.0, size.width - longOf(row)),
        row.length,
      );
      var x = first;
      for (final one in row) {
        final down = switch (_acrossOf(one)) {
          CrossAxisAlignment.start => 0.0,
          CrossAxisAlignment.center => (heights[i] - one.height) / 2,
          CrossAxisAlignment.end => heights[i] - one.height,
          CrossAxisAlignment.baseline => lines[i] - one.line,
          CrossAxisAlignment.stretch => 0.0,
        };
        if (_acrossOf(one) == CrossAxisAlignment.stretch) {
          layout(
            one.box,
            BoxConstraints.tightFor(width: one.width, height: heights[i]),
          );
          one.height = heights[i];
        }
        placed.add((one, Offset(x, y + down)));
        x += one.width + how.spacing + more;
      }
      y += heights[i] + between;
    }
    return (size: size, placed: placed);
  }

  @override
  void performLayout() {
    final (:size, :placed) = _lay(
      constraints,
      ChildLayoutHelper.layoutChild,
      ChildLayoutHelper.getBaseline,
    );
    this.size = size;
    for (final (one, at) in placed) {
      (one.box.parentData! as LineParentData).offset = at;
    }
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) => _lay(
    constraints,
    ChildLayoutHelper.dryLayoutChild,
    ChildLayoutHelper.getDryBaseline,
  ).size;

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    final (:placed, size: _) = _lay(
      constraints,
      ChildLayoutHelper.dryLayoutChild,
      ChildLayoutHelper.getDryBaseline,
    );
    double? highest;
    for (final (one, at) in placed) {
      final own = _acrossOf(one) == CrossAxisAlignment.stretch
          ? BoxConstraints.tightFor(width: one.width, height: one.height)
          : BoxConstraints(minWidth: one.width, maxWidth: one.width);
      final line = one.box.getDryBaseline(own, baseline);
      if (line != null) {
        highest = math.min(highest ?? double.infinity, at.dy + line);
      }
    }
    return highest;
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      defaultComputeDistanceToHighestActualBaseline(baseline);

  @override
  double computeMinIntrinsicWidth(double height) {
    final all = [
      for (final box in getChildrenAsList())
        box.getMinIntrinsicWidth(double.infinity),
    ];
    if (how.runSpacing != null) return all.fold(0.0, math.max);
    return all.fold(
      how.spacing * math.max(all.length - 1, 0),
      (sum, one) => sum + one,
    );
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    var sum = how.spacing * math.max(childCount - 1, 0);
    for (final box in getChildrenAsList()) {
      final claim = (box.parentData! as LineParentData).claim;
      final own = claim.grow > 0 || claim.from == null
          ? box.getMaxIntrinsicWidth(double.infinity)
          : 0.0;
      sum += math.max(own, claim.from ?? 0.0);
    }
    return sum;
  }

  @override
  double computeMinIntrinsicHeight(double width) =>
      computeMaxIntrinsicHeight(width);

  @override
  double computeMaxIntrinsicHeight(double width) =>
      getDryLayout(BoxConstraints(maxWidth: width)).height;

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);
}
`
