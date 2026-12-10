import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;
import 'package:photo_sync/models/app_settings_models.dart';
import 'package:photo_sync/models/blob_store.dart';
import 'package:photo_sync/models/board_model.dart';
import 'package:photo_sync/provider/database_providers.dart';
import 'package:photo_sync/services/sync.dart';

enum StorageMode { capped, full, thumbsOnly }

class StoragePolicy {
  const StoragePolicy({
    this.mode = StorageMode.capped,
    this.maxMp = 2,
    this.quality = 80,
    this.budgetMb = 0, // 0 = no limit
  });
  final StorageMode mode;
  final double maxMp;
  final int quality;
  final int budgetMb;

  StoragePolicy copyWith({StorageMode? mode, double? maxMp, int? quality, int? budgetMb}) =>
      StoragePolicy(
        mode: mode ?? this.mode,
        maxMp: maxMp ?? this.maxMp,
        quality: quality ?? this.quality,
        budgetMb: budgetMb ?? this.budgetMb,
      );

  bool sameAs(StoragePolicy o) =>
      mode == o.mode && maxMp == o.maxMp && quality == o.quality && budgetMb == o.budgetMb;

  String toJson() =>
      jsonEncode({'mode': mode.name, 'maxMp': maxMp, 'q': quality, 'budget': budgetMb});

