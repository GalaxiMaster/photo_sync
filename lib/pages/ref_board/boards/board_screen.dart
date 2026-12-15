import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photo_sync/Widgets/board_text.dart';
import 'package:photo_sync/models/app_settings_models.dart';
import 'package:photo_sync/models/blob_store.dart';
import 'package:photo_sync/models/board_model.dart';
import 'package:photo_sync/models/db/ref_dao.dart';
import 'package:photo_sync/pages/ref_board/item/annotations_screen.dart';
import 'package:photo_sync/provider/ref_providers.dart';
import 'package:photo_sync/services/annotations_service.dart';
import 'package:photo_sync/services/crop_service.dart';
import 'package:photo_sync/services/sync.dart';
import 'package:uuid/uuid.dart';
import 'package:pasteboard/pasteboard.dart';

// todo move providers out to their own file probably
final boardItemsProvider = StreamProvider.autoDispose<Map<String, RefItem>>((ref) =>
    ref.watch(refDaoProvider).watchLibrary().map((l) => {for (final i in l) i.id: i}));

final boardAnnProvider = StreamProvider.family<AnnotationDoc, String>((ref, id) =>
    ref.watch(refDaoProvider).watchAnnotation(id).map((r) => AnnotationDoc.parse(r?.shapesJson)));

final boardsProvider = StreamProvider.autoDispose<List<RefBoard>>(
    (ref) => ref.watch(refDaoProvider).watchBoards());

enum _Mode { none, move, resize, marquee, pan, pinch, ink, erase }
enum InkTool { pen, highlighter, line, arrow, rect, ellipse, eraser }

const _hdr = 44.0; // frame title bar height, in board units
const _groupFont = 22.0; // frame title font size, in board units

TextStyle _textStyle(double size) =>
    TextStyle(color: Colors.white, fontSize: size, letterSpacing: 0, height: 1.25);

class BoardScreen extends ConsumerStatefulWidget {
  const BoardScreen({super.key, required this.boardId});
  final String boardId;

  @override
  ConsumerState<BoardScreen> createState() => _BoardScreenState();
}

class _BoardScreenState extends ConsumerState<BoardScreen> {
  static const _uuid = Uuid();
  static const _inkColors = [0xFFE53935, 0xFFFFC107, 0xFF43A047, 0xFF1E88E5, 0xFFFFFFFF, 0xFF000000];

  late final RefDao _dao;
  late final Future<SyncService> _syncF;
  final _focus = FocusNode();
  final _editFocus = FocusNode();

  BlobStore? _store;
  String _title = 'Board';
  List<BoardNode> _nodes = [];
  List<dynamic> _edges = const [];
  final _sel = <String>{};
  final _undo = <List<BoardNode>>[];
  final _redo = <List<BoardNode>>[];

  // view: screen = (board - _pan) * _z
  Offset _pan = Offset.zero;
  double _z = 1;
  Size _canvas = Size.zero;

  bool _loaded = false, _dirty = false, _showAnn = true;
  bool _hand = Platform.isAndroid || Platform.isIOS; // one-finger drag pans on touch
  Timer? _timer;

  // inline text editing
  String? _editing;
  RichController? _editCtl;
  bool _editPushed = false;

  // drawing on the board
  bool _draw = false;
  InkTool _inkTool = InkTool.pen;
  int _inkColor = _inkColors.first;
  double _inkPx = 3;
  Shape? _ink;
  bool _erasePushed = false;

  // gesture state
  final _ptrs = <int, Offset>{};
  _Mode _mode = _Mode.none;
  Offset _downPx = Offset.zero;
  bool _moved = false;
  Map<String, Offset> _startPos = {};
  String? _rsId;
  Offset _rsAnchor = Offset.zero, _rsDir = Offset.zero;
  Size _rsSize0 = Size.zero;
  Offset? _mqStart, _mqNow;
  Set<String> _mqBase = {};
  double _pinchD0 = 1, _pinchZ0 = 1, _pzScale = 1;
  Offset _pinchBoard0 = Offset.zero;
  Duration _lastDownT = Duration.zero;
  Offset _lastDownPx = Offset.zero;
  String? _lastDownNode;

  Offset? _hover; // mouse position on the canvas, used as the paste target

  List<BoardNode> get _selected => [for (final n in _nodes) if (_sel.contains(n.id)) n];

  @override
  void initState() {
    super.initState();
    _dao = ref.read(refDaoProvider);
    _syncF = ref.read(syncServiceProvider.future);
    _load();
  }

