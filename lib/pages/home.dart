import 'dart:io';
import 'dart:math';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:photo_sync/Widgets/Side_Panels/menu_panel.dart';
import 'package:photo_sync/Widgets/Side_Panels/photo_info_panel.dart';
import 'package:photo_sync/Widgets/add_tag_dialogue.dart';
import 'package:photo_sync/Widgets/delete_confirmation.dart';
import 'package:photo_sync/Widgets/search_popup.dart';
import 'package:photo_sync/Widgets/snack_bars.dart';
import 'package:photo_sync/models/app_settings_models.dart';
import 'package:photo_sync/pages/explore.dart';
import 'package:photo_sync/pages/gallary_screen.dart';
import 'package:photo_sync/pages/person_page.dart';
import 'package:photo_sync/pages/ref_board/boards/boards_page.dart';
import 'package:photo_sync/pages/ref_board/capture/add_item_sheet.dart';
import 'package:photo_sync/pages/ref_board/library/library_page.dart';
import 'package:photo_sync/pages/settings.dart';
import 'package:photo_sync/pages/tags_screen.dart';
import 'package:photo_sync/provider/body_provider.dart';
import 'package:photo_sync/provider/crop_sync_provider.dart';
import 'package:photo_sync/provider/ref_providers.dart';
import 'package:photo_sync/provider/selection_provider.dart';
import 'package:photo_sync/services/api_service.dart';
import 'package:photo_sync/services/ml.dart';
import 'package:photo_sync/services/storage_service.dart';
import 'package:photo_sync/services/sync.dart';
import '../provider/gallary_provider.dart';

class MainApp extends ConsumerStatefulWidget {
  const MainApp({super.key});

  @override
  ConsumerState<MainApp> createState() => _MainAppState();
}

