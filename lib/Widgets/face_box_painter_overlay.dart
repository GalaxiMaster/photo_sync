import 'package:material_ui/material_ui.dart';

class FaceHoverOverlay extends StatefulWidget {
  final GlobalKey imageKey;
  final Rect normalizedBox; // x, y, w, h all 0–1
  final Size imageSize;

  const FaceHoverOverlay({
    super.key,
    required this.imageKey,
    required this.normalizedBox,
    required this.imageSize,
  });

  @override
  State<FaceHoverOverlay> createState() => _FaceHoverOverlayState();
}

class _FaceHoverOverlayState extends State<FaceHoverOverlay> {
  Rect? _faceRect;

  void _measure() {
    if (!mounted) return;
    final overlay = context.findRenderObject() as RenderBox?;
    final viewer = widget.imageKey.currentContext?.findRenderObject() as RenderBox?;
    if (overlay == null || viewer == null || !viewer.hasSize) return;

    // Where BoxFit.contain puts the photo inside the viewer
    final photo = Alignment.center.inscribe(
      applyBoxFit(BoxFit.contain, widget.imageSize, viewer.size).destination,
      Offset.zero & viewer.size,
    );

    // accounts for zoom and pan
    Offset toOverlay(double x, double y) => overlay.globalToLocal(
      viewer.localToGlobal(
        Offset(photo.left + x * photo.width, photo.top + y * photo.height),
      ),
    );

    final box = widget.normalizedBox;
    final rect = Rect.fromPoints(
      toOverlay(box.left, box.top),
      toOverlay(box.right, box.bottom),
    );

    if (rect != _faceRect) setState(() => _faceRect = rect);
  }

  @override
  Widget build(BuildContext context) {
    // Re-measure after every rebuild, once layout is done
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());

    final rect = _faceRect;
    if (rect == null) return const SizedBox.expand();

    return CustomPaint(painter: _HoverBoxPainter(rect));
  }
}

class _HoverBoxPainter extends CustomPainter {
  final Rect rect;
  const _HoverBoxPainter(this.rect);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(8)),
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5,
    );
  }

  @override
  bool shouldRepaint(_HoverBoxPainter old) => old.rect != rect;
}