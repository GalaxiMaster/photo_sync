import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:photo_sync/models/immich_models.dart';
import 'package:photo_sync/pages/gallary_screen.dart';
import 'package:photo_sync/provider/body_provider.dart';
import 'package:photo_sync/provider/gallary_provider.dart';

final _galleryAssetCountProvider = Provider<int>((ref) {
  return ref.watch(
    galleryBucketProvider.select((s) => s.assets.length + s.pendingCount),
  );
});

class PersonPage extends ConsumerStatefulWidget {
  const PersonPage({super.key});

  @override
  ConsumerState<PersonPage> createState() => _PersonPageState();
}

class _PersonPageState extends ConsumerState<PersonPage> {
  @override
  void initState() {
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    final person = ref.watch(selectedPersonProvider);
    if (person == null) return const SizedBox.shrink();

    final assetCount = ref.watch(_galleryAssetCountProvider);

    return GalleryScreen(
      header: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
        child: Row(
          children: [
            CircleAvatar(
              radius: 50,
              foregroundImage: CachedNetworkImageProvider(
                person.thumbnailUrl(ref.read(immichConfigProvider).baseUrl),
                headers: {'x-api-key': ref.read(immichConfigProvider).apiKey},
              ),
              child: Text(person.name.isNotEmpty ? person.name[0] : '?'),
            ),
            const SizedBox(width: 15),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  person.name.isEmpty ? 'Unknown' : person.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 30),
                ),
                Text(
                  "$assetCount assets",
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
