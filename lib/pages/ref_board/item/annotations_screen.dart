import 'dart:async';
import 'dart:io';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photo_sync/models/app_settings_models.dart';
import 'package:photo_sync/provider/ref_providers.dart';
import 'package:photo_sync/services/annotations_service.dart';
import 'package:photo_sync/services/crop_service.dart';
import 'package:photo_sync/services/storage_service.dart';
import 'package:photo_sync/services/sync.dart';
import 'package:uuid/uuid.dart';
// + your imports: annotations.dart, RefItem, refDaoProvider, syncServiceProvider, parseCrop (crop_service.dart)

enum Tool { pen, highlighter, line, arrow, rect, ellipse, text, eraser }

const _toolIcons = {
  Tool.pen: Icons.edit,
  Tool.highlighter: Icons.highlight,
  Tool.line: Icons.horizontal_rule,
  Tool.arrow: Icons.arrow_right_alt,
  Tool.rect: Icons.crop_square,
  Tool.ellipse: Icons.circle_outlined,
  Tool.text: Icons.text_fields,
  Tool.eraser: Icons.layers_clear,
};

ShapeKind _kindOf(Tool t) => switch (t) {
      Tool.pen => ShapeKind.pen,
      Tool.highlighter => ShapeKind.highlighter,
      Tool.line => ShapeKind.line,
      Tool.arrow => ShapeKind.arrow,
      Tool.rect => ShapeKind.rect,
      Tool.ellipse => ShapeKind.ellipse,
      _ => ShapeKind.text,
    };

class AnnotateScreen extends ConsumerStatefulWidget {
  const AnnotateScreen({super.key, required this.item, required this.file});
  final RefItem item;
  final File file; // the item's current image (the cropped one if it has a crop)

  @override
  ConsumerState<AnnotateScreen> createState() => _AnnotateScreenState();
}

class _AnnotateScreenState extends ConsumerState<AnnotateScreen> {
  static const _uuid = Uuid();
  static const _colors = [0xFFE53935, 0xFFFFC107, 0xFF43A047, 0xFF1E88E5, 0xFFFFFFFF, 0xFF000000];
  static const _defaultSizes = {
    Tool.pen: 0.004, Tool.highlighter: 0.014, Tool.line: 0.004, Tool.arrow: 0.005,
    Tool.rect: 0.004, Tool.ellipse: 0.004, Tool.text: 0.035, Tool.eraser: 0.004,
  };

  late final _dao = ref.read(refDaoProvider);
  late final _syncF = ref.read(syncServiceProvider.future);
  late final _ctl = AnnotationController(onChanged: _scheduleSave);
  late final Rect _crop = parseCrop(widget.item.cropJson) ?? const Rect.fromLTWH(0, 0, 1, 1);
  final _textCtl = TextEditingController();

