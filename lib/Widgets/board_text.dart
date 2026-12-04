import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import 'package:photo_sync/models/board_model.dart';

class RichController extends TextEditingController {
  RichController({required List<TextRun> runs, required double base})
      : _sizes = [
          for (final r in runs)
            for (var i = 0; i < r.text.length; i++) r.size,
        ],
        typing = runs.isEmpty ? base : runs.last.size,
        super(text: runs.map((r) => r.text).join());

  final List<double> _sizes;
  double typing; // size given to newly typed characters
  double zoom = 1; // board zoom so spans are drawn at the correct magnification

  double _sizeBefore(int off) {
    if (_sizes.isEmpty) return typing;
    return _sizes[(off - 1).clamp(0, _sizes.length - 1).toInt()];
  }

  @override
  set value(TextEditingValue v) {
    final old = super.value;
    if (v.text != old.text) {
      _resize(old.text, v.text, v.selection.isValid ? v.selection.extentOffset : -1);
    } else if (v.selection != old.selection &&
        v.selection.isValid &&
        v.selection.isCollapsed) {
      typing = _sizeBefore(v.selection.baseOffset); // caret moved: adopt the size there
    }
    super.value = v;
  }

  void _resize(String o, String n, int caret) {
    final cap = math.min(o.length, n.length);
    int s;
    if (caret >= 0 && caret <= n.length && n.length - caret <= cap &&
        o.endsWith(n.substring(caret))) {
      s = n.length - caret; // text after the caret is untouched (typing, pasting, deleting)
    } else {
      s = 0;
      while (s < cap && o.codeUnitAt(o.length - 1 - s) == n.codeUnitAt(n.length - 1 - s)) {
        s++;
      }
    }
    var p = 0;
    final maxP = cap - s;
    while (p < maxP && o.codeUnitAt(p) == n.codeUnitAt(p)) {
      p++;
    }
    final removed = o.length - p - s, inserted = n.length - p - s;
    _sizes.replaceRange(p, p + removed, List<double>.filled(inserted, typing));
  }

  List<TextRun> runs() {
    final t = text;
    final out = <TextRun>[];
    var start = 0;
    for (var i = 1; i <= t.length && _sizes.length == t.length; i++) {
      if (i == t.length || _sizes[i] != _sizes[start]) {
        out.add(TextRun(t.substring(start, i), _sizes[start]));
        start = i;
      }
    }
    return out;
  }

  /// What the size box shows: the selection's size, or null if the selection is mixed.
  double? shownSize() {
    if (_sizes.isEmpty) return typing;
    final s = selection;
    if (s.isValid && !s.isCollapsed) {
      final a = s.start.clamp(0, _sizes.length).toInt();
      final b = s.end.clamp(0, _sizes.length).toInt();
      if (a >= b) return typing;
      final first = _sizes[a];
      for (var i = a + 1; i < b; i++) {
        if (_sizes[i] != first) return null;
      }
      return first;
    }
    final first = _sizes.first;
    return _sizes.every((x) => x == first) ? first : typing;
  }

  /// selection resizes that part
  void applySize(double size) {
    final s = selection;
    if (_sizes.isNotEmpty) {
      if (s.isValid && !s.isCollapsed) {
        final a = s.start.clamp(0, _sizes.length).toInt();
        final b = s.end.clamp(0, _sizes.length).toInt();
        for (var i = a; i < b; i++) {
          _sizes[i] = size;
        }
      } else if (_sizes.every((x) => x == _sizes.first)) {
        for (var i = 0; i < _sizes.length; i++) {
          _sizes[i] = size;
        }
      }
    }
    typing = size;
    notifyListeners();
  }

  @override
  TextSpan buildTextSpan(
      {required BuildContext context, TextStyle? style, required bool withComposing}) {
    final t = text;
    if (t.isEmpty || _sizes.length != t.length) {
      return super.buildTextSpan(context: context, style: style, withComposing: withComposing);
    }
    final children = <TextSpan>[];
    var start = 0;
    for (var i = 1; i <= t.length; i++) {
      if (i == t.length || _sizes[i] != _sizes[start]) {
        children.add(TextSpan(
            text: t.substring(start, i),
            style: TextStyle(fontSize: _sizes[start] * zoom)));
        start = i;
      }
    }
    return TextSpan(style: style, children: children);
  }
}

/// [-]  28  [+], where the number can be typed.
class SizeStepper extends StatefulWidget {
  const SizeStepper({super.key, required this.value, required this.onChanged});
  final double? value; // null = mixed
  final ValueChanged<double> onChanged;

  @override
  State<SizeStepper> createState() => _SizeStepperState();
}

class _SizeStepperState extends State<SizeStepper> {
  final _ctl = TextEditingController();
  final _focus = FocusNode();

  String _fmt(double v) =>
      v == v.roundToDouble() ? v.round().toString() : v.toStringAsFixed(1);

  @override
  void initState() {
    super.initState();
    _sync();
    _focus.addListener(() {
      if (!_focus.hasFocus) _submit(_ctl.text);
    });
  }

  @override
  void didUpdateWidget(SizeStepper old) {
    super.didUpdateWidget(old);
    _sync();
  }

  @override
  void dispose() {
    _ctl.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _sync() {
    if (_focus.hasFocus) return;
    final v = widget.value;
    final t = v == null ? '' : _fmt(v);
    if (_ctl.text != t) _ctl.text = t;
  }

  void _submit(String s) {
    final v = double.tryParse(s.trim().replaceAll(',', '.'));
    if (v == null) {
      _sync();
      return;
    }
    final c = v.clamp(6.0, 400.0).toDouble();
    if (c != widget.value) widget.onChanged(c);
  }

  void _bump(int dir) {
    final cur = widget.value ?? 28;
    final step = cur < 40 ? 2.0 : (cur < 100 ? 4.0 : 10.0);
    widget.onChanged((cur + dir * step).clamp(6.0, 400.0).toDouble());
  }

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
    IconButton(
        tooltip: 'Smaller',
        icon: const Icon(Icons.remove),
        onPressed: () => _bump(-1)),
    SizedBox(
      width: 60,
      child: TextField(
        controller: _ctl,
        focusNode: _focus,
        textAlign: TextAlign.center,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: const InputDecoration(isDense: true, hintText: '—'),
        onSubmitted: _submit,
      ),
    ),
    IconButton(
        tooltip: 'Larger',
        icon: const Icon(Icons.add),
        onPressed: () => _bump(1)),
  ]);
}