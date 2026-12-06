import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:photo_sync/models/immich_models.dart';

/// Gzipped, light-weight index of the main timeline (no EXIF/people/tags).
class GalleryDiskCache {
  static const _version = 1;
  static const _fileName = 'gallery_index_main.json.gz';

  static Future<String> _path() async =>
      p.join((await getApplicationSupportDirectory()).path, _fileName);

  // Only the fields the grid needs. Keys match ImageAsset.fromJson.
  static Map<String, Object?> _toJson(ImageAsset a) => {
    'id': a.id,
    'type': a.type,
    'originalFileName': a.originalFileName,
    'fileCreatedAt': a.fileCreatedAt.toUtc().toIso8601String(),
    'originalMimeType': a.mimeType,
    'isFavorite': a.isFavorite,
    'deviceId': a.deviceId,
    'localPath': a.localPath,
  };

  static Future<void> write(List<ImageAsset> assets, int total) async {
    try {
      final path = await _path();
      final rows = [for (final a in assets) _toJson(a)];
      final savedAt = DateTime.now().millisecondsSinceEpoch;
      await Isolate.run(() {
        final bytes = gzip.encode(utf8.encode(jsonEncode({
          'v': _version,
          'total': total,
          'savedAt': savedAt,
          'assets': rows,
        })));
        // write-then-rename so a crash can't leave a half-written file
        final tmp = File('$path.tmp')..writeAsBytesSync(bytes, flush: true);
        tmp.renameSync(path);
      });
    } catch (e) {
      debugPrint('[GalleryDiskCache] write failed: $e');
    }
  }

  static Future<({List<ImageAsset> assets, int total, DateTime savedAt})?>
      read() async {
    try {
      final path = await _path();
      if (!File(path).existsSync()) return null;
      return await Isolate.run<
          ({List<ImageAsset> assets, int total, DateTime savedAt})?>(() {
        final map = jsonDecode(
          utf8.decode(gzip.decode(File(path).readAsBytesSync())),
        ) as Map<String, dynamic>;
        if (map['v'] != _version) return null;
        final assets = [
          for (final m in map['assets'] as List)
            ImageAsset.fromJson(m as Map<String, dynamic>),
        ];
        return (
          assets: assets,
          total: map['total'] as int,
          savedAt: DateTime.fromMillisecondsSinceEpoch(map['savedAt'] as int),
        );
      });
    } catch (e) {
      debugPrint('[GalleryDiskCache] read failed: $e');
      return null;
    }
  }

  /// Call when the server URL / API key / account changes.
  static Future<void> clear() async {
    try {
      final f = File(await _path());
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }
}