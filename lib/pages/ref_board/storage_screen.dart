import 'dart:math' as math;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photo_sync/models/app_settings_models.dart';
import 'package:photo_sync/pages/ref_board/boards/board_screen.dart';
import 'package:photo_sync/services/storage_service.dart';

class StorageScreen extends ConsumerStatefulWidget {
  const StorageScreen({super.key});

  @override
  ConsumerState<StorageScreen> createState() => _StorageScreenState();
}

class _StorageScreenState extends ConsumerState<StorageScreen> {
  static const _caps = [1.0, 2.0, 4.0, 8.0];
  static const _budgets = [0, 100, 250, 500, 1000, 2000];

  StoragePolicy? _draft;
  bool _busy = false;

  String _dims(double mp) {
    final w = math.sqrt(mp * 1e6 * 4 / 3).round(); // a 4:3 photo at this many megapixels
    return '$w×${(w * 3 / 4).round()}';
  }

  String _budgetLabel(int mb) =>
      mb == 0 ? 'No limit' : (mb >= 1000 ? '${mb / 1000} GB' : '$mb MB');

  void _say(String s) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));

  Future<void> _free(StorageService storage) async {
    setState(() => _busy = true);
    try {
      final r = await storage.freeSpace();
      _say(r.files == 0
          ? 'Nothing to remove'
          : 'Removed ${r.files} full-size files, freed ${fmtBytes(r.bytes)}');
    } catch (e) {
      _say("Couldn't confirm the server has these files, so nothing was deleted ($e)");
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final storage = ref.watch(storageServiceProvider).value;
    final saved = ref.watch(storagePolicyProvider).value ?? StoragePolicy.parse(null);
    final boards = ref.watch(boardsProvider).value ?? const <RefBoard>[];
    final pinned = ref.watch(pinnedBoardsProvider).value ?? const <String>{};
    if (storage == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Storage')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    final d = _draft ?? saved;
    final changed = !d.sameAs(saved);
    final text = Theme.of(context).textTheme;
    final sized = d.mode != StorageMode.full;

    return Scaffold(
      appBar: AppBar(title: const Text('Storage')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        _UsageCard(storage: storage),
        ListenableBuilder(
          listenable: storage.progress,
          builder: (_, _) {
            final pr = storage.progress.value;
            if (pr == null) return const SizedBox.shrink();
            return Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                LinearProgressIndicator(value: pr.total == 0 ? null : pr.done / pr.total),
                const SizedBox(height: 4),
                Text('Downloading ${pr.done} of ${pr.total}'),
              ]),
            );
          },
        ),
        const SizedBox(height: 20),
        Text('Quality on this device', style: text.titleMedium),
        const SizedBox(height: 8),
        SegmentedButton<StorageMode>(
          segments: const [
            ButtonSegment(value: StorageMode.capped, label: Text('Size cap')),
            ButtonSegment(value: StorageMode.full, label: Text('Originals')),
            ButtonSegment(value: StorageMode.thumbsOnly, label: Text('Thumbnails')),
          ],
          selected: {d.mode},
          onSelectionChanged: (s) => setState(() => _draft = d.copyWith(mode: s.first)),
        ),
        const SizedBox(height: 8),
        Text(switch (d.mode) {
          StorageMode.capped =>
            'Every image is downloaded once at up to the size below. Images that are already '
                'smaller are left untouched.',
          StorageMode.full => 'Every original is downloaded. Uses the most space.',
          StorageMode.thumbsOnly =>
            'Only thumbnails are kept. An image is downloaded at the size below the first '
                'time you open it.',
        }, style: text.bodySmall),
        if (sized) ...[
          const SizedBox(height: 16),
          Text('Largest size', style: text.titleSmall),
          Wrap(spacing: 8, children: [
            for (final mp in _caps)
              ChoiceChip(
                label: Text('${mp.round()} MP  ·  ${_dims(mp)}'),
                selected: d.maxMp == mp,
                onSelected: (_) => setState(() => _draft = d.copyWith(maxMp: mp)),
              ),
          ]),
          const SizedBox(height: 12),
          Text('JPEG quality: ${d.quality}', style: text.titleSmall),
          Slider(
            min: 60,
            max: 95,
            divisions: 35,
            value: d.quality.toDouble(),
            onChanged: (v) => setState(() => _draft = d.copyWith(quality: v.round())),
          ),
        ],
        if (d.mode == StorageMode.capped) ...[
          const SizedBox(height: 8),
          Text('Storage budget', style: text.titleSmall),
          Text('Stops downloading new copies at this size. Pinned boards ignore it.',
              style: text.bodySmall),
          Wrap(spacing: 8, children: [
            for (final b in _budgets)
              ChoiceChip(
                label: Text(_budgetLabel(b)),
                selected: d.budgetMb == b,
                onSelected: (_) => setState(() => _draft = d.copyWith(budgetMb: b)),
              ),
          ]),
        ],
        if (changed) ...[
          const SizedBox(height: 12),
          FilledButton(
            onPressed: () async {
              await storage.setPolicy(d);
              if (mounted) setState(() => _draft = null);
            },
            child: const Text('Apply'),
          ),
          Text('Changing the size or quality re-downloads the device copies.',
              style: text.bodySmall),
        ],
        const Divider(height: 32),
        Text('Keep in full quality', style: text.titleMedium),
        Text('Pinned boards download at full size and stay on this device. Switch one off '
            'to give the space back.', style: text.bodySmall),
        if (boards.isEmpty) const Padding(padding: EdgeInsets.all(8), child: Text('No boards yet')),
        for (final b in boards)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            secondary: Icon(pinned.contains(b.id) ? Icons.offline_pin : Icons.dashboard_outlined),
            title: Text(b.title),
            value: pinned.contains(b.id),
            onChanged: (v) => storage.setBoardPinned(b.id, v),
          ),
        const Divider(height: 32),
        Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton.tonalIcon(
            onPressed: (_busy || d.mode == StorageMode.full) ? null : () => _free(storage),
            icon: const Icon(Icons.cleaning_services_outlined),
            label: const Text('Free up space'),
          ),
          if (d.mode == StorageMode.thumbsOnly)
            OutlinedButton(
              onPressed: _busy ? null : () => storage.clearDeviceCopies(),
              child: const Text('Remove device copies too'),
            ),
        ]),
        const SizedBox(height: 4),
        Text('Removes full-size files only after the server confirms it has them.',
            style: text.bodySmall),
      ]),
    );
  }
}

