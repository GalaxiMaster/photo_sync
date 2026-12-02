import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:photo_sync/Widgets/snack_bars.dart';
import 'package:photo_sync/services/ref_item_actions.dart';

enum CropSyncStatus {
  crop, sync, working
}

class CropSyncNotifier extends Notifier<CropSyncStatus> {
  String? activeId;
  int? done;
  int? total;

  @override
  CropSyncStatus build() => CropSyncStatus.crop;

  void setWorking(List<String> itemIds) async {
    state = CropSyncStatus.working;
    done = 0;
    total = itemIds.length;

    hidePersistentBanner();
    showPersistentBanner(
      'Syncing crop to other photos...',
      tailing: Text('${done ?? 0}/${total ?? 0}'),
    );

    try {
      await syncCrops(ref, activeId!, itemIds, onProgress: (done, total) => onProgress(done, total));
    } finally {
      cancel();
    }
  }
  
  void select(String item) {
    state = CropSyncStatus.sync;
    activeId = item;
  }
  void cancel() {
    state = CropSyncStatus.crop;
    activeId = null;
    hidePersistentBanner();
  }

  void onProgress(int done, int total) {
    this.done = done;
    this.total = total;
    showPersistentBanner(
      'Syncing crop to other photos...',
      tailing: Text('$done/$total'),
    );
  }
}

final cropSyncProvider = NotifierProvider.autoDispose<CropSyncNotifier, CropSyncStatus>(
  CropSyncNotifier.new,
);