import 'package:material_ui/material_ui.dart';
import 'package:photo_sync/models/settings/settings.dart';

abstract final class AppSettings {
  static const photoSyncServerUrl = StringSetting(
    key: 'photoSyncServerUrl',
    category: 'Photo Sync',
    subcategory: 'Connection',
    title: 'Server URL',
    description: 'The address of your immich server.',
    keyboardType: TextInputType.url,
  );

  static const photoSyncApiKey = StringSetting(
    key: 'photoSyncApiKey',
    category: 'Photo Sync',
    subcategory: 'Connection',
    title: 'API Key',
    description: 'Immich server API key',
    secret: true,
  );

  static const photoRefServerUrl = StringSetting(
    key: 'photoRefServerUrl',
    category: 'Photo Reference',
    subcategory: 'Connection',
    title: 'Server URL',
    description: 'The address of your photo reference server.',
    keyboardType: TextInputType.url,
  );

  static const photoRefApiKey = StringSetting(
    key: 'photoRefApiKey',
    category: 'Photo Reference',
    subcategory: 'Connection',
    title: 'API Key',
    description: 'PhotoRef server API key',
    secret: true,
  );

  static const photoRefDownloadedImageQuality = PercentSetting(
    key: 'photoRefDownloadedImageQuality',
    category: 'Photo Reference',
    subcategory: 'Connection',
    title: 'Downloaded Image Quality',
    description: 'The quality of downloaded images.',
    defaultValue: 100,
    min: 50,
    max: 100,
  );

  /// Display order on the settings page.
  static const all = <Setting<dynamic>>[
    photoSyncServerUrl,
    photoSyncApiKey,
    photoRefServerUrl,
    photoRefApiKey,
    photoRefDownloadedImageQuality,
  ];
}