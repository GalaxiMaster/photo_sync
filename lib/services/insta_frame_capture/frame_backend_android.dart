import 'package:flutter/services.dart';
import 'package:photo_sync/services/insta_frame_capture/frame_models.dart';

/// Android: MediaMetadataRetriever via a platform channel (adds ~0 MB to the APK).
class AndroidFrameBackend implements FrameBackend {
  static const _ch = MethodChannel('photo_sync/video_frames');

  @override
  Future<VideoInfo> probe(String video) async {
    final m =
        await _ch.invokeMapMethod<String, dynamic>('probe', {'path': video});
    if (m == null) throw Exception('Could not read video info');
    return VideoInfo(
      (m['durationMs'] as num) / 1000,
      (m['fps'] as num).toDouble(),
    );
  }

  @override
  Future<int> extractPreviews(
    String video,
    String dir, {
    required double previewFps,
    required double seconds,
    required int width,
  }) async {
    final count = (seconds * previewFps).ceil().clamp(1, 1 << 20).toInt();
    // Frame k (1-based) sits at (k-1)/previewFps, matching ffmpeg's fps filter.
    final times = [
      for (var k = 0; k < count; k++) (k * 1000 / previewFps).round(),
    ];
    await _ch.invokeMethod<void>('previews', {
      'path': video,
      'dir': dir,
      'times': times,
      'width': width,
    });
    return count;
  }

  @override
  Future<void> extractFrame(
    String video,
    Duration pos,
    String out, {
    int? maxWidth,
  }) async {
    await _ch.invokeMethod<void>('frame', {
      'path': video,
      'posMs': pos.inMilliseconds,
      'out': out,
      'maxWidth': maxWidth,
    });
  }
}