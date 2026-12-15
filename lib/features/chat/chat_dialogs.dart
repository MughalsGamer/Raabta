import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/format.dart';
import '../../core/ids.dart';
import '../../data/models/models.dart';
import '../../state/session.dart';

/// Quick reactions (WhatsApp's six + a few more).
const quickReactions = ['👍', '❤️', '😂', '😮', '😢', '🙏', '🔥', '👏', '🎉', '😍', '🤲', '💯'];

Future<String?> pickReaction(BuildContext context, {String? current}) {
  return showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            alignment: WrapAlignment.center,
            children: [
              for (final e in quickReactions)
                InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: () => Navigator.pop(ctx, e),
                  child: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: e == current ? Theme.of(ctx).colorScheme.primary.withValues(alpha: 0.18) : null,
                    ),
                    child: Text(e, style: const TextStyle(fontSize: 30)),
                  ),
                ),
            ],
          ),
          if (current != null) ...[
            const SizedBox(height: 8),
            TextButton(onPressed: () => Navigator.pop(ctx, current), child: const Text('Remove my reaction')),
          ],
        ]),
      ),
    ),
  );
}

/// Returns 0 (unmute), -1 (always) or an epoch-ms "until".
Future<int?> pickMute(BuildContext context, Chat chat) async {
  if (chat.isMuted) return 0;
  final choice = await showDialog<int>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: const Text('Mute notifications'),
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
          child: Text('Other members won\'t know you muted this chat. You\'ll still get messages.'),
        ),
        SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 8), child: const Text('8 hours')),
        SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 24 * 7), child: const Text('1 week')),
        SimpleDialogOption(onPressed: () => Navigator.pop(ctx, -1), child: const Text('Always')),
      ],
    ),
  );
  if (choice == null) return null;
  if (choice == -1) return -1;
  return nowMs() + choice * 3600 * 1000;
}

Future<int?> pickDisappearing(BuildContext context, int current) {
  const options = [0, 24 * 3600, 7 * 24 * 3600, 90 * 24 * 3600];
  return showDialog<int>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: const Text('Disappearing messages'),
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
          child: Text('New and old messages in this chat disappear from everyone\'s phone after the chosen time. '
              'Starred messages are kept.'),
        ),
        for (final o in options)
          ListTile(
            leading: Icon(o == current ? Icons.radio_button_checked : Icons.radio_button_off),
            title: Text(o == 0 ? 'Off' : formatTimer(o)),
            onTap: () => Navigator.pop(ctx, o),
          ),
      ],
    ),
  );
}

/// Wallpaper choices. '' = default, '#RRGGBB' = colour, a path = photo.
const chatThemeColors = [
  '#EAF3EC', '#DCEFE0', '#FFF4E0', '#FCE4EC', '#E3F2FD', '#EDE7F6',
  '#E0F2F1', '#F5F5F5', '#1B2A22', '#263238', '#2E1A1A', '#101418',
];

Future<String?> pickChatTheme(BuildContext context, String? current) {
  return showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Chat theme', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          const SizedBox(height: 12),
          Wrap(spacing: 10, runSpacing: 10, children: [
            for (final c in chatThemeColors)
              GestureDetector(
                onTap: () => Navigator.pop(ctx, c),
                child: Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    color: parseHex(c),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: c == current ? Theme.of(ctx).colorScheme.primary : Colors.black12,
                      width: c == current ? 3 : 1,
                    ),
                  ),
                ),
              ),
          ]),
          const SizedBox(height: 12),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.wallpaper),
            title: const Text('Choose a photo'),
            onTap: () async {
              final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 1600, imageQuality: 85);
              if (x == null) return;
              final dir = Directory(p.join((await getApplicationDocumentsDirectory()).path, 'media', 'wallpapers'));
              await dir.create(recursive: true);
              final dest = p.join(dir.path, 'wp_${newId()}${p.extension(x.path)}');
              await File(x.path).copy(dest);
              if (ctx.mounted) Navigator.pop(ctx, dest);
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.restart_alt),
            title: const Text('Default'),
            onTap: () => Navigator.pop(ctx, ''),
          ),
        ]),
      ),
    ),
  );
}

Color? parseHex(String? v) {
  if (v == null || !v.startsWith('#') || v.length != 7) return null;
  final n = int.tryParse(v.substring(1), radix: 16);
  return n == null ? null : Color(0xFF000000 | n);
}

/// Background decoration for a chat theme.
BoxDecoration chatBackground(String? theme, Color fallback) {
  final color = parseHex(theme);
  if (color != null) return BoxDecoration(color: color);
  if (theme != null && theme.isNotEmpty && File(theme).existsSync()) {
    return BoxDecoration(
      color: fallback,
      image: DecorationImage(image: FileImage(File(theme)), fit: BoxFit.cover, opacity: 0.85),
    );
  }
  return BoxDecoration(color: fallback);
}

/// Returns a list name, '' to remove from its list, or null (cancel).
Future<String?> pickList(BuildContext context, RaabtaSession s, Chat chat) async {
  final names = await s.chats.listNames();
  if (!context.mounted) return null;
  return showDialog<String>(
    context: context,
    builder: (ctx) {
      final controller = TextEditingController();
      return AlertDialog(
        title: const Text('Add to list'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (final n in names)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(n == chat.listName ? Icons.radio_button_checked : Icons.radio_button_off),
                title: Text(n),
                onTap: () => Navigator.pop(ctx, n),
              ),
            TextField(
              controller: controller,
              maxLength: 24,
              decoration: const InputDecoration(hintText: 'New list, e.g. Family, Work'),
              onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
            ),
          ]),
        ),
        actions: [
          if (chat.listName != null) TextButton(onPressed: () => Navigator.pop(ctx, ''), child: const Text('Remove from list')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(80, 40)),
            onPressed: () {
              final v = controller.text.trim();
              if (v.isNotEmpty) Navigator.pop(ctx, v);
            },
            child: const Text('Create'),
          ),
        ],
      );
    },
  );
}

