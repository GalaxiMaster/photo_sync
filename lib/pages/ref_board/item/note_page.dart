import 'package:material_ui/material_ui.dart';
import 'package:photo_sync/models/app_settings_models.dart';

class EditableItemPage extends StatefulWidget {
  final RefItem item;
  final ValueChanged<String>? onTitleChanged;
  final ValueChanged<String>? onBodyChanged;

  const EditableItemPage({
    super.key,
    required this.item,
    this.onTitleChanged,
    this.onBodyChanged,
  });

  @override
  State<EditableItemPage> createState() => _EditableItemPageState();
}

class _EditableItemPageState extends State<EditableItemPage> {
  late final TextEditingController _titleController;
  late final TextEditingController _bodyController;
  final _bodyFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.item.title ?? '');
    _bodyController = TextEditingController(text: widget.item.bodyText ?? '');
  }

  @override
  void dispose() {
    _titleController.dispose();
    _bodyController.dispose();
    _bodyFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 80),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                widget.item.kind == 'link' ? Icons.link : Icons.notes,
                size: 50,
                color: Colors.white24,
              ),
              const SizedBox(height: 16),

              // Title
              TextField(
                controller: _titleController,
                onChanged: widget.onTitleChanged,
                onSubmitted: (_) => _bodyFocus.requestFocus(), // Enter -> body
                textInputAction: TextInputAction.next,
                style: const TextStyle(fontSize: 40, fontWeight: FontWeight.bold),
                decoration: const InputDecoration(
                  hintText: 'Untitled',
                  border: InputBorder.none,
                  isCollapsed: true,
                ),
              ),
              const SizedBox(height: 16),

              // Body
              TextField(
                controller: _bodyController,
                focusNode: _bodyFocus,
                onChanged: widget.onBodyChanged,
                maxLines: null,
                keyboardType: TextInputType.multiline,
                style: const TextStyle(fontSize: 16, height: 1.5),
                decoration: const InputDecoration(
                  hintText: "Type something...",
                  border: InputBorder.none,
                  isCollapsed: true,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}