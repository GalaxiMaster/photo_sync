import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:photo_sync/models/immich_models.dart';
import 'package:photo_sync/provider/body_provider.dart';
import 'package:photo_sync/provider/gallary_provider.dart';
import 'package:photo_sync/provider/people_provider.dart';

class ExplorePage extends ConsumerStatefulWidget {
  const ExplorePage({super.key});

  @override
  ConsumerState<ExplorePage> createState() => _ExplorePageState();
}

class _ExplorePageState extends ConsumerState<ExplorePage> {
  
  @override
  Widget build(BuildContext context) {
    final peopleAsync = ref.watch(peopleStoreProvider);
    return Expanded(
      child: peopleAsync.when(
        data: (people){
          return GridView.builder(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 150,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12,
              mainAxisExtent: 120,
            ),
            itemCount: people.length,
            itemBuilder: (context, index) {
              final person = people[index];
              return PersonBox(person: person, itemWidth: 100);
            },
          );
        }, 
        error: (error, stack) => Center(child: Text('Error loading people: $error')), 
        loading: ()=> Center(child: CircularProgressIndicator())
      )
    );
  }
}

class PersonBox extends ConsumerWidget {
  const PersonBox({
    super.key,
    required this.person,
    required this.itemWidth,
  });

  final ImmichPerson person;
  final double itemWidth;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return GestureDetector(
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: (){
            ref.read(galleryBucketProvider.notifier).loadCloud(personId: person.id);
            ref.read(appBodyProvider.notifier).goToPerson(person);
          },
          child: SizedBox(
            width: itemWidth,
            child: Column(
              children: [
                Stack(
                  children: [
                    CircleAvatar(
                      radius: itemWidth / 2 - 4,
                      foregroundImage: CachedNetworkImageProvider(
                        person.thumbnailUrl(ref.read(immichConfigProvider).baseUrl),
                        headers: {'x-api-key': ref.read(immichConfigProvider).apiKey},
                      ),
                      child: Text(person.name.isNotEmpty ? person.name[0] : '?'),
                    ),
                    if (person.isFavorite)
                    Positioned(
                      bottom: 0,
                      right: 0,
                      child: Icon(Icons.favorite, color: Color(0xffe4443e),),
                    )
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  person.name.isEmpty ? 'Unknown' : person.name,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}