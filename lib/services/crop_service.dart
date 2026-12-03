import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' show Rect;
import 'package:drift/drift.dart' show Value;
import 'package:flutter/painting.dart' show decodeImageFromList;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:photo_sync/models/app_settings_models.dart';
import 'package:photo_sync/models/blob_store.dart';
import 'package:photo_sync/models/db/ref_dao.dart';
import 'package:photo_sync/provider/crop_sync_provider.dart';
import 'package:photo_sync/provider/ref_providers.dart';
// + your imports for RefDao, RefItem, RefItemsCompanion, BlobStore, refDaoProvider

/// Detects the real format from the file header (blob files have no extension).
Future<String> sniffMime(File f) async {
  final raf = await f.open();
  try {
    final h = await raf.read(12);
    if (h.length >= 4 && h[0] == 0x89 && h[1] == 0x50 && h[2] == 0x4E && h[3] == 0x47) return 'image/png';
    if (h.length >= 3 && h[0] == 0xFF && h[1] == 0xD8 && h[2] == 0xFF) return 'image/jpeg';
    if (h.length >= 12 && h[8] == 0x57 && h[9] == 0x45 && h[10] == 0x42 && h[11] == 0x50) return 'image/webp';
    if (h.length >= 3 && h[0] == 0x47 && h[1] == 0x49 && h[2] == 0x46) return 'image/gif';
  } finally {
    await raf.close();
  }
  return 'image/jpeg';
}

Rect? parseCrop(String? s) {
  if (s == null) return null;
  try {
    final v = [for (final e in jsonDecode(s) as List) (e as num).toDouble()];
    return Rect.fromLTRB(v[0], v[1], v[2], v[3]);
  } catch (_) {
    return null;
  }
}

/// Normalised rect with the source crop's pixel shape, the same relative width where it
/// fits, centred at the same relative position. Shared by the preview overlay and the
/// real crop, so what you see is what you get.
({double l, double t, double r, double b}) fitCrop(
    double l, double t, double r, double b, double aspect, double W, double H) {
  var w = (r - l) * W;
  var h = w / aspect;
  if (h > H) { h = H; w = h * aspect; }
  if (w > W) { w = W; h = w / aspect; }
  final cx = (l + r) / 2 * W, cy = (t + b) / 2 * H;
  final x0 = (cx - w / 2).clamp(0.0, math.max(0.0, W - w)).toDouble();
  final y0 = (cy - h / 2).clamp(0.0, math.max(0.0, H - h)).toDouble();
  return (l: x0 / W, t: y0 / H, r: (x0 + w) / W, b: (y0 + h) / H);
}

class CropSpec {
  const CropSpec({required this.sourceId, required this.rect, required this.aspect});
  final String sourceId;
  final Rect rect;      // normalised, in the source's oriented original
  final double aspect;  // pixel width / height of the cropped result
}

/// The crop currently applied to [item], or null if it has none.
CropSpec? specOf(RefItem item) {
  final r = parseCrop(item.cropJson);
  final w = item.width, h = item.height;
  if (r == null || w == null || h == null || w <= 0 || h <= 0) return null;
  return CropSpec(sourceId: item.id, rect: r, aspect: w / h);
}

class CropClipboard extends Notifier<CropSpec?> {
  @override
  CropSpec? build() => null;
  void set(CropSpec? s) => state = s;
}

final cropClipboardProvider =
    NotifierProvider<CropClipboard, CropSpec?>(CropClipboard.new);

typedef _CropRes = ({int w, int h, double l, double t, double r, double b});

// Runs in a background isolate. Orientation is baked in first so the normalised rect
// matches what the editor showed. If [keepAspect] is set, the rect is re-fitted to this
// image first.
_CropRes? _cropSync(String src, String dst, double l, double t, double r, double b,
    bool png, double? keepAspect) {
  final decoded = img.decodeImage(File(src).readAsBytesSync());
  if (decoded == null) return null;
  final im = img.bakeOrientation(decoded);
  final W = im.width.toDouble(), H = im.height.toDouble();
  if (keepAspect != null) {
    final f = fitCrop(l, t, r, b, keepAspect, W, H);
    l = f.l; t = f.t; r = f.r; b = f.b;
  }
  final x = (l * W).round().clamp(0, im.width - 1).toInt();
  final y = (t * H).round().clamp(0, im.height - 1).toInt();
  final w = ((r - l) * W).round().clamp(1, im.width - x).toInt();
  final h = ((b - t) * H).round().clamp(1, im.height - y).toInt();
  final out = img.copyCrop(im, x: x, y: y, width: w, height: h);
  File(dst).writeAsBytesSync(png ? img.encodePng(out) : img.encodeJpg(out, quality: 95));
  return (w: w, h: h, l: x / W, t: y / H, r: (x + w) / W, b: (y + h) / H);
}

