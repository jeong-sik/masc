// Shows the page that the machine asks for: at three widths, to tell where every view lies, then step by step for its pictures, and at last as the screen that an app has.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:check/check.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'pages.dart';

/// Asks the machine that drives this phone, or tells it something.
Future<String> ask(String path, [Object? told]) async {
  final line = await HttpClient().postUrl(Uri.parse('http://127.0.0.1:9099/$path'));
  if (told != null) line.add(utf8.encode(json.encode(told)));
  return utf8.decodeStream(await line.close());
}

void main() {
  final before = FlutterError.onError;
  FlutterError.onError = (details) {
    ask('said', {'text': details.exceptionAsString().split('\n').take(6).join(' | ')});
    before?.call(details);
  };
  runApp(const Check());
}

const step = 700.0;

class Check extends StatefulWidget {
  const Check({super.key});

  @override
  State<Check> createState() => _CheckState();
}

class _CheckState extends State<Check> {
  final _scroll = ScrollController();
  Shown? _page;
  double _width = 390;
  bool _whole = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _show());
  }

  Map<String, List<num>> get _marks {
    final all = <String, List<num>>{};
    void visit(Element element) {
      final widget = element.widget;
      if (widget is Told) {
        final box = element.renderObject;
        if (box is RenderBox && box.hasSize) {
          final from = box.localToGlobal(Offset.zero);
          all[widget.mark] = [from.dx, from.dy, box.size.width, box.size.height, (widget.wide ? 0 : 1) | (widget.high ? 0 : 2)];
        }
      }
      element.visitChildren(visit);
    }

    context.visitChildElements(visit);
    return all;
  }

  Future<void> _settled() async {
    // Nothing has moved before the next frame, however long that takes.
    await WidgetsBinding.instance.endOfFrame;
    var before = '';
    var same = 0;
    for (var i = 0; i < 40 && same < 4; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 150));
      final now = json.encode(_marks);
      same = now == before && now != '{}' ? same + 1 : 0;
      before = now;
    }
  }

  Future<void> _show() async {
    final name = (await ask('page')).trim();
    final view = View.of(context);
    await ask('said', {'text': '${Platform.operatingSystem} ${Platform.operatingSystemVersion}, density ${view.devicePixelRatio}, ${view.physicalSize}, ${kDebugMode ? 'debug' : 'release'}'});
    final found = <String, Map<String, List<num>>>{};
    for (final width in [360.0, 440.0, 390.0]) {
      setState(() {
        _page = pages[name];
        _width = width;
      });
      await _settled();
      found['${width.toInt()}'] = _marks;
    }
    await ask('boxes', found);
    final most = _scroll.position.maxScrollExtent;
    for (var y = 0.0; ; y = math.min(y + step, most)) {
      _scroll.jumpTo(y);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await ask('shoot', {'y': y.toInt()});
      if (y >= most || y > 9 * step) break;
    }
    setState(() => _whole = true);
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    await ask('shoot', {'y': 9999});
    await ask('done', {'high': most});
  }

  @override
  Widget build(BuildContext context) {
    final page = _page;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: page == null
          ? const SizedBox()
          : _whole
          ? page.screen
          : ColoredBox(
              color: page.ground,
              child: SingleChildScrollView(
                controller: _scroll,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: OverflowBox(
                    minWidth: _width,
                    maxWidth: _width,
                    alignment: Alignment.topLeft,
                    fit: OverflowBoxFit.deferToChild,
                    child: page.content,
                  ),
                ),
              ),
            ),
    );
  }
}
