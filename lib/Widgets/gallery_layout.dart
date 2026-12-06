import 'dart:math' as math;

// Import whichever of these files defines GalleryItem / ImageAsset in your project.
import 'package:photo_sync/models/immich_models.dart';
import 'package:photo_sync/services/api_service.dart';

const double kTileSpacing = 2.0;
const double kHeaderHeight = 32.0;
const double kMaxTileExtent = 100.0;

const _monthNames = [
  '', 'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];
String monthName(int m) => _monthNames[m];

// ---------------------------------------------------------------------------
// Grouping: done ONCE over the whole list, so a stack can never be split
// across separately loaded chunks.
// ---------------------------------------------------------------------------

/// Input must be sorted newest-first. Output keeps that order, with each
/// stack placed where its NEWEST member appears (so a stack that straddles a
/// month boundary lands in the newer / "first" month).
List<GalleryItem> groupAssets(List<ImageAsset> assets) {
  final grouped = <String, List<ImageAsset>>{}; // LinkedHashMap: insertion order
  for (final a in assets) {
    // NOTE: pixelPairKey is never null, so the baseName fallback is unreachable.
    grouped.putIfAbsent(a.pixelPairKey ?? a.baseName, () => []).add(a);
  }

  final result = <GalleryItem>[];
  for (final group in grouped.values) {
    if (group.length == 1) {
      result.add(SingleAsset(group.first));
      continue;
    }
    final primary = group.firstWhere(
      (a) {
        final name = a.originalFileName.toLowerCase().split('-').last;
        return name.contains('01') || name.contains('cover');
      },
      orElse: () => group.firstWhere((a) => a.isJpg, orElse: () => group.first),
    );
    result.add(StackedAssets(
      primary: primary,
      containsRaw: group.any((a) => a.isRaw),
      children: group.where((a) => a.id != primary.id).toList(),
    ));
  }
  return result;
}

/// The date that decides which month an item is listed under.
/// Change this one function if you want UTC or Immich's localDateTime instead.
DateTime _monthDate(GalleryItem item) {
  final d = switch (item) {
    SingleAsset(:final asset) => asset.fileCreatedAt,
    StackedAssets(:final primary, :final children) => children.fold<DateTime>(
        primary.fileCreatedAt,
        (m, a) => a.fileCreatedAt.isAfter(m) ? a.fileCreatedAt : m,
      ),
  };
  return d.toLocal();
}
int _assetCount(GalleryItem item) => switch (item) {
      SingleAsset() => 1,
      StackedAssets(:final children) => 1 + children.length,
    };
// ---------------------------------------------------------------------------
// Layout: flat rows + prefix-sum offsets. Every extent is known up front, so
// the scrubber and scroll extents are exact and never need correcting.
// ---------------------------------------------------------------------------

sealed class GalleryRow {
  const GalleryRow();
}

class HeaderRow extends GalleryRow {
  final int year, month, count;
  const HeaderRow(this.year, this.month, this.count);
}

class TileRow extends GalleryRow {
  final List<GalleryItem> items;
  const TileRow(this.items);
}

/// Stand-in for assets that are still being fetched (bottom of the list only).
class PlaceholderRow extends GalleryRow {
  final int count;
  const PlaceholderRow(this.count);
}

class MonthMark {
  final int year, month, count;
  final double offset; // from the start of the rows (excludes any list header)
  const MonthMark(this.year, this.month, this.count, this.offset);
}

class GalleryLayout {
  final List<GalleryRow> rows;
  final List<double> offsets; // length rows.length + 1
  final List<MonthMark> months;
  final int cols;
  final double tileSize;

  static GalleryLayout? _last;
  static List<GalleryItem>? _lastItems;
  static int _lastCols = -1, _lastPending = -1;
  static double _lastTile = -1;
  static bool _lastHeaders = true;

  const GalleryLayout._(
      this.rows, this.offsets, this.months, this.cols, this.tileSize);

  double get totalHeight => offsets.last;
  double extentOf(int i) => offsets[i + 1] - offsets[i];

  /// The month whose header is at or above [offset] (rows-relative).
  MonthMark? monthAtOffset(double offset) {
    if (months.isEmpty) return null;
    var lo = 0, hi = months.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (months[mid].offset <= offset) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return months[lo];
  }

  factory GalleryLayout.build({
    required List<GalleryItem> items,
    required int cols,
    required double tileSize,
    int pending = 0,
    bool showHeaders = true,
  }) {
    final rows = <GalleryRow>[];
    final offsets = <double>[0.0];
    final months = <MonthMark>[];
    final rowH = tileSize + kTileSpacing;

    void add(GalleryRow r, double h) {
      rows.add(r);
      offsets.add(offsets.last + h);
    }

    void addTiles(int from, int to) {
      for (var k = from; k < to; k += cols) {
        add(TileRow(items.sublist(k, math.min(k + cols, to))), rowH);
      }
    }

    if (!showHeaders) {
      addTiles(0, items.length);
    } else {
      final dates = [for (final it in items) _monthDate(it)];
      var i = 0;
      while (i < items.length) {
        final y = dates[i].year, m = dates[i].month;
        var j = i;
        var count = 0;
        while (j < items.length && dates[j].year == y && dates[j].month == m) {
          count += _assetCount(items[j]);
          j++;
        }
        months.add(MonthMark(y, m, count, offsets.last));
        add(HeaderRow(y, m, count), kHeaderHeight);
        addTiles(i, j);
        i = j;
      }
    }

    var left = pending;
    while (left > 0) {
      final n = math.min(cols, left);
      add(PlaceholderRow(n), rowH);
      left -= n;
    }

    return GalleryLayout._(rows, offsets, months, cols, tileSize);
  }
  factory GalleryLayout.cached({
    required List<GalleryItem> items,
    required int cols,
    required double tileSize,
    int pending = 0,
    bool showHeaders = true,
  }) {
    final l = _last;
    if (l != null &&
        identical(_lastItems, items) &&
        _lastCols == cols &&
        (_lastTile - tileSize).abs() < 0.01 &&
        _lastPending == pending &&
        _lastHeaders == showHeaders) {
      return l;
    }
    _lastItems = items;
    _lastCols = cols;
    _lastTile = tileSize;
    _lastPending = pending;
    _lastHeaders = showHeaders;
    return _last = GalleryLayout.build(
      items: items,
      cols: cols,
      tileSize: tileSize,
      pending: pending,
      showHeaders: showHeaders,
    );
  }
}