  @override
  void dispose() {
    _save(); // flush pending changes
    _timer?.cancel();
    _editCtl?.removeListener(_onEdit);
    _editCtl?.dispose();
    _focus.dispose();
    _editFocus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final store = await BlobStore.open();
      final row = await _dao.getBoard(widget.boardId);
      final doc = BoardDoc.parse(row?.canvasJson);
      if (!mounted) return;
      setState(() {
        _store = store;
        _title = row?.title ?? 'Board';
        _nodes = doc.nodes;
        _normalizeZ();
        _edges = doc.edges;
        _loaded = true;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _heal();
        _fit();
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Could not open this board: $e')));
      Navigator.pop(context);
    }
  }

  /// Frames always sit behind everything else.
  void _normalizeZ() {
    _nodes = [
      ..._nodes.where((n) => n.type == 'group'),
      ..._nodes.where((n) => n.type != 'group'),
    ];
  }

  // saving and history

  void _scheduleSave() {
    _dirty = true;
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 800), _save);
  }

  void _save() {
    _timer?.cancel();
    if (!_dirty) return;
    _dirty = false;
    final json = BoardDoc(_nodes, _edges).encode();
    _dao.saveBoardCanvas(widget.boardId, json)
        .then((_) => _syncF.then((s) => s.run()).catchError((_) {}))
        .ignore();
  }

  void _changed() {
    setState(() {});
    _scheduleSave();
  }

  List<BoardNode> _snapshot() => [for (final n in _nodes) n.copy()];

  void _push() {
    _undo.add(_snapshot());
    if (_undo.length > 100) _undo.removeAt(0);
    _redo.clear();
  }

  void _undoOp() {
    _endEdit();
    if (_undo.isEmpty) return;
    _redo.add(_snapshot());
    _nodes = _undo.removeLast();
    _sel.removeWhere((id) => !_nodes.any((n) => n.id == id));
    _changed();
  }

  void _redoOp() {
    _endEdit();
    if (_redo.isEmpty) return;
    _undo.add(_snapshot());
    _nodes = _redo.removeLast();
    _sel.removeWhere((id) => !_nodes.any((n) => n.id == id));
    _changed();
  }

  /// After an item is re-cropped its shape changes; keep each node's width and fix the height.
  void _heal() {
    final items = ref.read(boardItemsProvider).value;
    if (items == null) return;
    var changed = false;
    for (final n in _nodes) {
      if (n.item == null) continue;
      final it = items[n.item];
      final w = it?.width, h = it?.height;
      if (w == null || h == null || w <= 0 || h <= 0) continue;
      final aspect = w / h;
      if ((n.w / n.h - aspect).abs() > aspect * 0.01) {
        n.h = n.w / aspect;
        changed = true;
      }
    }
    if (changed) _changed();
  }

  // view

  Offset _toScreen(Offset b) => (b - _pan) * _z;
  Offset _toBoard(Offset s) => s / _z + _pan;
  Rect _screenRect(BoardNode n) => Rect.fromPoints(_toScreen(n.rect.topLeft), _toScreen(n.rect.bottomRight));

  void _zoomAt(Offset screen, double factor) {
    final before = _toBoard(screen);
    final z = (_z * factor).clamp(0.05, 8.0).toDouble();
    setState(() {
      _z = z;
      _pan = before - screen / z;
    });
  }

  void _fit() {
    if (_nodes.isEmpty || _canvas.isEmpty) return;
    var r = _nodes.first.rect;
    for (final n in _nodes.skip(1)) {
      r = r.expandToInclude(n.rect);
    }
    final z = math
        .min(_canvas.width / (r.width + 80), _canvas.height / (r.height + 80))
        .clamp(0.05, 1.5)
        .toDouble();
    setState(() {
      _z = z;
      _pan = r.center - Offset(_canvas.width, _canvas.height) / 2 / z;
    });
  }

  // hit testing 

  bool _inside(BoardNode g, BoardNode n) =>
      n.id != g.id &&
      n.x >= g.x - 0.5 &&
      n.y >= g.y - 0.5 &&
      n.x + n.w <= g.x + g.w + 0.5 &&
      n.y + n.h <= g.y + g.h + 0.5;

  /// The selection plus everything inside any selected frame.
  Set<String> _moveSet() {
    final ids = <String>{..._sel};
    for (final g in _nodes) {
      if (g.type == 'group' && _sel.contains(g.id)) {
        for (final n in _nodes) {
          if (_inside(g, n)) ids.add(n.id);
        }
      }
    }
    return ids;
  }

  BoardNode? _nodeAt(Offset board) {
    for (final n in _nodes.reversed) {
      switch (n.type) {
        case 'group':
          // only the title bar and the border are clickable; the inside is see-through
          final r = n.rect;
          if (!r.contains(board)) continue;
          final edge = 8 / _z;
          if (board.dy <= r.top + _hdr ||
              board.dx <= r.left + edge ||
              board.dx >= r.right - edge ||
              board.dy >= r.bottom - edge) {
            return n;
          }
        case 'ink':
          // precise: only the stroke itself
          final s = n.shape;
          if (s != null &&
              s.hits(board, FrameMap(const Rect.fromLTWH(0, 0, 1, 1), n.rect), 10 / _z)) {
            return n;
          }
        default:
          if (n.rect.contains(board)) return n;
      }
    }
    return null;
  }

  bool _marqueeHit(BoardNode n, Rect r) => n.type == 'group'
      ? (r.contains(n.rect.topLeft) && r.contains(n.rect.bottomRight)) // whole frame only
      : n.rect.overlaps(r);

  ({BoardNode node, Offset anchor, Offset dir})? _handleAt(Offset screen) {
    if (_sel.length != 1) return null;
    final n = _nodes.where((x) => x.id == _sel.first).firstOrNull;
    if (n == null) return null;
    final r = _screenRect(n);
    final corners = <(Offset, Offset)>[
      (r.topLeft, const Offset(-1, -1)),
      (r.topRight, const Offset(1, -1)),
      (r.bottomLeft, const Offset(-1, 1)),
      (r.bottomRight, const Offset(1, 1)),
    ];
    for (final (p, dir) in corners) {
      if ((screen - p).distance <= 18) {
        // the anchor is the opposite corner, in board coordinates
        final a = Offset(dir.dx > 0 ? n.x : n.x + n.w, dir.dy > 0 ? n.y : n.y + n.h);
        return (node: n, anchor: a, dir: dir);
      }
    }
    return null;
  }

  // pointer input (mouse, touch, stylus, trackpad)

  void _down(PointerDownEvent e) {
    if (!_loaded) return;
    if (_editing != null) {
      final n = _nodes.where((x) => x.id == _editing).firstOrNull;
      if (n != null && _editRect(n).contains(e.localPosition)) return; // the text field owns it
      _endEdit();
    }
    _focus.requestFocus();
    _ptrs[e.pointer] = e.localPosition;
    if (_ptrs.length == 2) {
      _beginPinch();
      return;
    }
    if (_ptrs.length > 2) return;

    _downPx = e.localPosition;
    _moved = false;
    final kb = HardwareKeyboard.instance;
    final isMouse = e.kind == PointerDeviceKind.mouse;
    if ((isMouse && (e.buttons & (kMiddleMouseButton | kSecondaryMouseButton)) != 0) ||
        kb.isLogicalKeyPressed(LogicalKeyboardKey.space)) {
      _mode = _Mode.pan;
      return;
    }

    if (_draw) {
      _beginDraw(e.localPosition);
      return;
    }

    final additive = kb.isShiftPressed || kb.isControlPressed || kb.isMetaPressed;

    final handle = _handleAt(e.localPosition);
    if (handle != null) {
      _mode = _Mode.resize;
      _rsId = handle.node.id;
      _rsAnchor = handle.anchor;
      _rsDir = handle.dir;
      _rsSize0 = Size(handle.node.w, handle.node.h);
      return;
    }

    final hit = _nodeAt(_toBoard(e.localPosition));

    final dbl = hit != null &&
        hit.id == _lastDownNode &&
        (e.timeStamp - _lastDownT) < const Duration(milliseconds: 380) &&
        (e.localPosition - _lastDownPx).distance < 16;
    _lastDownT = e.timeStamp;
    _lastDownPx = e.localPosition;
    _lastDownNode = hit?.id;
    if (dbl&& (hit.type == 'text' || hit.type == 'group')) {
      _lastDownNode = null;
      _mode = _Mode.none;
      _startEdit(hit);
      return;
    }

    if (hit != null) {
      setState(() {
        if (additive) {
          if (!_sel.remove(hit.id)) _sel.add(hit.id);
        } else if (!_sel.contains(hit.id)) {
          _sel
            ..clear()
            ..add(hit.id);
        }
      });
      if (_sel.contains(hit.id)) {
        _mode = _Mode.move;
        final ids = _moveSet(); // a frame carries what is inside it
        _startPos = {
          for (final n in _nodes)
            if (ids.contains(n.id)) n.id: Offset(n.x, n.y)
        };
      } else {
        _mode = _Mode.none;
      }
      return;
    }

    // empty space
    if (!additive) setState(_sel.clear);
    if (_hand) {
      _mode = _Mode.pan;
    } else {
      _mode = _Mode.marquee;
      _mqStart = e.localPosition;
      _mqNow = e.localPosition;
      _mqBase = additive ? Set<String>.of(_sel) : <String>{};
    }
  }

  void _move(PointerMoveEvent e) {
    final prev = _ptrs[e.pointer];
    if (prev == null) return;
    _ptrs[e.pointer] = e.localPosition;

    if (_mode == _Mode.pinch) {
      _updatePinch();
      return;
    }
    if (_ptrs.length > 1) return;
    final delta = e.localPosition - prev;

    switch (_mode) {
      case _Mode.pan:
        setState(() => _pan -= delta / _z);
      case _Mode.move:
        {
          if (!_moved && (e.localPosition - _downPx).distance < 4) return;
          if (!_moved) {
            _push(); // one history step per drag
            _moved = true;
          }
          final d = (e.localPosition - _downPx) / _z;
          setState(() {
            for (final n in _nodes) {
              final s = _startPos[n.id];
              if (s != null) {
                n.x = s.dx + d.dx;
                n.y = s.dy + d.dy;
              }
            }
          });
          _scheduleSave();
        }
      case _Mode.resize:
        {
          final n = _nodes.where((x) => x.id == _rsId).firstOrNull;
          if (n == null) return;
          if (!_moved && (e.localPosition - _downPx).distance < 4) return;
          if (!_moved) {
            _push();
            _moved = true;
          }
          final p = _toBoard(e.localPosition);
          const minW = 40.0;
          double w, h;
          if (n.type == 'text' || n.type == 'group') {
            w = math.max(minW, (p.dx - _rsAnchor.dx) * _rsDir.dx);
            h = math.max(minW / 2, (p.dy - _rsAnchor.dy) * _rsDir.dy);
          } else {
            // images, annotation layers and drawings keep their aspect ratio
            final sc = math.max(
                (p.dx - _rsAnchor.dx) * _rsDir.dx / _rsSize0.width,
                (p.dy - _rsAnchor.dy) * _rsDir.dy / _rsSize0.height);
            final s = math.max(sc, minW / _rsSize0.width);
            w = _rsSize0.width * s;
            h = _rsSize0.height * s;
          }
          setState(() {
            n.w = w;
            n.h = h;
            n.x = _rsDir.dx > 0 ? _rsAnchor.dx : _rsAnchor.dx - w;
            n.y = _rsDir.dy > 0 ? _rsAnchor.dy : _rsAnchor.dy - h;
          });
          _scheduleSave();
        }
      case _Mode.marquee:
        setState(() => _mqNow = e.localPosition);
      case _Mode.ink:
        _extendInk(e.localPosition);
      case _Mode.erase:
        _eraseAt(e.localPosition);
      case _Mode.pinch || _Mode.none:
        break;
    }
  }

  void _up(PointerEvent e) {
    if (_ptrs.remove(e.pointer) == null) return;
    if (_mode == _Mode.pinch) {
      _mode = _Mode.none; // ignore the remaining finger until it lifts
      return;
    }
    if (_mode == _Mode.ink) {
      if (e is PointerCancelEvent) {
        setState(() => _ink = null);
      } else {
        _commitInk();
      }
    }
    if (_mode == _Mode.marquee && _mqStart != null && _mqNow != null) {
      if (e is! PointerCancelEvent && (_mqNow! - _mqStart!).distance > 3) {
        final r = Rect.fromPoints(_toBoard(_mqStart!), _toBoard(_mqNow!));
        _sel
          ..clear()
          ..addAll(_mqBase)
          ..addAll([for (final n in _nodes) if (_marqueeHit(n, r)) n.id]);
      }
    }
    setState(() {
      _mode = _Mode.none;
      _mqStart = null;
      _mqNow = null;
    });
  }

  void _beginPinch() {
    _mode = _Mode.pinch;
    _mqStart = null;
    _mqNow = null;
    _ink = null; // a second finger cancels a stroke in progress
    final p = _ptrs.values.toList();
    _pinchD0 = math.max(1.0, (p[0] - p[1]).distance);
    _pinchZ0 = _z;
    _pinchBoard0 = _toBoard((p[0] + p[1]) / 2);
    setState(() {});
  }

  void _updatePinch() {
    if (_ptrs.length < 2) return;
    final p = _ptrs.values.toList();
    final c = (p[0] + p[1]) / 2;
    final d = math.max(1.0, (p[0] - p[1]).distance);
    final z = (_pinchZ0 * d / _pinchD0).clamp(0.05, 8.0).toDouble();
    setState(() {
      _z = z;
      _pan = _pinchBoard0 - c / z;
    });
  }

  void _pzStart(PointerPanZoomStartEvent e) => _pzScale = 1;

  void _pzUpdate(PointerPanZoomUpdateEvent e) {
    final f = e.scale / _pzScale;
    _pzScale = e.scale;
    final before = _toBoard(e.localPosition);
    final z = (_z * f).clamp(0.05, 8.0).toDouble();
    setState(() {
      _z = z;
      _pan = before - e.localPosition / z - e.localPanDelta / z;
    });
  }

  // drawing on the board

  ShapeKind _kindFor(InkTool t) => switch (t) {
        InkTool.highlighter => ShapeKind.highlighter,
        InkTool.line => ShapeKind.line,
        InkTool.arrow => ShapeKind.arrow,
        InkTool.rect => ShapeKind.rect,
        InkTool.ellipse => ShapeKind.ellipse,
        InkTool.pen || InkTool.eraser => ShapeKind.pen,
      };

  /// The slider is in screen pixels so a stroke looks the same at any zoom.
  double get _inkBoardWidth => (_inkTool == InkTool.highlighter ? _inkPx * 4 : _inkPx) / _z;

  void _toggleDraw() {
    _endEdit();
    setState(() {
      _draw = !_draw;
      _sel.clear();
      _ink = null;
    });
  }

  void _beginDraw(Offset px) {
    setState(_sel.clear);
    if (_inkTool == InkTool.eraser) {
      _mode = _Mode.erase;
      _erasePushed = false;
      _eraseAt(px);
      return;
    }
    _mode = _Mode.ink;
    setState(() => _ink = Shape(
      id: _uuid.v4(),
      kind: _kindFor(_inkTool),
      color: _inkColor,
      width: _inkBoardWidth,
      points: [_toBoard(px)],
    ));
  }

  void _extendInk(Offset px) {
    final s = _ink;
    if (s == null) return;
    final b = _toBoard(px);
    if (s.kind == ShapeKind.pen || s.kind == ShapeKind.highlighter) {
      if ((_toScreen(s.points.last) - px).distance >= 2) setState(() => s.points.add(b));
    } else {
      setState(() => _ink = s.withPoints([s.points.first, b]));
    }
  }

  void _commitInk() {
    final s = _ink;
    _ink = null;
    if (s == null) return;
    final pts = s.points;
    final isStroke = s.kind == ShapeKind.pen || s.kind == ShapeKind.highlighter;
    if (!isStroke && (pts.length < 2 || (pts.last - pts.first).distance * _z < 4)) {
      setState(() {});
      return;
    }
    var minX = pts.first.dx, maxX = minX, minY = pts.first.dy, maxY = minY;
    for (final p in pts) {
      minX = math.min(minX, p.dx);
      maxX = math.max(maxX, p.dx);
      minY = math.min(minY, p.dy);
      maxY = math.max(maxY, p.dy);
    }
    final pad = math.max(s.width * 2, 6 / _z); // room for the stroke width
    final bx = minX - pad, by = minY - pad;
    final bw = (maxX - minX) + 2 * pad, bh = (maxY - minY) + 2 * pad;
    final shape = Shape(
      id: s.id,
      kind: s.kind,
      color: s.color,
      width: s.width / bw, // fraction of the node's width
      points: [for (final p in pts) Offset((p.dx - bx) / bw, (p.dy - by) / bh)],
    );
    _push();
    _nodes.add(BoardNode(
        id: _uuid.v4(), type: 'ink', x: bx, y: by, w: bw, h: bh, shape: shape));
    _changed();
  }

  void _eraseAt(Offset px) {
    final b = _toBoard(px);
    for (final n in _nodes.reversed) {
      final s = n.shape;
      if (n.type != 'ink' || s == null) continue;
      if (s.hits(b, FrameMap(const Rect.fromLTWH(0, 0, 1, 1), n.rect), 10 / _z)) {
        if (!_erasePushed) {
          _push();
          _erasePushed = true;
        }
        _nodes.remove(n);
        _changed();
        return;
      }
    }
  }

  // inline text editing

  Rect _editRect(BoardNode n) {
    final r = _screenRect(n);
    if (n.type != 'group') return r;
    return Rect.fromLTWH(r.left + 14 * _z, r.top + 8 * _z,
        math.max(40.0, r.width - 28 * _z), (_hdr - 12) * _z);
  }

  void _startEdit(BoardNode n, {bool selectAll = false}) {
    if (n.type != 'text' && n.type != 'group') return;
    _endEdit();
    final isGroup = n.type == 'group';
    final c = RichController(
      runs: isGroup ? [TextRun(n.text, _groupFont)] : n.runs,
      base: isGroup ? _groupFont : n.baseSize,
    )..zoom = _z;
    c.selection = selectAll
        ? TextSelection(baseOffset: 0, extentOffset: c.text.length)
        : TextSelection.collapsed(offset: c.text.length);
    c.addListener(_onEdit);
    setState(() {
      _editing = n.id;
      _editCtl = c;
      _editPushed = false;
      _sel
        ..clear()
        ..add(n.id);
    });
  }

  void _onEdit() {
    final id = _editing, c = _editCtl;
    if (id == null || c == null) return;
    final n = _nodes.where((x) => x.id == id).firstOrNull;
    if (n == null) return;
    if (n.type == 'group') {
      if (c.text != n.text) {
        if (!_editPushed) {
          _push();
          _editPushed = true;
        }
        n.text = c.text;
        _scheduleSave();
      }
    } else {
      final runs = c.runs();
      if (!sameRuns(runs, n.runs)) {
        if (!_editPushed) {
          _push(); // push whole edit at once
          _editPushed = true;
        }
        n.setRuns(runs);
        _growToFit(n);
        _scheduleSave();
      }
    }
    setState(() {});
  }

  void _endEdit() {
    final id = _editing, c = _editCtl;
    if (id == null) return;
    c?.removeListener(_onEdit);
    _editing = null;
    _editCtl = null;
    _editPushed = false;
    final n = _nodes.where((x) => x.id == id).firstOrNull;
    if (n != null && n.type == 'text' && n.text.trim().isEmpty) {
      _nodes.remove(n); // remove empty notes
      _sel.remove(id);
      _scheduleSave();
    }
    _focus.requestFocus();
    if (mounted) setState(() {});
    if (c != null) WidgetsBinding.instance.addPostFrameCallback((_) => c.dispose());
  }

  void _editSelected() {
    final s = _selected;
    if (s.length == 1) _startEdit(s.first, selectAll: s.first.type == 'group');
  }

  /// Text boxes grow taller as you type (they never shrink on their own).
  void _growToFit(BoardNode n) {
    if (n.type != 'text') return;
    final tp = TextPainter(
      text: TextSpan(children: [
        for (final r in n.runs) TextSpan(text: r.text, style: _textStyle(r.size))
      ]),
      textDirection: ui.TextDirection.ltr,
      textScaler: TextScaler.noScaling,
    )..layout(maxWidth: math.max(10.0, n.w - 20));
    final need = tp.height + 20;
    tp.dispose();
    if (need > n.h) n.h = need;
  }

  void _setTextSize(BoardNode n, double size) {
    if (n.runs.isEmpty) return;
    _push();
    n.setRuns([for (final r in n.runs) TextRun(r.text, size)]);
    _growToFit(n);
    _changed();
  }

  double? _uniformSize(BoardNode n) {
    if (n.runs.isEmpty) return null;
    final f = n.runs.first.size;
    return n.runs.every((r) => r.size == f) ? f : null;
  }

  /// Clicking the size box takes focus away from the editor; hand it back with the selection intact.
  void _refocusEditor() {
    final c = _editCtl;
    if (c == null) return;
    final sel = c.selection;
    _editFocus.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_editCtl == c && sel.isValid) c.selection = sel;
    });
  }

  // actions

  void _deleteSelected() {
    if (_sel.isEmpty) return;
    _push();
    _nodes.removeWhere((n) => _sel.contains(n.id)); // deleting a frame leaves its contents
    _sel.clear();
    _changed();
  }

  void _deleteWithContents(BoardNode g) {
    _push();
    final ids = {g.id, ..._nodes.where((n) => _inside(g, n)).map((n) => n.id)};
    _nodes.removeWhere((n) => ids.contains(n.id));
    _sel.removeAll(ids);
    _changed();
  }

  void _selectAll() => setState(() => _sel
    ..clear()
    ..addAll(_nodes.map((n) => n.id)));

  void _toFront() {
    final s = _selected.where((n) => n.type != 'group').toList();
    if (s.isEmpty) return;
    _push();
    _nodes.removeWhere((n) => s.contains(n));
    _nodes.addAll(s);
    _changed();
  }

  void _toBack() {
    final s = _selected.where((n) => n.type != 'group').toList();
    if (s.isEmpty) return;
    _push();
    _nodes.removeWhere((n) => s.contains(n));
    final gi = _nodes.where((n) => n.type == 'group').length; // stay in front of the frames
    _nodes.insertAll(gi, s);
    _changed();
  }

  void _duplicate() {
    if (_sel.isEmpty) return;
    _push();
    final ids = _moveSet();
    final copies = [
      for (final n in _nodes)
        if (ids.contains(n.id)) n.dup(_uuid.v4(), dx: 24, dy: 24)
    ];
    _nodes.addAll(copies);
    _normalizeZ();
    _sel
      ..clear()
      ..addAll(copies.map((c) => c.id));
    _changed();
  }

  /// A frame around the selection, ready to be named.
  void _group() {
    final s = _selected;
    if (s.isEmpty) return;
    var r = s.first.rect;
    for (final n in s.skip(1)) {
      r = r.expandToInclude(n.rect);
    }
    _push();
    final g = BoardNode(
        id: _uuid.v4(), type: 'group',
        x: r.left - 24, y: r.top - 24 - _hdr,
        w: r.width + 48, h: r.height + 48 + _hdr, text: 'Group');
    _nodes.insert(0, g);
    _sel
      ..clear()
      ..add(g.id);
    _changed();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _startEdit(g, selectAll: true);
    });
  }

  void _addFrame() {
    _endEdit();
    final c = _toBoard(Offset(_canvas.width / 2, _canvas.height / 2));
    _push();
    final g = BoardNode(
        id: _uuid.v4(), type: 'group',
        x: c.dx - 300, y: c.dy - 200, w: 600, h: 400, text: 'Group');
    _nodes.insert(0, g);
    _sel
      ..clear()
      ..add(g.id);
    _changed();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _startEdit(g, selectAll: true);
    });
  }

  /// The annotations leave the image and become their own movable layer, in the same spot.
  void _detach(BoardNode img) {
    if (img.item == null) return;
    _push();
    img.ann = false;
    final a = BoardNode(
        id: _uuid.v4(), type: 'annotation',
        x: img.x, y: img.y, w: img.w, h: img.h, item: img.item);
    _nodes.add(a);
    _sel
      ..clear()
      ..add(a.id);
    _changed();
  }

  void _attach(BoardNode a) {
    final targets = _nodes.where((n) => n.type == 'image' && n.item == a.item).toList();
    if (targets.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No image of this item on the board')));
      return;
    }
    targets.sort((p, q) => (p.rect.center - a.rect.center)
        .distance
        .compareTo((q.rect.center - a.rect.center).distance));
    _push();
    targets.first.ann = true;
    _nodes.removeWhere((n) => n.id == a.id);
    _sel
      ..clear()
      ..add(targets.first.id);
    _changed();
  }

  void _addNote() {
    if (!_loaded) return;
    _endEdit();
    final c = _toBoard(Offset(_canvas.width / 2, _canvas.height / 2));
    _push();
    final n = BoardNode(
        id: _uuid.v4(), type: 'text', x: c.dx - 130, y: c.dy - 60, w: 260, h: 120);
    _nodes.add(n);
    _sel
      ..clear()
      ..add(n.id);
    _changed();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _startEdit(n);
    });
  }

  Future<void> _addImages() async {
    _endEdit();
    final picked = await Navigator.push<List<RefItem>>(
        context, MaterialPageRoute(builder: (_) => const PickItemsScreen()));
    if (picked == null || picked.isEmpty || !mounted) return;
    await _placeItems(picked, _toBoard(Offset(_canvas.width / 2, _canvas.height / 2)));
  }

  Future<void> _placeItems(List<RefItem> picked, Offset center) async {
    final store = _store!;

    // size each node from the item's shape (thumbnail as a fallback)
    final sizes = <Size>[];
    for (final it in picked) {
      double? w = it.width?.toDouble(), h = it.height?.toDouble();
      if ((w == null || h == null || w <= 0 || h <= 0) && it.blobHash != null) {
        try {
          final im = await decodeImageFromList(
              await store.thumbFile(it.blobHash!).readAsBytes());
          w = im.width.toDouble();
          h = im.height.toDouble();
          im.dispose();
        } catch (_) {}
      }
      final aspect = (w != null && h != null && w > 0 && h > 0) ? w / h : 4 / 3;
      sizes.add(Size(320, 320 / aspect));
    }
    if (!mounted) return;

    // lay them out in rows, centred on the middle of the view
    const gap = 24.0;
    final cols = math.max(1, math.sqrt(picked.length).ceil());
    final pos = <Offset>[];
    var x = 0.0, y = 0.0, rowH = 0.0, maxX = 0.0, col = 0;
    for (final s in sizes) {
      if (col == cols) {
        col = 0;
        x = 0;
        y += rowH + gap;
        rowH = 0;
      }
      pos.add(Offset(x, y));
      x += s.width + gap;
      maxX = math.max(maxX, x - gap);
      rowH = math.max(rowH, s.height);
      col++;
    }
    final center = _toBoard(Offset(_canvas.width / 2, _canvas.height / 2));
    final origin = center - Offset(maxX / 2, (y + rowH) / 2);

    _push();
    final added = [
      for (var i = 0; i < picked.length; i++)
        BoardNode(
            id: _uuid.v4(), type: 'image',
            x: origin.dx + pos[i].dx, y: origin.dy + pos[i].dy,
            w: sizes[i].width, h: sizes[i].height, item: picked[i].id),
    ];
    _nodes.addAll(added );
    _sel
      ..clear()
      ..addAll(added.map((n) => n.id));
    _changed();
  }

  Future<void> _paste() async {
    if (!_loaded || _draw || _editing != null) return;
    final at = _toBoard(_hover ?? Offset(_canvas.width / 2, _canvas.height / 2));

    final capture = ref.read(refCaptureServiceProvider);
    Directory? tmp;

    try {
      if (!Platform.isAndroid) {
        // files copied in Explorer / Finder
        var ids = await capture.addImageFiles((await Pasteboard.files()).map(File.new));

        // raw image data (screenshot, "Copy image" in a browser)
        if (ids.isEmpty) {
          final bytes = await Pasteboard.image;
          if (bytes != null) {
            tmp = await Directory.systemTemp.createTemp('paste');
            final file = File('${tmp.path}/paste.png');
            await file.writeAsBytes(await _toPng(bytes));
            ids = await capture.addImageFiles([file]);
          }
        }

        if (ids.isNotEmpty) {
          final all = {for (final i in await _dao.watchLibrary().first) i.id: i};
          if (!mounted) return;
          await _placeItems([for (final id in ids) if (all[id] != null) all[id]!], at);
          return;
        }
      }

      final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
      if (!mounted || text == null || text.trim().isEmpty) return;
      _pasteText(text, at);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Paste failed: $e')));
    } finally {
      await tmp?.delete(recursive: true);
    }
  }

  Future<Uint8List> _toPng(Uint8List bytes) async {
    final im = await decodeImageFromList(bytes);
    final data = await im.toByteData(format: ui.ImageByteFormat.png);
    im.dispose();
    return data!.buffer.asUint8List();
  }

  void _pasteText(String text, Offset at) {
    _push();
    final n = BoardNode(
        id: _uuid.v4(), type: 'text', x: at.dx - 180, y: at.dy - 60, w: 360, h: 60);
    n.setRuns([TextRun(text.replaceAll('\r\n', '\n'), n.baseSize)]);
    _growToFit(n);
    _nodes.add(n);
    _sel
      ..clear()
      ..add(n.id);
    _changed();
  }

  // UI

  Widget _editorOverlay(BoardNode n) {
    final c = _editCtl!;
    c.zoom = _z;
    final isGroup = n.type == 'group';
    final size = (isGroup ? _groupFont : c.typing) * _z;
    return Positioned.fromRect(
      key: ValueKey('editor-${n.id}'),
      rect: _editRect(n),
      child: MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.noScaling),
        child: CallbackShortcuts(
          bindings: {const SingleActivator(LogicalKeyboardKey.escape): _endEdit},
          child: Padding(
            padding: isGroup ? EdgeInsets.zero : EdgeInsets.all(10 * _z),
            child: TextField(
              controller: c,
              focusNode: _editFocus,
              autofocus: true,
              maxLines: isGroup ? 1 : null,
              expands: !isGroup,
              textAlignVertical: TextAlignVertical.top,
              cursorColor: Colors.white,
              style: _textStyle(size)
                  .copyWith(fontWeight: isGroup ? FontWeight.w600 : null),
              decoration: const InputDecoration.collapsed(hintText: ''),
              onSubmitted: isGroup ? (_) => _endEdit() : null,
            ),
          ),
        ),
      ),
    );
  }

  Widget _canvasView(Map<String, RefItem> items, Color accent) {
    return LayoutBuilder(builder: (context, c) {
      _canvas = Size(c.maxWidth, c.maxHeight);
      final cull = (Offset.zero & _canvas).inflate(64); // skip nodes that are off-screen
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final store = _store!;

      final nodeWidgets = <Widget>[];
      for (final n in _nodes) {
        final r = _screenRect(n);
        if (!r.overlaps(cull)) continue;
        nodeWidgets.add(Positioned.fromRect(
          key: ValueKey(n.id), // keeps image state while panning
          rect: r,
          child: _NodeView(
            node: n,
            item: n.item == null ? null : items[n.item],
            store: store,
            showAnn: _showAnn,
            dpr: dpr,
            size: r.size,
            hideText: n.id == _editing,
          ),
        ));
      }

      final editNode = _editing == null ? null : _nodes.where((x) => x.id == _editing).firstOrNull;
      final sel = _draw ? const <BoardNode>[] : _selected;
      final ink = _ink;
      final visible = Rect.fromLTWH(_pan.dx, _pan.dy, _canvas.width / _z, _canvas.height / _z);

      return ClipRect(
        child: MouseRegion(
          onHover: (e) => _hover = e.localPosition,
          onExit: (_) => _hover = null,
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: _down,
            onPointerMove: _move,
            onPointerUp: _up,
            onPointerCancel: _up,
            onPointerSignal: (e) {
              if (e is PointerScrollEvent && _editing == null) {
                _zoomAt(e.localPosition, math.exp(-e.scrollDelta.dy / 400));
              }
            },
            onPointerPanZoomStart: _pzStart,
            onPointerPanZoomUpdate: _pzUpdate,
            child: Stack(children: [
              Positioned.fill(child: CustomPaint(painter: _GridPainter(_pan, _z))),
              ...nodeWidgets,
              if (ink != null)
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: AnnotationPainter(
                        map: FrameMap(visible, Offset.zero & _canvas), shapes: [ink]
                      ),
                    ),
                  ),
                ),
              if (editNode != null) _editorOverlay(editNode),
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(
                    painter: _OverlayPainter(
                      sel: [for (final n in sel) _screenRect(n)],
                      handles: sel.length == 1 && _editing == null,
                      marquee: (_mode == _Mode.marquee && _mqStart != null && _mqNow != null)
                          ? Rect.fromPoints(_mqStart!, _mqNow!)
                          : null,
                      accent: accent,
                    ),
                  ),
                ),
              ),
            ]),
          ),
        ),
      );
    });
  }

  Widget _drawBar() {
    final scheme = Theme.of(context).colorScheme;
    const tools = {
      InkTool.pen: Icons.edit,
      InkTool.highlighter: Icons.highlight,
      InkTool.line: Icons.horizontal_rule,
      InkTool.arrow: Icons.arrow_right_alt,
      InkTool.rect: Icons.crop_square,
      InkTool.ellipse: Icons.circle_outlined,
      InkTool.eraser: Icons.layers_clear,
    };
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Wrap(spacing: 4, runSpacing: 4, alignment: WrapAlignment.center, children: [
            for (final e in tools.entries)
              IconButton(
                tooltip: e.key.name,
                style: _inkTool == e.key
                  ? IconButton.styleFrom(backgroundColor: scheme.primaryContainer)
                  : null,
                icon: Icon(e.value),
                onPressed: () => setState(() => _inkTool = e.key),
              ),
            TextButton(onPressed: _toggleDraw, child: const Text('Done')),
          ]),
          Row(children: [
            for (final col in _inkColors)
              GestureDetector(
                onTap: () => setState(() => _inkColor = col),
                child: Container(
                  margin: const EdgeInsets.all(4),
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(
                    color: Color(col),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: _inkColor == col ? scheme.primary : Colors.white24,
                      width: _inkColor == col ? 3 : 1
                    ),
                  ),
                ),
              ),
            Expanded(
              child: Slider(
                min: 1,
                max: 16,
                value: _inkPx,
                onChanged: _inkTool == InkTool.eraser ? null : (v) => setState(() => _inkPx = v),
              ),
            ),
          ]),
        ]),
      ),
    );
  }

  Widget _editBar() {
    final c = _editCtl!;
    final n = _nodes.where((x) => x.id == _editing).firstOrNull;
    final isGroup = n?.type == 'group';
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(children: [
          if (!isGroup) ...[
            const Text('Size'),
            const SizedBox(width: 8),
            ListenableBuilder(
              listenable: c,
              builder: (_, _) => SizeStepper(
                value: c.shownSize(),
                onChanged: (v) {
                  c.applySize(v);
                  _refocusEditor();
                },
              ),
            ),
            const SizedBox(width: 12),
            const Text('Select text to resize part of it',
                style: TextStyle(color: Colors.white54)),
          ],
          const SizedBox(width: 12),
          FilledButton.tonal(onPressed: _endEdit, child: const Text('Done')),
        ]),
      ),
    );
  }

  Widget _bar(Map<String, RefItem> items) {
    if (_draw) return _drawBar();
    if (_editing != null && _editCtl != null) return _editBar();

    final sel = _selected;
    // if (sel.isEmpty) {
    //   return const SafeArea(
    //     top: false,
    //     child: Padding(
    //       padding: EdgeInsets.all(10),
    //       child: Text(
    //           'Drag to select · double-click text to edit · wheel or pinch to zoom · '
    //           'space or middle-drag to pan',
    //           style: TextStyle(color: Colors.white54)),
    //     ),
    //   );
    // }

    final children = <Widget>[];
    if (sel.length == 1) {
      final n = sel.first;
      final item = n.item == null ? null : items[n.item];
      final hasAnn = item != null &&
          (ref.watch(boardAnnProvider(item.id)).value?.shapes.isNotEmpty ?? false);

      switch (n.type) {
        case 'image':
          children.addAll([
            TextButton.icon(
              onPressed: hasAnn
                ? () {
                    _push();
                    n.ann = !n.ann;
                    _changed();
                  }
                : null,
              icon: Icon(n.ann ? Icons.layers : Icons.layers_clear),
              label: Text(n.ann ? 'Hide annotations' : 'Show annotations'),
            ),
            TextButton.icon(
              onPressed: hasAnn ? () => _detach(n) : null,
              icon: const Icon(Icons.call_split),
              label: const Text('Detach annotations'),
            ),
            if (item != null)
              TextButton.icon(
                onPressed: () => annotateItem(context, ref, item),
                icon: const Icon(Icons.draw),
                label: const Text('Edit annotations'),
              ),
          ]);
        case 'annotation':
          children.addAll([
            TextButton.icon(
              onPressed: () => _attach(n),
              icon: const Icon(Icons.merge),
              label: const Text('Attach to image'),
            ),
            if (item != null)
              TextButton.icon(
                onPressed: () => annotateItem(context, ref, item),
                icon: const Icon(Icons.draw),
                label: const Text('Edit annotations'),
              ),
          ]);
        case 'text':
          children.addAll([
            TextButton.icon(
              onPressed: () => _startEdit(n),
              icon: const Icon(Icons.edit),
              label: const Text('Edit text'),
            ),
            const SizedBox(width: 8),
            SizeStepper(value: _uniformSize(n), onChanged: (v) => _setTextSize(n, v)),
          ]);
        case 'group':
          children.addAll([
            TextButton.icon(
              onPressed: () => _startEdit(n, selectAll: true),
              icon: const Icon(Icons.edit),
              label: const Text('Rename'),
            ),
            TextButton(onPressed: _deleteSelected, child: const Text('Ungroup')),
            TextButton(
              onPressed: () => _deleteWithContents(n),
              child: const Text('Delete with contents')
            ),
          ]);
      }
    }

    children.addAll([
      TextButton.icon(
        onPressed: _group,
        icon: const Icon(Icons.group_work_outlined),
        label: const Text('Group'),
      ),
      IconButton(tooltip: 'Bring to front', icon: const Icon(Icons.flip_to_front), onPressed: _toFront),
      IconButton(tooltip: 'Send to back', icon: const Icon(Icons.flip_to_back), onPressed: _toBack),
      IconButton(tooltip: 'Duplicate (Ctrl+D)', icon: const Icon(Icons.content_copy), onPressed: _duplicate),
      IconButton(tooltip: 'Delete', icon: const Icon(Icons.delete_outline), onPressed: _deleteSelected),
    ]);

    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(children: children),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(boardItemsProvider, (_, next) {
      if (next.hasValue) _heal();
    });
    final items = ref.watch(boardItemsProvider).value ?? const <String, RefItem>{};
    final scheme = Theme.of(context).colorScheme;

    // While editing, the text field needs Delete, Backspace and the arrows for itself.
    final bindings = _editing != null
      ? <ShortcutActivator, VoidCallback>{}
      : <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.delete): _deleteSelected,
        const SingleActivator(LogicalKeyboardKey.backspace): _deleteSelected,
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): _undoOp,
        const SingleActivator(LogicalKeyboardKey.keyY, control: true): _redoOp,
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true, shift: true): _redoOp,
        const SingleActivator(LogicalKeyboardKey.keyA, control: true): _selectAll,
        const SingleActivator(LogicalKeyboardKey.keyD, control: true): _duplicate,
        const SingleActivator(LogicalKeyboardKey.keyG, control: true): _group,
        const SingleActivator(LogicalKeyboardKey.enter): _editSelected,
        const SingleActivator(LogicalKeyboardKey.keyV, control: true): _paste,
        const SingleActivator(LogicalKeyboardKey.keyV, meta: true): _paste,
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_draw) {
            _toggleDraw();
          } else {
            setState(_sel.clear);
          }
        },
      };

    return Scaffold(
      appBar: AppBar(
        title: Text(_title),
        actions: [
          IconButton(
              tooltip: 'Add images',
              icon: const Icon(Icons.add_photo_alternate_outlined),
              onPressed: _loaded ? _addImages : null),
          IconButton(
              tooltip: 'Add note',
              icon: const Icon(Icons.sticky_note_2_outlined),
              onPressed: _loaded ? _addNote : null),
          IconButton(
            tooltip: 'Draw on the board',
            style: _draw ? IconButton.styleFrom(backgroundColor: scheme.primaryContainer) : null,
            icon: const Icon(Icons.brush),
            onPressed: _loaded ? _toggleDraw : null,
          ),
          IconButton(
              tooltip: 'Undo (Ctrl+Z)',
              icon: const Icon(Icons.undo),
              onPressed: _undo.isEmpty ? null : _undoOp),
          IconButton(
              tooltip: 'Redo (Ctrl+Y)',
              icon: const Icon(Icons.redo),
              onPressed: _redo.isEmpty ? null : _redoOp),
          PopupMenuButton<String>(
            onSelected: (v) {
              switch (v) {
                case 'frame':
                  _addFrame();
                case 'ann':
                  setState(() => _showAnn = !_showAnn);
                case 'hand':
                  setState(() => _hand = !_hand);
                case 'fit':
                  _fit();
                case 'paste':
                  _paste();
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'frame', child: Text('Add frame')),
              PopupMenuItem(
                  value: 'ann',
                  child: Text(_showAnn ? 'Hide all annotations' : 'Show all annotations')),
              PopupMenuItem(
                  value: 'hand',
                  child: Text(_hand ? 'Drag selects (box)' : 'Drag pans (hand)')),
              const PopupMenuItem(value: 'fit', child: Text('Fit to content')),
              const PopupMenuItem(value: 'paste', child: Text('Paste')),
            ],
          ),
        ],
      ),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : Column(children: [
              // the shortcuts cover only the canvas, so the size box in the bar keeps its keys
              Expanded(
                child: CallbackShortcuts(
                  bindings: bindings,
                  child: Focus(
                    focusNode: _focus,
                    autofocus: true,
                    child: _canvasView(items, scheme.primary),
                  ),
                ),
              ),
              if (_selected.isNotEmpty)
              _bar(items),
            ]),
    );
  }
}
// node rendering

