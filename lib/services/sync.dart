import 'dart:io';
import 'dart:math';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:photo_sync/models/app_settings_models.dart';
import 'package:photo_sync/models/blob_store.dart';
import 'package:photo_sync/models/settings/app_settings.dart';
import 'package:photo_sync/provider/database_providers.dart';
import 'package:photo_sync/provider/settings_provider.dart';
import 'package:photo_sync/services/storage_service.dart';

class SyncRow {
  SyncRow(
    {required this.table, required this.id, required this.updatedAt,
    required this.deleted, required this.data, this.seq}
  );
  final String table, id;
  final int updatedAt; // ms since epoch
  final bool deleted;
  final Map<String, dynamic> data;
  final int? seq;

  Map<String, dynamic> toJson() => {
    'table': table, 'id': id, 'updatedAt': updatedAt,
    'deleted': deleted, 'data': data,
  };
  factory SyncRow.fromJson(Map<String, dynamic> j) => SyncRow(
    table: j['table'], id: j['id'], updatedAt: j['updatedAt'],
    deleted: j['deleted'], data: Map<String, dynamic>.from(j['data']),
    seq: j['seq'],
  );
}

class PullResult {
  PullResult(this.rows, this.nextSeq, this.more);
  final List<SyncRow> rows;
  final int nextSeq;
  final bool more;
}

class SyncApi {
  SyncApi(String baseUrl, String token)
    : _dio = Dio(BaseOptions(
        baseUrl: baseUrl,
        headers: {'Authorization': 'Bearer $token'},
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(minutes: 2),
      ));
  final Dio _dio;

  void close() => _dio.close(force: true);

  /// Returns the ids ("table/id") the server accepted.
  Future<Set<String>> push(List<SyncRow> rows) async {
    final res = await _dio.post('/sync/push',
        data: {'rows': rows.map((r) => r.toJson()).toList()});
    return {
      for (final a in res.data['accepted'] as List) '${a['table']}/${a['id']}'
    };
  }

  Future<PullResult> pull(int since) async {
    final res = await _dio.get('/sync/pull', queryParameters: {'since': since});
    return PullResult(
      (res.data['rows'] as List)
          .map((j) => SyncRow.fromJson(Map<String, dynamic>.from(j)))
          .toList(),
      res.data['nextSeq'] as int,
      res.data['more'] as bool,
    );
  }

  Future<List<String>> missing(List<String> hashes) async {
    if (hashes.isEmpty) return [];
    final res = await _dio.post('/blobs/missing', data: {'hashes': hashes});
    return List<String>.from(res.data['missing']);
  }

  Future<void> putBlob(String hash, File file) async {
    final len = await file.length();
    await _dio.put('/blobs/$hash',
        data: file.openRead(),
        options: Options(headers: {
          Headers.contentLengthHeader: len,
          Headers.contentTypeHeader: 'application/octet-stream',
        }));
  }

  Future<void> downloadThumb(String hash, String savePath) =>
      _dio.download('/thumbs/$hash', savePath);
      
  Future<void> downloadBlob(String hash, String savePath,
          {void Function(int, int)? onProgress}) =>
      _dio.download('/blobs/$hash', savePath, onReceiveProgress: onProgress);

  Future<void> downloadScaled(String hash, String savePath,
          {required double maxMp, required int quality, void Function(int, int)? onProgress}) =>
      _dio.download('/blobs/$hash/scaled', savePath,
          queryParameters: {'max_mp': maxMp, 'q': quality}, onReceiveProgress: onProgress);

  Future<void> ping() => _dio.get('/health');
}

final syncApiProvider = Provider<SyncApi>((ref) {
  final url = ref.watch(settingValue(AppSettings.photoRefServerUrl));
  final token = ref.watch(settingValue(AppSettings.photoRefApiKey));

  final api = SyncApi('$url/sync', token);
  ref.onDispose(api.close);
  return api;
});

class _Spec {
  const _Spec(this.table, this.pk);
  final String table;
  final List<String> pk;
  String get where => pk.map((c) => '$c = ?').join(' AND ');
  String idOf(Map<String, Object?> d) => pk.map((c) => d[c]).join(':');
}

Variable _v(Object? x) => switch (x) {
  null => Variable<String>(null),
  int i => Variable<int>(i),
  double d => Variable<double>(d),
  _ => Variable<String>(x.toString()),
};

class SyncService {
  SyncService(this.db, this.api, this.store, this.storage);
  final AppDatabase db;
  final SyncApi api;
  final BlobStore store;
  final StorageService storage;
  static const _specs = [
    _Spec('ref_items', ['id']),
    _Spec('ref_tags', ['id']),
    _Spec('ref_item_tags', ['item_id', 'tag_id']),
    _Spec('ref_notes', ['item_id']),
    _Spec('ref_annotations', ['item_id']),
    _Spec('ref_boards', ['id']),
    _Spec('ref_feedback', ['item_id', 'label']),
  ];

  late final _tables = {for (final t in db.allTables) t.actualTableName: t};
  final _columns = <String, Set<String>>{};
  bool _running = false;

  /// Push local changes, then pull remote ones. Throws if the server is unreachable.
  Future<void> run() async {
    if (_running) return;
    _running = true;
    try {
      await _push();
      await _pull();
    } finally {
      _running = false;
    }
    await _push();
    await _pull();
    storage.reconcile().ignore(); // start fetching device copies in the background
  }

