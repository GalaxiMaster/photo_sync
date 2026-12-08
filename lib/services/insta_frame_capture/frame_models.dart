// todo think about moving to /models instead of sitting in a services subfolder

/// Platform-neutral interface used by [FrameExtractor].
class VideoInfo {
  const VideoInfo(this.seconds, this.fps);
  final double seconds;
  final double fps;
}

abstract class FrameBackend {
  Future<VideoInfo> probe(String video);

  Future<int> extractPreviews(
    String video,
    String dir, {
    required double previewFps,
    required double seconds,
    required int width,
  });

  Future<void> extractFrame(
    String video,
    Duration pos,
    String out, {
    int? maxWidth,
  });
}