int _bucket(double px) {
  for (final b in const [768, 1280, 1920]) {
    if (px <= b) return b;
  }
  return 1920;
}

class _AnnLayer extends CustomPainter {
  _AnnLayer(this.shapes, this.crop);
  final List<Shape> shapes;
  final Rect crop;

  @override
  void paint(Canvas canvas, Size size) =>
      AnnotationPainter(map: FrameMap(crop, Offset.zero & size), shapes: shapes).paint(canvas, size);

  @override
  bool shouldRepaint(_AnnLayer old) => old.shapes != shapes || old.crop != crop;
}

class _NodeView extends ConsumerWidget {
  const _NodeView({
    required this.node,
    required this.item,
    required this.store,
    required this.showAnn,
    required this.dpr,
    required this.size,
    required this.hideText,
  });
  final BoardNode node;
  final RefItem? item;
  final BlobStore store;
  final bool showAnn;
  final double dpr;
  final Size size;
  final bool hideText;

  static const _missing = ColoredBox(
    color: Color(0xFF2A2A2D),
    child: Center(child: Icon(Icons.image_not_supported, color: Colors.white38)),
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final it = item;
    final wantsAnn =
        node.type == 'annotation' || (node.type == 'image' && node.ann);
    final doc = (wantsAnn && showAnn && it != null)
        ? ref.watch(boardAnnProvider(it.id)).value
        : null;
    final crop = parseCrop(it?.cropJson) ?? const Rect.fromLTWH(0, 0, 1, 1);

    final Widget body = switch (node.type) {
      'text' => _text(),
      'group' => _group(),
      'ink' => _ink(),
      'annotation' => _annotation(it, doc, crop),
      _ => _image(it, doc, crop),
    };
    return IgnorePointer(child: body);
  }

