// Touches everything on the screen that one can tick, in the turn of turns.json, and holds what is on then against the page in a browser.
// ignore_for_file: avoid_print, implementation_imports
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:touched/src/design_views.dart';
import 'package:touched/touched.dart';

void main() {
  testWidgets('what one touches', (tester) async {
    final told = json.decode(File('turns.json').readAsStringSync()) as Map<String, dynamic>;
    final labels = (told['labels'] as List).cast<String>();
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    await tester.pumpWidget(const MaterialApp(home: TouchedScreen()));
    await tester.pumpAndSettle();
    Finder tick(String label) => find.byWidgetPredicate((one) => one is Tick && one.label == label);
    List<bool> on() => [for (final label in labels) tester.widget<Tick>(tick(label)).isOn];
    final wrong = <String>[];
    void held(String what, List page) {
      final now = on();
      if ('$now' == '$page') return;
      wrong.add(what);
      print('$what: $now and not $page');
    }

    held('begins', told['on'] as List);
    final turns = (told['turns'] as List).cast<Map<String, dynamic>>();
    for (final turn in turns) {
      final label = turn['touch'] as String;
      await tester.ensureVisible(tick(label));
      await tester.pumpAndSettle();
      await tester.tap(tick(label));
      await tester.pumpAndSettle();
      held(label, turn['on'] as List);
    }
    print('told: ${turns.length + 1 - wrong.length} of ${turns.length} touches and the beginning are as on the page');
    final memo = find.byType(EditableText);
    await tester.ensureVisible(memo);
    await tester.enterText(memo, 'bread');
    await tester.pumpAndSettle();
    print('told: typed ${tester.widget<EditableText>(memo).controller.text}');
    final more = find.textContaining('더 보기', findRichText: true), inside = find.textContaining('열어야 보이는 글이에요', findRichText: true);
    final before = inside.evaluate().length;
    await tester.ensureVisible(more.first);
    await tester.pumpAndSettle();
    await tester.tap(more.first);
    await tester.pumpAndSettle();
    print('told: closed $before, touched ${inside.evaluate().length}');
    expect(wrong, isEmpty);
  });
}
