import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:photo_sync/models/app_settings_models.dart';
import 'package:photo_sync/pages/ref_board/boards/board_screen.dart';
import 'package:photo_sync/services/storage_service.dart';
import 'package:photo_sync/services/sync.dart';

import '../../../provider/ref_providers.dart';

  Future<void> showCreateBoardDialog(BuildContext context, WidgetRef ref) async {
    final controller = TextEditingController();
    final title = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A1A),
        title: const Text('New board',
            style: TextStyle(color: Colors.white, fontSize: 18)),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(
            hintText: 'Board name',
            hintStyle: TextStyle(color: Colors.white38),
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: const Text('Create'),
          ),
        ],
      ),
    );
    if (title != null && title.trim().isNotEmpty) {
      await ref.read(refDaoProvider).createBoard(title.trim());
      ref.read(syncServiceProvider.future).then((s) => s.run()).catchError((_) {});
    }
  }

class BoardsPage extends ConsumerWidget {
  const BoardsPage({super.key});

  Future<void> _menu(BuildContext context, WidgetRef ref, RefBoard b, String v) async {
    final dao = ref.read(refDaoProvider);
    if (v == 'rename') {
      final t = await askText(context, 'Rename board', initial: b.title);
      if (t == null || t.isEmpty) return;
      await dao.renameBoard(b.id, t);
    } else if (v == 'delete') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Delete "${b.title}"?'),
          content: const Text('The images stay in your library.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
          ],
        ),
      );
      if (ok != true) return;
      await dao.softDeleteBoard(b.id);
    }
    if (v == 'pin') {
      final storage = await ref.read(storageServiceProvider.future);
      final on = !(await storage.pinnedBoardIds()).contains(b.id);
      await storage.setBoardPinned(b.id, on);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(on
            ? 'Downloading full-quality copies in the background'
            : 'Freed the full-size copies')));
      }
      return;
    }
    _syncNow(ref);
  }


  
  void _syncNow(WidgetRef ref) =>
    ref.read(syncServiceProvider.future).then((s) => s.run()).catchError((_) {});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final boards = ref.watch(refBoardsProvider);
    final query = ref.watch(refQueryProvider).toLowerCase();
    final pinned = ref.watch(pinnedBoardsProvider).value ?? {};

    return Expanded(
      child: boards.when(
        skipLoadingOnReload: true,
        loading: () => const Center(child: CircularProgressIndicator(color: Colors.white)),
        error: (e, _) => Center(
          child: Text('Could not load boards: $e',
              style: const TextStyle(color: Colors.white54)),
        ),
        data: (all) {
          final list = query.isEmpty
              ? all
              : all.where((b) => b.title.toLowerCase().contains(query)).toList();
          if (list.isEmpty) {
            return Center(
              child: Text(
                query.isEmpty ? 'No boards yet. Use + to create one.' : 'No matches.',
                style: const TextStyle(color: Colors.white54),
              ),
            );
          }
          return ListView(
            padding: EdgeInsets.zero,
            children: [
              for (final b in list)
                GestureDetector(
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => BoardScreen(boardId: b.id),
                    ),
                  ),
                  child: ListTile(
                    mouseCursor: SystemMouseCursors.click,
                    leading: Icon(pinned.contains(b.id) ? Icons.offline_pin : Icons.dashboard_outlined),

                    title: Text(
                      b.title,
                      style: const TextStyle(color: Colors.white),
                    ),
                    subtitle: Text(
                      'Updated ${b.updatedAt.toLocal().toString().split('.').first}',
                      style: const TextStyle(
                        color: Colors.white38,
                        fontSize: 12,
                      ),
                    ),
                    trailing: PopupMenuButton<String>(
                      onSelected: (v) => _menu(context, ref, b, v),
                      itemBuilder: (_) => [
                        PopupMenuItem(value: 'rename', child: Text('Rename')),
                        PopupMenuItem(value: 'delete', child: Text('Delete')),
                        PopupMenuItem(
                          value: 'pin',
                          child: Text(pinned.contains(b.id)
                              ? 'Stop keeping offline in full quality'
                              : 'Keep offline in full quality'),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}