  /// pen / highlighter / shape stroke. Its points are in 0..1 coordinates of the node.
  Widget _ink() {
    final s = node.shape;
    if (s == null) return const SizedBox.shrink();
    return CustomPaint(
      painter: _AnnLayer([s], const Rect.fromLTWH(0, 0, 1, 1)),
    );
  }

  /// frame: see-through, with a title bar. The title sits exactly where the editor puts it.
  Widget _group() {
    final z = size.width / node.w;
    return Stack(children: [
      Positioned.fill(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: const Color(0x0DFFFFFF),
            borderRadius: BorderRadius.circular(8 * z),
          ),
          position: DecorationPosition.background,
        ),
      ),
      Positioned(
        left: 0,
        top: 0,
        right: 0,
        height: _hdr * z,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: const Color(0x26FFFFFF),
            borderRadius: BorderRadius.vertical(top: Radius.circular(8 * z)),
          ),
        ),
      ),
      Positioned.fill(
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8 * z),
            border: Border.all(color: const Color(0x66FFFFFF)),
          ),
        ),
      ),
      if (!hideText)
        Positioned(
          left: 14 * z,
          top: 8 * z,
          width: math.max(40.0 * z, size.width - 28 * z),
          height: (_hdr - 12) * z,
          child: Text(
            node.text,
            maxLines: 1,
            overflow: TextOverflow.clip,
            softWrap: false,
            textScaler: TextScaler.noScaling,
            style: _textStyle(_groupFont * z).copyWith(fontWeight: FontWeight.w600),
          ),
        ),
    ]);
  }

  /// Must match the editor: same style, per-run sizes, no text scaling, and a border that is painted on top rather than taking up layout space.
  Widget _text() {
    final z = size.width / node.w;
    final Widget content = hideText
      ? const SizedBox.shrink()
      : Text.rich(
          TextSpan(
            style: _textStyle(node.baseSize * z),
            children: node.runs.isEmpty
                ? [TextSpan(text: node.text)]
                : [
                    for (final r in node.runs)
                      TextSpan(text: r.text, style: TextStyle(fontSize: r.size * z)),
                  ],
          ),
          textScaler: TextScaler.noScaling,
        );
    return Container(
      padding: EdgeInsets.all(10 * z),
      decoration: BoxDecoration(
        color: const Color(0xCC1E1E20),
        borderRadius: BorderRadius.circular(8 * z),
      ),
      foregroundDecoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8 * z),
        border: Border.all(color: const Color(0x33FFFFFF)),
      ),
      child: ClipRect(child: Align(alignment: Alignment.topLeft, child: content)),
    );
  }

  Widget _annotation(RefItem? it, AnnotationDoc? doc, Rect crop) { // image annotation
    if (it == null) return _missing;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0x14FFFFFF),
        border: Border.all(color: const Color(0x44FFFFFF)),
      ),
      child: (doc == null || doc.shapes.isEmpty)
        ? null
        : CustomPaint(painter: _AnnLayer(doc.shapes, crop)),
    );
  }

  Widget _image(RefItem? it, AnnotationDoc? doc, Rect crop) {
    final hash = it?.blobHash;
    if (it == null || hash == null) return _missing;

    final thumb = Image.file(
      store.thumbFile(hash),
      fit: BoxFit.fill,
      cacheWidth: 512,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => _missing,
    );
    final px = size.width * dpr;
    final photo = px <= 500
      ? thumb
      : Image.file(
          store.originalFile(hash),
          fit: BoxFit.fill,
          cacheWidth: _bucket(px),
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => thumb,
        );

    return Stack(fit: StackFit.expand, children: [
      photo,
      if (doc != null && doc.shapes.isNotEmpty)
        CustomPaint(painter: _AnnLayer(doc.shapes, crop)),
    ]);
  }
}

