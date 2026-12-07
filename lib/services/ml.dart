import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photo_sync/models/app_settings_models.dart';
import 'package:photo_sync/models/settings/app_settings.dart';
import 'package:photo_sync/provider/ref_providers.dart';
import 'package:photo_sync/provider/settings_provider.dart';

class SearchResponse {
  SearchResponse(this.ids, this.label);
  final List<String> ids;
  final String? label; // null for colour/composition-only queries
}

class ItemTags {
  ItemTags(this.labels, this.palette, this.comp, this.match);
  final List<({String label, String key, double p})> labels;
  final List<({String hex, double frac})> palette;
  final Map<String, double> comp;
  final Map<String, dynamic>? match; // {label, sim, rank, of}

  factory ItemTags.fromJson(Map<String, dynamic> j) => ItemTags(
        [
          for (final l in j['labels'] as List)
            (label: l['label'] as String, key: l['key'] as String, p: (l['p'] as num).toDouble())
        ],
        [
          for (final c in (j['palette'] as List? ?? const []))
            (hex: c['hex'] as String, frac: (c['frac'] as num).toDouble())
        ],
        {
          for (final e in (j['comp'] as Map).entries)
            e.key as String: (e.value as num).toDouble()
        },
        j['match'] as Map<String, dynamic>?,
      );
}

class SearchApi {
  SearchApi(String baseUrl, String token)
      : _dio = Dio(BaseOptions(
          baseUrl: baseUrl,
          headers: {'Authorization': 'Bearer $token'},
          connectTimeout: const Duration(seconds: 3), // fail fast when offline
          receiveTimeout: const Duration(seconds: 15),
        ));
  final Dio _dio;

  void close() => _dio.close(force: true);

  Future<SearchResponse> search(String q, {double? margin, double? minSim}) async {
    final res = await _dio.get('/search', queryParameters: {
      'q': q,
      'limit': 100,
      'margin': ?margin,
      'min_sim': ?minSim,
    });
    return SearchResponse(
      [for (final r in res.data['results'] as List) r['itemId'] as String],
      res.data['label'] as String?,
    );
  }

  Future<ItemTags> tags(String hash, {String q = ''}) async {
    final res = await _dio.get('/tags/$hash', queryParameters: {if (q.isNotEmpty) 'q': q});
    return ItemTags.fromJson(Map<String, dynamic>.from(res.data));
  }
}

final searchApiProvider = Provider<SearchApi>((ref) {
  final url = ref.watch(settingValue(AppSettings.photoRefServerUrl));
  final token = ref.watch(settingValue(AppSettings.photoRefApiKey));

  final api = SearchApi('$url/ml', token);
  ref.onDispose(api.close);
  return api;
});

List<RefItem> fuse(List<RefItem> keyword, List<RefItem> semantic) {
  final scores = <String, double>{};
  final byId = <String, RefItem>{};
  void add(List<RefItem> list) {
    for (var i = 0; i < list.length; i++) {
      byId[list[i].id] = list[i];
      scores[list[i].id] = (scores[list[i].id] ?? 0) + 1 / (60 + i); // reciprocal rank fusion
    }
  }
  add(keyword);
  add(semantic);
  final ids = scores.keys.toList()..sort((a, b) => scores[b]!.compareTo(scores[a]!));
  return [for (final id in ids) byId[id]!];
}

class SearchQuery extends Notifier<String> {
  @override
  String build() => '';
  void set(String q) => state = q.trim();
}

final searchQueryProvider = NotifierProvider<SearchQuery, String>(SearchQuery.new);

final keywordResultsProvider = StreamProvider.autoDispose<List<RefItem>>((ref) {
  final q = ref.watch(searchQueryProvider);
  if (q.isEmpty) return Stream.value(const <RefItem>[]);
  return ref.watch(refDaoProvider).watchKeywordSearch(q);
});

final semanticSearchProvider = FutureProvider.autoDispose<SearchResponse?>((ref) async {
  final q = ref.watch(searchQueryProvider);
  if (q.isEmpty) return null;
  try {
    return await ref.read(searchApiProvider).search(q);
  } catch (e) {
    debugPrint('semantic search failed: $e'); // offline, model loading, bad URL
    return null;
  }
});

final semanticItemsProvider = FutureProvider.autoDispose<List<RefItem>>((ref) async {
  final r = await ref.watch(semanticSearchProvider.future);
  if (r == null) return const <RefItem>[];
  return ref.read(refDaoProvider).itemsByIds(r.ids);
});

/// The label corrections attach to for the current query (null = none available).
final searchLabelProvider = Provider.autoDispose<String?>(
    (ref) => ref.watch(semanticSearchProvider).value?.label);

final verdictsProvider = StreamProvider.autoDispose<Map<String, int>>((ref) {
  final label = ref.watch(searchLabelProvider);
  if (label == null) return Stream.value(const <String, int>{});
  return ref.watch(refDaoProvider).watchVerdicts(label);
});

final confirmedItemsProvider = FutureProvider.autoDispose<List<RefItem>>((ref) async {
  final v = await ref.watch(verdictsProvider.future);
  final ids = [for (final e in v.entries) if (e.value > 0) e.key];
  return ref.read(refDaoProvider).itemsByIds(ids);
});

final searchResultsProvider = Provider.autoDispose<List<RefItem>>((ref) {
  final kw = ref.watch(keywordResultsProvider).value ?? const <RefItem>[];
  final sem = ref.watch(semanticItemsProvider).value ?? const <RefItem>[];
  final yes = ref.watch(confirmedItemsProvider).value ?? const <RefItem>[];
  final verdicts = ref.watch(verdictsProvider).value ?? const <String, int>{};
  final fused = sem.isEmpty ? kw : fuse(kw, sem);

  // Your corrections apply instantly, before the server has seen them.
  final seen = <String>{};
  return [
    for (final i in [...yes, ...fused])
      if (verdicts[i.id] != -1 && seen.add(i.id)) i,
  ];
});