import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:photo_sync/models/settings/app_settings.dart';
import 'package:photo_sync/models/settings/settings.dart';
import 'package:photo_sync/models/settings/settings_repo.dart';
import 'package:photo_sync/provider/database_providers.dart';

final settingsRepositoryProvider = Provider<SettingsRepository>((ref) {
  return SettingsRepository(ref.watch(databaseProvider).settingsDao);
});

final settingsProvider =
    AsyncNotifierProvider<SettingsNotifier, Map<String, String>>(
  SettingsNotifier.new,
);

class SettingsNotifier extends AsyncNotifier<Map<String, String>> {
  SettingsRepository get _repo => ref.read(settingsRepositoryProvider);

  @override
  Future<Map<String, String>> build() => _repo.loadAll(AppSettings.all);

  /// Typed write of a single setting.
  Future<void> set<T>(Setting<T> setting, T value) =>
      setRaw(setting, setting.encode(value));

  /// Write a single setting from its text form (used by the settings page).
  Future<void> setRaw(Setting<dynamic> setting, String text) async {
    // Persist first. This does not depend on build() having finished.
    await _repo.write(setting, text);

    // Merge into whatever is loaded now (empty if build is still running or
    // failed; build's own result is the same data plus this write).
    final current = state.value ?? const <String, String>{};
    state = AsyncData({...current, setting.key: text});
  }

  /// Restore a setting to its default by deleting the stored value.
  Future<void> reset(Setting<dynamic> setting) async {
    await _repo.remove(setting);
    final current = state.value ?? const <String, String>{};
    state = AsyncData({...current}..remove(setting.key));
  }
}

ProviderListenable<T> settingValue<T>(Setting<T> setting) {
  return settingsProvider.select(
    (async) => setting.read(async.value?[setting.key]),
  );
}