// Touches everything on the screen that one can tick, in the turn of turns.json, and holds what is on then against the page in a browser.
// ignore_for_file: avoid_print, implementation_imports
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:touched_design/src/design_views.dart';
import 'package:touched_design/touched_design.dart';

void main() {
  testWidgets('what one touches', (tester) async {
    final heard = tester.ensureSemantics();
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
    // Beside a box, where a finger that means it can land.
    final far = labels[on().indexOf(false)];
    await tester.ensureVisible(tick(far));
    await tester.pumpAndSettle();
    await tester.tapAt(tester.getRect(tick(far)).centerRight + const Offset(7, 0));
    await tester.pumpAndSettle();
    print('told: 7 px beside $far: ${tester.widget<Tick>(tick(far)).isOn ? 'on' : 'OFF'}');
    final memo = find.byType(EditableText).at(0), secret = find.byType(EditableText).at(1);
    await tester.ensureVisible(memo);
    await tester.enterText(memo, 'bread');
    await tester.pumpAndSettle();
    print('told: typed ${tester.widget<EditableText>(memo).controller.text}');
    final field = tester.getSemantics(memo);
    print('told: a reader hears label «${field.label}», value «${field.value}», hint «${field.hint}»');
    await tester.ensureVisible(secret);
    await tester.enterText(secret, 'rye-44');
    await tester.pumpAndSettle();
    final hidden = tester.getSemantics(secret);
    print('told: a password is obscured ${tester.widget<EditableText>(secret).obscureText}, and a reader hears label «${hidden.label}», value «${hidden.value}», hint «${hidden.hint}»');
    final more = find.textContaining('더 보기', findRichText: true), inside = find.textContaining('열어야 보이는 글이에요', findRichText: true);
    final before = inside.evaluate().length;
    await tester.ensureVisible(more.first);
    await tester.pumpAndSettle();
    await tester.tap(more.first);
    await tester.pumpAndSettle();
    print('told: closed $before, touched ${inside.evaluate().length}');
    heard.dispose();
    expect(wrong, isEmpty);
  });
}
