import 'package:material_ui/material_ui.dart';

class AddTagDialog extends StatefulWidget {
  const AddTagDialog({
    super.key,
    required this.suggestions,
    required this.decoration,
    this.exclude = const {},
  });

  final List<String> suggestions;
  final Set<String> exclude;
  final InputDecoration decoration;

  @override
  State<AddTagDialog> createState() => _AddTagDialogState();
}

class _TagOption {
  const _TagOption(this.name, {this.isNew = false});
  final String name;
  final bool isNew;
}

class _AddTagDialogState extends State<AddTagDialog> {
  static const _width = 320.0;
  final _controller = TextEditingController();
  final _focus = FocusNode();

  late final List<String> _pool = [
    for (final s in widget.suggestions)
      if (!widget.exclude.contains(s.toLowerCase())) s,
  ];

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  Iterable<_TagOption> _options(TextEditingValue v) {
    final raw = v.text.trim();
    final q = raw.toLowerCase();
    if (q.isEmpty) return _pool.map(_TagOption.new);

    bool starts(String s) => s.toLowerCase().startsWith(q);
    bool has(String s) => s.toLowerCase().contains(q);
    final exact = _pool.where((s) => s.toLowerCase() == q);

    return [
      // First row is always "what you typed": the existing tag if there is one, else a new one
      exact.isNotEmpty ? _TagOption(exact.first) : _TagOption(raw, isNew: true),
      ..._pool.where((s) => s.toLowerCase() != q && starts(s)).map(_TagOption.new),
      ..._pool.where((s) => s.toLowerCase() != q && !starts(s) && has(s)).map(_TagOption.new),
    ];
  }

  void _submitTyped() {
    final t = _controller.text.trim();
    if (t.isNotEmpty) Navigator.of(context).pop(t);
  }

  @override
  Widget build(BuildContext context) {
    const text = TextStyle(color: Colors.white);
    return AlertDialog(
      backgroundColor: const Color.fromRGBO(19, 19, 20, 1),
      title: const Text('Add tag'),
      content: SizedBox(
        width: _width,
        child: RawAutocomplete<_TagOption>(
          textEditingController: _controller,
          focusNode: _focus,
          optionsBuilder: _options,
          displayStringForOption: (o) => o.name,
          onSelected: (o) => Navigator.of(context).pop(o.name),
          fieldViewBuilder: (context, controller, focusNode, onFieldSubmitted) => TextField(
            controller: controller,
            focusNode: focusNode,
            autofocus: true,
            style: text,
            decoration: widget.decoration,
            onSubmitted: (_) => onFieldSubmitted(), // picks the highlighted row
          ),
          optionsViewBuilder: (context, onSelected, options) => Align(
            alignment: Alignment.topLeft,
            child: Material(
              color: const Color.fromRGBO(30, 30, 32, 1),
              elevation: 4,
              borderRadius: BorderRadius.circular(8),
              clipBehavior: Clip.antiAlias,
              child: SizedBox(
                width: _width,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 240),
                  child: ListView.builder(
                    padding: EdgeInsets.zero,
                    shrinkWrap: true,
                    itemCount: options.length,
                    itemBuilder: (context, i) {
                      final o = options.elementAt(i);
                      final highlighted = AutocompleteHighlightedOption.of(context) == i;
                      return InkWell(
                        onTap: () => onSelected(o),
                        child: Container(
                          color: highlighted ? Colors.white12 : null,
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                          child: Row(children: [
                            if (o.isNew) ...[
                              const Icon(Icons.add, size: 18, color: Colors.white70),
                              const SizedBox(width: 8),
                            ],
                            Expanded(
                              child: Text(o.isNew ? 'Add "${o.name}"' : o.name,
                                  style: text, overflow: TextOverflow.ellipsis),
                            ),
                          ]),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submitTyped, child: const Text('Add')),
      ],
    );
  }
}