class CropService {
  CropService(this.dao, this.store);
  final RefDao dao;
  final BlobStore store;

  Future<void> apply(RefItem item, Rect n) async {
    if (n.left <= 0.001 && n.top <= 0.001 && n.right >= 0.999 && n.bottom >= 0.999) {
      return reset(item); // full image selected = restore the original
    }
    await _bake(item, n, null);
  }

  /// Applies a copied crop, adapting it to this image's size and shape.
  Future<void> applySpec(RefItem item, CropSpec spec) =>
      _bake(item, spec.rect, spec.aspect);

  /// Sequential on purpose (one big decode at a time). Never throws for a single image.
  Future<({int ok, List<String> errors, bool cancelled})> applyToMany(
    List<RefItem> items,
    CropSpec spec, {
    Future<File> Function(String hash)? ensureOriginal,
    void Function(int done, int total)? onProgress,
    CropCancelToken? cancelToken,
  }) async {
    var ok = 0;
    final errors = <String>[];

    for (var i = 0; i < items.length; i++) {
      if (cancelToken?.isCancelled ?? false) break;

      final it = items[i];

      try {
        await ensureOriginal?.call(it.originalHash ?? it.blobHash!);

        // Check again in case cancellation happened during ensureOriginal.
        if (cancelToken?.isCancelled ?? false) break;

        await applySpec(it, spec);
        ok++;
      } catch (e) {
        errors.add('${it.id}: $e');
      }

      onProgress?.call(i + 1, items.length);
    }

    return (
      ok: ok,
      errors: errors,
      cancelled: cancelToken?.isCancelled ?? false,
    );
  }

  Future<void> _bake(RefItem item, Rect n, double? keepAspect) async {
    final originalHash = item.originalHash ?? item.blobHash!;
    final src = store.originalFile(originalHash);
    final png = await sniffMime(src) == 'image/png';
    final tmp = await getTemporaryDirectory();
    final dst = p.join(tmp.path,
        'crop_${DateTime.now().microsecondsSinceEpoch}.${png ? 'png' : 'jpg'}');

    final (l, t, r, b, srcPath) = (n.left, n.top, n.right, n.bottom, src.path);
    final res = await Isolate.run(() => _cropSync(srcPath, dst, l, t, r, b, png, keepAspect));
    if (res == null) {
      throw Exception('This image format cannot be cropped yet (HEIC is not supported).');
    }
    try {
      final stored = await store.ingestImage(File(dst)); // hash, copy, thumbnail
      await dao.updateItem(item.id, RefItemsCompanion(
        blobHash: Value(stored.hash),
        mime: Value(stored.mime),
        width: Value(res.w),
        height: Value(res.h),
        originalHash: Value(originalHash),
        cropJson: Value(jsonEncode([res.l, res.t, res.r, res.b])),
      ));
    } finally {
      File(dst).delete().ignore();
    }
  }

  Future<void> reset(RefItem item) async {
    final oh = item.originalHash;
    if (oh == null) return; // never cropped
    final f = store.originalFile(oh);
    final im = await decodeImageFromList(await f.readAsBytes());
    final (w, h) = (im.width, im.height);
    im.dispose();
    await dao.updateItem(item.id, RefItemsCompanion(
      blobHash: Value(oh),
      mime: Value(await sniffMime(f)),
      width: Value(w),
      height: Value(h),
      originalHash: const Value<String?>(null),
      cropJson: const Value<String?>(null),
    ));
  }
}

final cropServiceProvider = FutureProvider<CropService>((ref) async =>
    CropService(ref.read(refDaoProvider), await BlobStore.open()));