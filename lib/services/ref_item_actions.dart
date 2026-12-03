import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photo_sync/Widgets/snack_bars.dart';
import 'package:photo_sync/pages/ref_board/item/crop_screen.dart';
import 'package:photo_sync/provider/crop_sync_provider.dart';
import 'package:photo_sync/provider/ref_providers.dart';
import 'package:photo_sync/services/crop_service.dart';
import 'package:photo_sync/services/sync.dart';

import '../models/app_settings_models.dart';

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
Future<void> cropItem(BuildContext context, WidgetRef ref, RefItem item) async {
  final hash = item.originalHash ?? item.blobHash;
  if (item.kind != 'image' || hash == null) return;
  try {
    // downloads the original first if this item arrived from another device
    final file = await (await ref.read(syncServiceProvider.future)).ensureOriginal(hash);
    if (!context.mounted) return;
    final rect = await Navigator.push<Rect>(
      context,
      MaterialPageRoute(
          builder: (_) => CropScreen(file: file, initial: parseCrop(item.cropJson))),
    );
    if (rect == null) return;
    await (await ref.read(cropServiceProvider.future)).apply(item, rect);
    _syncSoon(ref.read(syncServiceProvider.future)); // helper from the feedback step
    showSuccessSnackbar('Crop applied');
  } catch (e) {
    showErrorSnackbar('Crop failed: $e');
  }
}

Future<void> syncCrops(
  Ref ref,
  String targetId,
  List<String> itemIds, {
  required void Function(int, int) onProgress,
  CropCancelToken? cancelToken,
}) async {
  try {
    final target = (await ref.read(refDaoProvider).itemsByIds([targetId])).first;
    final items = (await ref.read(refDaoProvider).itemsByIds(itemIds)).toList();

    final hash = items.first.originalHash ?? items.first.blobHash;
    if (items.every((item) => item.kind != 'image') || hash == null) {
      throw Exception('No valid image items to sync');
    }

    final spec = specOf(target);
    if (spec == null) return;

    final result = await (await ref.read(cropServiceProvider.future)).applyToMany(
      items,
      spec,
      cancelToken: cancelToken,
      onProgress: onProgress,
    );

    if (result.cancelled) return;

    _syncSoon(ref.read(syncServiceProvider.future));
    showSuccessSnackbar('Crop applied');
  } on StateError catch (e) {
    showErrorSnackbar('Crop failed, target item not found: $e');
  } catch (e) {
    showErrorSnackbar('Crop failed: $e');
  }
}