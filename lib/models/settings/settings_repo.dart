import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:photo_sync/models/settings/settings.dart';
import 'package:photo_sync/models/settings/settings_dao.dart';

/// Reads and writes raw setting strings, hiding whether a value lives in the database or in secure storage.
class SettingsRepository {
  SettingsRepository(
    this._dao, [
    this._secure = const FlutterSecureStorage(),
  ]);

  final SettingsDao _dao;
  final FlutterSecureStorage _secure;

  static const _secureTimeout = Duration(seconds: 5);

  /// Secure storage can hang forever on some platforms so every call is bounded.
  Future<T> _bounded<T>(Future<T> call, String op) => call.timeout(
    _secureTimeout,
    onTimeout: () => throw TimeoutException(
      'Secure storage did not respond ($op). '
      'On Linux, check that libsecret and a keyring service are running.',
    ),
  );

  Future<Map<String, String>> loadAll(
    Iterable<Setting<dynamic>> settings,
  ) async {
    final result = await _dao.getAll();

    await Future.wait(settings.where((s) => s.secret).map((s) async {
      try {
        final value = await _bounded(_secure.read(key: s.key), 'read ${s.key}');
        if (value != null) result[s.key] = value;
      } catch (e) {
        debugPrint('Settings: secure storage failed for ${s.key}: $e');
      }
    }));

    return result;
  }

  Future<void> write(Setting<dynamic> setting, String value) {
    if (setting.secret) {
      return value.isEmpty
          ? _bounded(_secure.delete(key: setting.key), 'delete ${setting.key}')
          : _bounded(
              _secure.write(key: setting.key, value: value),
              'write ${setting.key}',
            );
    }
    return _dao.put(setting.key, value);
  }

  Future<void> remove(Setting<dynamic> setting) => setting.secret
      ? _bounded(_secure.delete(key: setting.key), 'delete ${setting.key}')
      : _dao.remove(setting.key);
}