  // push
  Future<void> _push() async {
    for (final spec in _specs) {
      final pending = (await db
          .customSelect("SELECT * FROM ${spec.table} WHERE sync_state != 'synced'")
          .get())
        .map((r) => r.data)
        .toList();

      for (var i = 0; i < pending.length; i += 200) {
        var chunk = pending.sublist(i, min(i + 200, pending.length));
        if (spec.table == 'ref_items') chunk = await _withBlobsUploaded(chunk);
        if (chunk.isEmpty) continue;

        final accepted = await api.push([
          for (final d in chunk)
            SyncRow(
              table: spec.table,
              id: spec.idOf(d),
              updatedAt: d['updated_at'] as int,
              deleted: d['deleted_at'] != null,
              data: Map.of(d),
            ),
        ]);

        for (final d in chunk) {
          if (!accepted.contains('${spec.table}/${spec.idOf(d)}')) continue;
          // only mark synced if the row wasn't edited again while we were pushing
          await db.customUpdate(
            "UPDATE ${spec.table} SET sync_state = 'synced' "
            'WHERE ${spec.where} AND updated_at = ?',
            variables: [for (final c in spec.pk) _v(d[c]), _v(d['updated_at'])],
          );
        }
      }
    }
  }

  /// Upload originals the server doesn't have. Items whose blob can't be uploaded are held back so other devices never see an item with no image.
  Future<List<Map<String, dynamic>>> _withBlobsUploaded(List<Map<String, dynamic>> rows) async {
    final hashes = {
      for (final r in rows) ...[
        if (r['blob_hash'] is String) r['blob_hash'] as String,
        if (r['original_hash'] is String) r['original_hash'] as String,
      ]
    };
    if (hashes.isEmpty) return rows;

    final failed = <String>{};
    for (final h in await api.missing(hashes.toList())) {
      final f = store.originalFile(h);
      try {
        if (!await f.exists()) throw Exception('original not on this device');
        await api.putBlob(h, f);
      } catch (_) {
        failed.add(h);
      }
    }
    return rows.where((r) => !failed.contains(r['blob_hash'])).toList();
  }

  // pull

  Future<void> _pull() async {
    var since = await _seq();
    final hashes = <String>{};
    while (true) {
      final page = await api.pull(since);
      await db.transaction(() async {
        for (final r in page.rows) {
          if (await _apply(r) && r.table == 'ref_items') {
            final h = r.data['blob_hash'];
            if (h is String) hashes.add(h);
          }
        }
        await _setSeq(page.nextSeq);
      });
      since = page.nextSeq;
      if (!page.more) break;
    }
    await _fetchThumbs(hashes);
  }

  Future<bool> _apply(SyncRow r) async {
    final spec = _specs.where((s) => s.table == r.table).firstOrNull;
    if (spec == null) return false; // unknown table, e.g. the smoke test row

    final cols = _columns[spec.table] ??= (await db
            .customSelect('PRAGMA table_info(${spec.table})')
            .get())
        .map((row) => row.read<String>('name'))
        .toSet();
    // only columns this build knows about (also keeps server-supplied names out of the SQL)
    final data = {
      for (final e in r.data.entries)
        if (cols.contains(e.key)) e.key: e.value
    };

    // keep a local edit that is newer than the incoming row
    final local = await db
        .customSelect(
          'SELECT updated_at, sync_state FROM ${spec.table} WHERE ${spec.where}',
          variables: [for (final c in spec.pk) _v(data[c])],
        )
        .getSingleOrNull();
    if (local != null &&
        local.read<String>('sync_state') != 'synced' &&
        local.read<int>('updated_at') > (data['updated_at'] as int)) {
      return false;
    }

    data['sync_state'] = 'synced';
    final keys = data.keys.toList();
    await db.customInsert(
      'INSERT OR REPLACE INTO ${spec.table} (${keys.join(',')}) '
      'VALUES (${List.filled(keys.length, '?').join(',')})',
      variables: [for (final k in keys) _v(data[k])],
      updates: {_tables[spec.table]!}, // makes your watch() streams refresh
    );
    return true;
  }

  // blobs
  Future<void> _fetchThumbs(Set<String> hashes) async {
    for (final h in hashes) {
      final f = store.thumbFile(h);
      if (await f.exists()) continue;
      try {
        await _download(f, (path) => api.downloadThumb(h, path));
      } catch (_) {/* retried on a later sync */}
    }
  }

  /// Call when the user opens a full-size image that was synced from another device.
  Future<File> ensureOriginal(String hash) async {
    final f = store.originalFile(hash);
    if (await f.exists()) return f;
    return _download(f, (path) => api.downloadBlob(hash, path));
  }

  Future<File> _download(File dest, Future<void> Function(String path) fetch) async {
    await dest.parent.create(recursive: true);
    final tmp = File('${dest.path}.part');
    try {
      await fetch(tmp.path);
      await tmp.rename(dest.path);
    } catch (_) {
      if (await tmp.exists()) await tmp.delete();
      rethrow;
    }
    return dest;
  }

  // cursor
  Future<int> _seq() async {
    final row = await (db.select(db.syncMeta)
          ..where((t) => t.metaKey.equals('last_pull_seq')))
        .getSingleOrNull();
    return int.tryParse(row?.metaValue ?? '') ?? 0;
  }

  Future<void> _setSeq(int v) => db.into(db.syncMeta).insertOnConflictUpdate(
      SyncMetaCompanion.insert(metaKey: 'last_pull_seq', metaValue: '$v'));
}

final syncServiceProvider = FutureProvider<SyncService>((ref) async => SyncService(
  ref.read(databaseProvider),
  ref.read(syncApiProvider),
  await BlobStore.open(),
  await ref.read(storageServiceProvider.future)
));