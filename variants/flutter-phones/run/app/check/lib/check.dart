import 'package:flutter/widgets.dart';

/// What the page calls the view in it. `wide` and `high` are false where nobody sees how far that goes.
class Told extends StatelessWidget {
  const Told(
    this.mark, {
    super.key,
    this.wide = true,
    this.high = true,
    required this.child,
  });

  final String mark;
  final bool wide;
  final bool high;
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}
