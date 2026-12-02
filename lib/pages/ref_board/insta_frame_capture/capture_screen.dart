import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photo_sync/services/insta_frame_capture/frame_extractor.dart';
import 'package:photo_sync/models/video_resolver_models.dart';
import 'package:photo_sync/provider/server_resolver_provider.dart';

class CapturedFrame {
  CapturedFrame(this.file, this.position);
  final File file;
  final Duration? position; // null for photo posts
}

typedef SaveFrames = Future<void> Function(
    Resolved media, String url, List<CapturedFrame> frames);

class CaptureScreen extends ConsumerStatefulWidget {
  const CaptureScreen({super.key, required this.onSave, required this.url});
  final SaveFrames onSave;
  final String url; // later: from the Android share intent

  @override
  ConsumerState<CaptureScreen> createState() => _CaptureScreenState();
}

class _CaptureScreenState extends ConsumerState<CaptureScreen> {
  static const _viewport = 0.86; // < 1 so neighbouring images peek in at the sides

  // video mode
  ResolvedVideo? _video;
  FrameExtractor? _fx;
  final _frames = <CapturedFrame>[];
  int _frame = 0, _seq = 0;
  File? _exact;
  Timer? _debounce;
  bool _busy = false;

  // photo-post mode
  ResolvedImages? _images;
  final _selected = <int>{};
  bool _gridView = true;
  int _page = 0;
  PageController _pager = PageController(viewportFraction: _viewport);

  double? _progress;
  bool _loading = false, _saving = false;
  String? _error;