  Size? _imgSize;
  FrameMap? _map; // refreshed in build; the pointer handlers read it
  Tool _tool = Tool.pen;
  int _color = _colors.first;
  final _sizes = Map<Tool, double>.of(_defaultSizes);
  List<double> _pad = const [0.0, 0.0, 0.0, 0.0];
  bool _grid = false, _loaded = false, _dirty = false;
  Timer? _timer;
  int? _pointer;
  Offset? _downPx;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _save(); // flush pending changes using only captured objects
    _ctl.dispose();
    _textCtl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final row = await _dao.watchAnnotation(widget.item.id).first;
    final doc = AnnotationDoc.parse(row?.shapesJson);
    final im = await decodeImageFromList(await widget.file.readAsBytes());
    final size = Size(im.width.toDouble(), im.height.toDouble());
    im.dispose();
    if (!mounted) return;
    _pad = doc.pad;
    _ctl.load(doc.shapes);
    setState(() { _imgSize = size; _loaded = true; });
  }

  void _scheduleSave() {
    _dirty = true;
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 800), _save);
  }

  void _save() {
    _timer?.cancel();
    if (!_dirty) return;
    _dirty = false;
    _dao
        .saveAnnotation(widget.item.id, AnnotationDoc(_ctl.shapes, pad: _pad).encode())
        .then((_) => _syncF.then((s) => s.run()).catchError((_) {}))
        .ignore();
  }

  // ---------- pointer input (mouse, touch and stylus all arrive here) ----------

  Offset _clamp(Rect r, Offset p) => Offset(
      p.dx.clamp(r.left, r.right).toDouble(), p.dy.clamp(r.top, r.bottom).toDouble());

  void _down(PointerDownEvent e) {
    final m = _map;
    if (m == null || !_loaded || _pointer != null) return; // a second finger is ignored
    if (e.kind == PointerDeviceKind.mouse && e.buttons != kPrimaryButton) return;
    if (!m.dst.inflate(8).contains(e.localPosition)) return;
    _pointer = e.pointer;
    final px = _clamp(m.dst, e.localPosition);
    _downPx = px;
    _ctl.beginGesture();
    if (_tool == Tool.eraser) { _erase(px); return; }
    if (_tool == Tool.text) return; // placed on pointer-up
    _ctl.setDraft(Shape(
      id: _uuid.v4(),
      kind: _kindOf(_tool),
      color: _color,
      width: _sizes[_tool]!,
      points: [m.fromPx(px)], // growable on purpose: pen strokes append in place
    ));
  }

  void _move(PointerMoveEvent e) {
    final m = _map;
    if (m == null || e.pointer != _pointer) return;
    final px = _clamp(m.dst, e.localPosition);
    if (_tool == Tool.eraser) { _erase(px); return; }
    final d = _ctl.draft;
    if (d == null) return;
    switch (d.kind) {
      case ShapeKind.pen || ShapeKind.highlighter:
        if ((px - m.toPx(d.points.last)).distance >= 2) {
          d.points.add(m.fromPx(px));
          _ctl.touch();
        }
      case ShapeKind.text:
        break;
      default:
        _ctl.setDraft(d.withPoints([d.points.first, m.fromPx(px)]));
    }
  }

  void _up(PointerEvent e) {
    final m = _map;
    if (m == null || e.pointer != _pointer) return;
    _pointer = null;
    final start = _downPx;
    _downPx = null;
    if (e is PointerCancelEvent) { _ctl.setDraft(null); return; }
    if (_tool == Tool.eraser) return;
    if (_tool == Tool.text) {
      final px = _clamp(m.dst, e.localPosition);
      if (start != null && (px - start).distance < 8) _promptText(m.fromPx(px));
      return;
    }
    final d = _ctl.draft;
    _ctl.setDraft(null);
    if (d == null) return;
    final isStroke = d.kind == ShapeKind.pen || d.kind == ShapeKind.highlighter;
    final tiny = !isStroke &&
        (m.toPx(d.points.last) - m.toPx(d.points.first)).distance < 4;
    if (!tiny) _ctl.add(d);
  }

  void _erase(Offset px) {
    final m = _map!;
    _ctl.removeWhere((s) => s.hits(px, m, 10));
  }

  Future<void> _promptText(Offset at) async {
    _textCtl.clear();
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add text'),
        content: TextField(
          controller: _textCtl,
          autofocus: true,
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, _textCtl.text), child: const Text('Add')),
        ],
      ),
    );
    final t = text?.trim();
    if (t == null || t.isEmpty || !mounted) return;
    _ctl.beginGesture();
    _ctl.add(Shape(
        id: _uuid.v4(), kind: ShapeKind.text, color: _color,
        width: _sizes[Tool.text]!, points: [at], text: t));
  }

  // ---------- UI ----------

  Widget _canvas(Size size) => LayoutBuilder(builder: (context, c) {
        final fit = applyBoxFit(
                BoxFit.contain, size, Size(c.maxWidth - 16, c.maxHeight - 16))
            .destination;
        final dst = Rect.fromLTWH((c.maxWidth - fit.width) / 2,
            (c.maxHeight - fit.height) / 2, fit.width, fit.height);
        final map = _map = FrameMap(_crop, dst);
        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: _down,
          onPointerMove: _move,
          onPointerUp: _up,
          onPointerCancel: _up,
          child: Stack(children: [
            Positioned.fromRect(
              rect: dst,
              child: Image.file(widget.file, fit: BoxFit.fill, gaplessPlayback: true),
            ),
            Positioned.fill(
              child: CustomPaint(painter: AnnotationPainter(map: map, ctl: _ctl, grid: _grid)),
            ),
          ]),
        );
      });

  Widget _toolbar() {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.all(8),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Wrap(spacing: 4, runSpacing: 4, alignment: WrapAlignment.center, children: [
          for (final t in Tool.values)
            IconButton(
              tooltip: t.name,
              style: _tool == t
                  ? IconButton.styleFrom(backgroundColor: scheme.primaryContainer)
                  : null,
              icon: Icon(_toolIcons[t]),
              onPressed: () => setState(() => _tool = t),
            ),
        ]),
        Row(children: [
          for (final col in _colors)
            GestureDetector(
              onTap: () => setState(() => _color = col),
              child: Container(
                margin: const EdgeInsets.all(4),
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: Color(col),
                  shape: BoxShape.circle,
                  border: Border.all(
                      color: _color == col ? scheme.primary : Colors.white24,
                      width: _color == col ? 3 : 1),
                ),
              ),
            ),
          Expanded(
            child: Slider(
              min: 0.001,
              max: 0.06,
              value: (_sizes[_tool] ?? 0.004).clamp(0.001, 0.06).toDouble(),
              onChanged: _tool == Tool.eraser
                  ? null
                  : (v) => setState(() => _sizes[_tool] = v),
            ),
          ),
        ]),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = _imgSize;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): _ctl.undo,
        const SingleActivator(LogicalKeyboardKey.keyY, control: true): _ctl.redo,
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true, shift: true): _ctl.redo,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Annotate'),
            actions: [
              IconButton(
                tooltip: 'Thirds guide',
                icon: Icon(_grid ? Icons.grid_on : Icons.grid_off),
                onPressed: () => setState(() => _grid = !_grid),
              ),
              ListenableBuilder(
                listenable: _ctl,
                builder: (context, _) => Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(
                      tooltip: 'Undo',
                      icon: const Icon(Icons.undo),
                      onPressed: _ctl.canUndo ? _ctl.undo : null),
                  IconButton(
                      tooltip: 'Redo',
                      icon: const Icon(Icons.redo),
                      onPressed: _ctl.canRedo ? _ctl.redo : null),
                  IconButton(
                      tooltip: 'Clear all (undoable)',
                      icon: const Icon(Icons.delete_sweep_outlined),
                      onPressed: _ctl.shapes.isEmpty ? null : _ctl.clear),
                ]),
              ),
            ],
          ),
          body: Column(children: [
            Expanded(
              child: size == null
                  ? const Center(child: CircularProgressIndicator())
                  : _canvas(size),
            ),
            _toolbar(),
          ]),
        ),
      ),
    );
  }
}

