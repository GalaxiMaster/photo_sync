import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:photo_sync/services/insta_frame_capture/frame_backend_android.dart';
import 'package:photo_sync/services/insta_frame_capture/frame_backend_cli.dart';
import 'package:photo_sync/services/insta_frame_capture/frame_models.dart';

class FrameExtractor {
  FrameExtractor._(this.video, this.duration, this.fps, this._dir,
      this._previewFps, this._previewCount);

  static final FrameBackend _backend =
      Platform.isAndroid ? AndroidFrameBackend() : CliFrameBackend();

  final File video;
  final Duration duration;
  final double fps;
  final Directory _dir;
  final double _previewFps;
  final int _previewCount;

  int get totalFrames => (duration.inMilliseconds / 1000 * fps).floor();
  Duration positionOf(int frame) =>
      Duration(milliseconds: (frame * 1000 / fps).round());

  static Future<FrameExtractor> open(File video) async {
    final info = await _backend.probe(video.path);

    final dir = await Directory.systemTemp.createTemp('frames_');
    final previewFps = (300 / (info.seconds > 0 ? info.seconds : 1))
        .clamp(0.5, 5.0)
        .toDouble();

    final count = await _backend.extractPreviews(
      video.path,
      dir.path,
      previewFps: previewFps,
      seconds: info.seconds,
      width: 360,
    );

    return FrameExtractor._(
      video,
      Duration(milliseconds: (info.seconds * 1000).round()),
      info.fps,
      dir,
      previewFps,
      count,
    );
  }

  File previewFor(int frame) {
    final k = ((frame / fps) * _previewFps)
            .round()
            .clamp(0, _previewCount - 1)
            .toInt() +
        1;
    return File(p.join(_dir.path, 'p_${k.toString().padLeft(4, '0')}.jpg'));
  }

  /// Exact frame at [pos]. Full resolution PNG unless [maxWidth] is given.
  Future<File> frameAt(Duration pos, {int? maxWidth, String ext = 'png'}) async {
    final out =
        p.join(_dir.path, 'f_${pos.inMilliseconds}_${maxWidth ?? 0}.$ext');
    if (await File(out).exists()) return File(out);

    return _enqueue(() async {
      if (await File(out).exists()) return File(out); // made while we waited
      await _backend.extractFrame(video.path, pos, out, maxWidth: maxWidth);
      return File(out);
    });
  }

  Future<void> dispose() async {
    try {
      await _dir.delete(recursive: true);
    } catch (_) {}
  }
}

Future<void> _tail = Future.value();

Future<T> _enqueue<T>(Future<T> Function() job) {
  final c = Completer<T>();
  _tail = _tail.then((_) async {
    try {
      c.complete(await job());
    } catch (e, st) {
      c.completeError(e, st);
    }
  });
  return c.future;
}