class _MainAppState extends ConsumerState<MainApp> with WidgetsBindingObserver {
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) _sync();
  }

  Future<void> _sync() async {
    try {
      await (await ref.read(syncServiceProvider.future)).run();
    } catch (e) {
      debugPrint(e.toString());
    }
  }

  final double iconSize = 22;
  final deleteKey = GlobalKey();
  final sideBarKey = GlobalKey();

  final sidebar = SidebarOverlay();
  late final SideBarContent sideBarContent = SideBarContent(key: sideBarKey, overlayController: sidebar);

  final TextEditingController queryController = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sync();
  }

  Widget _buildSearchBar({
    required AppBody current,
    required SearchOptions currentSearch,
    required bool isMobile,
  }) {
    return Material(
      elevation: 8,
      borderRadius: BorderRadius.circular(24),
      color: const Color.fromARGB(255, 43, 43, 43),
      child: SizedBox(
        height: 44,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              const Icon(
                Icons.search,
                color: Colors.white,
                size: 20,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextFormField(
                  controller: queryController,
                  textAlignVertical: TextAlignVertical.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    height: 1.0,
                  ),
                  decoration: InputDecoration(
                    hintText: 'Search...',
                    hintStyle: TextStyle(
                      color: Colors.white70,
                      fontSize: 16,
                      height: 1.0,
                    ),
                    border: InputBorder.none,
                    isCollapsed: true,
                    contentPadding: isMobile ? EdgeInsets.zero : EdgeInsets.only(bottom: 4),
                  ),
                  onFieldSubmitted: (value) {
                    switch (current) {
                      case AppBody.photoRefHome:
                        ref.read(searchQueryProvider.notifier).set(value);
                      default:
                        final newOptions = ref.read(searchOptionsProvider.notifier).updateQuery(value);
                        ref.read(galleryBucketProvider.notifier).searchFromOptions(newOptions);
                    }
                  },
                ),
              ),
              IconButton(
                onPressed: () async {
                  final SearchOptions? searchOptions = await showSearchOptionsDialog(
                    context,
                    initialSettings: currentSearch,
                    localSearch: ref.read(galleryBucketProvider.notifier).isLocal,
                  );

                  if (searchOptions != null) {
                    ref.read(galleryBucketProvider.notifier).searchFromOptions(searchOptions);
                    ref.read(searchOptionsProvider.notifier).updateState(searchOptions);
                  }
                },
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 36,
                  height: 36,
                ),
                visualDensity: VisualDensity.compact,
                iconSize: 20,
                icon: const Icon(
                  Icons.filter_list,
                  color: Colors.white,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSelectBar(
    AppBody current,
    Set<String> selection, {
    required bool spread,
  }) {
    return switch (current.bodyType) {
      AppType.pSync => PhotoSyncSelectBar(
          ref: ref,
          iconSize: iconSize,
          selection: selection,
          deleteKey: deleteKey,
          selectionScope: current,
          spread: spread,
        ),
      AppType.pRef => PhotoRefSelectBar(
          ref: ref,
          iconSize: iconSize,
          selection: selection,
          deleteKey: deleteKey,
          selectionScope: current,
          spread: spread,
        ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final current = ref.watch(appBodyProvider);
    final inSelectionMode = ref.watch(isSelectionModeProvider(current));
    final selection = ref.watch(selectionProvider(current));
    final previousPage = ref.watch(appBodyProvider.notifier).previousPage;
    final currentSearch = ref.watch(searchOptionsProvider);

    ref.listen(searchOptionsProvider.select((state) => state.query),
        (oldQuery, query) => queryController.text = query);
    final isMobile = Platform.isAndroid ||
        Platform.isIOS ||
        MediaQuery.sizeOf(context).width < 600;

    return Scaffold(
      backgroundColor: Colors.black,
      body: Column(
        children: [
          SizedBox(height: MediaQuery.paddingOf(context).top),
          SizedBox(
            height: 65,
            width: double.infinity,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  if (previousPage == null)
                    IconButton(
                      onPressed: () {
                        sidebar.show(context, sideBarContent);
                      },
                      icon: const Icon(Icons.menu),
                    )
                  else
                    IconButton(
                      onPressed: () {
                        ref.read(appBodyProvider.notifier).goToPrevious();
                      },
                      icon: const Icon(Icons.arrow_back_outlined),
                    ),

                  if (!isMobile) ...[
                    const Text(
                      'Gallery',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w300,
                      ),
                    ),
                    const SizedBox(width: 16),
                  ],

                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final availableWidth = constraints.maxWidth;

                        if (isMobile) {
                          return AnimatedSwitcher(
                            duration: const Duration(milliseconds: 250),
                            child: inSelectionMode
                            ? SizedBox(
                                key: const ValueKey('mobile-selection'),
                                width: availableWidth,
                                child: Material(
                                  elevation: 12,
                                  borderRadius: BorderRadius.circular(24),
                                  color: const Color(0xFF1A1A1A),
                                  clipBehavior: Clip.antiAlias,
                                  child: SingleChildScrollView(
                                    scrollDirection: Axis.horizontal,
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 5,
                                      ),
                                      child: _buildSelectBar(
                                        current,
                                        selection,
                                        spread: false,
                                      ),
                                    ),
                                  ),
                                ),
                              )
                            : SizedBox(
                                key: const ValueKey('mobile-search'),
                                width: availableWidth,
                                child: _buildSearchBar(
                                  current: current,
                                  currentSearch: currentSearch,
                                  isMobile: isMobile,
                                ),
                              ),
                          );
                        }

                        // Desktop bar
                        final double barWidth = min(800, availableWidth);
                        final double searchWidth = min(400, availableWidth);

                        return Center(
                          child: Stack(
                            alignment: Alignment.center,
                            clipBehavior: Clip.none,
                            children: [
                              AnimatedContainer(
                                duration: const Duration(milliseconds: 350),
                                curve: Curves.easeOutCubic,
                                width: inSelectionMode ? barWidth : searchWidth,
                                child: AnimatedOpacity(
                                  duration: const Duration(milliseconds: 200),
                                  opacity: inSelectionMode ? 1.0 : 0.0,
                                  child: IgnorePointer(
                                    ignoring: !inSelectionMode,
                                    child: Align(
                                      alignment: Alignment.centerLeft,
                                      child: Material(
                                        elevation: 12,
                                        borderRadius: BorderRadius.circular(24),
                                        color: const Color(0xFF1A1A1A),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 20,
                                            vertical: 5,
                                          ),
                                          child: _buildSelectBar(
                                            current,
                                            selection,
                                            spread: true,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),

                              Align(
                                alignment: Alignment.center,
                                child: SizedBox(
                                  width: searchWidth,
                                  child: _buildSearchBar(
                                    current: current,
                                    currentSearch: currentSearch,
                                    isMobile: isMobile,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),

                  const SizedBox(width: 8),

                  // Trailing action button
                  switch (current) {
                    AppBody.photoRefHome => IconButton(
                        icon: const Icon(Icons.add, color: Colors.white),
                        onPressed: () => showAddItemSheet(context, ref),
                      ),
                    AppBody.photoRefBoards => IconButton(
                        icon: const Icon(Icons.add, color: Colors.white),
                        onPressed: () => showCreateBoardDialog(context, ref),
                      ),
                    _ => IconButton(
                        icon: const Icon(Icons.refresh, color: Colors.white),
                        onPressed: () {
                          ref.read(galleryBucketProvider.notifier).refresh();
                        },
                      ),
                  },
                ],
              ),
            ),
          ),

          // Main page content
          switch (current) {
            AppBody.gallery => const GalleryScreen(),
            AppBody.explore => const ExplorePage(),
            AppBody.person => const PersonPage(),
            AppBody.tags => const TagsScreen(),
            AppBody.photoRefHome => LibraryPage(),
            AppBody.photoRefBoards => BoardsPage(),
            AppBody.settings => const SettingsPage(),
          },
        ],
      ),
    );
  }
}

class PhotoSyncSelectBar extends StatelessWidget {
  const PhotoSyncSelectBar({
    super.key,
    required this.ref,
    required this.iconSize,
    required this.selection,
    required this.deleteKey,
    required this.selectionScope,
    this.spread = false,
  });

  final WidgetRef ref;
  final double iconSize;
  final Set<String> selection;
  final GlobalKey<State<StatefulWidget>> deleteKey;
  final AppBody selectionScope;

  /// true (desktop): fill the width and push the actions to the right.
  /// false (mobile): shrink to content (safe inside a horizontal scroll view).
  final bool spread;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: spread ? MainAxisSize.max : MainAxisSize.min,
      children: [
        IconButton(
          onPressed: () => ref.read(selectionProvider(selectionScope).notifier).clear(),
          padding: EdgeInsets.zero,
          iconSize: iconSize,
          icon: const Icon(Icons.clear, color: Colors.white),
        ),
        Text(
          '${selection.length} selected',
          style: const TextStyle(color: Colors.white70, fontSize: 14),
        ),
        if (spread) const Spacer() else const SizedBox(width: 8),
        IconButton(onPressed: () {}, visualDensity: VisualDensity.compact, iconSize: iconSize, icon: const Icon(Icons.share_outlined, color: Colors.white)),
        IconButton(onPressed: () {}, visualDensity: VisualDensity.compact, iconSize: iconSize, icon: const Icon(Icons.photo_album_outlined, color: Colors.white)),
        IconButton(onPressed: () {}, visualDensity: VisualDensity.compact, iconSize: iconSize, icon: const Icon(Icons.label_outline, color: Colors.white)),
        IconButton(
          key: deleteKey,
          onPressed: () async {
            try {
              final assets = ref.read(flatGalleryProvider).where((asset) => selection.contains(asset.id)).map((el) => el.leadAsset).toSet();
              if (assets.isEmpty) throw Exception('Could not find assets to delete');

              final int totalBytes = assets.fold(0, (sum, asset) {
                final size = asset.exifInfo['fileSizeInByte'] ?? 0;
                return sum + (size as int);
              });
              final bool? confirm = await DeletePopups.delete(
                itemCount: assets.length,
                spaceSaved: totalBytes / pow(1024, 2),
                context: context,
                anchorKey: deleteKey,
                sources: assets.expand((asset) => asset.imageSources).toSet(),
                isTrashed: assets.every((a) => a.isTrashed ?? false),
              );
              if (confirm ?? false) {
                ref.read(galleryBucketProvider.notifier).deleteAssets(
                  assets,
                  isTrashed: assets.every((a) => a.isTrashed ?? false),
                  deleteFromExternalSource: (assetsFound) => confirmExternalSourceDelete(context, assetsFound),
                );
                if (context.mounted) {
                  showSuccessSnackbar('Successfully sent selected assets to the trash');
                }
              }
            } catch (e) {
              if (!context.mounted) return;
              showErrorSnackbar('Failed to delete selected assets. Please try again:\n$e');
            }
          },
          visualDensity: VisualDensity.compact,
          iconSize: iconSize,
          icon: const Icon(Icons.delete_outline, color: Colors.white),
        ),
      ],
    );
  }
}

class PhotoRefSelectBar extends StatelessWidget {
  const PhotoRefSelectBar({
    super.key,
    required this.ref,
    required this.iconSize,
    required this.selection,
    required this.deleteKey,
    required this.selectionScope,
    this.spread = false,
  });

  final WidgetRef ref;
  final double iconSize;
  final Set<String> selection;
  final GlobalKey<State<StatefulWidget>> deleteKey;
  final AppBody selectionScope;
  final bool spread;

  @override
  Widget build(BuildContext context) {
    final cropSync = ref.watch(cropSyncProvider);
    final tags = ref.watch(refCommonTagsProvider(selection.toList())).value;
    final allTags = ref.watch(tagCountsProvider).value?.map((e) => e.tag).toList() ?? const <RefTag>[];

    return Row(
      mainAxisSize: spread ? MainAxisSize.max : MainAxisSize.min,
      children: [
        IconButton(
          onPressed: () => ref.read(selectionProvider(selectionScope).notifier).clear(),
          padding: EdgeInsets.zero,
          iconSize: iconSize,
          icon: const Icon(Icons.clear, color: Colors.white),
        ),
        Text(
          '${selection.length} selected',
          style: const TextStyle(color: Colors.white70, fontSize: 14),
        ),
        if (spread) const Spacer() else const SizedBox(width: 8),
        IconButton(
          onPressed: () async {
            try {
              final tag = await showDialog<String>(
                context: context,
                builder: (_) => AddTagDialog(
                  suggestions: [for (final t in allTags) t.name],
                  exclude: tags != null ? {...tags.map((t) => t.name.toLowerCase())} : const <String>{},
                  decoration: referenceInputDecoration('Tag name'),
                ),
              );
              if (tag != null && tag.trim().isNotEmpty && context.mounted) {
                for (final itemId in selection) {
                  await ref.read(refDaoProvider).addTag(itemId, tag.trim());
                }
              }
              ref.read(selectionProvider(selectionScope).notifier).clear();
            } catch (e) {
              if (!context.mounted) return;
              showErrorSnackbar('Failed to add tags to selected items. Please try again:\n$e');
            }
          },
          visualDensity: VisualDensity.compact,
          iconSize: iconSize,
          tooltip: 'Add tags',
          icon: const Icon(Icons.label_outlined, color: Colors.white),
        ),
        IconButton(
          onPressed: () async {
            if (cropSync == CropSyncStatus.crop) {
              if (selection.length > 1) return; // buttons gonna be greyed out anyway
              ref.read(cropSyncProvider.notifier).select(selection.first);
            } else if (cropSync == CropSyncStatus.sync) {
              ref.read(cropSyncProvider.notifier).setWorking(selection.toList());
            } else if (cropSync == CropSyncStatus.working) {
              ref.read(cropSyncProvider.notifier).cancel();
            }

            ref.read(selectionProvider(selectionScope).notifier).clear();
            showPersistentBanner(
              'Crop sync active: select other photos to sync the selected items crop to',
              tailing: TextButton(
                onPressed: () {
                  hidePersistentBanner();
                  ref.read(cropSyncProvider.notifier).cancel();
                },
                child: const Text(
                  'CANCEL',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            );
          },
          visualDensity: VisualDensity.compact,
          iconSize: iconSize,
          tooltip: 'Sync crops',
          icon: SizedBox(
            width: 28,
            height: 28,
            child: Stack(
              children: [
                Align(
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.crop,
                    size: 24,
                    color: cropSync == CropSyncStatus.crop && selection.length > 1 ? Colors.grey : Colors.white,
                  ),
                ),
                Positioned(
                  left: 0,
                  bottom: 0,
                  child: Container(
                    decoration: const BoxDecoration(
                      color: Color(0xFF1A1A1A),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      switch (cropSync) {
                        CropSyncStatus.crop => Icons.add,
                        CropSyncStatus.sync => Icons.sync,
                        CropSyncStatus.working => Icons.cancel_outlined,
                      },
                      size: 14,
                      color: cropSync == CropSyncStatus.crop && selection.length > 1 ? Colors.grey : Colors.white,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        IconButton(
          onPressed: () async { // todo clean
            for (final itemId in selection) {
              final on = ref.watch(pinnedItemsProvider).value?.contains(itemId) ?? false;
              (await ref.read(storageServiceProvider.future)).setItemPinned(itemId, !on);
            }
          },
          visualDensity: VisualDensity.compact,
          iconSize: iconSize,
          tooltip: 'Pin',
          icon: const Icon(Icons.pin, color: Colors.white),
        ),
        IconButton(
          key: deleteKey,
          onPressed: () async {
            try {
              final bool? confirm = await DeletePopups.deleteRefItem(
                itemCount: selection.length,
                context: context,
                anchorKey: deleteKey,
              );
              if (confirm ?? false) {
                for (final String itemId in selection) {
                  await ref.read(refDaoProvider).softDeleteItem(itemId);
                }
                ref.read(selectionProvider(selectionScope).notifier).clear();
                if (context.mounted) Navigator.of(context).maybePop();
                if (context.mounted) {
                  showSuccessSnackbar('Successfully deleted items');
                }
              }
            } catch (e) {
              if (!context.mounted) return;
              showErrorSnackbar('Failed to delete selected items. Please try again:\n$e');
            }
          },
          visualDensity: VisualDensity.compact,
          iconSize: iconSize,
          tooltip: 'Delete',
          icon: const Icon(Icons.delete_outline, color: Colors.white),
        ),
      ],
    );
  }
}