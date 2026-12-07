import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math';
import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:photo_sync/Widgets/gallery_layout.dart';
import 'package:photo_sync/Widgets/progress_popups.dart';
import 'package:photo_sync/Widgets/search_popup.dart';
import 'package:photo_sync/models/immich_models.dart';
import 'package:photo_sync/provider/body_provider.dart';
import 'package:photo_sync/provider/database_providers.dart';
import 'package:photo_sync/provider/people_provider.dart';
import 'package:photo_sync/provider/selection_provider.dart';
import 'package:photo_sync/services/api_service.dart';
import 'package:photo_sync/services/tools.dart';

import '../services/gallery_disk_cache.dart';

class MonthBucket {
  final String timeBucket;
  final String key;
  final int year;
  final int month;
  final int count;
  final List<GalleryItem>? assets;
  final bool loading;

  const MonthBucket({
    required this.timeBucket,
    required this.key,
    required this.year,
    required this.month,
    required this.count,
    this.assets,
    this.loading = false,
  });

  MonthBucket copyWith({List<GalleryItem>? assets, bool? loading, int? count}) =>
    MonthBucket(
      timeBucket: timeBucket,
      key: key,
      year: year,
      month: month,
      count: count ?? this.count,
      assets: assets ?? this.assets,
      loading: loading ?? this.loading,
    );
}

class GalleryBucketState {
  final List<ImageAsset> assets;
  final List<GalleryItem> items; // grouped (stacked) view of [assets]
  final int pendingCount; // assets not loaded yet; sizes placeholder rows
  final bool showHeaders; // false for search results (not date ordered)
  final bool initialising;
  final String? error;

  GalleryBucketState({
    this.assets = const [],
    this.pendingCount = 0,
    this.showHeaders = true,
    this.initialising = false,
    this.error,
  }) : items = groupAssets(assets);

  const GalleryBucketState._(this.assets, this.items, this.pendingCount,
      this.showHeaders, this.initialising, this.error);

  GalleryBucketState copyWith({
    List<ImageAsset>? assets,
    int? pendingCount,
    bool? initialising,
    String? error,
  }) =>
      GalleryBucketState._(
        assets ?? this.assets,
        assets == null ? items : groupAssets(assets), // regroup only on change
        pendingCount ?? this.pendingCount,
        showHeaders,
        initialising ?? this.initialising,
        error ?? this.error,
      );
}

class _CacheEntry {
  final GalleryBucketState state; // always a COMPLETE load (pendingCount == 0)
  final int total; // month-count total from the server when it was loaded
  final DateTime at;
  const _CacheEntry(this.state, this.total, this.at);
}


final immichServiceProvider = Provider<ImmichService>((ref) {
  final config = ref.watch(immichConfigProvider);
  final service = ImmichService(config);
  ref.onDispose(service.close);
  return service;
});

final galleryBucketProvider = NotifierProvider<GalleryBucketNotifier, GalleryBucketState>(
  GalleryBucketNotifier.new,
);

final flatGalleryProvider = Provider<List<GalleryItem>>(
  (ref) => ref.watch(galleryBucketProvider).items,
);

class SearchOptionsNotifier extends Notifier<SearchOptions> {
  @override
  SearchOptions build() {
    return SearchOptions(query: '', searchType: SearchType.context);
  }

  void updateState(SearchOptions options) {
    state = options;
  }

  SearchOptions updateQuery(String query) {
    state = state.copyWith(query: query);
    return state;
  }
}

final searchOptionsProvider = NotifierProvider<SearchOptionsNotifier, SearchOptions>(
  SearchOptionsNotifier.new,
);

class GalleryBucketNotifier extends Notifier<GalleryBucketState> {
  ImmichService get _service => ref.read(immichServiceProvider);
  bool isLocal = false;
  List<ImageAsset> fullLocal = [];

  SearchOptions get _activeOptions => ref.read(searchOptionsProvider);
  CancelToken _cancelToken = CancelToken();

  bool get hasMore => _hasMore;
  bool _hasMore = false;

  Set<ImageAsset> uploadQueue = {};