/// true = video, false = voice, null = cancel.
Future<bool?> pickCallType(BuildContext context, {required String title}) {
  return showDialog<bool>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: Text(title),
      children: [
        SimpleDialogOption(
          onPressed: () => Navigator.pop(ctx, false),
          child: const ListTile(leading: Icon(Icons.call_outlined), title: Text('Voice call')),
        ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(ctx, true),
          child: const ListTile(leading: Icon(Icons.videocam_outlined), title: Text('Video call')),
        ),
      ],
    ),
  );
}

typedef SchedulePlan = ({String title, int at, bool video});

Future<SchedulePlan?> pickSchedule(BuildContext context) {
  return showModalBottomSheet<SchedulePlan>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
      child: const _ScheduleForm(),
    ),
  );
}

class _ScheduleForm extends StatefulWidget {
  const _ScheduleForm();

  @override
  State<_ScheduleForm> createState() => _ScheduleFormState();
}

class _ScheduleFormState extends State<_ScheduleForm> {
  final _title = TextEditingController();
  late DateTime _when = DateTime.now().add(const Duration(hours: 1));
  bool _video = false;

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Schedule call', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          const SizedBox(height: 12),
          TextField(
            controller: _title,
            maxLength: 60,
            decoration: const InputDecoration(labelText: 'Call name (optional)'),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.calendar_today_outlined),
            title: const Text('Date'),
            trailing: Text('${_when.day}/${_when.month}/${_when.year}'),
            onTap: () async {
              final now = DateTime.now();
              final d = await showDatePicker(
                context: context,
                firstDate: DateTime(now.year, now.month, now.day),
                lastDate: now.add(const Duration(days: 365)),
                initialDate: _when,
              );
              if (d != null) setState(() => _when = DateTime(d.year, d.month, d.day, _when.hour, _when.minute));
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.schedule),
            title: const Text('Time'),
            trailing: Text(formatClock(_when)),
            onTap: () async {
              final t = await showTimePicker(
                context: context,
                initialTime: TimeOfDay.fromDateTime(_when),
                builder: (c, child) => MediaQuery(
                  data: MediaQuery.of(c).copyWith(alwaysUse24HourFormat: false),
                  child: child!,
                ),
              );
              if (t != null) setState(() => _when = DateTime(_when.year, _when.month, _when.day, t.hour, t.minute));
            },
          ),
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, icon: Icon(Icons.call_outlined), label: Text('Voice')),
              ButtonSegment(value: true, icon: Icon(Icons.videocam_outlined), label: Text('Video')),
            ],
            selected: {_video},
            onSelectionChanged: (v) => setState(() => _video = v.first),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () {
              if (!_when.isAfter(DateTime.now())) {
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Pick a time in the future')));
                return;
              }
              Navigator.pop<SchedulePlan>(
                  context, (title: _title.text.trim(), at: _when.millisecondsSinceEpoch, video: _video));
            },
            child: const Text('Schedule'),
          ),
        ]),
      ),
    );
  }
}

typedef ReportPlan = ({String reason, bool includeMessages, bool block});

Future<ReportPlan?> pickReport(BuildContext context, {required bool canBlock}) {
  return showDialog<ReportPlan>(
    context: context,
    builder: (ctx) => _ReportDialog(canBlock: canBlock),
  );
}

class _ReportDialog extends StatefulWidget {
  const _ReportDialog({required this.canBlock});
  final bool canBlock;

  @override
  State<_ReportDialog> createState() => _ReportDialogState();
}

class _ReportDialogState extends State<_ReportDialog> {
  final _reason = TextEditingController();
  bool _include = true;
  bool _block = false;

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Report to admin'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: _reason,
            maxLength: 500,
            maxLines: 3,
            decoration: const InputDecoration(hintText: 'What happened?'),
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: _include,
            onChanged: (v) => setState(() => _include = v ?? false),
            title: const Text('Include the last 5 messages'),
          ),
          if (widget.canBlock)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _block,
              onChanged: (v) => setState(() => _block = v ?? false),
              title: const Text('Also block this contact'),
            ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        TextButton(
          onPressed: () {
            final r = _reason.text.trim();
            Navigator.pop<ReportPlan>(context, (reason: r.isEmpty ? 'No reason given' : r, includeMessages: _include, block: _block));
          },
          child: const Text('Report'),
        ),
      ],
    );
  }
}

Future<bool> confirm(BuildContext context, String title, String body, {required String action}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(action)),
      ],
    ),
  );
  return ok == true;
}

/// Returns keepStarred, or null if cancelled.
Future<bool?> confirmClear(BuildContext context) {
  return showDialog<bool>(
    context: context,
    builder: (ctx) {
      var keep = true;
      return StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: const Text('Clear this chat?'),
          content: CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: keep,
            onChanged: (v) => setState(() => keep = v ?? true),
            title: const Text('Keep starred messages'),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(ctx, keep), child: const Text('Clear chat')),
          ],
        ),
      );
    },
  );
}
