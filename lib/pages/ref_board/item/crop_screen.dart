import 'dart:io';
import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';

double _cl(double v, double lo, double hi) => math.min(math.max(v, lo), hi);

enum _Grab { none, move, tl, tr, bl, br, top, bottom, left, right }

class CropScreen extends StatefulWidget {
  const CropScreen({super.key, required this.file, this.initial});
  final File file;
  final Rect? initial; // normalised 0..1

  @override
  State<CropScreen> createState() => _CropScreenState();
}

class _CropScreenState extends State<CropScreen> {
  static const _slop = 30.0, _minPx = 48.0, _pad = 24.0;
  static const _presets = <(String, double?)>[
    ('Free', null), ('Original', -1.0), ('1:1', 1.0), ('4:5', 4 / 5), ('3:4', 3 / 4),
    ('2:3', 2 / 3), ('9:16', 9 / 16), ('5:4', 5 / 4), ('4:3', 4 / 3), ('3:2', 3 / 2),
    ('16:9', 16 / 9),
  ];

  Size? _imgSize; // image pixels
  Rect _n = const Rect.fromLTWH(0, 0, 1, 1); // crop, normalised
  double? _ratio; // width/height; null = free
  String _preset = 'Free';
  _Grab _grab = _Grab.none;
  Rect _startPx = Rect.zero;
  Offset _dragStart = Offset.zero;
  Size _area = Size.zero; // displayed image size, pixels

  @override
  void initState() {
    super.initState();
    if (widget.initial != null) _n = widget.initial!;
    _loadSize();
  }

  Future<void> _loadSize() async {
    final im = await decodeImageFromList(await widget.file.readAsBytes());
    final s = Size(im.width.toDouble(), im.height.toDouble());
    im.dispose();
    if (mounted) setState(() => _imgSize = s);
  }

  Rect get _px => Rect.fromLTRB(_n.left * _area.width, _n.top * _area.height,
      _n.right * _area.width, _n.bottom * _area.height);

  _Grab _hit(Offset p, Rect r) {
    bool near(Offset q) => (p - q).distance <= _slop;
    if (near(r.topLeft)) return _Grab.tl;
    if (near(r.topRight)) return _Grab.tr;
    if (near(r.bottomLeft)) return _Grab.bl;
    if (near(r.bottomRight)) return _Grab.br;
    if (_ratio == null) { // edge handles only when the ratio is free
      if ((p.dy - r.top).abs() <= _slop && p.dx > r.left && p.dx < r.right) return _Grab.top;
      if ((p.dy - r.bottom).abs() <= _slop && p.dx > r.left && p.dx < r.right) return _Grab.bottom;
      if ((p.dx - r.left).abs() <= _slop && p.dy > r.top && p.dy < r.bottom) return _Grab.left;
      if ((p.dx - r.right).abs() <= _slop && p.dy > r.top && p.dy < r.bottom) return _Grab.right;
    }
    return r.contains(p) ? _Grab.move : _Grab.none;
  }

  ({Offset anchor, Offset dir, Offset corner}) _cornerInfo(Rect r, _Grab g) => switch (g) {
        _Grab.tl => (anchor: r.bottomRight, dir: const Offset(-1, -1), corner: r.topLeft),
        _Grab.tr => (anchor: r.bottomLeft, dir: const Offset(1, -1), corner: r.topRight),
        _Grab.bl => (anchor: r.topRight, dir: const Offset(-1, 1), corner: r.bottomLeft),
        _ => (anchor: r.topLeft, dir: const Offset(1, 1), corner: r.bottomRight),
      };

  Rect _resizeCorner(Offset anchor, Offset dir, Offset pointer) {
    final maxW = dir.dx > 0 ? _area.width - anchor.dx : anchor.dx;
    final maxH = dir.dy > 0 ? _area.height - anchor.dy : anchor.dy;
    var w = _cl((pointer.dx - anchor.dx) * dir.dx, _minPx, maxW);
    var h = _cl((pointer.dy - anchor.dy) * dir.dy, _minPx, maxH);
    final ratio = _ratio;
    if (ratio != null) {
      w = _cl(math.max(w, h * ratio), _minPx, math.min(maxW, maxH * ratio));
      h = w / ratio;
    }
    return Rect.fromPoints(anchor, anchor + Offset(w * dir.dx, h * dir.dy));
  }

  void _update(Offset pos) {
    final a = _area;
    final d = pos - _dragStart;
    var r = _startPx;
    switch (_grab) {
      case _Grab.none:
        return;
      case _Grab.move:
        final s = r.shift(d);
        final dx = s.left < 0 ? -s.left : (s.right > a.width ? a.width - s.right : 0.0);
        final dy = s.top < 0 ? -s.top : (s.bottom > a.height ? a.height - s.bottom : 0.0);
        r = s.shift(Offset(dx, dy));
      case _Grab.tl || _Grab.tr || _Grab.bl || _Grab.br:
        final c = _cornerInfo(_startPx, _grab);
        r = _resizeCorner(c.anchor, c.dir, c.corner + d);
      case _Grab.top:
        r = Rect.fromLTRB(r.left, _cl(r.top + d.dy, 0, r.bottom - _minPx), r.right, r.bottom);
      case _Grab.bottom:
        r = Rect.fromLTRB(r.left, r.top, r.right, _cl(r.bottom + d.dy, r.top + _minPx, a.height));
      case _Grab.left:
        r = Rect.fromLTRB(_cl(r.left + d.dx, 0, r.right - _minPx), r.top, r.right, r.bottom);
      case _Grab.right:
        r = Rect.fromLTRB(r.left, r.top, _cl(r.right + d.dx, r.left + _minPx, a.width), r.bottom);
    }
    setState(() => _n = Rect.fromLTRB(
        r.left / a.width, r.top / a.height, r.right / a.width, r.bottom / a.height));
  }