  factory StoragePolicy.parse(String? s) {
    final base = StoragePolicy(
        mode: (Platform.isAndroid || Platform.isIOS) ? StorageMode.capped : StorageMode.full);
    if (s == null) return base;
    try {
      final j = jsonDecode(s) as Map<String, dynamic>;
      return StoragePolicy(
        mode: StorageMode.values.firstWhere((m) => m.name == j['mode'], orElse: () => base.mode),
        maxMp: (j['maxMp'] as num?)?.toDouble() ?? 2,
        quality: (j['q'] as num?)?.toInt() ?? 80,
        budgetMb: (j['budget'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return base;
    }
  }
}

class StorageUsage {
  const StorageUsage(this.thumbs, this.copies, this.copyCount, this.originals,
      this.originalCount, this.pinned);
  final int thumbs, copies, copyCount, originals, originalCount, pinned; // bytes
  int get total => thumbs + copies + originals;
}

String fmtBytes(int b) {
  if (b < 1024 * 1024) return '${(b / 1024).round()} KB';
  if (b < 1024 * 1024 * 1024) return '${(b / 1048576).toStringAsFixed(1)} MB';
  return '${(b / 1073741824).toStringAsFixed(2)} GB';
}

class StorageService {
  StorageService(this.db, this.api, this.store);
  final AppDatabase db;
  final SyncApi api;
  final BlobStore store;

  /// Download progress for the settings screen; null when idle.
  final progress = ValueNotifier<({int done, int total})?>(null);
  /// Bumped whenever the numbers on the settings screen may have changed.
  final usageTick = ValueNotifier<int>(0);

  bool _busy = false, _again = false;
  final _failedAt = <String, DateTime>{};

  // settings: local to this device, kept in sync_meta, not currently synced
  Future<String?> _get(String k) async => (await (db.select(db.syncMeta)
          ..where((t) => t.metaKey.equals(k)))
        .getSingleOrNull())
    ?.metaValue;

  Future<void> _set(String k, String v) => db
      .into(db.syncMeta)
      .insertOnConflictUpdate(SyncMetaCompanion.insert(metaKey: k, metaValue: v));

  Future<StoragePolicy> policy() async => StoragePolicy.parse(await _get('storage_policy'));

  Stream<StoragePolicy> watchPolicy() => (db.select(db.syncMeta)
        ..where((t) => t.metaKey.equals('storage_policy')))
      .watchSingleOrNull()
      .map((r) => StoragePolicy.parse(r?.metaValue));

  Future<void> setPolicy(StoragePolicy pol) async {
    await _set('storage_policy', pol.toJson());
    reconcile().ignore();
  }

  Set<String> _decode(String? s) {
    try {
      return {for (final e in jsonDecode(s ?? '[]') as List) e as String};
    } catch (_) {
      return <String>{};
    }
  }

  Future<Set<String>> _ids(String k) async => _decode(await _get(k));

  Stream<Set<String>> _watchIds(String k) => (db.select(db.syncMeta)
        ..where((t) => t.metaKey.equals(k)))
      .watchSingleOrNull()
      .map((r) => _decode(r?.metaValue));

  Future<Set<String>> pinnedBoardIds() => _ids('pinned_boards');
  Stream<Set<String>> watchPinnedBoards() => _watchIds('pinned_boards');
  Stream<Set<String>> watchPinnedItems() => _watchIds('pinned_items');

  Future<void> setBoardPinned(String id, bool on) => _setPin('pinned_boards', id, on);
  Future<void> setItemPinned(String id, bool on) => _setPin('pinned_items', id, on);

  Future<void> _setPin(String key, String id, bool on) async {
    final before = await pinnedHashes();
    final ids = await _ids(key);
    on ? ids.add(id) : ids.remove(id);
    await _set(key, jsonEncode(ids.toList()));
    if (!on && (await policy()).mode != StorageMode.full) {
      final gone = before.difference(await pinnedHashes());
      try {
        await _deleteOriginals(gone); // gives the space back right away
      } catch (_) {} // offline: they stay until the next "Free up space"
    }
    reconcile().ignore();
    usageTick.value++;
  }

  /// Blob hashes of everything pinned: pinned images plus every image on a pinned board.
  Future<Set<String>> pinnedHashes() async {
    final itemIds = {...await _ids('pinned_items')};
    final boardIds = await _ids('pinned_boards');
    if (boardIds.isNotEmpty) {
      final rows = await (db.select(db.refBoards)
            ..where((t) => t.id.isIn(boardIds) & t.deletedAt.isNull()))
          .get();
      for (final r in rows) {
        try {
          for (final n in BoardDoc.parse(r.canvasJson).nodes) {
            if (n.item != null) itemIds.add(n.item!);
          }
        } catch (_) {}
      }
    }
    if (itemIds.isEmpty) return <String>{};
    final items = await (db.select(db.refItems)
          ..where((t) => t.id.isIn(itemIds) & t.blobHash.isNotNull()))
        .get();
    return {for (final i in items) i.blobHash!};
  }

  // downloading
  Future<File> _download(File dest, Future<void> Function(String path) fetch) async {
    await dest.parent.create(recursive: true);
    final tmp = File('${dest.path}.${DateTime.now().microsecondsSinceEpoch}.part');
    try {
      await fetch(tmp.path);
      await tmp.rename(dest.path);
    } catch (_) {
      if (await tmp.exists()) await tmp.delete();
      if (await dest.exists() && await dest.length() > 0) return dest; // another download won
      rethrow;
    }
    return dest;
  }

  /// For viewers: something to show now. Returns the original or device copy if present
  Future<File> ensureViewable(String hash, {void Function(int, int)? onProgress}) async {
    final o = store.originalFile(hash);
    if (await o.exists()) return o;
    final c = store.cacheFile(hash);
    if (await c.exists()) return c;
    final pol = await policy();
    if (pol.mode == StorageMode.full) {
      return _download(o, (path) => api.downloadBlob(hash, path, onProgress: onProgress));
    }
    final f = await _download(
      c,
      (path) => api.downloadScaled(hash, path, maxMp: pol.maxMp, quality: pol.quality, onProgress: onProgress)
    );
    usageTick.value++;
    return f;
  }

  /// The thumbnail, downloaded if this device never got it.
  Future<File> ensureThumb(String hash) async {
    final f = store.thumbFile(hash);
    if (await f.exists()) return f;
    return _download(f, (path) => api.downloadThumb(hash, path));
  }

  /// The true original, for the viewer's "Load full quality" button.
  Future<File> fetchOriginal(String hash, {void Function(int, int)? onProgress}) async {
    final f = store.originalFile(hash);
    if (await f.exists()) return f;
    final r = await _download(f, (path) => api.downloadBlob(hash, path, onProgress: onProgress));
    usageTick.value++;
    return r;
  }

  /// Makes this device match the policy. Safe to call often.
  Future<void> reconcile() async {
    if (_busy) {
      _again = true;
      return;
    }
    _busy = true;
    try {
      do {
        _again = false;
        await _reconcileOnce();
      } while (_again);
    } catch (_) {
      // offline etc.: try again at the next sync
    } finally {
      _busy = false;
      progress.value = null;
      usageTick.value++;
    }
  }

  Future<void> _reconcileOnce() async {
    final pol = await policy();

    // changing the cap or quality makes the old device copies obsolete (needs the server to rebuild)
    final sig = '${pol.maxMp}_${pol.quality}';
    if (await _get('cache_sig') != sig) {
      await api.ping();
      if (await store.cacheDir.exists()) await store.cacheDir.delete(recursive: true);
      await _set('cache_sig', sig);
    }

    final pinned = await pinnedHashes();
    final rows = await db.customSelect(
      "SELECT blob_hash FROM ref_items WHERE kind = 'image' AND deleted_at IS NULL "
      "AND blob_hash IS NOT NULL AND sync_state = 'synced' ORDER BY created_at DESC",
    ).get();
    final all = <String>{for (final r in rows) r.read<String>('blob_hash')};

    final jobs = <(String, bool)>[]; // (hash, fullQuality)
    for (final h in pinned) {
      if (!store.originalFile(h).existsSync()) jobs.add((h, true));
    }
    for (final h in all) {
      if (pinned.contains(h) || store.originalFile(h).existsSync()) continue;
      if (pol.mode == StorageMode.full) {
        jobs.add((h, true));
      } else if (pol.mode == StorageMode.capped && !store.cacheFile(h).existsSync()) {
        jobs.add((h, false));
      }
    }
    final now = DateTime.now();
    jobs.removeWhere((j) {
      final t = _failedAt[j.$1];
      return t != null && now.difference(t) < const Duration(minutes: 10);
    });
    if (jobs.isEmpty) return;

    var used = 0;
    final budget = pol.budgetMb * 1024 * 1024;
    if (pol.budgetMb > 0) {
      final u = await usage();
      used = u.copies + u.originals - u.pinned;
    }

    var done = 0, fails = 0, next = 0;
    progress.value = (done: 0, total: jobs.length);
    Future<void> worker() async {
      while (fails < 5 && next < jobs.length) {
        final (h, full) = jobs[next++];
        if (!full && pol.budgetMb > 0 && used >= budget) continue; // over budget: stays a thumbnail
        try {
          final dest = full ? store.originalFile(h) : store.cacheFile(h);
          await _download(
            dest,
            (path) => full
                ? api.downloadBlob(h, path)
                : api.downloadScaled(h, path, maxMp: pol.maxMp, quality: pol.quality),
          );
          if (!full) used += await dest.length();
          fails = 0;
        } catch (_) {
          fails++;
          _failedAt[h] = DateTime.now();
        }
        progress.value = (done: ++done, total: jobs.length);
        if (done % 10 == 0) usageTick.value++;
      }
    }

    await Future.wait([worker(), worker(), worker()]);
  }

  // freeing space

  /// Deletes originals only if the server confirms it has them. Throws if the server can't be reached, in which case nothing is deleted.
  Future<({int files, int bytes})> _deleteOriginals(Iterable<String> hashes) async {
    final list = [for (final h in hashes) if (store.originalFile(h).existsSync()) h];
    if (list.isEmpty) return (files: 0, bytes: 0);
    final missing = <String>{};
    for (var i = 0; i < list.length; i += 400) {
      missing.addAll(await api.missing(list.sublist(i, math.min(i + 400, list.length))));
    }
    var files = 0, bytes = 0;
    for (final h in list) {
      if (missing.contains(h)) continue; // server doesn't have it: ours is the only copy
      final f = store.originalFile(h);
      try {
        final n = await f.length();
        await f.delete();
        files++;
        bytes += n;
      } catch (_) {}
    }
    return (files: files, bytes: bytes);
  }

  /// Removes full-size originals nobody needs on this device (not pinned, safe on the server).
  Future<({int files, int bytes})> freeSpace() async {
    if ((await policy()).mode == StorageMode.full) return (files: 0, bytes: 0);
    final pinned = await pinnedHashes();
    final hashes = <String>[];
    if (await store.originalsDir.exists()) {
      final re = RegExp(r'^[0-9a-f]{64}$');
      await for (final e in store.originalsDir.list(recursive: true, followLinks: false)) {
        final name = p.basename(e.path);
        if (e is File && re.hasMatch(name) && !pinned.contains(name)) hashes.add(name);
      }
    }
    final r = await _deleteOriginals(hashes);
    reconcile().ignore(); // refills device copies according to the policy
    usageTick.value++;
    return r;
  }

  /// Thumbnails-only mode: drop the device copies as well.
  Future<void> clearDeviceCopies() async {
    if (await store.cacheDir.exists()) await store.cacheDir.delete(recursive: true);
    usageTick.value++;
  }

  Future<StorageUsage> usage() async {
    final pinned = await pinnedHashes();
    var thumbs = 0, copies = 0, copyCount = 0, originals = 0, originalCount = 0, pinnedBytes = 0;
    Future<void> walk(Directory d, void Function(File f, int len) visit) async {
      if (!await d.exists()) return;
      await for (final e in d.list(recursive: true, followLinks: false)) {
        if (e is File) {
          try {
            visit(e, await e.length());
          } catch (_) {}
        }
      }
    }

    await walk(Directory(p.join(store.root.path, 'thumbs')), (_, n) => thumbs += n);
    await walk(store.cacheDir, (_, n) {
      copies += n;
      copyCount++;
    });
    await walk(store.originalsDir, (f, n) {
      originals += n;
      originalCount++;
      if (pinned.contains(p.basename(f.path))) pinnedBytes += n;
    });
    return StorageUsage(thumbs, copies, copyCount, originals, originalCount, pinnedBytes);
  }
}

final storageServiceProvider = FutureProvider<StorageService>((ref) async =>
    StorageService(ref.read(databaseProvider), ref.read(syncApiProvider), await BlobStore.open()));

final storagePolicyProvider = StreamProvider.autoDispose<StoragePolicy>((ref) async* {
  yield* (await ref.watch(storageServiceProvider.future)).watchPolicy();
});

final pinnedBoardsProvider = StreamProvider.autoDispose<Set<String>>((ref) async* {
  yield* (await ref.watch(storageServiceProvider.future)).watchPinnedBoards();
});

final pinnedItemsProvider = StreamProvider.autoDispose<Set<String>>((ref) async* {
  yield* (await ref.watch(storageServiceProvider.future)).watchPinnedItems();
});