import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photo_sync/Widgets/snack_bars.dart';
import 'package:photo_sync/models/settings/app_settings.dart';
import 'package:photo_sync/models/settings/settings.dart';
import 'package:photo_sync/pages/ref_board/storage_screen.dart';
import 'package:photo_sync/provider/settings_provider.dart';

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  static const _accent = Color(0xFFA9C9FF);
  static const _maxFieldWidth = 520.0;

  final _controllers = <String, TextEditingController>{};
  final _searchController = TextEditingController();

  /// Keys of secret fields currently showing their text.
  final _revealed = <String>{};

  /// Last saved text per key, used to detect unsaved changes and to reset.
  final _saved = <String, String>{};

  String _search = '';

  @override
  void initState() {
    super.initState();
    for (final s in AppSettings.all) {
      final controller = TextEditingController(text: s.defaultText);
      controller.addListener(() => setState(() {}));
      _controllers[s.key] = controller;
      _saved[s.key] = s.defaultText;
    }
    _load();
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    _searchController.dispose();
    super.dispose();
  }

  bool get _dirty => AppSettings.all.any(
        (s) => _controllers[s.key]!.text != _saved[s.key],
      );

  void _load() {
    final values = ref.read(settingsProvider);
    for (final s in AppSettings.all) {
      final text = values[s.key] ?? s.defaultText;
      _saved[s.key] = text;
      _controllers[s.key]!.text = text;
    }
  }
  
  Future<void> _save() async {
    try {
      // Saved one at a time; only changed settings are written.
      for (final s in AppSettings.all) {
        final raw = _controllers[s.key]!.text;
        final text = s is StringSetting ? raw.trim() : raw;
        if (text == _saved[s.key]) continue;

        await ref.read(settingsProvider.notifier).setRaw(s, text);
        _saved[s.key] = text;
        _controllers[s.key]!.text = text;
      }
      showSuccessSnackbar('Settings saved');
    } catch (e) {
      showErrorSnackbar('Could not save settings: $e');
    }
    if (mounted) setState(() {});
  }

  void _reset() {
    for (final s in AppSettings.all) {
      _controllers[s.key]!.text = _saved[s.key]!;
    }
  }

  @override
  Widget build(BuildContext context) {
    final isNarrow = MediaQuery.of(context).size.width < 600;
    final hPad = isNarrow ? 16.0 : 24.0;

    final query = _search.trim().toLowerCase();
    final visible = AppSettings.all.where((s) {
      if (query.isEmpty) return true;
      return s.title.toLowerCase().contains(query) ||
          s.description.toLowerCase().contains(query) ||
          s.category.toLowerCase().contains(query) ||
          (s.subcategory?.toLowerCase().contains(query) ?? false);
    }).toList();

    final sections = <String, Map<String, List<Setting<dynamic>>>>{};
    for (final s in visible) {
      sections
          .putIfAbsent(s.category, () => {})
          .putIfAbsent(s.subcategory ?? '', () => [])
          .add(s);
    }

    return Expanded(
      child: Align(
        alignment: Alignment.topCenter,
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(hPad, 24, hPad, 24),
                children: [
                  const Text(
                    'Settings',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 22,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 16),
                  _searchField(),
                  const SizedBox(height: 8),
                  for (final section in sections.entries) ...[
                    _sectionHeading(section.key),
                    for (final group in section.value.entries) ...[
                      if (group.key.isNotEmpty) _subsectionHeading(group.key),
                      for (final s in group.value) ...[
                        _settingInput(s),
                        const SizedBox(height: 24),
                      ],
                    ],
                  ],
                  if (sections.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 24),
                      child: Text(
                        'No matching settings.',
                        style: TextStyle(color: Colors.white54),
                      ),
                    ),
                  FilledButton(
                    onPressed: ()=> Navigator.push(
                      context,
                      MaterialPageRoute(builder: (context) => StorageScreen())
                    ), 
                    child: Text('storage screen temp')
                  )
                ],
              ),
            ),
            _actionBar(hPad),
          ],
        ),
      ),
    );
  }

  Widget _searchField() {
    return TextField(
      controller: _searchController,
      onChanged: (value) => setState(() => _search = value),
      style: const TextStyle(color: Color(0xFFDDDDDD), fontSize: 14),
      decoration: InputDecoration(
        hintText: 'Search settings',
        hintStyle: const TextStyle(color: Colors.white38, fontSize: 14),
        prefixIcon: const Icon(Icons.search, color: Colors.white54, size: 18),
        suffixIcon: _search.isEmpty
            ? null
            : IconButton(
                icon: const Icon(Icons.close, color: Colors.white54, size: 18),
                onPressed: () {
                  _searchController.clear();
                  setState(() => _search = '');
                },
              ),
        filled: true,
        fillColor: const Color(0xFF171717),
        isDense: true,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: _accent, width: 1),
        ),
      ),
    );
  }

  Widget _sectionHeading(String title) {
    return Padding(
      padding: const EdgeInsets.only(top: 24, bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: _accent,
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          const Divider(height: 1, color: Color(0xFF292929)),
        ],
      ),
    );
  }

  Widget _subsectionHeading(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Text(
        title,
        style: const TextStyle(
          color: Colors.white70,
          fontSize: 13,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.3,
        ),
      ),
    );
  }

  Widget _actionBar(double hPad) {
    final dirty = _dirty;
    return Container(
      padding: EdgeInsets.symmetric(horizontal: hPad, vertical: 12),
      child: Row(
        children: [
          if (dirty)
            const Text(
              'Unsaved changes',
              style: TextStyle(color: Colors.white54, fontSize: 12),
            ),
          const Spacer(),
          TextButton(
            onPressed: dirty ? _reset : null,
            child: const Text('Reset'),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: dirty ? _save : null,
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  Widget _settingInput(Setting<dynamic> setting) {
    return switch (setting) {
      final StringSetting s => _textInput(s),
      final PercentSetting s => _percentageInput(s),
    };
  }

  Widget _percentageInput(PercentSetting s) {
    final controller = _controllers[s.key]!;
    final value = (int.tryParse(controller.text) ?? s.defaultValue)
        .clamp(s.min, s.max)
        .toDouble();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _maxFieldWidth),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  s.title,
                  style: const TextStyle(
                    color: Color(0xFFE5E5E5),
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              Text(
                '${value.round()}%',
                style: const TextStyle(
                  color: _accent,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _maxFieldWidth),
          child: Slider(
            value: value,
            min: s.min.toDouble(),
            max: s.max.toDouble(),
            divisions: s.max - s.min,
            label: '${value.round()}%',
            activeColor: _accent,
            inactiveColor: const Color(0xFF292929),
            onChanged: (v) => controller.text = v.round().toString(),
          ),
        ),
        Text(
          s.description,
          style: const TextStyle(color: Color(0xFF858585), fontSize: 12),
        ),
      ],
    );
  }

  Widget _textInput(StringSetting s) {
    final controller = _controllers[s.key]!;
    final obscure = s.secret && !_revealed.contains(s.key);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          s.title,
          style: const TextStyle(
            color: Color(0xFFE5E5E5),
            fontSize: 14,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 8),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _maxFieldWidth),
          child: TextField(
            controller: controller,
            obscureText: obscure,
            keyboardType: s.keyboardType,
            autocorrect: !s.secret,
            enableSuggestions: !s.secret,
            style: const TextStyle(color: Color(0xFFDDDDDD), fontSize: 14),
            decoration: InputDecoration(
              filled: true,
              fillColor: const Color(0xFF171717),
              isDense: true,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide.none,
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide.none,
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: const BorderSide(color: _accent, width: 1),
              ),
              suffixIcon: s.secret
                ? IconButton(
                    onPressed: () => setState(() {
                      if (!_revealed.remove(s.key)) _revealed.add(s.key);
                    }),
                    icon: Icon(
                      obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      color: Colors.white54,
                      size: 18,
                    ),
                  )
                : null,
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          s.description,
          style: const TextStyle(color: Color(0xFF858585), fontSize: 12),
        ),
      ],
    );
  }
}