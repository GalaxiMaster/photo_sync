import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:photo_sync/Widgets/gallery_layout.dart';
import 'package:photo_sync/models/immich_models.dart';
import 'package:photo_sync/pages/full_screen_view.dart';
import 'package:photo_sync/provider/body_provider.dart';
import 'package:photo_sync/provider/gallary_provider.dart';
import 'package:photo_sync/provider/selection_provider.dart';
import 'package:photo_sync/services/api_service.dart';
import 'package:photo_sync/services/exiftool.dart';
// REPLACES everything in gallery_screen.dart from `// helpers` down to and
// including `_PlaceholderTile`. Keep TileShell, ImageTile, LocalAssetTile, etc.
//
// Imports: keep your existing ones and add:
//   import 'dart:math' as math;
//   import 'package:photo_sync/pages/gallery_layout.dart'; // wherever you put it
//
// Remove the old constants (_kCrossAxisCount, _kHeaderHeight, _kGridDelegate,
// _bucketHeight). _exifRotation stays where it is (used by the tile widgets).

int _exifRotation(Map exifInfo) {
  final o = exifInfo['Orientation']?.toString().toLowerCase() ?? '';
  if (o.contains('rotate 90') || o.contains('90 cw')) return 1;
  if (o.contains('rotate 180') || o.contains('180')) return 2;
  if (o.contains('rotate 270') || o.contains('90 ccw')) return 3;
  return 0;
}

const double _kScrubberWidth = 36.0;

class GalleryScreen extends ConsumerStatefulWidget {
  final bool canScroll;
  final Widget? header;

  const GalleryScreen({super.key, this.canScroll = true, this.header});

  @override
  GalleryScreenState createState() => GalleryScreenState();
}

class GalleryScreenState extends ConsumerState<GalleryScreen> {
  final _scroll = ScrollController();
  final _scrubbing = ValueNotifier<bool>(false);
  final _headerKey = GlobalKey();
  double _headerH = 0;

  @override
  void dispose() {
    _scroll.dispose();
    _scrubbing.dispose();
    super.dispose();
  }

  GalleryLayout _layoutFor(GalleryBucketState s, double width) {
    final cols = math.max(1, (width / (kMaxTileExtent + kTileSpacing)).ceil());
    final tile = (width - (cols - 1) * kTileSpacing) / cols;
    return GalleryLayout.cached(
      items: s.items,
      cols: cols,
      tileSize: tile,
      pending: s.pendingCount,
      showHeaders: s.showHeaders,
    );
  }

  void _measureHeader() {
    if (!mounted) return;
    final box = _headerKey.currentContext?.findRenderObject() as RenderBox?;
    final h = box?.size.height ?? 0.0;
    if ((h - _headerH).abs() > 0.5) setState(() => _headerH = h);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(galleryBucketProvider);
    final scope = ref.watch(appBodyProvider);

    if (widget.header != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _measureHeader());
    }

    if (s.initialising) {
      return const Expanded(
        child: Center(child: CircularProgressIndicator(color: Colors.white)),
      );
    }

    if (s.error != null && s.items.isEmpty) {
      return Expanded(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off, color: Colors.white54, size: 48),
              const SizedBox(height: 12),
              Text(s.error!, style: const TextStyle(color: Colors.white54)),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: () =>
                    ref.read(galleryBucketProvider.notifier).refresh(),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    if (!widget.canScroll) {
      final w = MediaQuery.sizeOf(context).width;
      return _buildScroll(_layoutFor(s, w), scope, scrollable: false);
    }

    return Expanded(
      child: LayoutBuilder(builder: (context, c) {
        final layout = _layoutFor(s, c.maxWidth - _kScrubberWidth);
        return Stack(
          children: [
            Positioned.fill(
              right: _kScrubberWidth,
              child: _buildScroll(layout, scope, scrollable: true),
            ),
            if (s.pendingCount == 0)
            Positioned(
              top: 0,
              bottom: 0,
              right: 0,
              width: _kScrubberWidth,
              child: _TimelineScrubber(
                layout: layout,
                controller: _scroll,
                headerExtent: _headerH,
                scrubbing: _scrubbing,
              ),
            ),
          ],
        );
      }),
    );
  }