  Resolved? get _media => _video ?? _images;
  int get _saveCount => _images != null ? _selected.length : _frames.length;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _seq++;
    _pager.dispose();
    _fx?.dispose().ignore();
    _video?.file.delete().ignore(); // never keep the video
    _deleteImages();                // or the downloaded photos
    super.dispose();
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; _progress = null; });
    try {
      final r = await ref.read(serverResolverProvider).resolve(
            widget.url,
            onProgress: (p) { if (mounted) setState(() => _progress = p); },
          );
      _fx?.dispose().ignore();
      _video?.file.delete().ignore();
      _deleteImages();
      switch (r) {
        case ResolvedVideo v:
          final fx = await FrameExtractor.open(v.file);
          setState(() { _video = v; _fx = fx; _images = null; });
          _seekFrame(0);
        case ResolvedImages imgs:
          setState(() {
            _video = null; _fx = null; _images = imgs;
            _gridView = true; _page = 0;
            _selected
              ..clear()
              ..addAll(List.generate(imgs.files.length, (i) => i)); // all selected to start
          });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _deleteImages() {
    for (final f in _images?.files ?? const <File>[]) {
      f.delete().ignore();
    }
  }

  // ---------- photo posts ----------

  void _toggle(int i) {
    setState(() {
      if (!_selected.remove(i)) _selected.add(i);
    });
  }

  void _openViewer(int index) {
    // a fresh controller each time, so the viewer starts on the right image
    final old = _pager;
    _pager = PageController(viewportFraction: _viewport, initialPage: index);
    setState(() { _gridView = false; _page = index; });
    WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
  }

  void _go(int delta) {
    final n = _images!.files.length;
    final target = (_page + delta).clamp(0, n - 1).toInt();
    if (target == _page || !_pager.hasClients) return;
    _pager.animateToPage(target,
        duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
  }

  Widget _checkBadge(bool on) {
    final primary = Theme.of(context).colorScheme.primary;
    return Container(
      width: 26,
      height: 26,
      decoration: BoxDecoration(
        color: on ? primary : Colors.black45,
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white, width: 2),
      ),
      child: on ? const Icon(Icons.check, size: 16, color: Colors.white) : null,
    );
  }

  Widget _imageGrid() {
    final files = _images!.files;
    final primary = Theme.of(context).colorScheme.primary;
    return GridView.builder(
      padding: const EdgeInsets.all(8),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 220, mainAxisSpacing: 8, crossAxisSpacing: 8),
      itemCount: files.length,
      itemBuilder: (_, i) {
        final on = _selected.contains(i);
        return GestureDetector(
          onTap: () => _openViewer(i), // tap the picture to see it large
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                  color: on ? primary : Colors.transparent, width: 3),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(9),
              child: Stack(fit: StackFit.expand, children: [
                Image.file(files[i], fit: BoxFit.cover, cacheWidth: 400),
                if (!on) Container(color: Colors.black38),
                Positioned(
                  top: 0,
                  right: 0,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _toggle(i), // tap the circle to select
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: _checkBadge(on),
                    ),
                  ),
                ),
              ]),
            ),
          ),
        );
      },
    );
  }

  Widget _gridBar() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(children: [
        TextButton(
          onPressed: () => setState(() => _selected
            ..clear()
            ..addAll(List.generate(_images!.files.length, (i) => i))),
          child: const Text('Select all'),
        ),
        TextButton(
          onPressed: () => setState(_selected.clear),
          child: const Text('Clear'),
        ),
      ]),
    );
  }

  Widget _arrow(IconData icon, bool enabled, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.all(8),
      child: IconButton.filledTonal(
        onPressed: enabled ? onTap : null,
        icon: Icon(icon, size: 32),
      ),
    );
  }

  Widget _pagerView() {
    final files = _images!.files;
    final onCurrent = _selected.contains(_page);

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _go(-1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _go(1),
        const SingleActivator(LogicalKeyboardKey.space): () => _toggle(_page),
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            setState(() => _gridView = true),
      },
      child: Focus(
        autofocus: true,
        child: Column(children: [
          Expanded(
            child: Stack(children: [
              PageView.builder(
                controller: _pager,
                itemCount: files.length,
                onPageChanged: (i) => setState(() => _page = i),
                itemBuilder: (_, i) => AnimatedBuilder(
                  animation: _pager,
                  builder: (context, child) {
                    var page = _page.toDouble();
                    if (_pager.hasClients && _pager.position.haveDimensions) {
                      page = _pager.page ?? page;
                    }
                    final t = (1 - (page - i).abs()).clamp(0.0, 1.0);
                    return Transform.scale(
                      scale: 0.9 + 0.1 * t, // neighbours sit slightly smaller and dimmer
                      child: Opacity(opacity: 0.55 + 0.45 * t, child: child),
                    );
                  },
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.black,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(13),
                        child: Stack(fit: StackFit.expand, children: [
                          Image.file(files[i], fit: BoxFit.contain),
                          Positioned(
                            top: 10,
                            right: 10,
                            child: _checkBadge(_selected.contains(i)),
                          ),
                        ]),
                      ),
                    ),
                  ),
                ),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: _arrow(Icons.chevron_left, _page > 0, () => _go(-1)),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: _arrow(Icons.chevron_right, _page < files.length - 1,
                    () => _go(1)),
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Text('${_page + 1} / ${files.length}'),
              const SizedBox(width: 16),
              FilledButton.tonalIcon(
                onPressed: () => _toggle(_page),
                icon: Icon(
                    onCurrent ? Icons.check_circle : Icons.circle_outlined),
                label: Text(onCurrent ? 'Selected' : 'Select'),
              ),
            ]),
          ),
        ]),
      ),
    );
  }

  // ---------- video ----------

  void _seekFrame(int frame) {
    final fx = _fx!;
    final f = frame.clamp(0, fx.totalFrames - 1).toInt();
    setState(() { _frame = f; _exact = null; }); // show fast preview first
    _debounce?.cancel();
    final seq = ++_seq;
    _debounce = Timer(const Duration(milliseconds: 180), () async {
      try {
        final file = await fx.frameAt(fx.positionOf(f), maxWidth: 720, ext: 'jpg');
        if (mounted && seq == _seq) setState(() => _exact = file);
      } catch (_) {}
    });
  }

  Future<void> _capture() async {
    final fx = _fx!;
    setState(() => _busy = true);
    try {
      final pos = fx.positionOf(_frame);
      final file = await fx.frameAt(pos); // full-res PNG in the temp dir
      setState(() => _frames.add(CapturedFrame(file, pos)));
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ---------- save ----------

  Future<void> _save() async {
    if (_saveCount == 0) return;
    setState(() => _saving = true);
    try {
      final frames = _images != null
          ? [
              for (final i in (_selected.toList()..sort()))
                CapturedFrame(_images!.files[i], null)
            ]
          : _frames;
      debugPrint('saving ${frames.length} of ${_images?.files.length ?? _frames.length}');
      await widget.onSave(_media!, widget.url, frames);
      if (mounted) Navigator.pop(context, frames.length);
    } catch (e) {
      setState(() { _saving = false; _error = e.toString(); });
    }
  }

  @override
  Widget build(BuildContext context) {
    final fx = _fx;
    return Scaffold(
      appBar: AppBar(
        title: Text(_images != null
            ? '${_selected.length} of ${_images!.files.length} selected'
            : 'Capture frames'),
        actions: [
          if (_images != null)
            IconButton(
              tooltip: _gridView ? 'Large view' : 'Grid view',
              icon: Icon(_gridView ? Icons.view_carousel_outlined : Icons.grid_view),
              onPressed: () {
                if (_gridView) {
                  _openViewer(_page);
                } else {
                  setState(() => _gridView = true);
                }
              },
            ),
          if (_saveCount > 0)
            TextButton(
              onPressed: _saving ? null : _save,
              child: Text('Save $_saveCount'),
            ),
        ],
      ),
      body: Column(children: [
        if (_loading) LinearProgressIndicator(value: _progress),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(_error!, style: const TextStyle(color: Colors.red)),
          ),
        Expanded(
          child: _images != null
              ? (_gridView ? _imageGrid() : _pagerView())
              : fx == null
                  ? const Center(child: Text('Loading link...'))
                  : Image.file(_exact ?? fx.previewFor(_frame),
                      fit: BoxFit.contain, gaplessPlayback: true),
        ),
        if (_images != null && _gridView) _gridBar(),
        if (fx != null) ...[
          Slider(
            value: _frame.toDouble(),
            max: (fx.totalFrames - 1).clamp(1, 1 << 30).toDouble(),
            onChanged: (v) => _seekFrame(v.round()),
          ),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            IconButton(
                icon: const Icon(Icons.skip_previous),
                onPressed: () => _seekFrame(_frame - 1)),
            Text('${(fx.positionOf(_frame).inMilliseconds / 1000).toStringAsFixed(2)} s'
                '  (frame $_frame)'),
            IconButton(
                icon: const Icon(Icons.skip_next),
                onPressed: () => _seekFrame(_frame + 1)),
            const SizedBox(width: 16),
            FilledButton.icon(
              onPressed: _busy ? null : _capture,
              icon: const Icon(Icons.photo_camera),
              label: const Text('Capture'),
            ),
          ]),
        ],
        SizedBox(
          height: _frames.isEmpty ? 8 : 96,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            itemCount: _frames.length,
            itemBuilder: (_, i) => Padding(
              padding: const EdgeInsets.all(4),
              child: GestureDetector(
                onLongPress: () => setState(() => _frames.removeAt(i)),
                child: Image.file(_frames[i].file, cacheHeight: 180),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}