  int pulledItems = 80;

  int _page = 1;
  // The fetcher used by the current flat mode - kept so loadMore() can request the next page without knowing which mode is active.
  Future<List<ImageAsset>> Function(int page)? _flatFetcher;
  static const _kIndexPageSize = 500;
  int _loadGen = 0; // invalidates in-flight index loads when a new load starts
  GalleryBucketState? _priorState;

static const _kMaxMemEntries = 3;
static const _kMaxAge = Duration(minutes: 5);
static const _kPublishEveryMs = 700;

final _memCache = LinkedHashMap<String, _CacheEntry>();
late final String _mainKey =
    _cacheKey(SearchOptions(query: '', searchType: SearchType.context));
String? _activeKey;
  @override
  GalleryBucketState build() {
    Future.microtask(_initRemote);
    return GalleryBucketState(initialising: true);
  }
  
  Future<void> refresh() async {
    if (isLocal) {
      state = GalleryBucketState(assets: fullLocal);
    } else {
      await _initRemote(force: true); // silent full reload, no spinner
      ref.invalidate(downloadedPhotosProvider);
    }
  }

  Future<void> loadCloud({bool? isFavorite, bool? isTrashed, bool? isArchived, String? personId, Set<String>? tags}) async {
    cancel();
    isLocal = false;
    fullLocal = [];
    _priorState = null;
    _flatFetcher = null;
    final newOptions = SearchOptions(query: '', searchType: SearchType.context, isFavorite: isFavorite, isTrashed: isTrashed, personIds: {?personId}, tags: {...?tags});
    ref.read(searchOptionsProvider.notifier).updateState(newOptions);
    await _initRemote();
  }

  Future<void> loadLocal(List<ImageAsset> assets) async {
    isLocal = true;
    fullLocal = [...assets]
      ..sort((a, b) => b.fileCreatedAt.compareTo(a.fileCreatedAt));
    _hasMore = fullLocal.length > pulledItems;
    _page = 1;
     _priorState = null;
    _flatFetcher = null;
    
    state = GalleryBucketState(assets: fullLocal);
    checkImmichStatusInBackground(fullLocal.take(pulledItems).toList());
  }

  void searchFromOptions(SearchOptions options, {bool force = false}) async {
    final results = await smartSearch(options, force: force);
    if (results == null) return;
    _hasMore = results.length >= pulledItems;
    _setFlat(await _applyLocalPaths(results), hasMore: _hasMore);
  }

  String _cacheKey(SearchOptions o) {
    final display = o.display?.map((e) => e.toString()).toList()?..sort();
    final persons = o.personIds.toList()..sort();
    final tags = o.tags.toList()..sort();
    return [
      o.query, o.searchType, o.sortOrder, o.mediaType, o.untagged,
      o.isFavorite, o.isTrashed,
      o.startDate?.toIso8601String(), o.endDate?.toIso8601String(),
      display, persons, tags,
      o.placeFilter.country, o.placeFilter.state, o.placeFilter.city,
      o.cameraFilter.make, o.cameraFilter.model, o.cameraFilter.lens,
    ].join('|');
  }

  Future<List<ImageAsset>?> smartSearch(
    SearchOptions options, {
    bool fetchMore = false,
    bool force = false,
  }) async {
    ref.read(searchOptionsProvider.notifier).updateState(options);

    // Empty context search -> restore prior
    if (options.isEmpty() && !force) {
      _restorePrior();
      return null;
    }

    if (!fetchMore) {
      _priorState ??= state;
      _page = 1;
      state = state.copyWith(initialising: true);
    } else {
      _page++;
    }

    final results = isLocal
      ? localSearch(searchOptions: options, page: _page)
      : (await _service.search(searchOptions: options, page: _page, cancelToken: _cancelToken)).$1;

    return results;
  }