  void _down(Offset local) {
    _startPx = _px;
    _dragStart = local - const Offset(_pad, _pad); // convert to image coordinates
    _grab = _hit(_dragStart, _startPx);
  }

  void _move(Offset local) => _update(local - const Offset(_pad, _pad));

  void _setRatio(double? ratio) {
    setState(() {
      _ratio = ratio;
      final s = _imgSize;
      if (ratio == null || s == null) return;
      // largest rect with this ratio that fits, centred on the current crop
      var w = s.width, h = s.width / ratio;
      if (h > s.height) { h = s.height; w = s.height * ratio; }
      final nw = w / s.width, nh = h / s.height;
      _n = Rect.fromLTWH(_cl(_n.center.dx - nw / 2, 0, 1 - nw),
          _cl(_n.center.dy - nh / 2, 0, 1 - nh), nw, nh);
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = _imgSize;
    final primary = Theme.of(context).colorScheme.primary;
    return Scaffold(
      appBar: AppBar(
        title: Text(s == null
            ? 'Crop'
            : '${(_n.width * s.width).round()} × ${(_n.height * s.height).round()} px'),
        actions: [
          TextButton(
            onPressed: () => setState(() {
              _n = const Rect.fromLTWH(0, 0, 1, 1);
              _ratio = null;
              _preset = 'Free';
            }),
            child: const Text('Reset'),
          ),
          TextButton(
            onPressed: s == null ? null : () => Navigator.pop(context, _n),
            child: const Text('Apply'),
          ),
        ],
      ),
      body: s == null
          ? const Center(child: CircularProgressIndicator())
          : Column(children: [
              Expanded(
                child: LayoutBuilder(builder: (context, c) {
                  final fit = applyBoxFit(BoxFit.contain, s,
                          Size(c.maxWidth - 2 * _pad, c.maxHeight - 2 * _pad)).destination;
                  _area = fit;
                  return Center(
                    child: SizedBox(
                      width: fit.width + 2 * _pad,
                      height: fit.height + 2 * _pad,
                      child: Listener(
                        behavior: HitTestBehavior.opaque,
                        onPointerDown: (e) => _down(e.localPosition),
                        onPointerMove: (e) => _move(e.localPosition),
                        onPointerUp: (_) => _grab = _Grab.none,
                        onPointerCancel: (_) => _grab = _Grab.none,
                        child: Stack(children: [
                          Positioned(
                            left: _pad, top: _pad, width: fit.width, height: fit.height,
                            child: Image.file(widget.file, fit: BoxFit.fill),
                          ),
                          Positioned.fill(
                            child: CustomPaint(painter: _CropPainter(_px, primary, _pad)),
                          ),
                        ]),
                      ),
                    ),
                  );
                }),
              ),
              SizedBox(
                height: 56,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  children: [
                    for (final (label, v) in _presets)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
                        child: ChoiceChip(
                          label: Text(label),
                          selected: _preset == label,
                          onSelected: (_) {
                            _preset = label;
                            _setRatio(v == -1 ? s.width / s.height : v);
                          },
                        ),
                      ),
                  ],
                ),
              ),
            ]),
    );
  }
}

class _CropPainter extends CustomPainter {
  _CropPainter(this.crop, this.accent, this.pad);
  final Rect crop; // pixels, relative to the image
  final Color accent;
  final double pad;

  @override
  void paint(Canvas canvas, Size full) {
    canvas.translate(pad, pad);
    final size = Size(full.width - 2 * pad, full.height - 2 * pad);
    final dim = Paint()..color = Colors.black54;
    canvas.drawRect(Rect.fromLTRB(0, 0, size.width, crop.top), dim);
    canvas.drawRect(Rect.fromLTRB(0, crop.bottom, size.width, size.height), dim);
    canvas.drawRect(Rect.fromLTRB(0, crop.top, crop.left, crop.bottom), dim);
    canvas.drawRect(Rect.fromLTRB(crop.right, crop.top, size.width, crop.bottom), dim);

    final grid = Paint()..color = Colors.white54..strokeWidth = 1;
    for (var i = 1; i < 3; i++) {
      final x = crop.left + crop.width * i / 3, y = crop.top + crop.height * i / 3;
      canvas.drawLine(Offset(x, crop.top), Offset(x, crop.bottom), grid);
      canvas.drawLine(Offset(crop.left, y), Offset(crop.right, y), grid);
    }
    canvas.drawRect(
        crop,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5);
    for (final p in [crop.topLeft, crop.topRight, crop.bottomLeft, crop.bottomRight]) {
      canvas.drawCircle(p, 9, Paint()..color = Colors.white);
      canvas.drawCircle(p, 6, Paint()..color = accent);
    }
  }

  @override
  bool shouldRepaint(_CropPainter old) => old.crop != crop;
}