import 'package:material_ui/material_ui.dart';

class SlidingPanel extends StatelessWidget {
  final bool open;
  final Widget child;
  final double width;

  const SlidingPanel({
    super.key,
    required this.open,
    required this.child,
    this.width = 400,
  });

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: open ? 1.0 : 0.0),
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeInOutCubic,
      child: SizedBox(width: width, child: child),
      builder: (context, t, child) {
        if (t == 0) return const SizedBox.shrink();
        return ClipRect(
          child: Align(
            alignment: Alignment.centerLeft,
            widthFactor: t,
            child: child,
          ),
        );
      },
    );
  }
}