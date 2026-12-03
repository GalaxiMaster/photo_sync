import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/widgets.dart';

enum ShapeKind { pen, highlighter, line, arrow, rect, ellipse, text }

/// Maps between original-image-normalised coordinates and screen pixels.
class FrameMap {
  const FrameMap(this.crop, this.dst);
  final Rect crop; // part of the original on screen (normalised); full = Rect.fromLTWH(0,0,1,1)
  final Rect dst;  // where that part is drawn, in pixels

  Offset toPx(Offset o) => Offset(
    dst.left + (o.dx - crop.left) / crop.width * dst.width,
    dst.top + (o.dy - crop.top) / crop.height * dst.height);
  Offset fromPx(Offset p) => Offset(
    crop.left + (p.dx - dst.left) / dst.width * crop.width,
    crop.top + (p.dy - dst.top) / dst.height * crop.height);
  double widthPx(double w) => w * dst.width / crop.width;
}

double _r(double v) => double.parse(v.toStringAsFixed(5));

double _dSeg(Offset q, Offset a, Offset b) {
  final ab = b - a;
  final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
  if (len2 == 0) return (q - a).distance;
  final aq = q - a;
  final t = ((aq.dx * ab.dx + aq.dy * ab.dy) / len2).clamp(0.0, 1.0).toDouble();
  return (q - (a + ab * t)).distance;
}

class Shape {
  const Shape({
    required this.id,
    required this.kind,
    required this.color,
    required this.width,
    required this.points,
    this.text,
  });
  final String id;
  final ShapeKind kind;
  final int color;           // ARGB
  final double width;        // fraction of the original width (font size for text)
  final List<Offset> points; // pen: many; line/arrow/rect/ellipse: start,end; text: anchor
  final String? text;

  Shape withPoints(List<Offset> p) =>
      Shape(id: id, kind: kind, color: color, width: width, points: p, text: text);

  Map<String, dynamic> toJson() => {
        'id': id,
        'k': kind.name,
        'c': color,
        'w': _r(width),
        'p': [for (final o in points) ...[_r(o.dx), _r(o.dy)]],
        if (text != null) 't': text,
      };

  static Shape? fromJson(Map<String, dynamic> j) {
    try {
      final p = [for (final e in j['p'] as List) (e as num).toDouble()];
      return Shape(
        id: j['id'] as String,
        kind: ShapeKind.values.byName(j['k'] as String),
        color: (j['c'] as num).toInt(),
        width: (j['w'] as num).toDouble(),
        points: [for (var i = 0; i + 1 < p.length; i += 2) Offset(p[i], p[i + 1])],
        text: j['t'] as String?,
      );
    } catch (_) {
      return null; // skip one unreadable shape instead of losing the drawing
    }
  }

  /// [q] is in pixels. Used by the eraser.
  bool hits(Offset q, FrameMap m, double tol) {
    if (points.isEmpty) return false;
    final p = [for (final o in points) m.toPx(o)];
    final t = tol + m.widthPx(width) / 2;
    switch (kind) {
      case ShapeKind.pen || ShapeKind.highlighter:
        if (p.length == 1) return (q - p.first).distance <= t;
        for (var i = 0; i < p.length - 1; i++) {
          if (_dSeg(q, p[i], p[i + 1]) <= t) return true;
        }
        return false;
      case ShapeKind.line || ShapeKind.arrow:
        return p.length > 1 && _dSeg(q, p[0], p[1]) <= t;
      case ShapeKind.rect:
        if (p.length < 2) return false;
        final r = Rect.fromPoints(p[0], p[1]);
        return _dSeg(q, r.topLeft, r.topRight) <= t ||
            _dSeg(q, r.topRight, r.bottomRight) <= t ||
            _dSeg(q, r.bottomRight, r.bottomLeft) <= t ||
            _dSeg(q, r.bottomLeft, r.topLeft) <= t;
      case ShapeKind.ellipse:
        if (p.length < 2) return false;
        final r = Rect.fromPoints(p[0], p[1]);
        final a = r.width / 2, b = r.height / 2;
        if (a < 1 || b < 1) return (q - r.center).distance <= t;
        final d = math.sqrt(math.pow((q.dx - r.center.dx) / a, 2) +
            math.pow((q.dy - r.center.dy) / b, 2));
        return (d - 1).abs() * math.min(a, b) <= t;
      case ShapeKind.text:
        final fs = math.max(8.0, m.widthPx(width));
        final box = Rect.fromLTWH(
            p.first.dx, p.first.dy, (text ?? '').length * fs * 0.55, fs * 1.25);
        return box.inflate(tol).contains(q);
    }
  }
}

