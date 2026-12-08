import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:photo_sync/services/insta_frame_capture/frame_models.dart';

/// Windows / desktop: runs ffmpeg and ffprobe as external processes.
/// Looks next to the app executable first, then falls back to PATH.
class CliFrameBackend implements FrameBackend {
  final String _ffmpeg = _find('ffmpeg');
  final String _ffprobe = _find('ffprobe');

  static String _find(String name) {
    final exe = Platform.isWindows ? '$name.exe' : name;
    final beside = p.join(p.dirname(Platform.resolvedExecutable), exe);
    return File(beside).existsSync() ? beside : exe;
  }

  Future<ProcessResult> _run(String exe, List<String> args) async {
    try {
      return await Process.run(exe, args); // no shell, so no quoting issues
    } on ProcessException {
      throw Exception(
          '$exe not found. Place it next to the app executable or add it to PATH.');
    }
  }

  @override
  Future<VideoInfo> probe(String video) async {
    final r = await _run(_ffprobe, [
      '-v', 'error',
      '-select_streams', 'v:0',
      '-show_entries', 'stream=avg_frame_rate:format=duration',
      '-of', 'json',
      video,
    ]);
    if (r.exitCode != 0) throw Exception('Could not read video info');

    final j = jsonDecode(r.stdout as String) as Map<String, dynamic>;
    final seconds =
        double.tryParse('${(j['format'] as Map?)?['duration'] ?? ''}') ?? 0;

    var fps = 30.0;
    final streams = j['streams'] as List?;
    if (streams != null && streams.isNotEmpty) {
      final parts = '${(streams.first as Map)['avg_frame_rate'] ?? ''}'.split('/');
      final n = double.tryParse(parts.first) ?? 0;
      final d = parts.length > 1 ? double.tryParse(parts[1]) ?? 1 : 1;
      if (n > 0 && d > 0) fps = n / d;
    }
    return VideoInfo(seconds, fps);
  }

  @override
  Future<int> extractPreviews(
    String video,
    String dir, {
    required double previewFps,
    required double seconds,
    required int width,
  }) async {
    final r = await _run(_ffmpeg, [
      '-hide_banner', '-loglevel', 'error',
      '-y', '-i', video,
      '-vf', 'fps=${previewFps.toStringAsFixed(3)},scale=$width:-2',
      '-q:v', '5',
      p.join(dir, 'p_%04d.jpg'),
    ]);
    if (r.exitCode != 0) throw Exception('Preview generation failed');
    return Directory(dir)
        .listSync()
        .where((f) => p.basename(f.path).startsWith('p_'))
        .length;
  }

  @override
  Future<void> extractFrame(
    String video,
    Duration pos,
    String out, {
    int? maxWidth,
  }) async {
    final ss = (pos.inMilliseconds - 1).clamp(0, 1 << 31).toInt() / 1000;
    final isJpg = out.toLowerCase().endsWith('.jpg');
    final r = await _run(_ffmpeg, [
      '-hide_banner', '-loglevel', 'error',
      '-y', '-ss', ss.toStringAsFixed(3), '-i', video,
      '-frames:v', '1', '-an',
      if (maxWidth != null) ...['-vf', 'scale=$maxWidth:-2'],
      if (isJpg) ...['-q:v', '2'],
      '-update', '1',
      out,
    ]);
    if (r.exitCode != 0) throw Exception('Frame extraction failed');
  }
}