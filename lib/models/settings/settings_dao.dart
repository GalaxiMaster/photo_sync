import 'package:drift/drift.dart';
import 'package:photo_sync/models/app_settings_models.dart';

part 'settings_dao.g.dart';

/// One row per setting. Values are stored as text; the typed [Setting] definitions handle encoding/decoding.
class SettingEntries extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

@DriftAccessor(tables: [SettingEntries])
class SettingsDao extends DatabaseAccessor<AppDatabase>
    with _$SettingsDaoMixin {
  SettingsDao(super.db);

  Future<Map<String, String>> getAll() async {
    final rows = await select(settingEntries).get();
    return {for (final r in rows) r.key: r.value};
  }

  Future<String?> get(String key) => (select(settingEntries)
        ..where((t) => t.key.equals(key)))
      .map((row) => row.value)
      .getSingleOrNull();

  Stream<String?> watch(String key) => (select(settingEntries)
        ..where((t) => t.key.equals(key)))
      .map((row) => row.value)
      .watchSingleOrNull();

  Future<void> put(String key, String value) =>
      into(settingEntries).insertOnConflictUpdate(
        SettingEntriesCompanion.insert(key: key, value: value),
      );

  Future<void> remove(String key) =>
      (delete(settingEntries)..where((t) => t.key.equals(key))).go();
}