class AnnotationDoc {
  const AnnotationDoc(this.shapes, {this.pad = const [0.0, 0.0, 0.0, 0.0]});
  final List<Shape> shapes;
  final List<double> pad; // reserved for a future drawable margin; unused for now

  static AnnotationDoc parse(String? s) {
    if (s == null || s.isEmpty) return const AnnotationDoc([]);
    try {
      final j = jsonDecode(s);
      final raw = j is List ? j : ((j as Map)['shapes'] as List? ?? const []); // old default was '[]'
      final pad = j is Map && j['pad'] is List
          ? [for (final e in j['pad'] as List) (e as num).toDouble()]
          : const [0.0, 0.0, 0.0, 0.0];
      return AnnotationDoc(
        raw.map((e) => Shape.fromJson(Map<String, dynamic>.from(e as Map))).whereType<Shape>().toList(),
        pad: pad,
      );
    } catch (_) {
      return const AnnotationDoc([]);
    }
  }

  String encode() => jsonEncode(
      {'v': 1, 'pad': pad, 'shapes': [for (final s in shapes) s.toJson()]});
}

class AnnotationController extends ChangeNotifier {
  AnnotationController({this.onChanged});
  final VoidCallback? onChanged;

  List<Shape> shapes = const [];
  Shape? draft;
  final _undo = <List<Shape>>[], _redo = <List<Shape>>[];
  bool _pushed = false;

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  void load(List<Shape> s) {
    shapes = s;
    _undo.clear();
    _redo.clear();
    notifyListeners();
  }

  /// Call at pointer-down so one drag (even one that erases several shapes) is one undo step.
  void beginGesture() => _pushed = false;

  void _commit(List<Shape> next) {
    if (!_pushed) {
      _undo.add(shapes);
      _redo.clear();
      _pushed = true;
    }
    shapes = next;
    notifyListeners();
    onChanged?.call();
  }

  void setDraft(Shape? s) { draft = s; notifyListeners(); }
  void touch() => notifyListeners();
  void add(Shape s) => _commit([...shapes, s]);

  void removeWhere(bool Function(Shape) test) {
    final next = shapes.where((s) => !test(s)).toList();
    if (next.length != shapes.length) _commit(next);
  }

  void clear() {
    beginGesture();
    if (shapes.isNotEmpty) _commit(const []);
  }

  void undo() {
    if (!canUndo) return;
    _redo.add(shapes);
    shapes = _undo.removeLast();
    draft = null;
    notifyListeners();
    onChanged?.call();
  }

  void redo() {
    if (!canRedo) return;
    _undo.add(shapes);
    shapes = _redo.removeLast();
    draft = null;
    notifyListeners();
    onChanged?.call();
  }
}