  List<ImageAsset> localSearch({
    required SearchOptions searchOptions,
    required int page,
  }) {
    return fullLocal.sorted((a, b) {
      final cmp = a.fileCreatedAt.compareTo(b.fileCreatedAt);
      return searchOptions.sortOrder == SortOrder.desc ? -cmp : cmp;
    })
    .where((asset) {
      final matchesQuery = searchOptions.query.isEmpty 
        || asset.baseName.toLowerCase().contains(searchOptions.query.toLowerCase());
      final matchesMediaType = searchOptions.mediaType == null 
        || asset.isOfType(searchOptions.mediaType!);
      final matchesDate = (searchOptions.startDate == null 
        || asset.fileCreatedAt.isAfter(searchOptions.startDate!)) &&
          (searchOptions.endDate == null || asset.fileCreatedAt.isBefore(searchOptions.endDate!));
      final matchesMake = (searchOptions.cameraFilter.isEmpty()) 
        ||  (asset.exifInfo['make'] != null && asset.exifInfo['make']!.toLowerCase() == searchOptions.cameraFilter.make!.toLowerCase());
      final matchesModel = (searchOptions.cameraFilter.isEmpty()) 
        ||  (asset.exifInfo['model'] != null && asset.exifInfo['model']!.toLowerCase() == searchOptions.cameraFilter.model!.toLowerCase());
      final matchesLensModel = (searchOptions.cameraFilter.isEmpty()) 
        ||  (asset.exifInfo['lensModel'] != null && asset.exifInfo['lensModel']!.toLowerCase() == searchOptions.cameraFilter.lens!.toLowerCase());

      return matchesQuery && matchesMediaType && matchesDate && matchesMake && matchesModel && matchesLensModel;
    }).skip((page - 1) * pulledItems).take(pulledItems).toList();
  }


  Future<void> loadMore() async {
    if (!_hasMore) return;

    List<ImageAsset> results;
    if (_flatFetcher != null) {
      _page++;
      results = await _flatFetcher!(_page);
    } else {
      final r = await smartSearch(_activeOptions, fetchMore: true);
      if (r == null) return;
      results = r;
    }

    _hasMore = results.length >= pulledItems;
    _setFlat([...state.assets, ...await _applyLocalPaths(results)],
        hasMore: _hasMore);
  }

  void removeAssets(Set<ImageAsset> toRemove) {
    final ids = toRemove.map((a) => a.id).toSet();
    state = state.copyWith(
      assets: state.assets.where((a) => !ids.contains(a.id)).toList(),
    );
    _syncCache();
    fullLocal.removeWhere(toRemove.contains);
  }

  Future<void> updateAssets(
    Map<String, ImageAsset Function(ImageAsset)> updates,
  ) async {
    var changed = false;
    final next = state.assets.map((a) {
      final u = updates[a.id];
      if (u == null) return a;
      changed = true;
      return u(a);
    }).toList();
    if (changed) state = state.copyWith(assets: next);
    _syncCache();
  }

  Future<void> updateAsset(
    String assetId,
    ImageAsset Function(ImageAsset asset) updater,
  ) => updateAssets({assetId: updater});

  Future<void> checkImmichStatusInBackground(List<ImageAsset> assets) async {
    const batchSize = 50;
    for (var i = 0; i < assets.length; i += batchSize) {
      final batch = assets.sublist(i, min(i + batchSize, assets.length));
      final results = await Future.wait(
        batch.map((a) => _service.findExistingByMetadata(asset: a)),
      );
      final updates = <String, ImageAsset Function(ImageAsset)>{};
      for (final (j, asset) in batch.indexed) {
        final match = results[j];
        if (match == null) continue;
        final enriched = asset.copyWith(
          imageSources: {...asset.imageSources, ImageSource.immich},
          id: match['id'] as String,
          isFavorite: match['isFavorite'] as bool,
        );
        final li = fullLocal.indexWhere((a) => a.localPath == asset.localPath);
        if (li != -1) fullLocal[li] = enriched;
        // Keyed by the id the asset has NOW (the old code used enriched.id,
        // which can't match yet. See question 7).
        updates[asset.id] = (_) => enriched;
      }
      await updateAssets(updates);
    }
  }

