import 'package:drift/drift.dart' hide Column;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:photo_sync/Widgets/Side_Panels/photo_info_panel.dart';
import 'package:photo_sync/models/app_settings_models.dart';
import 'package:photo_sync/pages/ref_board/boards/board_screen.dart';
import 'package:photo_sync/pages/ref_board/item/annotations_screen.dart';
import 'package:photo_sync/pages/ref_board/item/item_image.dart';
import 'package:photo_sync/pages/ref_board/item/note_page.dart';
import 'package:photo_sync/services/ref_item_actions.dart';
import '../../../provider/ref_providers.dart';
import 'guide_painter.dart';

const kPanelColor = Color(0xFF1A1A1A);

class ItemPage extends ConsumerStatefulWidget {
  const ItemPage({super.key, required this.id});
  final String id;

  @override
  ConsumerState<ItemPage> createState() => _ItemPageState();
}

class _ItemPageState extends ConsumerState<ItemPage> {
  bool _showInfo = false;
  Guide _guide = Guide.none;

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kPanelColor,
        title: const Text(
          'Delete this item?',
          style: TextStyle(color: Colors.white, fontSize: 18),
        ),
        content: const Text(
          'It will be removed from your reference library.',
          style: TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await ref.read(refDaoProvider).softDeleteItem(widget.id);
      if (mounted) Navigator.of(context).maybePop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = ref.watch(refItemProvider(widget.id));

    return Scaffold(
      backgroundColor: Colors.black,
      body: item.when(
        loading: () =>
            const Center(child: CircularProgressIndicator(color: Colors.white)),
        error: (e, _) => Center(
          child: Text(
            'Could not load item: $e',
            style: const TextStyle(color: Colors.white54),
          ),
        ),
        data: (it) {
          if (it == null || it.deletedAt != null) {
            return const Center(
              child: Text(
                'This item no longer exists.',
                style: TextStyle(color: Colors.white54),
              ),
            );
          }
          return LayoutBuilder(
            builder: (context, c) {
              final panelWidth = c.maxWidth < 400 ? c.maxWidth : 400.0;
              final infoPanel = InfoPanel.reference(
                item: it,
                onClose: () => setState(() => _showInfo = false),
              );
              final viewer = _viewerWithToolbar(context, it);

              if (c.maxWidth >= 760) {
                return Row(
                  children: [
                    Expanded(child: viewer),
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 250),
                      curve: Curves.easeInOut,
                      width: _showInfo ? 400 : 0,
                      decoration: const BoxDecoration(),
                      clipBehavior: Clip.hardEdge,
                      child: OverflowBox(
                        alignment: Alignment.centerLeft,
                        minWidth: 400,
                        maxWidth: 400,
                        child: infoPanel,
                      ),
                    ),
                  ],
                );
              }

              return Stack(
                children: [
                  Positioned.fill(child: viewer),
                  AnimatedPositioned(
                    duration: const Duration(milliseconds: 250),
                    curve: Curves.easeInOut,
                    top: 0,
                    bottom: 0,
                    right: _showInfo ? 0 : -panelWidth,
                    width: panelWidth,
                    child: ClipRect(child: infoPanel),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }

  Widget _viewerWithToolbar(BuildContext context, RefItem it) {
    return Stack(
      children: [
        Positioned.fill(
          child: _Viewer(item: it, guide: _guide),
        ),
        Positioned(
          top: 0,
          right: 0,
          left: 0,
          child: SafeArea(
            bottom: false,
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Back',
                  icon: const Icon(Icons.arrow_back, color: Colors.white),
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
                Expanded(
                  child: Text(
                    it.title ?? 'Reference',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 20,
                      fontWeight: FontWeight.w300,
                    ),
                  ),
                ),
                if (it.kind == 'image')
                  PopupMenuButton<Guide>(
                    tooltip: 'Composition guide',
                    icon: const Icon(Icons.grid_on, color: Colors.white),
                    initialValue: _guide,
                    color: kPanelColor,
                    onSelected: (guide) => setState(() => _guide = guide),
                    itemBuilder: (_) => [
                      for (final guide in Guide.values)
                        PopupMenuItem(
                          value: guide,
                          child: Text(
                            guide.label,
                            style: const TextStyle(color: Colors.white),
                          ),
                        ),
                    ],
                  ),
                if (it.kind == 'image' && it.blobHash != null)...[
                  IconButton(
                    tooltip: 'Crop',
                    icon: Icon(
                      Icons.crop,
                      color: Colors.white,
                    ),
                    onPressed: () => cropItem(context, ref, it),
                  ),
                  IconButton(
                    tooltip: 'Annotate',
                    icon: Icon(
                      Icons.draw,
                      color: Colors.white,
                    ),
                    onPressed: () => annotateItem(context, ref, it),
                  ),
                ],
                OutlinedButton.icon(
                  onPressed: () async {
                    final dao = ref.read(refDaoProvider);
                    final boards = await dao.watchBoards().first;
                    if (!context.mounted) return;
                    final id = await pickBoard(context, boards);
                    if (id == null) return;
                    await addItemsToBoard(dao, id, [it]);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Added to board')));
                    }
                  },
                  icon: const Icon(Icons.dashboard_customize_outlined),
                  label: const Text('Add to board'),
                ),
                IconButton(
                  tooltip: 'Info',
                  icon: Icon(
                    _showInfo ? Icons.info : Icons.info_outline,
                    color: Colors.white,
                  ),
                  onPressed: () => setState(() => _showInfo = !_showInfo),
                ),
                IconButton(
                  tooltip: 'Delete',
                  icon: const Icon(Icons.delete_outline, color: Colors.white),
                  onPressed: _delete,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

}

class _Viewer extends ConsumerStatefulWidget {
  const _Viewer({required this.item, required this.guide});
  final RefItem item;
  final Guide guide;

  @override
  ConsumerState<_Viewer> createState() => _ViewerState();
}

class _ViewerState extends ConsumerState<_Viewer> {
  final _img = ItemImageController();

  @override
  void dispose() {
    _img.dispose();
    super.dispose();
  }

  Widget _controls() => Positioned(
    left: 12,
    right: 12,
    bottom: 12,
    child: SafeArea(
      child: ListenableBuilder(
        listenable: _img,
        builder: (context, _) {
          final chips = <Widget>[
            if (_img.error != null)
              Text(_img.error!,
                  style: const TextStyle(
                      color: Colors.white, shadows: [Shadow(blurRadius: 4)])),
            if (_img.error != null)
              ActionChip(
                avatar: const Icon(Icons.refresh, size: 18),
                label: const Text('Retry'),
                onPressed: _img.retry,
              ),
            if (_img.canLoadFull)
              ActionChip(
                avatar: const Icon(Icons.high_quality, size: 18),
                label: Text(_img.level == ImageLevel.thumb
                    ? 'Preview only · load full quality'
                    : 'Reduced size · load full quality'),
                onPressed: _img.loadFull,
              ),
          ];
          if (!_img.busy && chips.isEmpty) return const SizedBox.shrink();
          return Column(mainAxisSize: MainAxisSize.min, children: [
            if (_img.busy) LinearProgressIndicator(value: _img.progress),
            if (chips.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: chips,
              ),
            ],
          ]);
        },
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    if (item.kind != 'image' || item.blobHash == null) {
      return EditableItemPage(
        item: item,
        onBodyChanged: (value) => ref
          .read(refDaoProvider)
          .updateItem(item.id, RefItemsCompanion(bodyText: Value(value))),
        onTitleChanged: (value) => ref
          .read(refDaoProvider)
          .updateItem(item.id, RefItemsCompanion(title: Value(value))),
      );
    }
    final ratio = (item.width != null && item.height != null && item.height! > 0)
      ? item.width! / item.height!
      : 4 / 3;

    return Stack(children: [
      Positioned.fill(
        child: InteractiveViewer(
          maxScale: 8,
          child: Center(
            // AspectRatio keeps the guide and annotations exactly on the image bounds.
            child: AspectRatio(
              aspectRatio: ratio,
              child: Stack(fit: StackFit.expand, children: [
                AnnotationOverlay(
                  item: item,
                  child: ItemImage(item: item, controller: _img),
                ),
                IgnorePointer(child: CustomPaint(painter: GuidePainter(widget.guide))),
              ]),
            ),
          ),
        ),
      ),
      _controls(), // outside the InteractiveViewer, so it doesn't zoom with the photo
    ]);
  }
}