class AnnotationPainter extends CustomPainter {
  AnnotationPainter({required this.map, this.ctl, this.shapes = const [], this.grid = false})
      : super(repaint: ctl);
  final FrameMap map;
  final AnnotationController? ctl; // live editing; otherwise paints [shapes]
  final List<Shape> shapes;
  final bool grid;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(map.dst); // bounded: nothing is drawn outside the image
    if (grid) _paintGrid(canvas);
    for (final s in ctl?.shapes ?? shapes) { _draw(canvas, s); }
    final d = ctl?.draft;
    if (d != null) _draw(canvas, d);
    canvas.restore();
  }

  void _paintGrid(Canvas c) {
    final paint = Paint()..color = const Color(0x88FFFFFF)..strokeWidth = 1;
    final r = map.dst;
    for (var i = 1; i < 3; i++) {
      final x = r.left + r.width * i / 3, y = r.top + r.height * i / 3;
      c.drawLine(Offset(x, r.top), Offset(x, r.bottom), paint);
      c.drawLine(Offset(r.left, y), Offset(r.right, y), paint);
    }
  }

  void _draw(Canvas c, Shape s) {
    if (s.points.isEmpty) return;
    final p = [for (final o in s.points) map.toPx(o)];
    final w = math.max(1.0, map.widthPx(s.width));
    final color = Color(s.color);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = w
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    switch (s.kind) {
      case ShapeKind.pen || ShapeKind.highlighter:
        if (s.kind == ShapeKind.highlighter) {
          paint
            ..color = color.withValues(alpha: 0.35)
            ..strokeCap = StrokeCap.square;
        }
        if (p.length == 1) {
          c.drawCircle(p.first, w / 2, paint..style = PaintingStyle.fill);
          return;
        }
        final path = Path()..moveTo(p.first.dx, p.first.dy);
        for (var i = 1; i < p.length - 1; i++) {
          final mid = (p[i] + p[i + 1]) / 2; // smooth through midpoints
          path.quadraticBezierTo(p[i].dx, p[i].dy, mid.dx, mid.dy);
        }
        path.lineTo(p.last.dx, p.last.dy);
        c.drawPath(path, paint);
      case ShapeKind.line || ShapeKind.arrow:
        if (p.length < 2) return;
        c.drawLine(p[0], p[1], paint);
        if (s.kind == ShapeKind.arrow) {
          final dir = (p[1] - p[0]).direction;
          final hl = math.max(w * 4, 14.0);
          for (final a in [dir + math.pi - 0.5, dir + math.pi + 0.5]) {
            c.drawLine(p[1], p[1] + Offset.fromDirection(a, hl), paint);
          }
        }
      case ShapeKind.rect:
        if (p.length >= 2) c.drawRect(Rect.fromPoints(p[0], p[1]), paint);
      case ShapeKind.ellipse:
        if (p.length >= 2) c.drawOval(Rect.fromPoints(p[0], p[1]), paint);
      case ShapeKind.text:
        final tp = TextPainter(
          text: TextSpan(
            text: s.text ?? '',
            style: TextStyle(
              color: color,
              fontSize: math.max(8.0, map.widthPx(s.width)),
              fontWeight: FontWeight.w600,
              shadows: const [Shadow(blurRadius: 3, color: Color(0x99000000))],
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: map.dst.width);
        tp.paint(c, p.first);
    }
  }

  @override
  bool shouldRepaint(AnnotationPainter old) =>
      old.map.dst != map.dst || old.map.crop != map.crop ||
      old.shapes != shapes || old.grid != grid || old.ctl != ctl;
}

/// Burns the annotations into a copy of the image at full resolution (PNG bytes).
Future<Uint8List> renderAnnotated(File image, List<Shape> shapes, Rect crop) async {
  final base = await decodeImageFromList(await image.readAsBytes());
  final size = Size(base.width.toDouble(), base.height.toDouble());
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  canvas.drawImage(base, Offset.zero, Paint());
  AnnotationPainter(map: FrameMap(crop, Offset.zero & size), shapes: shapes)
      .paint(canvas, size);
  final out = await rec.endRecording().toImage(base.width, base.height);
  base.dispose();
  final bytes = (await out.toByteData(format: ui.ImageByteFormat.png))!;
  out.dispose();
  return bytes.buffer.asUint8List();
}