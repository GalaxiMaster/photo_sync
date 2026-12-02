import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photo_sync/models/app_settings_models.dart';
import 'package:photo_sync/provider/ref_providers.dart';
import 'package:photo_sync/services/ref_item_actions.dart';

Future<void> showFeedbackMenu(BuildContext context, WidgetRef ref, RefItem item,
    String label, Offset at) async {
  final current =
      (await ref.read(refDaoProvider).watchItemVerdicts(item.id).first)[label] ?? 0;
  if (!context.mounted) return;
  final v = await showMenu<int>(
    context: context,
    position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
    items: [
      PopupMenuItem(value: -1, child: Text('Not "$label"')),
      PopupMenuItem(value: 1, child: Text('Yes, this is "$label"')),
      if (current != 0) const PopupMenuItem(value: 0, child: Text('Clear my correction')),
    ],
  );
  if (v != null && context.mounted) await applyVerdict(context, ref, item, label, v);
}