class _GridPainter extends CustomPainter {
  _GridPainter(this.pan, this.z);
  final Offset pan;
  final double z;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF111112));
    var step = 40.0;
    while (step * z < 22) {
      step *= 2;
    }
    final pts = <Offset>[];
    for (var bx = (pan.dx / step).floor() * step; (bx - pan.dx) * z < size.width; bx += step) {
      for (var by = (pan.dy / step).floor() * step; (by - pan.dy) * z < size.height; by += step) {
        pts.add(Offset((bx - pan.dx) * z, (by - pan.dy) * z));
      }
    }
    canvas.drawPoints(
      ui.PointMode.points,
      pts,
      Paint()
        ..color = const Color(0x33FFFFFF)
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round
    );
  }

  @override
  bool shouldRepaint(_GridPainter old) => old.pan != pan || old.z != z;
}

class _OverlayPainter extends CustomPainter {
  _OverlayPainter({
    required this.sel,
    required this.handles,
    required this.marquee,
    required this.accent,
  });
  final List<Rect> sel;
  final bool handles;
  final Rect? marquee;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    for (final r in sel) {
      canvas.drawRect(r, line);
    }
    if (handles && sel.length == 1) {
      final r = sel.first;
      for (final p in [r.topLeft, r.topRight, r.bottomLeft, r.bottomRight]) {
        canvas.drawCircle(p, 8, Paint()..color = Colors.white);
        canvas.drawCircle(p, 5.5, Paint()..color = accent);
      }
    }
    final m = marquee;
    if (m != null) {
      canvas.drawRect(m, Paint()..color = accent.withValues(alpha: 0.15));
      canvas.drawRect(m, line..strokeWidth = 1);
    }
  }

  @override
  bool shouldRepaint(_OverlayPainter old) => true;
}

