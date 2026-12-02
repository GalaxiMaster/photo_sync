import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photo_sync/Widgets/snack_bars.dart';
import 'package:photo_sync/models/app_settings_models.dart';
import 'package:photo_sync/provider/ref_providers.dart';
import 'package:photo_sync/services/sync.dart';

void _syncSoon(Future<SyncService> service) =>
    service.then((s) => s.run()).catchError((_) {});

/// verdict: 1 = yes, -1 = no, 0 = clear. Shows a snackbar with Undo.
Future<void> applyVerdict(BuildContext context, WidgetRef ref, RefItem item,
    String label, int verdict) async {
  final dao = ref.read(refDaoProvider);
  final service = ref.read(syncServiceProvider.future); // captured: `ref` can't be used later
  final prev = (await dao.watchItemVerdicts(item.id).first)[label] ?? 0;

  Future<void> put(int v) =>
      v == 0 ? dao.clearVerdict(item.id, label) : dao.setVerdict(item.id, label, v);

  await put(verdict);
  _syncSoon(service);
  if (!context.mounted) return;
  showSuccessSnackbar(
    switch (verdict) {
      -1 => 'Marked as not "$label"',
      1 => 'Marked as "$label"',
      _ => 'Correction cleared',
    },
    action: SnackBarAction(
      label: 'Undo',
      onPressed: () async {
        await put(prev);
        _syncSoon(service);
      },
    ),
  );
}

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