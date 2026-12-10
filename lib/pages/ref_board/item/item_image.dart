import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photo_sync/models/app_settings_models.dart';
import 'package:photo_sync/services/storage_service.dart';

enum ImageLevel { thumb, copy, full }

/// Lets a parent draw the progress bar and buttons outside a zoomed area.
class ItemImageController extends ChangeNotifier {
  bool ready = false; // false until the image has decided what it is showing
  ImageLevel level = ImageLevel.thumb;
  bool busy = false;
  double? progress;
  String? error;
  Future<void> Function()? _retry, _loadFull;

  bool get canLoadFull => ready && level != ImageLevel.full && !busy;
  Future<void> retry() async => _retry?.call();
  Future<void> loadFull() async => _loadFull?.call();

  void _update(ImageLevel l, bool b, double? p, String? e) {
    if (ready && l == level && b == busy && p == progress && e == error) return;
    ready = true;
    level = l;
    busy = b;
    progress = p;
    error = e;
    notifyListeners();
  }
}

class ItemImage extends ConsumerStatefulWidget {
  const ItemImage({
    super.key,
    required this.item,
    this.fit = BoxFit.contain,
    this.showControls = true,
    this.controller,
  });
  final RefItem item;
  final BoxFit fit;
  final bool showControls; // built-in chips; hidden when a controller is given
  final ItemImageController? controller;

  @override
  ConsumerState<ItemImage> createState() => _ItemImageState();
}

class _ItemImageState extends ConsumerState<ItemImage> {
  StorageService? _storage;
  File? _file;
  ImageLevel _level = ImageLevel.thumb;
  bool _loading = false; // fetching something to show
  bool _loadingFull = false; // fetching the original on request
  double? _progress;
  String? _error;
  int _gen = 0; // ignores results that arrive after the image changed

  String? get _hash => widget.item.blobHash;

  void _set(VoidCallback fn) {
    if (!mounted) return;
    setState(fn);
    widget.controller?._update(_level, _loading || _loadingFull, _progress, _error);
  }

  void _attach() {
    widget.controller?._retry = () => _fetch(_gen);
    widget.controller?._loadFull = _loadFull;
  }

  @override
  void initState() {
    super.initState();
    _attach();
    _start();
  }

  @override
  void didUpdateWidget(ItemImage old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller?._retry = null;
      old.controller?._loadFull = null;
      _attach();
    }
    if (old.item.blobHash != widget.item.blobHash) {
      _file = null;
      _error = null;
      _loading = false;
      _loadingFull = false;
      widget.controller?.ready = false;
      _start();
    }
  }

  @override
  void dispose() {
    _gen++;
    widget.controller?._retry = null;
    widget.controller?._loadFull = null;
    super.dispose();
  }

  void _show(File f, ImageLevel l) => _set(() { _file = f; _level = l; });

  Future<void> _start() async {
    final hash = _hash;
    final gen = ++_gen;
    if (hash == null) return;
    final storage = await ref.read(storageServiceProvider.future);
    if (!mounted || gen != _gen) return;
    _storage = storage;
    final store = storage.store;

    final o = store.originalFile(hash), c = store.cacheFile(hash), t = store.thumbFile(hash);
    if (o.existsSync()) return _show(o, ImageLevel.full);
    if (c.existsSync()) return _show(c, ImageLevel.copy);
    if (t.existsSync()) _show(t, ImageLevel.thumb); // something to look at straight away
    await _fetch(gen);
  }

  Future<void> _fetch(int gen) async {
    final hash = _hash, storage = _storage;
    if (hash == null || storage == null) return;
    _set(() { _loading = true; _error = null; _progress = null; });
    try {
      final f = await storage.ensureViewable(hash, onProgress: (c, t) {
        if (mounted && gen == _gen && t > 0) _set(() => _progress = c / t);
      });
      if (!mounted || gen != _gen) return;
      final isOriginal = f.path == storage.store.originalFile(hash).path;
      _show(f, isOriginal ? ImageLevel.full : ImageLevel.copy);
    } catch (_) {
      if (!mounted || gen != _gen) return;
      if (_file == null) {
        // the thumbnail itself never arrived on this device: try to get it
        try {
          final t = await storage.ensureThumb(hash);
          if (mounted && gen == _gen) _show(t, ImageLevel.thumb);
        } catch (_) {}
      }
      if (mounted && gen == _gen) {
        _set(() => _error = "Couldn't load the full image (offline?)");
      }
    } finally {
      if (mounted && gen == _gen) _set(() => _loading = false);
    }
  }

  Future<void> _loadFull() async {
    final hash = _hash, storage = _storage;
    if (hash == null || storage == null) return;
    final gen = _gen;
    _set(() { _loadingFull = true; _error = null; _progress = null; });
    try {
      final f = await storage.fetchOriginal(hash, onProgress: (c, t) {
        if (mounted && gen == _gen && t > 0) _set(() => _progress = c / t);
      });
      if (mounted && gen == _gen) _show(f, ImageLevel.full);
    } catch (_) {
      if (mounted && gen == _gen) {
        _set(() => _error = "Couldn't download the original (offline?)");
      }
    } finally {
      if (mounted && gen == _gen) _set(() => _loadingFull = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final f = _file;
    final busy = _loading || _loadingFull;
    final inline = widget.showControls && widget.controller == null;
    final showQuality = f != null && _level != ImageLevel.full;

    return Stack(fit: StackFit.expand, children: [
      if (f != null)
        Image.file(
          f,
          fit: widget.fit,
          gaplessPlayback: true, // keeps the preview on screen until the sharp one is decoded
          cacheWidth: _level == ImageLevel.full ? 3000 : null, // don't decode a 50 MP file whole
          errorBuilder: (_, _, _) => const Center(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text("This image format can't be previewed here.",
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white54)),
            ),
          ),
        )
      else if (!busy)
        const Center(
            child: Icon(Icons.image_not_supported_outlined, size: 48, color: Colors.white54)),
      if (inline && busy)
        Positioned(top: 0, left: 0, right: 0, child: LinearProgressIndicator(value: _progress)),
      if (inline && !busy && (_error != null || showQuality))
        Positioned(
          left: 12, right: 12, bottom: 12,
          child: Center(
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (_error != null)
                  Text(_error!,
                      style: const TextStyle(color: Colors.white, shadows: [Shadow(blurRadius: 4)])),
                if (_error != null)
                  ActionChip(
                    avatar: const Icon(Icons.refresh, size: 18),
                    label: const Text('Retry'),
                    onPressed: () => _fetch(_gen),
                  ),
                if (showQuality)
                  ActionChip(
                    avatar: const Icon(Icons.high_quality, size: 18),
                    label: Text(_level == ImageLevel.thumb
                        ? 'Preview only · load full quality'
                        : 'Reduced size · load full quality'),
                    onPressed: _loadFull,
                  ),
              ],
            ),
          ),
        ),
    ]);
  }
}