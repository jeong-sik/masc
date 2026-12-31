// Holds what is off on the screen, and what is on after each touch, against the page in a browser. Then writes in fields that are on and off.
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
    final named = (told['named'] as List).cast<Map<String, dynamic>>();
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    await tester.pumpWidget(const MaterialApp(home: TouchedScreen()));
    await tester.pumpAndSettle();
    final wrong = <String>[];
    // What somebody hears of each: whether it says that it is on or off, and which.
    var right = 0;
    for (final one in named) {
      final name = one['name'] as String, isOff = one['off'] as bool;
      final found = find.bySemanticsLabel(RegExp('^${RegExp.escape(name)}(\\n|\$)'));
      if (found.evaluate().isEmpty) {
        wrong.add(name);
        print('told: $name MISSING');
        continue;
      }
      await tester.ensureVisible(found.first);
      await tester.pumpAndSettle();
      final flags = tester.getSemantics(found.first).getSemanticsData().flagsCollection;
      final says = '${flags.isEnabled}';
      if (says.contains(isOff ? 'isFalse' : 'isTrue') || says == '${!isOff}') {
        right++;
      } else {
        wrong.add(name);
        print('told: $name (${one['kind']}) is ${isOff ? 'off' : 'on'} on the page, and here $says');
      }
    }
    print('told: $right of ${named.length} are on or off as on the page');
    Finder tick(String label) => find.byWidgetPredicate((one) => one is Tick && one.label == label);
    List<bool> on() => [for (final label in labels) tester.widget<Tick>(tick(label)).isOn];
    void held(String what, List page) {
      final now = on();
      if ('$now' == '$page') return;
      wrong.add(what);
      print('$what: $now and not $page');
    }

    held('begins', told['on'] as List);
    final before = wrong.length;
    final turns = (told['turns'] as List).cast<Map<String, dynamic>>();
    for (final turn in turns) {
      final label = turn['touch'] as String;
      await tester.ensureVisible(tick(label));
      await tester.pumpAndSettle();
      await tester.tap(tick(label));
      await tester.pumpAndSettle();
      held(label, turn['on'] as List);
    }
    print('told: ${turns.length - (wrong.length - before)} of ${turns.length} touches leave on what the page has on');
    final fields = find.byType(EditableText);
    final words = named.where((one) => ['write', 'choose'].contains(one['kind'])).toList();
    for (final (i, one) in words.indexed) {
      final field = fields.at(i), isOff = one['off'] as bool;
      await tester.ensureVisible(field);
      await tester.pumpAndSettle();
      await tester.tap(field, warnIfMissed: false);
      await tester.pumpAndSettle();
      final has = tester.widget<EditableText>(field).focusNode.hasFocus;
      print('told: ${one['name']} (${isOff ? 'off' : 'on'}): ${has ? 'focused' : 'not focused'}, colour ${tester.widget<EditableText>(field).style.color}');
      if (has == isOff) wrong.add('${one['name']} to write in');
    }
    final slides = find.byType(Slider);
    for (final (i, one) in named.where((one) => one['kind'] == 'slide').indexed) {
      final was = tester.widget<Slider>(slides.at(i)).value;
      await tester.ensureVisible(slides.at(i));
      await tester.pumpAndSettle();
      await tester.drag(slides.at(i), const Offset(120, 0), warnIfMissed: false);
      await tester.pumpAndSettle();
      final now = tester.widget<Slider>(slides.at(i)).value;
      print('told: ${one['name']} (${one['off'] == true ? 'off' : 'on'}): $was → $now');
      if ((was == now) != (one['off'] as bool)) wrong.add('${one['name']} to slide');
    }
    heard.dispose();
    expect(wrong, isEmpty);
  });
}
