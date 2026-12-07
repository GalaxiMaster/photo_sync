import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:photo_sync/models/db/ref_dao.dart';
import 'package:photo_sync/models/db/ref_paths.dart';
import 'package:photo_sync/models/db/ref_tables.dart';
import 'package:photo_sync/models/settings/settings_dao.dart';

part 'app_settings_models.g.dart';

class SettingsTable extends Table {
  IntColumn get id => integer()();
  TextColumn get theme => text().withDefault(const Constant('system'))();
  BoolColumn get notificationsEnabled => boolean().withDefault(const Constant(true))();

  TextColumn get photoSyncServerUrl => text().nullable()();
  TextColumn get photoSyncApiKey => text().nullable()();
  TextColumn get photoRefServerUrl => text().nullable()();
  TextColumn get photoRefApiKey => text().nullable()();
  // IntColumn get photoRefDownloadedImageQuality => integer().withDefault(const Constant(100))();

  @override
  Set<Column> get primaryKey => {id};
}

@DriftDatabase(
  tables: [
    SettingsTable,
    SettingEntries,
    // Photo Ref tables
    RefItems, RefTags, RefItemTags, RefNotes, RefAnnotations, RefBoards,
    SyncMeta,
    RefFeedback
  ],
  daos: [RefDao, SettingsDao],
)

class AppDatabase extends _$AppDatabase {
  AppDatabase() : super(_openConnection());

  @override
  int get schemaVersion => 7;

  Future<SettingsTableData?> getSettings() => (select(settingsTable)..where((t) => t.id.equals(1))).getSingleOrNull();

  Future<void> saveSettings(SettingsTableCompanion settings) => into(settingsTable).insertOnConflictUpdate(settings);
  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
    },
    onUpgrade: (m, from, to) async {
      
    },
  );
}

/// %LOCALAPPDATA%\PhotoSync\app.db on Windows (see RefPaths for other platforms).
LazyDatabase _openConnection() {
  return LazyDatabase(() async {
    final paths = await RefPaths.get();
    return kDebugMode // Weird bug where .createInBackground causes the database to take almost a minute to load in debug mode specifically
      ? NativeDatabase(paths.databaseFile)
      : NativeDatabase.createInBackground(paths.databaseFile);
  });
}