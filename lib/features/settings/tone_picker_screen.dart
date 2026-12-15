import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../services/platform/native_bridge.dart';
import '../../widgets/common.dart';

/// Result of [TonePickerScreen]: [uri] null = default, 'silent', or a tone uri.
class ToneChoice {
  const ToneChoice(this.uri, this.title);
  final String? uri;
  final String title;
}

/// Lists every tone saved on the phone (notification tones, ringtones,
/// alarms) so the user can pick any of them, or their own audio file.
class TonePickerScreen extends StatefulWidget {
  const TonePickerScreen({
    super.key,
    required this.type,
    required this.title,
    this.currentUri,
    this.defaultLabel = 'Default',
  });

  /// [ToneType] — decides which list opens first and how previews play.
  final String type;
  final String title;
  final String? currentUri;
  final String defaultLabel;

  @override
  State<TonePickerScreen> createState() => _TonePickerScreenState();
}

class _TonePickerScreenState extends State<TonePickerScreen> {
  static const _kinds = ['notification', 'ringtone', 'alarm'];
  final Map<String, List<PhoneTone>> _lists = {};
  bool _loading = true;
  String? _selected; // null = default
  String _selectedTitle = 'Default';
  PhoneTone? _imported;

  bool get _isRing => widget.type == ToneType.call || widget.type == ToneType.outgoing;

  @override
  void initState() {
    super.initState();
    _selected = widget.currentUri;
    _selectedTitle = widget.currentUri == null ? widget.defaultLabel : 'Current';
    _load();
  }

  @override
  void dispose() {
    NativeBridge.stopPreview();
    super.dispose();
  }

  Future<void> _load() async {
    final version = await NativeBridge.nativeVersion();
    for (final k in _kinds) {
      _lists[k] = await NativeBridge.listTones(k);
    }
    if (widget.currentUri != null && widget.currentUri != 'silent') {
      _selectedTitle = await NativeBridge.toneTitleFor(widget.currentUri);
    } else if (widget.currentUri == 'silent') {
      _selectedTitle = 'Silent';
    }
    if (!mounted) return;
    setState(() => _loading = false);
    if (version == null && mounted) {
      showSnack(context, 'Android part is missing — run "dart run tool/setup_android.dart" and rebuild', error: true);
    }
  }

  void _pick(String? uri, String title) {
    setState(() {
      _selected = uri;
      _selectedTitle = title;
    });
    if (uri != 'silent') NativeBridge.previewTone(uri, type: widget.type);
  }

  Future<void> _fromFile() async {
    final r = await FilePicker.platform.pickFiles(type: FileType.audio);
    final path = r?.files.single.path;
    if (path == null) return;
    final t = await NativeBridge.importTone(widget.type, path);
    if (!mounted) return;
    if (t == null) {
      showSnack(context, 'Couldn\'t use this file (needs Android 10+ and a normal audio file)', error: true);
      return;
    }
    setState(() => _imported = t);
    _pick(t.uri, t.title);
  }

  Widget _tile(String? uri, String title, {IconData? icon, String? subtitle}) {
    final sel = _selected == uri;
    return ListTile(
      leading: Icon(sel ? Icons.radio_button_checked : Icons.radio_button_off,
          color: sel ? Theme.of(context).colorScheme.primary : null),
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle),
      trailing: icon == null ? null : Icon(icon),
      onTap: () => _pick(uri, title),
    );
  }

  @override
  Widget build(BuildContext context) {
    final order = _isRing ? ['ringtone', 'notification', 'alarm'] : ['notification', 'ringtone', 'alarm'];
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.title),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, ToneChoice(_selected, _selectedTitle)),
              child: const Text('Save'),
            ),
          ],
          bottom: TabBar(tabs: [
            for (final k in order)
              Tab(text: switch (k) { 'ringtone' => 'Ringtones', 'alarm' => 'Alarms', _ => 'Notification' }),
          ]),
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : Column(children: [
                _tile(null, widget.defaultLabel, icon: Icons.phone_android),
                _tile('silent', 'Silent', icon: Icons.volume_off_outlined),
                if (_imported != null) _tile(_imported!.uri, _imported!.title, subtitle: 'Your file'),
                ListTile(
                  leading: const Icon(Icons.audio_file_outlined),
                  title: const Text('Use my own audio file'),
                  subtitle: const Text('MP3 / M4A / OGG from your phone'),
                  onTap: _fromFile,
                ),
                const Divider(height: 1),
                Expanded(
                  child: TabBarView(children: [
                    for (final k in order)
                      (_lists[k] ?? const []).isEmpty
                          ? const Center(child: Text('No tones found'))
                          : ListView(children: [for (final t in _lists[k]!) _tile(t.uri, t.title)]),
                  ]),
                ),
              ]),
      ),
    );
  }
}
