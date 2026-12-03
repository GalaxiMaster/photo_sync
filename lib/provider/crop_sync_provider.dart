import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photo_sync/Widgets/snack_bars.dart';
import 'package:photo_sync/services/ref_item_actions.dart';

enum CropSyncStatus {
  crop, sync, working
}

class CropCancelToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() => _cancelled = true;
}

class CropSyncNotifier extends Notifier<CropSyncStatus> {
  String? activeId;
  int? done;
  int? total;

  CropCancelToken? _cancelToken;

  @override
  CropSyncStatus build() => CropSyncStatus.crop;

  Future<void> setWorking(List<String> itemIds) async {
    state = CropSyncStatus.working;
    done = 0;
    total = itemIds.length;

    final token = CropCancelToken();
    _cancelToken = token;

    hidePersistentBanner();
    showPersistentBanner(
      'Syncing crop to other photos...',
      tailing: TextButton(
        onPressed: cancel,
        child: const Text('Cancel'),
      ),
    );

    try {
      await syncCrops(
        ref,
        activeId!,
        itemIds,
        cancelToken: token,
        onProgress: onProgress,
      );
    } finally {
      if (identical(_cancelToken, token)) {
        cancel();
      }
    }
  }

  void select(String item) {
    state = CropSyncStatus.sync;
    activeId = item;
  }

  void cancel() {
    _cancelToken?.cancel();
    _cancelToken = null;

    state = CropSyncStatus.crop;
    activeId = null;
    hidePersistentBanner();
  }

  void onProgress(int done, int total) {
    this.done = done;
    this.total = total;

    showPersistentBanner(
      'Syncing crop to other photos...',
      tailing: TextButton(
        onPressed: cancel,
        child: Text('$done/$total  Cancel'),
      ),
    );
  }
}

final cropSyncProvider = NotifierProvider.autoDispose<CropSyncNotifier, CropSyncStatus>(
  CropSyncNotifier.new,
);