  Widget _buildScroll(GalleryLayout layout, AppBody scope,
      {required bool scrollable}) {
    return CustomScrollView(
      controller: scrollable ? _scroll : null,
      physics: scrollable ? null : const NeverScrollableScrollPhysics(),
      shrinkWrap: !scrollable,
      slivers: [
        if (widget.header != null)
          SliverToBoxAdapter(
            child: KeyedSubtree(key: _headerKey, child: widget.header!),
          ),
        // Heights come from the layout, so Flutter never has to measure rows
        // to know the scroll extent, and only visible rows are built.
        SliverVariedExtentList(
          itemExtentBuilder: (i, _) => layout.extentOf(i),
          delegate: SliverChildBuilderDelegate(
            (context, i) => _RowView(
              row: layout.rows[i],
              layout: layout,
              scope: scope,
              scrubbing: _scrubbing,
            ),
            childCount: layout.rows.length,
            addAutomaticKeepAlives: false,
          ),
        ),
      ],
    );
  }
}

class _RowView extends StatelessWidget {
  const _RowView({
    required this.row,
    required this.layout,
    required this.scope,
    required this.scrubbing,
  });

  final GalleryRow row;
  final GalleryLayout layout;
  final AppBody scope;
  final ValueNotifier<bool> scrubbing;

  Widget _line(int count, Widget Function(int k) cell) => Padding(
        padding: const EdgeInsets.only(bottom: kTileSpacing),
        child: Row(
          children: [
            for (var k = 0; k < count; k++) ...[
              if (k > 0) const SizedBox(width: kTileSpacing),
              SizedBox(
                width: layout.tileSize,
                height: layout.tileSize,
                child: cell(k),
              ),
            ],
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    return switch (row) {
      HeaderRow r => _MonthHeader(year: r.year, month: r.month, count: r.count),
      PlaceholderRow r => _line(r.count, (_) => const _PlaceholderTile()),
      // While the scrubber is being dragged, show cheap placeholders so we don't
      // fire a thumbnail request for every row we fly past.
      TileRow r => ValueListenableBuilder<bool>(
          valueListenable: scrubbing,
          builder: (_, isScrubbing, _) => _line(
            r.items.length,
            (k) => isScrubbing
                ? const _PlaceholderTile()
                : ImageTile(
                    key: ValueKey(r.items[k].id),
                    asset: r.items[k],
                    scope: scope,
                  ),
          ),
        ),
    };
  }
}

class _MonthHeader extends StatelessWidget {
  const _MonthHeader(
      {required this.year, required this.month, required this.count});
  final int year, month, count;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: kHeaderHeight,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      alignment: Alignment.centerLeft,
      child: Row(
        children: [
          Text(
            '${monthName(month)} $year',
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 12,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.5,
            ),
          ),
          const SizedBox(width: 8),
          Text('$count',
              style: const TextStyle(color: Colors.white38, fontSize: 11)),
        ],
      ),
    );
  }
}

class _TimelineScrubber extends StatefulWidget {
  const _TimelineScrubber({
    required this.layout,
    required this.controller,
    required this.headerExtent,
    required this.scrubbing,
  });

  final GalleryLayout layout;
  final ScrollController controller;
  final double headerExtent;
  final ValueNotifier<bool> scrubbing;

  @override
  State<_TimelineScrubber> createState() => _TimelineScrubberState();
}

class _TimelineScrubberState extends State<_TimelineScrubber> {
  static const _thumbH = 20.0;

  GalleryLayout? _markerLayout;
  double _markerHeader = -1, _markerUsable = -1;
  Widget _markerLayer = const SizedBox.shrink();

