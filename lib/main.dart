import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:photo_sync/models/app_settings_models.dart';
import 'package:photo_sync/models/settings/app_settings.dart';
import 'package:photo_sync/models/settings/settings_repo.dart';
import 'package:photo_sync/pages/home.dart';
import 'package:photo_sync/provider/database_providers.dart';
import 'package:photo_sync/provider/ref_providers.dart';
import 'package:photo_sync/models/blob_store.dart';
import 'package:photo_sync/provider/settings_provider.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final db = AppDatabase();
  final repo = SettingsRepository(db.settingsDao);

  final (settings, blobs) = await (
    repo.loadAll(AppSettings.all),
    BlobStore.open(),
  ).wait;

  runApp(
    ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        settingsRepositoryProvider.overrideWithValue(repo),
        initialSettingsProvider.overrideWithValue(settings),
        refBlobStoreProvider.overrideWithValue(blobs),
      ],
      child: App(),
    ),
  );
}

final GlobalKey<ScaffoldMessengerState> scaffoldMessengerKey = GlobalKey();

class App extends StatelessWidget {
  const App({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Immich Gallery',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: Colors.black,
        colorScheme: const ColorScheme.dark(),
      ),
      scaffoldMessengerKey: scaffoldMessengerKey,
      home: const MainApp(),
    );
  }
}