//  picking images from the library // MIGHT REDO LATER THIS GENED FOR SIMPLICITY

class PickItemsScreen extends ConsumerStatefulWidget {
  const PickItemsScreen({super.key});

  @override
  ConsumerState<PickItemsScreen> createState() => _PickItemsScreenState();
}

class _PickItemsScreenState extends ConsumerState<PickItemsScreen> {
  late final RefDao _dao;
  late Stream<List<RefItem>> _stream;
  final _search = TextEditingController();
  final _picked = <String, RefItem>{}; // kept across searches
  BlobStore? _store;

  @override
  void initState() {
    super.initState();
    _dao = ref.read(refDaoProvider);
    _stream = _dao.watchLibrary();
    BlobStore.open().then((s) {
      if (mounted) setState(() => _store = s);
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _runSearch(String q) {
    final t = q.trim();
    setState(() => _stream = t.isEmpty ? _dao.watchLibrary() : _dao.watchKeywordSearch(t));
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final store = _store;
    return Scaffold(
      appBar: AppBar(
        title: Text('Add images (${_picked.length})'),
        actions: [
          TextButton(
            onPressed: _picked.isEmpty
                ? null
                : () => Navigator.pop(context, _picked.values.toList()),
            child: const Text('Add'),
          ),
        ],
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: TextField(
            controller: _search,
            decoration: const InputDecoration(
                hintText: 'Search library', prefixIcon: Icon(Icons.search), isDense: true),
            onSubmitted: _runSearch,
          ),
        ),
        Expanded(
          child: store == null
              ? const Center(child: CircularProgressIndicator())
              : StreamBuilder<List<RefItem>>(
                  stream: _stream,
                  builder: (context, snap) {
                    final list = [
                      for (final i in snap.data ?? const <RefItem>[])
                        if (i.kind == 'image' && i.blobHash != null) i
                    ];
                    if (list.isEmpty) return const Center(child: Text('No images'));
                    return GridView.builder(
                      padding: const EdgeInsets.all(8),
                      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 160, mainAxisSpacing: 8, crossAxisSpacing: 8),
                      itemCount: list.length,
                      itemBuilder: (_, i) {
                        final it = list[i];
                        final on = _picked.containsKey(it.id);
                        return GestureDetector(
                          onTap: () => setState(() {
                            if (on) {
                              _picked.remove(it.id);
                            } else {
                              _picked[it.id] = it;
                            }
                          }),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                  color: on ? primary : Colors.transparent, width: 3),
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(7),
                              child: Stack(fit: StackFit.expand, children: [
                                Image.file(
                                  store.thumbFile(it.blobHash!),
                                  fit: BoxFit.cover,
                                  cacheWidth: 300,
                                  errorBuilder: (_, _, _) => const ColoredBox(
                                      color: Colors.black26,
                                      child: Icon(Icons.image_not_supported)),
                                ),
                                if (!on) Container(color: Colors.black26),
                                if (on)
                                  const Positioned(
                                      top: 6,
                                      right: 6,
                                      child: Icon(Icons.check_circle, color: Colors.white)),
                              ]),
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
        ),
      ]),
    );
  }
}

// helpers

Future<String?> askText(BuildContext context, String title,
  {String initial = '', bool multiline = false}) =>
    showDialog<String>(
      context: context,
      builder: (_) => _TextDialog(title: title, initial: initial, multiline: multiline),
    );

class _TextDialog extends StatefulWidget {
  const _TextDialog({required this.title, required this.initial, required this.multiline});
  final String title, initial;
  final bool multiline;

  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  late final _ctl = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        content: SizedBox(
          width: 320,
          child: TextField(
            controller: _ctl,
            autofocus: true,
            minLines: widget.multiline ? 3 : 1,
            maxLines: widget.multiline ? 8 : 1,
            onSubmitted: widget.multiline ? null : (v) => Navigator.pop(context, v.trim()),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, _ctl.text.trim()),
              child: const Text('OK')),
        ],
      );
}

/// Adds items to a board that isn't open
Future<void> addItemsToBoard(RefDao dao, String boardId, List<RefItem> items) async {
  final row = await dao.getBoard(boardId);
  if (row == null) return;
  final doc = BoardDoc.parse(row.canvasJson);
  var left = 0.0, top = 0.0;
  if (doc.nodes.isNotEmpty) {
    var r = doc.nodes.first.rect;
    for (final n in doc.nodes.skip(1)) {
      r = r.expandToInclude(n.rect);
    }
    left = r.right + 40; // to the right of whatever is already there
    top = r.top;
  }
  for (var i = 0; i < items.length; i++) {
    final w = items[i].width, h = items[i].height;
    final aspect = (w != null && h != null && w > 0 && h > 0) ? w / h : 4 / 3;
    doc.nodes.add(BoardNode(
      id: const Uuid().v4(),
      type: 'image',
      x: left + (i % 4) * 344,
      y: top + (i ~/ 4) * 420,
      w: 320,
      h: 320 / aspect,
      item: items[i].id,
    ));
  }
  await dao.saveBoardCanvas(boardId, doc.encode());
}

Future<String?> pickBoard(BuildContext context, List<RefBoard> boards) =>
    showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Add to board'),
        children: [
          for (final b in boards)
            SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, b.id), child: Text(b.title)),
        ],
      ),
    );