  Widget _markersFor(double usable, double maxExtent) {
    final layout = widget.layout;
    if (identical(_markerLayout, layout) &&
        _markerHeader == widget.headerExtent &&
        _markerUsable == usable) {
      return _markerLayer;
    }

    final markers = <Widget>[];
    int? lastYear;
    for (final m in layout.months) {
      final frac =
          ((widget.headerExtent + m.offset) / maxExtent).clamp(0.0, 1.0);
      final top = frac * usable;
      final firstOfYear = m.year != lastYear;
      lastYear = m.year;

      markers.add(Positioned(
        top: top - 0.5,
        right: 3,
        child: Container(
          width: firstOfYear ? 10 : 5,
          height: firstOfYear ? 1.5 : 1.0,
          color: firstOfYear ? Colors.white54 : Colors.white24,
        ),
      ));

      if (firstOfYear) {
        markers.add(Positioned(
          top: top.clamp(0.0, usable - 10),
          left: 0,
          right: 14,
          child: Text(
            '${m.year}',
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Colors.white60,
              fontSize: 9,
              fontWeight: FontWeight.w600,
              height: 1,
            ),
          ),
        ));
      }
    }

    _markerLayout = layout;
    _markerHeader = widget.headerExtent;
    _markerUsable = usable;
    return _markerLayer = RepaintBoundary(child: Stack(children: markers));
  }

  @override
  Widget build(BuildContext context) {
    final layout = widget.layout;
    final controller = widget.controller;
    final scrubbing = widget.scrubbing;
    if (layout.months.isEmpty) return const SizedBox.shrink();

    return LayoutBuilder(builder: (context, c) {
      final usable = c.maxHeight;
      final maxExtent =
          math.max(1.0, widget.headerExtent + layout.totalHeight - usable);

      double fromLocal(double y) => (y / usable).clamp(0.0, 1.0);
      void jumpToFraction(double f) {
        if (!controller.hasClients) return;
        controller.jumpTo(f * controller.position.maxScrollExtent);
      }

      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragStart: (d) {
          scrubbing.value = true;
          jumpToFraction(fromLocal(d.localPosition.dy));
        },
        onVerticalDragUpdate: (d) =>
            jumpToFraction(fromLocal(d.localPosition.dy)),
        onVerticalDragEnd: (_) => scrubbing.value = false,
        onVerticalDragCancel: () => scrubbing.value = false,
        onTapDown: (d) {
          if (!controller.hasClients) return;
          controller.animateTo(
            fromLocal(d.localPosition.dy) * controller.position.maxScrollExtent,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOut,
          );
        },
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned(
              left: _kScrubberWidth / 2 - 0.5,
              top: 0,
              height: usable,
              width: 1,
              child: const ColoredBox(color: Color(0xFF333333)),
            ),
            _markersFor(usable, maxExtent), // cached: skipped when unchanged
            Positioned.fill(
              // Only this part rebuilds while scrolling.
              child: ListenableBuilder(
                listenable: Listenable.merge([controller, scrubbing]),
                builder: (context, _) {
                  var f = 0.0;
                  if (controller.hasClients &&
                      controller.position.hasContentDimensions &&
                      controller.position.maxScrollExtent > 0) {
                    f = (controller.offset /
                            controller.position.maxScrollExtent)
                        .clamp(0.0, 1.0);
                  }
                  final thumbTop =
                      (f * usable - _thumbH / 2).clamp(0.0, usable - _thumbH);

                  MonthMark? mark;
                  if (scrubbing.value && controller.hasClients) {
                    mark = layout.monthAtOffset(
                        controller.offset - widget.headerExtent);
                  }

                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned(
                        top: thumbTop,
                        left: 0,
                        right: 0,
                        child: Center(
                          child: Container(
                            width: 6,
                            height: _thumbH,
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(3),
                              boxShadow: const [
                                BoxShadow(
                                  color: Colors.black45,
                                  blurRadius: 4,
                                  offset: Offset(0, 1),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (mark != null)
                        Positioned(
                          top: thumbTop,
                          right: _kScrubberWidth,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: Colors.black87,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              '${monthName(mark.month)} ${mark.year}',
                              style: const TextStyle(
                                  color: Colors.white, fontSize: 12),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      );
    });
  }
}

class _PlaceholderTile extends StatelessWidget {
  const _PlaceholderTile();

  @override
  Widget build(BuildContext context) =>
      const ColoredBox(color: Color(0xFF1A1A1A));
}

class TileShell extends StatefulWidget {
  const TileShell({
    super.key,
    required this.child,
    required this.isSelected,
    required this.inSelectionMode,
    required this.onTap,
    required this.onToggleSelect,
    this.badges = const [],
  });

  final Widget child;
  final bool isSelected;
  final bool inSelectionMode;
  final VoidCallback onTap;
  final VoidCallback onToggleSelect;
  final List<Widget>? badges; // Positioned widgets

  @override
  State<TileShell> createState() => _TileShellState();
}

class _TileShellState extends State<TileShell> {
  final _isHovered = ValueNotifier(false);

  @override
  void dispose() {
    _isHovered.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => _isHovered.value = true,
      onExit: (_) => _isHovered.value = false,
      child: GestureDetector(
        onTap: () => widget.inSelectionMode ? widget.onToggleSelect() : widget.onTap(),
        onLongPress: widget.onToggleSelect,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(child: RepaintBoundary(child: widget.child)),
            ValueListenableBuilder<bool>(
              valueListenable: _isHovered,
              builder: (context, hovered, _) => Stack(
                fit: StackFit.expand,
                children: [
                  if (hovered)
                    Positioned(
                      left: 0, right: 0, bottom: 0,
                      height: MediaQuery.of(context).size.height / 6,
                      child: const DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            stops: [0.0, 0.6, 1.0],
                            colors: [Colors.transparent, Colors.transparent, Color(0x99212121)],
                          ),
                        ),
                      ),
                    ),
                  if (hovered || widget.inSelectionMode)
                    Positioned(
                      top: 10, left: 10,
                      child: GestureDetector(
                        onTap: widget.onToggleSelect,
                        child: Icon(
                          Icons.check_circle,
                          color: widget.isSelected ? Colors.blueAccent : Colors.white38,
                          size: 20,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            ...?widget.badges,
          ],
        ),
      ),
    );
  }
}

class ImageTile extends ConsumerWidget {
  const ImageTile({super.key, required this.asset, required this.scope});
  final GalleryItem asset;
  final AppBody scope;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final all = switch (asset) {
      SingleAsset a => [a.asset],
      StackedAssets a => [a.primary, ...a.children],
    };
    final isSelected = ref.watch(selectionProvider(scope).select((s) => s.contains(asset.leadAsset.id)));
    final inSelectionMode = ref.watch(isSelectionModeProvider(scope));

    void toggle() {
      final notifier = ref.read(selectionProvider(scope).notifier);
      for (final el in all) {
        notifier.toggle(el.id);
      }
    }

    return TileShell(
      isSelected: isSelected,
      inSelectionMode: inSelectionMode,
      onToggleSelect: toggle,
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => FullscreenView(asset: asset)),
      ),
      badges: [
        if (asset is StackedAssets)
          const Positioned(right: 10, bottom: 10,
              child: Icon(Icons.filter_none, size: 14, color: Colors.white70)),
        if (asset.isRaw)
          const Positioned(top: 10, right: 12.5,
              child: Text('RAW', style: TextStyle(color: Colors.white70, fontSize: 10))),
        // source icon badge as before
      ],
      child: asset.imageSources.contains(ImageSource.immich)
          ? CachedNetworkImage(
            imageUrl: asset.thumbnailUrl(),
            httpHeaders: {'x-api-key': ImmichConfig.apiKey},
            fit: BoxFit.cover,
            memCacheWidth: 300,
            fadeInDuration: Duration.zero,
            placeholderFadeInDuration: Duration.zero,
            errorWidget: (_, _, _) => const _ErrorTile(),
            placeholder: (_, _) => const ColoredBox(color: Color(0xFF1A1A1A)),
          )
          : LocalAssetTile(asset: asset.leadAsset),
    );
  }
}

class LocalAssetTile extends StatelessWidget {
  final ImageAsset asset;
  final bool preview;
  final void Function(ImageAsset asset)? onTap;

  const LocalAssetTile(
      {super.key, required this.asset, this.onTap, this.preview = true});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => onTap?.call(asset),
      child: asset.isVideo
          ? _VideoTile(asset: asset)
          : LocalImage(asset: asset, preview: preview),
    );
  }
}

// Shared FutureBuilder body for RAW/video embedded JPEG thumbnails.
class _EmbeddedJpegImage extends StatelessWidget {
  final Future<Uint8List?> future;
  final Object cacheKey;
  final Map exifInfo;
  final int cacheWidth;

  const _EmbeddedJpegImage({
    required this.future,
    required this.cacheKey,
    required this.exifInfo,
    this.cacheWidth = 400,
  });

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: future,
      key: ValueKey(cacheKey),
      builder: (context, snapshot) {
        if (!snapshot.hasData || snapshot.hasError || snapshot.data == null) {
          return const Icon(Icons.broken_image);
        }
        return RotatedBox(
          quarterTurns: _exifRotation(exifInfo),
          child: Image.memory(
            snapshot.data!,
            fit: BoxFit.cover,
            cacheWidth: cacheWidth,
            key: ValueKey(cacheKey),
            errorBuilder: (_, error, _) {
              debugPrint('Image decode failed: $error');
              return const Icon(Icons.warning_amber_rounded);
            },
            frameBuilder: (_, child, frame, _) =>
                frame == null ? const ColoredBox(color: Colors.black12) : child,
          ),
        );
      },
    );
  }
}

