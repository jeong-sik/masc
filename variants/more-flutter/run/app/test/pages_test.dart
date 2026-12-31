// Draws every page at three widths, and writes where each of its views came to lie, what went wrong, and what a screen reader has of it.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:check/check.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'pages.dart';

const widths = [390.0, 360.0, 440.0];
const ratio = 2.0;
final out = Platform.environment['OUT']!;

Future<void> loadFonts() async {
  final all = json.decode(await rootBundle.loadString('FontManifest.json')) as List<dynamic>;
  for (final one in all.cast<Map<String, dynamic>>()) {
    final loader = FontLoader(one['family'] as String);
    for (final font in (one['fonts'] as List<dynamic>).cast<Map<String, dynamic>>()) {
      loader.addFont(rootBundle.load(font['asset'] as String));
    }
    await loader.load();
  }
  File('$out/fonts.txt').writeAsStringSync(all.join('\n'));
}

/// The least that an app has around its screens.
Widget inApp(Widget child) => WidgetsApp(
  color: const Color(0xFFFFFFFF),
  debugShowCheckedModeBanner: false,
  locale: const Locale('ko'),
  supportedLocales: const [Locale('ko')],
  pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) =>
      PageRouteBuilder<T>(settings: settings, pageBuilder: (context, _, _) => builder(context)),
  home: child,
);

/// Pictures and drawings are read outside of the time that a test makes.
Future<void> settle(WidgetTester tester, int rounds) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> picture(WidgetTester tester, Key key, String file) => tester.runAsync(() async {
  final image = await tester.renderObject<RenderRepaintBoundary>(find.byKey(key)).toImage(pixelRatio: ratio);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  File(file).writeAsBytesSync(data!.buffer.asUint8List());
  image.dispose();
});

void main() {
  setUpAll(loadFonts);
  for (final MapEntry(key: name, value: page) in pages.entries) {
    testWidgets(name, (tester) async {
      final said = <String>{};
      var at = '';
      final before = FlutterError.onError;
      FlutterError.onError = (details) => said.add('$at: ${details.exceptionAsString().split('\n').take(12).join('\n    ')}\n    ${details.context ?? ''}\n    ${details.stack.toString().split('\n').where((line) => line.contains('package:') && !line.contains('package:flutter')).take(4).join('\n    ')}');
      debugDisableShadows = false;
      tester.view.devicePixelRatio = ratio;
      final found = <String, Map<String, List<num>>>{};
      const whole = Key('whole'), scrolled = Key('scrolled');
      try {
        for (final width in widths) {
          at = '${width.toInt()}';
          tester.view.physicalSize = Size(width, 844) * ratio;
          await tester.pumpWidget(
            inApp(
              RepaintBoundary(
                key: whole,
                child: ColoredBox(
                  color: page.ground,
                  child: SingleChildScrollView(key: scrolled, child: page.content),
                ),
              ),
            ),
          );
          await settle(tester, width == widths.first ? 12 : 3);
          final inside = tester.renderObject<RenderBox>(find.descendant(of: find.byKey(scrolled), matching: find.byWidget(page.content)));
          tester.view.physicalSize = Size(width, math.max(844, inside.size.height.ceilToDouble())) * ratio;
          await settle(tester, 2);
          final marks = found[at] = <String, List<num>>{};
          for (final element in find.byType(Told, skipOffstage: false).evaluate()) {
            final told = element.widget as Told, box = element.renderObject;
            if (box is! RenderBox || !box.hasSize) continue;
            final from = box.localToGlobal(Offset.zero);
            marks[told.mark] = [from.dx, from.dy, box.size.width, box.size.height, (told.wide ? 0 : 1) | (told.high ? 0 : 2)];
          }
          if (width != widths.first) continue;
          await picture(tester, whole, '$out/$name/is.390.png');
          // What a screen reader has of it, in the order in which it reads.
          final handle = tester.ensureSemantics();
          await tester.pump();
          final root = tester.binding.renderViews.first.owner?.semanticsOwner?.rootSemanticsNode;
          File('$out/$name/reader.txt').writeAsStringSync(root?.toStringDeep(childOrder: DebugSemanticsDumpOrder.traversalOrder) ?? 'nothing');
          handle.dispose();
        }
        // The screen itself, on a phone with bars.
        at = 'screen';
        tester.view.physicalSize = const Size(390, 844) * ratio;
        tester.view.padding = const FakeViewPadding(top: 47 * ratio, bottom: 34 * ratio);
        tester.view.viewPadding = const FakeViewPadding(top: 47 * ratio, bottom: 34 * ratio);
        await tester.pumpWidget(inApp(RepaintBoundary(key: whole, child: page.screen)));
        await settle(tester, 3);
        await picture(tester, whole, '$out/$name/screen.png');
        await tester.pumpWidget(const SizedBox());
      } catch (error, stack) {
        said.add('$at: thrown: $error\n${stack.toString().split('\n').take(12).join('\n')}');
      }
      File('$out/$name/is.json').writeAsStringSync(json.encode(found));
      File('$out/$name/said.txt').writeAsStringSync(said.join('\n\n'));
      debugPrint('$name ${found.map((width, marks) => MapEntry(width, marks.length))} ${said.length} said');
      tester.view.reset();
      debugDisableShadows = true;
      FlutterError.onError = before;
    });
  }
}
