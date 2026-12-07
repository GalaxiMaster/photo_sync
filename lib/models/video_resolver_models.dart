import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

sealed class Resolved {
  Resolved({this.caption, this.uploader});
  final String? caption, uploader;
}

class ResolvedVideo extends Resolved {
  ResolvedVideo(this.file, this.serverJobId,
      {super.caption, super.uploader, this.duration});
  final File file;
  final String serverJobId;
  final double? duration;
}

class ResolvedImages extends Resolved {
  ResolvedImages(this.files, this.serverJobId, {super.caption, super.uploader});
  final List<File> files;
  final String serverJobId;
}

class ServerResolver {
  ServerResolver(String baseUrl, String token)
      : _dio = Dio(BaseOptions(
          baseUrl: baseUrl,
          headers: {'Authorization': 'Bearer $token'},
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(minutes: 2),
        ));
  final Dio _dio;
  
  void close() => _dio.close(force: true);

  Future<Resolved> resolve(String url, {void Function(double)? onProgress}) async {
    final res = await _dio.post('/resolve', data: {'url': url});
    final d = res.data as Map<String, dynamic>;
    final id = d['id'] as String;
    final tmp = await getTemporaryDirectory();
    try {
      if (d['kind'] == 'images') {
        final imgs = (d['images'] as List).cast<Map>();
        final files = <File>[];
        for (var i = 0; i < imgs.length; i++) {
          final path = p.join(tmp.path, 'ref_${id}_${imgs[i]['name']}');
          await _dio.download(imgs[i]['path'] as String, path);
          files.add(File(path));
          onProgress?.call((i + 1) / imgs.length);
        }
        return ResolvedImages(files, id,
            caption: d['caption'], uploader: d['uploader']);
      }
      final path = p.join(tmp.path, 'reel_$id.mp4');
      await _dio.download(d['videoPath'], path, onReceiveProgress: (got, total) {
        if (total > 0) onProgress?.call(got / total);
      });
      return ResolvedVideo(File(path), id,
          caption: d['caption'], uploader: d['uploader'],
          duration: (d['duration'] as num?)?.toDouble());
    } finally {
      unawaited(_cleanup(id)); // free the server's copy
    }
  }

  Future<void> _cleanup(String id) async {
    try {
      await _dio.delete('/video/$id');
    } catch (_) {}
  }
}