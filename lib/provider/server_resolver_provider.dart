import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:photo_sync/models/settings/app_settings.dart';
import 'package:photo_sync/models/video_resolver_models.dart';
import 'package:photo_sync/provider/settings_provider.dart';

final serverResolverProvider = Provider<ServerResolver>((ref) {
    final url = ref.watch(settingValue(AppSettings.photoRefServerUrl));
  final token = ref.watch(settingValue(AppSettings.photoRefApiKey));

  final api = ServerResolver('$url/api', token);
  ref.onDispose(api.close);
  return api;
});
