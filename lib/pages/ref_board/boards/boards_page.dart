import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:photo_sync/pages/ref_board/boards/board_screen.dart';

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
  }
}

class BoardsPage extends ConsumerWidget {
  const BoardsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final boards = ref.watch(refBoardsProvider);
    final query = ref.watch(refQueryProvider).toLowerCase();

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
                    leading: const Icon(
                      Icons.dashboard_outlined,
                      color: Colors.white54,
                    ),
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
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
// 
// class BoardsScreen extends ConsumerWidget {
//   const BoardsScreen({super.key});

//   void _syncNow(WidgetRef ref) =>
//       ref.read(syncServiceProvider.future).then((s) => s.run()).catchError((_) {});

//   Future<void> _create(BuildContext context, WidgetRef ref) async {
//     final title = await askText(context, 'New board');
//     if (title == null || title.isEmpty || !context.mounted) return;
//     final id = await ref.read(refDaoProvider).createBoard(title);
//     _syncNow(ref);
//     if (!context.mounted) return;
//     Navigator.push(context, MaterialPageRoute(builder: (_) => BoardScreen(boardId: id)));
//   }

//   Future<void> _menu(BuildContext context, WidgetRef ref, RefBoard b, String v) async {
//     final dao = ref.read(refDaoProvider);
//     if (v == 'rename') {
//       final t = await askText(context, 'Rename board', initial: b.title);
//       if (t == null || t.isEmpty) return;
//       await dao.renameBoard(b.id, t);
//     } else if (v == 'delete') {
//       final ok = await showDialog<bool>(
//         context: context,
//         builder: (ctx) => AlertDialog(
//           title: Text('Delete "${b.title}"?'),
//           content: const Text('The images stay in your library.'),
//           actions: [
//             TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
//             FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
//           ],
//         ),
//       );
//       if (ok != true) return;
//       await dao.softDeleteBoard(b.id);
//     }
//     _syncNow(ref);
//   }

//   @override
//   Widget build(BuildContext context, WidgetRef ref) {
//     final boards = ref.watch(boardsProvider).value ?? const <RefBoard>[];
//     return Scaffold(
//       appBar: AppBar(title: const Text('Boards')),
//       floatingActionButton: FloatingActionButton.extended(
//         onPressed: () => _create(context, ref),
//         icon: const Icon(Icons.add),
//         label: const Text('New board'),
//       ),
//       body: boards.isEmpty
//           ? const Center(child: Text('No boards yet'))
//           : ListView(children: [
//               for (final b in boards)
//                 ListTile(
//                   leading: const Icon(Icons.dashboard_outlined),
//                   title: Text(b.title),
//                   subtitle: Text(DateFormat.yMMMd().add_jm().format(b.updatedAt)),
//                   onTap: () => Navigator.push(context,
//                       MaterialPageRoute(builder: (_) => BoardScreen(boardId: b.id))),
//                   trailing: PopupMenuButton<String>(
//                     onSelected: (v) => _menu(context, ref, b, v),
//                     itemBuilder: (_) => const [
//                       PopupMenuItem(value: 'rename', child: Text('Rename')),
//                       PopupMenuItem(value: 'delete', child: Text('Delete')),
//                     ],
//                   ),
//                 ),
//             ]),
//     );
//   }
// }