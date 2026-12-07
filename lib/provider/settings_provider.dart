import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:photo_sync/models/settings/settings.dart';
import 'package:photo_sync/models/settings/settings_repo.dart';

/// Overridden in main() with the values loaded before runApp.
final initialSettingsProvider = Provider<Map<String, String>>(
  (ref) => throw UnimplementedError('Override initialSettingsProvider in main()'),
);

/// Overridden in main() with the same repository used for the preload.
final settingsRepositoryProvider = Provider<SettingsRepository>(
  (ref) => throw UnimplementedError('Override settingsRepositoryProvider in main()'),
);

final settingsProvider =
    NotifierProvider<SettingsNotifier, Map<String, String>>(
  SettingsNotifier.new,
);

class SettingsNotifier extends Notifier<Map<String, String>> {
  SettingsRepository get _repo => ref.read(settingsRepositoryProvider);

  @override
  Map<String, String> build() => ref.read(initialSettingsProvider);

  /// Typed write of a single setting.
  Future<void> set<T>(Setting<T> setting, T value) =>
      setRaw(setting, setting.encode(value));

  /// Write a single setting from its text form (used by the settings page).
  Future<void> setRaw(Setting<dynamic> setting, String text) async {
    await _repo.write(setting, text); // persist first, then update memory
    state = {...state, setting.key: text};
  }

  /// Restore a setting to its default by deleting the stored value.
  Future<void> reset(Setting<dynamic> setting) async {
    await _repo.remove(setting);
    state = {...state}..remove(setting.key);
  }
}

/// Watch or read one typed setting. Rebuilds only when that value changes.
ProviderListenable<T> settingValue<T>(Setting<T> setting) {
  return settingsProvider.select((map) => setting.read(map[setting.key]));
}