part of 'photo_info_panel.dart';

final itemVerdictsProvider =
    StreamProvider.autoDispose.family<Map<String, int>, String>(
        (ref, id) => ref.watch(refDaoProvider).watchItemVerdicts(id));

final itemTagsProvider =
    FutureProvider.autoDispose.family<ItemTags?, ({String hash, String q})>((ref, a) async {
  try {
    return await ref.read(searchApiProvider).tags(a.hash, q: a.q);
  } catch (e) {
    debugPrint('tags failed: $e'); // offline, or image not indexed yet
    return null;
  }
});
class ReferenceInfoView extends ConsumerWidget {
  final RefItem item;
  final VoidCallback onClose;
  final TextEditingController noteController;
  final TextEditingController tagController;
  final ValueChanged<String> onNoteChanged;
  final Future<void> Function(String) onAddTag;
  final Future<void> Function(String) onRemoveTag;

  const ReferenceInfoView({
    super.key, 
    required this.item,
    required this.onClose,
    required this.noteController,
    required this.tagController,
    required this.onNoteChanged,
    required this.onAddTag,
    required this.onRemoveTag,
  });

  Future<void> _promptAddTag(BuildContext context) async {
    tagController.clear();
    final tag = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color.fromRGBO(19, 19, 20, 1),
        title: const Text('Add tag'),
        content: TextField(
          controller: tagController,
          autofocus: true,
          style: const TextStyle(color: Colors.white),
          decoration: _referenceInputDecoration('Tag name'),
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(tagController.text),
            child: const Text('Add'),
          ),
        ],
      ),
    );
    if (tag != null && context.mounted) await onAddTag(tag);
  }
  Color _hex(String h) => Color(int.parse(h.substring(1), radix: 16) | 0xFF000000);

  Widget _section(BuildContext context, String title, Widget child) => Padding(
    padding: const EdgeInsets.only(bottom: 18),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: Theme.of(context).textTheme.titleSmall),
      const SizedBox(height: 8),
      child,
    ]),
  );

  Widget _labelChip(String text, int verdict) => Chip(
    avatar: verdict == 0
        ? null
        : Icon(verdict > 0 ? Icons.check_circle : Icons.cancel, size: 18),
    label: Text(text,
        style: TextStyle(
            decoration: verdict < 0 ? TextDecoration.lineThrough : null)),
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tags = ref.watch(refItemTagsProvider(item.id));
    final note = ref.watch(refNoteProvider(item.id));

    // for ai labels
    final query = ref.watch(searchQueryProvider);
    final verdicts = ref.watch(itemVerdictsProvider(item.id)).value ?? const <String, int>{};
    final async = item.blobHash == null
        ? null
        : ref.watch(itemTagsProvider((hash: item.blobHash!, q: query)));
    final data = async?.value;

    return Container(
      color: const Color.fromRGBO(19, 19, 20, 1),
      padding: const EdgeInsets.all(8),
      width: 400,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              spacing: 10,
              children: [
                IconButton(
                  onPressed: onClose,
                  mouseCursor: SystemMouseCursors.click,
                  icon: const Icon(Icons.close),
                ),
                const Padding(
                  padding: EdgeInsets.only(bottom: 4),
                  child: Text('Info', style: TextStyle(fontSize: 24)),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('Details'),
                  if (item.sourceUrl != null) ...[
                    _infoBox(
                      leadingIcon: Icons.link,
                      centerContent: SelectableText(
                        item.sourceUrl!,
                        style: const TextStyle(color: Colors.white70),
                      ),
                    ),
                  ],
                  if (item.bodyText != null) ...[
                    _infoBox(
                      leadingIcon: Icons.notes,
                      centerContent: SelectableText(item.bodyText!),
                    ),
                  ],
                  _infoBox(
                    leadingIcon: Icons.image_outlined,
                    centerContent: _infoColumn(context, [
                      item.itemType ?? item.kind,
                      if (item.mime != null) item.mime!,
                      if (item.width != null && item.height != null)
                        '${item.width} × ${item.height}',
                      'Added ${item.createdAt.toLocal().toString().split(' ').first}',
                      if (item.syncState == 'local_only') 'Not synced yet',
                    ]),
                  ),
                  if (async?.isLoading ?? false) const LinearProgressIndicator(),

                  if (data?.match != null)
                    _section(context, 'Why it matched', Builder(builder: (_) {
                      final m = data!.match!;
                      final key = m['label'] as String;
                      final v = verdicts[key] ?? 0;
                      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('"$key": similarity ${m['sim']}, rank ${m['rank']} of ${m['of']} '
                            '(before your corrections)'),
                        const SizedBox(height: 8),
                        Wrap(spacing: 8, children: [
                          FilledButton.tonalIcon(
                            onPressed: () => applyVerdict(context, ref, item, key, v < 0 ? 0 : -1),
                            icon: Icon(v < 0 ? Icons.cancel : Icons.thumb_down_outlined),
                            label: Text('Not "$key"'),
                          ),
                          FilledButton.tonalIcon(
                            onPressed: () => applyVerdict(context, ref, item, key, v > 0 ? 0 : 1),
                            icon: Icon(v > 0 ? Icons.check_circle : Icons.thumb_up_outlined),
                            label: Text('Yes, "$key"'),
                          ),
                        ]),
                      ]);
                    })),

                  _section(
                    context,
                    'AI labels',
                    data == null
                      ? Text(item.blobHash == null
                        ? 'Only images get AI labels.'
                        : 'Unavailable (server offline, or image not indexed yet).')
                      : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Wrap(spacing: 6, runSpacing: 6, children: [
                          for (final l in data.labels)
                            PopupMenuButton<int>(
                              tooltip: 'Correct "${l.label}"',
                              onSelected: (v) => applyVerdict(context, ref, item, l.key, v),
                              itemBuilder: (_) => const [
                                PopupMenuItem(value: 1, child: Text('Yes, this applies')),
                                PopupMenuItem(value: -1, child: Text('No, this does not apply')),
                                PopupMenuItem(value: 0, child: Text('Clear my correction')),
                              ],
                              child: _labelChip(
                                  '${l.label} ${(l.p * 100).round()}%', verdicts[l.key] ?? 0),
                            ),
                          ]),
                          const SizedBox(height: 6),
                          Text('Percentages are relative within a fixed vocabulary, so the top '
                              'labels can be the least wrong rather than correct.',
                              style: Theme.of(context).textTheme.bodySmall),
                        ]
                      ),
                  ),

                  if (data != null && data.palette.isNotEmpty)
                    _section(
                      context,
                      'Colours',
                      Row(children: [
                        for (final c in data.palette)
                          Expanded(
                            flex: (c.frac * 100).round().clamp(1, 100).toInt(),
                            child: Tooltip(
                              message: '${c.hex}  ${(c.frac * 100).round()}%',
                              child: Container(height: 24, color: _hex(c.hex)),
                            ),
                          ),
                      ]),
                    ),

                  if (data != null)
                    _section(
                      context,
                      'Composition (rough, automatic)',
                      Column(children: [
                        for (final k in const ['thirds', 'center', 'symmetry', 'space'])
                          if (data.comp[k] != null)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 3),
                              child: Row(children: [
                                SizedBox(width: 76, child: Text(k)),
                                Expanded(child: LinearProgressIndicator(value: data.comp[k]!.clamp(0.0, 1.0), backgroundColor: Colors.white12)),
                              ]),
                            ),
                      ]),
                    ),

                  const SizedBox(height: 12),
                  const Text('Tags'),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      ...tags.when(
                        data: (items) => items
                            .map(
                              (tag) => Chip(
                                label: Text(tag.name),
                                onDeleted: () => onRemoveTag(tag.id),
                              ),
                            )
                            .toList(),
                        loading: () => [const CircularProgressIndicator()],
                        error: (error, _) => [
                          Text(
                            'Could not load tags: $error',
                            style: const TextStyle(color: Colors.white54),
                          ),
                        ],
                      ),
                      Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () => _promptAddTag(context),
                          borderRadius: BorderRadius.circular(10),
                          child: const Padding(
                            padding: EdgeInsets.all(8),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 10,
                              children: [
                                Icon(Icons.sell_outlined, size: 20),
                                Text('Add tag', style: TextStyle(fontSize: 16)),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Text('Notes'),
                  if (note.hasError) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Could not load note: ${note.error}',
                      style: const TextStyle(color: Colors.white54),
                    ),
                  ],
                  const SizedBox(height: 8),
                  TextField(
                    controller: noteController,
                    minLines: 5,
                    maxLines: 14,
                    onChanged: onNoteChanged,
                    decoration: _referenceInputDecoration(
                      'Why you saved this, what to study…',
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AddTagField extends StatefulWidget {
  const _AddTagField({required this.onAdd});
  final void Function(String) onAdd;
  @override
  State<_AddTagField> createState() => _AddTagFieldState();
}

class _AddTagFieldState extends State<_AddTagField> {
  final _ctl = TextEditingController();
  @override
  void dispose() { _ctl.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) => TextField(
        controller: _ctl,
        decoration: const InputDecoration(hintText: 'Add a tag', isDense: true),
        onSubmitted: (v) {
          if (v.trim().isNotEmpty) widget.onAdd(v);
          _ctl.clear();
        },
      );
}