// show saved annotations anywhere an image is shown

final annotationProvider = StreamProvider.autoDispose.family<AnnotationDoc, String>(
    (ref, id) => ref
        .watch(refDaoProvider)
        .watchAnnotation(id)
        .map((r) => AnnotationDoc.parse(r?.shapesJson)));

/// Wrap an image shown with BoxFit.contain to draw its annotations over it.
class AnnotationOverlay extends ConsumerWidget {
  const AnnotationOverlay({super.key, required this.item, required this.child});
  final RefItem item;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final doc = ref.watch(annotationProvider(item.id)).value;
    final w = item.width, h = item.height;
    if (doc == null || doc.shapes.isEmpty || w == null || h == null) return child;
    return LayoutBuilder(builder: (context, c) {
      final fit = applyBoxFit(BoxFit.contain, Size(w.toDouble(), h.toDouble()), c.biggest)
          .destination;
      final dst = Rect.fromLTWH((c.maxWidth - fit.width) / 2,
          (c.maxHeight - fit.height) / 2, fit.width, fit.height);
      final crop = parseCrop(item.cropJson) ?? const Rect.fromLTWH(0, 0, 1, 1);
      return Stack(fit: StackFit.expand, children: [
        child,
        IgnorePointer(
          child: CustomPaint(
              painter: AnnotationPainter(map: FrameMap(crop, dst), shapes: doc.shapes)),
        ),
      ]);
    });
  }
}

Future<void> annotateItem(BuildContext context, WidgetRef ref, RefItem item) async {
  if (item.kind != 'image' || item.blobHash == null) return;
  final messenger = ScaffoldMessenger.of(context);
  final navigator = Navigator.of(context);
  final storageF = ref.read(storageServiceProvider.future);
  try {
    final storage = await storageF;
    final file = await storage.ensureViewable(item.blobHash!); // downloads a copy if missing
    if (!context.mounted) return;
    await navigator.push(MaterialPageRoute(
        builder: (_) => AnnotateScreen(item: item, file: file)));
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('Could not open: $e')));
  }
}