class LocalImage extends ConsumerStatefulWidget {
  final ImageAsset asset;
  final bool preview;
  const LocalImage({super.key, required this.asset, this.preview = true});

  @override
  ConsumerState<LocalImage> createState() => _LocalImageState();
}

class _LocalImageState extends ConsumerState<LocalImage> {
  Future<Uint8List?>? _rawFuture;

  @override
  void initState() {
    super.initState();
    _maybeLoadRaw();
  }

  @override
  void didUpdateWidget(covariant LocalImage old) {
    super.didUpdateWidget(old);
    if (old.asset.localPath != widget.asset.localPath) _maybeLoadRaw();
  }

  void _maybeLoadRaw() {
    _rawFuture = widget.asset.isRaw
        ? getEmbeddedJpeg(widget.asset.localPath!)
        : null;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.asset.isRaw) {
      return _EmbeddedJpegImage(
        future: _rawFuture!,
        cacheKey: widget.asset.originalUrl,
        exifInfo: widget.asset.exifInfo,
        cacheWidth: widget.preview ? 400 : (widget.asset.exifInfo['exifImageWidth'] ?? 0),
      );
    }

    return RotatedBox(
      quarterTurns: _exifRotation(widget.asset.exifInfo),
      child: Image.file(
        File(widget.asset.localPath!),
        fit: BoxFit.cover,
        cacheWidth: widget.preview ? 200 : null,
        key: ValueKey(widget.asset.originalUrl),
        frameBuilder: (_, child, frame, wasSync) =>
            wasSync || frame != null ? child : const ColoredBox(color: Color(0xFF1A1A1A)),
        errorBuilder: (_, _, _) => const _ErrorTile(),
      ),
    );
  }
}

class _VideoTile extends ConsumerStatefulWidget {
  final ImageAsset asset;
  const _VideoTile({required this.asset});

  @override
  ConsumerState<_VideoTile> createState() => _VideoTileState();
}

class _VideoTileState extends ConsumerState<_VideoTile> {
  late final Future<Uint8List?> _future;

  @override
  void initState() {
    super.initState();
    _future = getEmbeddedJpeg(widget.asset.localPath!);
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        SizedBox.expand(
          child: _EmbeddedJpegImage(
            future: _future,
            cacheKey: widget.asset.originalUrl,
            exifInfo: widget.asset.exifInfo,
          ),
        ),
        const Center(child: Icon(Icons.play_circle, color: Colors.white70, size: 30)),
      ],
    );
  }
}

class _ErrorTile extends StatelessWidget {
  const _ErrorTile();

  @override
  Widget build(BuildContext context) {
    return const ColoredBox(
      color: Color(0xFF2A2A2A),
      child: Column(
        children: [
          Icon(Icons.broken_image, color: Colors.white38),
          Text('broken'),
        ],
      ),
    );
  }
}