class _UsageCard extends StatefulWidget {
  const _UsageCard({required this.storage});
  final StorageService storage;

  @override
  State<_UsageCard> createState() => _UsageCardState();
}

class _UsageCardState extends State<_UsageCard> {
  late Future<StorageUsage> _f = widget.storage.usage();

  void _reload() {
    if (!mounted) return;
    setState(() {
      _f = widget.storage.usage();
    });
  }

  @override
  void initState() {
    super.initState();
    widget.storage.usageTick.addListener(_reload);
  }

  @override
  void dispose() {
    widget.storage.usageTick.removeListener(_reload);
    super.dispose();
  }

  Widget _row(String label, int bytes, {bool bold = false}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(children: [
      Expanded(child: Text(label)),
      Text(fmtBytes(bytes),
          style: TextStyle(fontWeight: bold ? FontWeight.w700 : null)),
    ]),
  );

  @override
  Widget build(BuildContext context) => FutureBuilder<StorageUsage>(
    future: _f,
    builder: (context, snap) {
      final u = snap.data;
      if (u == null) return const LinearProgressIndicator();
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(children: [
            _row('Thumbnails (always kept)', u.thumbs),
            _row('Device copies (${u.copyCount})', u.copies),
            _row('Full-size originals (${u.originalCount})', u.originals),
            if (u.pinned > 0) _row('   of which pinned', u.pinned),
            const Divider(),
            _row('Total', u.total, bold: true),
          ]),
        ),
      );
    },
  );
}