  void toggleFavorite(ImageAsset asset) async {
    final newValue = !asset.isFavorite;
    await updateAsset(asset.id, (a) => a.copyWith(isFavorite: newValue));
    await _service.favoriteImmichAsset(asset.id, newValue);
  }

  Future<bool> restoreFromTrash(ImageAsset asset) async {
    removeAssets({asset});
    return _service.restoreFromTrash([asset.id]);
  }

  Future<void> deleteAssets(
    Set<ImageAsset> assets, {
    bool isTrashed = false,
    Function(List<ImageAsset>)? deleteFromExternalSource,
  }) async {
    List<ImageAsset> externalSourceAssets = [];
    try {
      if (isLocal) {
        final toDelete = fullLocal.where(assets.contains).toList();
        for (final asset in toDelete) {
          fullLocal.remove(asset);
          if (asset.localPath != null) {
            final f = File(asset.localPath!);
            if (f.existsSync()) f.deleteSync();
            if (asset.imageSources.contains(ImageSource.immich)) {
              externalSourceAssets.add(asset);
            }
          }
        }
        if (externalSourceAssets.isNotEmpty &&
            deleteFromExternalSource != null) {
          final confirmed =
              await deleteFromExternalSource(externalSourceAssets);
          await _service.deleteAssets(
            confirmed.map((e) => e.id).toList(),
            force: true,
          );
        }
      } else {
        await _service.deleteAssets(
          assets.map((e) => e.id).toList(),
          force: isTrashed,
        );
        for (final asset in assets) {
          if (asset.localPath != null) {
            final f = File(asset.localPath!);
            if (!f.existsSync()) continue;
            externalSourceAssets.add(asset);
          }
        }
        if (externalSourceAssets.isNotEmpty &&
            deleteFromExternalSource != null) {
          final confirmed =
              await deleteFromExternalSource(externalSourceAssets);
          for (final a in confirmed) {
            final f = File(a.localPath!);
            if (f.existsSync()) f.deleteSync();
          }
        }
      }
      removeAssets(assets);
      final currentPage = ref.read(appBodyProvider);
      ref.read(selectionProvider(currentPage).notifier).clear();
    } catch (e) {
      throw Exception('Failed to delete assets: $e');
    }
  }

