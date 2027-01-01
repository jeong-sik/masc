// The Dart of what people write in, move or choose from. It goes with the screens that have
// such a field, and is all that needs the Material of Flutter.

export const ENTRIES = `// The fields of the design that people write in, its sliders and its lists. They are those of Material without its look.
import 'package:material_ui/material_ui.dart';

import 'design_words.dart';

/// Material asks what is around it for its words and for something to draw on. An app may have neither.
class _OnMaterial extends StatelessWidget {
  const _OnMaterial({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final whole = Material(type: MaterialType.transparency, child: child);
    final words = Localizations.of<MaterialLocalizations>(
      context,
      MaterialLocalizations,
    );
    if (words != null) return whole;
    return Localizations.override(
      context: context,
      delegates: GlobalMaterialLocalizations.delegates,
      child: whole,
    );
  }
}

/// A field to write in. [hint] shows as long as nothing stands in it, and [label] is what it is called for whoever
/// does not see it.
class Field extends StatelessWidget {
  const Field(
    this.controller,
    this.face, {
    super.key,
    required this.size,
    required this.line,
    required this.ink,
    this.tracking = 0,
    this.lined = TextDecoration.none,
    this.linedInk,
    this.even = false,
    this.italic = false,
    this.hint,
    this.hintInk,
    this.isLong = false,
    this.isSecret = false,
    this.isEnabled = true,
    this.label,
    this.padding = EdgeInsets.zero,
  });

  final TextEditingController controller;
  final Face face;
  final double size;
  final double line;
  final Color ink;
  final double tracking;
  final TextDecoration lined;
  final Color? linedInk;
  final bool even;
  final bool italic;
  final String? hint;
  final Color? hintInk;

  /// Whether what somebody writes goes on in the next line.
  final bool isLong;

  /// Whether what somebody writes shows as dots.
  final bool isSecret;

  /// Whether anybody can write in it.
  final bool isEnabled;
  final String? label;

  /// What it keeps free around its words. A tap there is one on the field.
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final style = lettering(
      face,
      size,
      line,
      ink,
      tracking: tracking,
      lined: lined,
      linedInk: linedInk,
      even: even,
      italic: italic,
    );
    return MergeSemantics(
      child: Semantics(
        label: label,
        child: _OnMaterial(
          child: TextField(
            controller: controller,
            enabled: isEnabled,
            style: style,
            cursorColor: ink,
            obscureText: isSecret,
            maxLines: isLong ? null : 1,
            expands: isLong,
            textAlignVertical: TextAlignVertical.top,
            decoration: InputDecoration(
              isCollapsed: true,
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              disabledBorder: InputBorder.none,
              contentPadding: padding,
              hintText: hint,
              hintStyle: style.copyWith(color: hintInk),
              hintMaxLines: isLong ? null : 1,
            ),
          ),
        ),
      ),
    );
  }
}

/// A list that opens where somebody touches it. [child] is how it looks while it is closed, with what is [chosen].
class Choice extends StatelessWidget {
  const Choice({
    super.key,
    required this.chosen,
    required this.offers,
    required this.onChanged,
    this.isEnabled = true,
    this.label,
    required this.child,
  });

  final String chosen;
  final List<String> offers;
  final ValueChanged<String> onChanged;

  /// Whether anybody can open it.
  final bool isEnabled;

  /// What it is called for whoever does not see it.
  final String? label;
  final Widget child;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Semantics(
      button: true,
      enabled: isEnabled,
      label: label,
      value: label == null ? null : chosen,
      child: _OnMaterial(
        child: PopupMenuButton<String>(
          initialValue: chosen,
          onSelected: onChanged,
          enabled: isEnabled,
          tooltip: '',
          itemBuilder: (context) => [
            for (final offer in offers)
              PopupMenuItem(value: offer, child: Text(offer)),
          ],
          child: label == null ? child : ExcludeSemantics(child: child),
        ),
      ),
    ),
  );
}

/// Something to move from one end to the other.
class Slide extends StatelessWidget {
  const Slide({
    super.key,
    required this.value,
    required this.onChanged,
    this.from = 0,
    this.to = 100,
    this.isEnabled = true,
    this.tint = const Color(0xFF0075FF),
    this.label,
  });

  final double value;
  final ValueChanged<double> onChanged;
  final double from;
  final double to;

  /// Whether anybody can move it.
  final bool isEnabled;
  final Color tint;
  final String? label;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Semantics(
      label: label,
      child: _OnMaterial(
        child: SliderTheme(
          data: const SliderThemeData(
            trackHeight: 4,
            trackShape: RoundedRectSliderTrackShape(),
            thumbShape: RoundSliderThumbShape(enabledThumbRadius: 8),
            overlayShape: RoundSliderOverlayShape(overlayRadius: 8),
          ),
          child: Slider(
            value: value.clamp(from, to).toDouble(),
            onChanged: isEnabled ? onChanged : null,
            min: from,
            max: to,
            activeColor: tint,
            inactiveColor: const Color(0xFFEFEFEF),
            padding: EdgeInsets.zero,
          ),
        ),
      ),
    ),
  );
}
`
