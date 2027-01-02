import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:links_design/links_design.dart';

/// What a screen reader is told of a part with a link among its words.
void main() {
  for (final (how, part) in [
    ('nothing', const LinksBreadNote(name: '호밀빵')),
    ('what it does', LinksBreadNote(name: '호밀빵', onPressed: () {})),
  ]) {
    testWidgets('given $how', (tester) async {
      final told = tester.ensureSemantics();
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(),
          child: Directionality(textDirection: TextDirection.ltr, child: part),
        ),
      );
      debugPrint('TOLD of a part that is given $how');
      debugDumpSemanticsTree();
      told.dispose();
    });
  }
}
