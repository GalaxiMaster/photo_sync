import 'dart:convert';
import 'dart:ui' show Rect;

import 'package:photo_sync/services/annotations_service.dart';
// + your import for annotations.dart (Shape)

double _r(double v) => double.parse(v.toStringAsFixed(2));

class TextRun {
  const TextRun(this.text, this.size);
  final String text;
  final double size;
  Map<String, dynamic> toJson() => {'t': text, 's': _r(size)};
}

bool sameRuns(List<TextRun> a, List<TextRun> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i].text != b[i].text || a[i].size != b[i].size) return false;
  }
  return true;
}

class BoardNode {
  BoardNode({
    required this.id,
    required this.type,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    this.item,
    this.ann = true,
    this.text = '',
    List<TextRun>? runs,
    this.shape,
  }) : runs = runs ?? <TextRun>[];

  final String id;
  final String type; // image | annotation | text | group | ink
  double x, y, w, h;
  String? item; // library item id (image and annotation nodes)
  bool ann; // image nodes: draw the item's annotations on top
  String text; // group: its label. text node: the plain text of [runs]
  List<TextRun> runs; // text nodes: styled runs
  Shape? shape; // ink nodes: one shape, in 0..1 coordinates of the node

  Rect get rect => Rect.fromLTWH(x, y, w, h);
  double get baseSize => runs.isEmpty ? 28 : runs.first.size;

  void setRuns(List<TextRun> r) {
    runs = r;
    text = r.map((e) => e.text).join();
  }

  BoardNode dup(String newId, {double dx = 0, double dy = 0}) => BoardNode(
        id: newId, type: type, x: x + dx, y: y + dy, w: w, h: h,
        item: item, ann: ann, text: text, runs: List.of(runs), shape: shape);

  BoardNode copy() => dup(id);

  Map<String, dynamic> toJson() => {
    'id': id,
    'type': type,
    'x': _r(x),
    'y': _r(y),
    'width': _r(w),
    'height': _r(h),
    if (item != null) 'item': item,
    if (type == 'image') 'ann': ann,
    if (type == 'text') ...{
      'text': text,
      'runs': [for (final r in runs) r.toJson()],
    },
    if (type == 'group') 'label': text,
    if (type == 'ink' && shape != null) 'shape': shape!.toJson(),
  };

  static BoardNode? fromJson(Map<String, dynamic> j) {
    try {
      final type = j['type'] as String;
      if (!const {'image', 'annotation', 'text', 'group', 'ink'}.contains(type)) return null;

      Shape? shape;
      if (type == 'ink') {
        shape = Shape.fromJson(Map<String, dynamic>.from(j['shape'] as Map));
        if (shape == null) return null;
      }
      final text = (type == 'group' ? j['label'] : j['text']) as String? ?? '';
      var runs = <TextRun>[];
      if (type == 'text') {
        final raw = j['runs'];
        if (raw is List) {
          runs = [
            for (final e in raw)
              TextRun((e as Map)['t'] as String, (e['s'] as num).toDouble())
          ];
          // out of step with `text` (edited elsewhere?): trust `text`
          if (runs.map((r) => r.text).join() != text) runs = [];
        }
        if (runs.isEmpty && text.isNotEmpty) {
          runs = [TextRun(text, (j['fontSize'] as num?)?.toDouble() ?? 28)];
        }
      }
      return BoardNode(
        id: j['id'] as String,
        type: type,
        x: (j['x'] as num).toDouble(),
        y: (j['y'] as num).toDouble(),
        w: (j['width'] as num).toDouble(),
        h: (j['height'] as num).toDouble(),
        item: j['item'] as String?,
        ann: j['ann'] as bool? ?? true,
        text: text,
        runs: runs,
        shape: shape,
      );
    } catch (_) {
      return null; // skip one unreadable node instead of losing the board
    }
  }
}

class BoardDoc {
  BoardDoc(this.nodes, [this.edges = const []]);
  final List<BoardNode> nodes;
  final List<dynamic> edges; // kept as-is for later

  /// Throws on corrupt JSON, so a bad read can never be auto-saved over the real board.
  static BoardDoc parse(String? s) {
    if (s == null || s.isEmpty) return BoardDoc(<BoardNode>[]);
    final j = jsonDecode(s) as Map<String, dynamic>;
    final nodes = <BoardNode>[];
    for (final e in (j['nodes'] as List? ?? const [])) {
      final n = BoardNode.fromJson(Map<String, dynamic>.from(e as Map));
      if (n != null) nodes.add(n);
    }
    return BoardDoc(nodes, List<dynamic>.of(j['edges'] as List? ?? const []));
  }

  String encode() => jsonEncode(
      {'v': 1, 'nodes': [for (final n in nodes) n.toJson()], 'edges': edges});
}