  Future<void> uploadToImmich(
    ImageAsset asset, {
    ProgressController? popupController,
  }) async {
    final cleanPath = asset.localPath?.replaceAll(r'\\', r'\');
    if (cleanPath == null || uploadQueue.contains(asset)) return;
    uploadQueue.add(asset);
    try {
      final newId = await _service.uploadToImmich(
        cleanPath,
        onProgress: popupController != null
          ? (sent, total) => popupController.update(
                filename: asset.originalFileName.split('/').last,
                sent: sent,
                total: total,
              )
          : null,
      );
      if (newId != null) {
        await updateAsset(asset.id, (a) => a.copyWith(
          imageSources: {...a.imageSources, ImageSource.immich},
          id: newId,
        ));
      }
    } finally {
      uploadQueue.remove(asset);
    }
  }

  Future<Map<String, Map>?> checkExisting(List<ImageAsset> assets) async {
    final result = <String, Map>{};
    for (final a in assets) {
      final res = await _service.findExistingByMetadata(asset: a);
      if (res != null) result[a.id] = res;
    }
    return result;
  }

  Future<void> changeAssetDate(ImageAsset asset, String dateString) async {
    await updateAsset(asset.id, (a) => a.copyWith(fileCreatedAt: DateTime.parse(dateString)));
    await _service.changeAssetDate(asset.id, dateString);
  }

  Future<List<ImmichPerson>> getPeople() => _service.getPeople();

  Future<void> _initRemote({bool force = false}) async {
    final gen = ++_loadGen;
    cancel();
    isLocal = false;
    _hasMore = false;
    _priorState = null;
    _flatFetcher = null;

    final opts = _activeOptions;
    final token = _cancelToken;
    final key = _cacheKey(opts);
    _activeKey = key;

    var cached = _memCache[key];
    if (cached == null && !force && key == _mainKey) {
      cached = await _readDisk();
      if (gen != _loadGen) return;
    }

    if (cached != null) {
      // Show what we have immediately, then check whether it is stale.
      _remember(key, cached.state, cached.total, cached.at);
      state = cached.state;
      await _revalidate(gen, opts, token, key, cached, forceFull: force);
      return;
    }

    state = GalleryBucketState(initialising: true);
    await _loadIndex(gen, opts, token, key, progressive: true);
  }
  Future<_CacheEntry?> _readDisk() async {
    final r = await GalleryDiskCache.read();
    if (r == null) return null;
    final assets = await _applyLocalPaths(r.assets);
    return _CacheEntry(GalleryBucketState(assets: assets), r.total, r.savedAt);
  }
  Future<void> _revalidate(
    int gen,
    SearchOptions opts,
    CancelToken token,
    String key,
    _CacheEntry cached, {
    required bool forceFull,
  }) async {
    if (!forceFull && DateTime.now().difference(cached.at) < _kMaxAge) {
      // One tiny request. Same count => nothing was added or removed.
      final total = await _fetchTotal(opts, token);
      if (gen != _loadGen) return;
      if (total < 0 || total == cached.total) return; // offline, or unchanged
    }
    await _loadIndex(gen, opts, token, key, progressive: false);
  }
  ///  progressive: true  -> publish page 1 at once, then at most every 700 ms
  ///                        (first load, nothing cached)
  ///  progressive: false -> publish once at the end (silent refresh over a cache)
  Future<void> _loadIndex(
    int gen,
    SearchOptions opts,
    CancelToken token,
    String key, {
    required bool progressive,
  }) async {
    try {
      final totalFuture = _fetchTotal(opts, token);
      final loaded = <ImageAsset>[];
      final clock = Stopwatch()..start();
      var lastPublish = 0;
      var page = 1;
      var total = -1;
      String? next;

      do {
        final (items, nextPage) = await _service.search(
          searchOptions: opts, // must be newest-first (see earlier question 5)
          page: page,
          size: _kIndexPageSize,
          cancelToken: token,
          withExif: false,
          withPeople: false,
        );
        if (gen != _loadGen) return;
        loaded.addAll(await _applyLocalPaths(items));
        if (gen != _loadGen) return;
        if (page == 1) total = await totalFuture;

        next = nextPage;
        final isLast = next == null;
        final due = progressive &&
            (page == 1 || clock.elapsedMilliseconds - lastPublish >= _kPublishEveryMs);
        if (isLast || due) {
          lastPublish = clock.elapsedMilliseconds;
          state = GalleryBucketState(
            assets: List<ImageAsset>.of(loaded),
            pendingCount: isLast ? 0 : max(1, total - loaded.length),
          );
        }
        page++;
      } while (next != null);

      _remember(key, state, total);
      if (key == _mainKey) unawaited(GalleryDiskCache.write(loaded, total));
    } catch (e) {
      if (gen != _loadGen) return; // superseded or cancelled
      debugPrint('[Gallery] index load failed: $e');
      // A failed silent refresh keeps showing the cache. Only a first load errors.
      if (progressive) {
        state = state.copyWith(
            initialising: false, pendingCount: 0, error: e.toString());
      }
    }
  }

  /// Sum of the month counts; -1 if the request fails (offline etc.).
  Future<int> _fetchTotal(SearchOptions o, CancelToken token) async {
    try {
      final m = await _service.fetchMonthBuckets(
        isFavorite: o.isFavorite,
        isTrashed: o.isTrashed,
        personId: o.personIds.elementAtOrNull(0),
        tags: o.tags,
        cancelToken: token,
      );
      return m.values.fold<int>(0, (a, b) => a + b);
    } catch (_) {
      return -1;
    }
  }

  void _setFlat(List<ImageAsset> assets, {required bool hasMore}) {
    state = GalleryBucketState(assets: assets, showHeaders: false);
    _hasMore = hasMore;
  }
  
  Future<List<ImageAsset>> _applyLocalPaths(List<ImageAsset> assets) async {
    final downloaded = await ref.read(downloadedPhotosProvider.future);
    if (downloaded.isEmpty) return assets;

    final dir = await getLocalPhotoDirectory();
    return assets.map((asset) {
      if (!downloaded.contains(asset.originalFileName)) return asset;
      final localPath = '${dir.path}\\${asset.originalFileName}';
      return asset.copyWith(
        localPath: localPath,
        imageSources: {...asset.imageSources, ImageSource.local},
      );
    }).toList();
  }

  void _restorePrior() {
    if (_priorState != null) {
      state = _priorState!;
      _priorState = null;
    }
    _flatFetcher = null;
    _hasMore = false;
  }

  void cancel() {
    _cancelToken.cancel();
    _cancelToken = CancelToken();
  }

  Future<File> downloadAsset(ImageAsset asset, ProgressController? popupController) async {
    Directory? dir = await getLocalPhotoDirectory();

    final String sanitizedName = asset.originalFileName.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
    final String fullSavePath = p.join(dir.path, sanitizedName);
    
    final File file =  await _service.downloadAsset(asset.id, fullSavePath, onProgress: popupController != null
      ? (received, total) => popupController.update(
            filename: asset.originalFileName.split('/').last,
            sent: received,
            total: total,
          )
      : null,
    );
    await updateAsset(asset.id, (a) => a.copyWith(imageSources: {...a.imageSources, ImageSource.local}));
    return file;
  }

  Future<void> addFace({
    required String assetId, 
    required String personId,
    required Map<String, double> boundingBox,
    required (int, int) imageSize,
  }) async {
    final result = await _service.addFace(
      assetId: assetId,
      personId: personId,
      boundingBox: boundingBox,
      imageSize: imageSize,
    );

    if (!result) return;
    await updateAsset(assetId, (a) => a.copyWith(
      people: {...a.people, personId},
    ));
    ref.invalidate(assetFacesProvider(assetId));
  }
  
  void removeFace({
    required String assetId, 
    required AssetFace face,
  }) async {
    final result = await _service.removeFace(
      faceId: face.id,
    );

    if (!result) return;
    await updateAsset(assetId, (a) => a.copyWith(
      people: a.people.where((p) => p != face.personId).toSet(),
    ));
    ref.invalidate(assetFacesProvider(assetId));
  }

  void reAssignFace({
    required String assetId, 
    required AssetFace face,
    required String newPersonId,
  }) async {
    final result = await _service.reAssignFace(
      faceId: face.id,
      assetId: assetId,
      newPersonId: newPersonId,
    );

    if (!result) return;
    await updateAsset(assetId, (a) => a.copyWith(
      people: (a.people.where((p) => p != face.personId).toSet())..add(newPersonId),
    ));
    ref.invalidate(assetFacesProvider(assetId));
  }

  Future<Set<ImmichTag>?> getAssetTags(String assetId) async{
    return await _service.getAssetTags(assetId);
  }

  Future<void> addAssetTags(Set<String> assetIds, Set<String> tags) async{
    final result = await _service.addAssetTags(assetIds, tags);
    if (!result) return;
    for (final id in assetIds) {
      await updateAsset(id, (a) => a.copyWith(
        tags: {...a.tags, ...tags},
      ));
    }
  }

  void _remember(String key, GalleryBucketState s, int total, [DateTime? at]) {
    _memCache.remove(key); // re-insert so the most recently used sits last
    _memCache[key] = _CacheEntry(s, total, at ?? DateTime.now());
    while (_memCache.length > _kMaxMemEntries) {
      final victim =
          _memCache.keys.firstWhere((k) => k != _mainKey, orElse: () => '');
      if (victim.isEmpty) break; // never evict the main timeline
      _memCache.remove(victim);
    }
  }

  /// Keep the cached copy in step with local edits (favourite, delete, ...).
  void _syncCache() {
    final key = _activeKey;
    final old = key == null ? null : _memCache[key];
    if (old == null ||
        isLocal ||
        state.initialising ||
        state.pendingCount != 0 ||
        !state.showHeaders) {
      return;
    }
    _memCache[key!] = _CacheEntry(state, old.total, old.at);
  }
}