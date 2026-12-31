// Shows the page that the machine asks for, and tells it where the keyboard begins.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'pages.dart';

Future<String> ask(String path, [Object? told]) async {
  final line = await HttpClient().postUrl(Uri.parse('http://127.0.0.1:9099/$path'));
  if (told != null) line.add(utf8.encode(json.encode(told)));
  return utf8.decodeStream(await line.close());
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SemanticsBinding.instance.ensureSemantics();
  final before = FlutterError.onError;
  FlutterError.onError = (details) {
    ask('ready', {'error': details.exceptionAsString().split('\n').take(6).join(' | ')});
    before?.call(details);
  };
  runApp(const Check());
}

class Check extends StatefulWidget {
  const Check({super.key});

  @override
  State<Check> createState() => _CheckState();
}

class _CheckState extends State<Check> with WidgetsBindingObserver {
  String? _page;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _show();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _show() async {
    final name = await ask('page');
    setState(() => _page = name.trim());
    await WidgetsBinding.instance.endOfFrame;
    await ask('ready', {'page': _page});
  }

  @override
  void didChangeMetrics() {
    final view = View.of(context);
    if (view.viewInsets.bottom > 0) {
      ask('keyboard', {'top': (view.physicalSize.height - view.viewInsets.bottom) / view.devicePixelRatio, 'scale': view.devicePixelRatio});
    }
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    home: pages[_page] ?? const SizedBox(),
  );
}
