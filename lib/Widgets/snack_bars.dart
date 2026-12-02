import 'dart:async' show Timer;
import 'package:material_ui/material_ui.dart';
import 'package:photo_sync/main.dart';

Timer? _snackbarTimer;
OverlayEntry? _persistentEntry;
final ValueNotifier<bool> _hasActiveSnackbar = ValueNotifier(false);

void showPersistentBanner(
  String message, {
  IconData icon = Icons.info_outline,
  Color? backgroundColor,
  Widget? tailing
}) {
  if (_persistentEntry != null) hidePersistentBanner(); // remove any existing banner

  final rootContext = scaffoldMessengerKey.currentContext;
  if (rootContext == null) return;

  // Search DOWN the tree from ScaffoldMessenger to find the Navigator's Overlay
  // Search DOWN the tree from ScaffoldMessenger to find the Navigator's Overlay
  OverlayState? overlayState;
  void findOverlay(Element element) {
    if (overlayState != null) return;
    if (element is StatefulElement && element.state is NavigatorState) {
      overlayState = (element.state as NavigatorState).overlay;
      return;
    }
    element.visitChildren(findOverlay);
  }

  (rootContext as Element).visitChildren(findOverlay);

  if (overlayState == null) return;

  _persistentEntry = OverlayEntry(
    builder: (context) => ValueListenableBuilder<bool>(
      valueListenable: _hasActiveSnackbar,
      builder: (context, isSnackbarShowing, child) {
        return AnimatedPositioned(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
          left: 16,
          right: 16,
          bottom: isSnackbarShowing ? 84 : 16,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900),
              child: Material(
                elevation: 6,
                borderRadius: BorderRadius.circular(8),
                color: backgroundColor ?? Colors.blueGrey.shade900,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  child: Row(
                    children: [
                      Icon(icon, color: Colors.white),
                      const SizedBox(width: 12),
                      Expanded(
                        child: SelectableText(
                          message,
                          style: const TextStyle(color: Colors.white),
                        ),
                      ),
                      tailing ?? TextButton(
                        onPressed: hidePersistentBanner,
                        child: const Text(
                          'DISMISS',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    ),
  );

  overlayState!.insert(_persistentEntry!);
}


/// Call this when the persistent condition is resolved or dismissed
void hidePersistentBanner() {
  _persistentEntry?.remove();
  _persistentEntry = null;
}

/// Internal helper to avoid duplicating SnackBar + Timer + Dodge logic
void _showBaseSnackbar({
  required String message,
  required IconData icon,
  required Color backgroundColor,
  SnackBarAction? action,
}) {
  final messenger = scaffoldMessengerKey.currentState;
  if (messenger == null) return;

  _snackbarTimer?.cancel();
  messenger.clearSnackBars();

  // Tell the persistent overlay to slide up
  _hasActiveSnackbar.value = true;

  final controller = messenger.showSnackBar(
    SnackBar(
      content: Row(
        children: [
          Icon(icon, color: Colors.white),
          const SizedBox(width: 12),
          Expanded(
            child: SelectableText(
              message,
              style: const TextStyle(color: Colors.white),
            ),
          ),
        ],
      ),
      backgroundColor: backgroundColor,
      behavior: SnackBarBehavior.floating,
      width: 900,
      duration: const Duration(seconds: 3),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
      ),
      action: action ??
          SnackBarAction(
            label: 'DISMISS',
            textColor: Colors.white,
            onPressed: () {
              messenger.hideCurrentSnackBar();
            },
          ),
    ),
  );

  // Slide persistent overlay back down once closed (whether by timer or DISMISS)
  controller.closed.then((_) {
    _hasActiveSnackbar.value = false;
  });

  // Workaround for Flutter desktop auto-dismiss bug
  _snackbarTimer = Timer(const Duration(seconds: 3), () {
    try {
      if (scaffoldMessengerKey.currentState != null) {
        controller.close();
      }
    } catch (_) {}
  });
}

void showErrorSnackbar(String errorMessage) {
  _showBaseSnackbar(
    message: errorMessage,
    icon: Icons.error_outline,
    backgroundColor: Colors.red.shade800,
  );
}

void showSuccessSnackbar(String message, {SnackBarAction? action}) {
  _showBaseSnackbar(
    message: message,
    icon: Icons.check_circle,
    backgroundColor: Colors.green.shade800,
    action: action,
  );
}
