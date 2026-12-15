import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/phone.dart';
import '../../core/theme.dart';
import '../../data/models/models.dart';
import '../../services/firebase/auth_service.dart';
import '../../state/providers.dart';
import '../../widgets/common.dart';

/// My profile: photo, name, about, number (like WhatsApp › Profile).
class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  Future<void> _pickPhoto(BuildContext context, WidgetRef ref, {required bool hasPhoto}) async {
    final s = ref.read(currentSessionProvider);
    if (s == null) return;
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Wrap(children: [
          ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Camera'),
              onTap: () => Navigator.pop(ctx, 'camera')),
          ListTile(
              leading: const Icon(Icons.photo_outlined),
              title: const Text('Gallery'),
              onTap: () => Navigator.pop(ctx, 'gallery')),
          if (hasPhoto)
            ListTile(
              leading: const Icon(Icons.delete_outline, color: RaabtaColors.danger),
              title: const Text('Remove photo'),
              onTap: () => Navigator.pop(ctx, 'remove'),
            ),
        ]),
      ),
    );
    if (choice == null) return;
    try {
      if (choice == 'remove') {
        await s.avatars.removeMyPhoto();
        return;
      }
      final x = await ImagePicker().pickImage(
        source: choice == 'camera' ? ImageSource.camera : ImageSource.gallery,
        maxWidth: 480,
        maxHeight: 480,
        imageQuality: 72,
      );
      if (x == null) return;
      await s.avatars.setMyPhoto(x.path);
      if (context.mounted) showSnack(context, 'Profile photo updated');
    } catch (e) {
      if (context.mounted) showSnack(context, 'Couldn\'t set photo: $e', error: true);
    }
  }

  Future<void> _editText(BuildContext context,
      {required String title, required String initial, required int max, required Future<void> Function(String) save}) async {
    final ctl = TextEditingController(text: initial);
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(controller: ctl, maxLength: max, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('Save')),
        ],
      ),
    );
    if (value == null || value.trim().isEmpty) return;
    try {
      await save(value);
    } catch (_) {
      if (context.mounted) showSnack(context, 'Couldn\'t save (check internet)', error: true);
    }
  }

  Future<void> _changeNumber(BuildContext context, WidgetRef ref, String? current) async {
    final ctl = TextEditingController(text: current == null ? '' : PhoneNumbers.pretty(current));
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Change number'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(
            controller: ctl,
            autofocus: true,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(hintText: '0300 1234567', prefixIcon: Icon(Icons.phone_outlined)),
          ),
          const SizedBox(height: 12),
          const Text(
            'After this you log in with the NEW number (same password). '
            'The old number will stop working. Friends will see your new number.',
            style: TextStyle(fontSize: 12.5, height: 1.4),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('Change')),
        ],
      ),
    );
    if (value == null || value.trim().isEmpty) return;
    final e164 = PhoneNumbers.normalize(value);
    if (e164 == null) {
      if (context.mounted) showSnack(context, 'Enter a valid phone number, e.g. 0300 1234567', error: true);
      return;
    }
    if (e164 == current) return;
    try {
      await ref.read(authServiceProvider).changePhone(e164);
      if (context.mounted) showSnack(context, 'Number changed to ${PhoneNumbers.pretty(e164)}');
    } on AuthException catch (e) {
      if (context.mounted) showSnack(context, e.message, error: true);
    } catch (e) {
      if (context.mounted) showSnack(context, 'Couldn\'t change number: $e', error: true);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(currentSessionProvider);
    final me = (ref.watch(usersProvider).valueOrNull ?? const <UserProfile>[]).where((u) => u.id == s?.uid).firstOrNull;
    final muted = Theme.of(context).brightness == Brightness.dark ? RaabtaColors.darkMuted : RaabtaColors.muted;
    return Scaffold(
      appBar: AppBar(title: const Text('Profile')),
      body: me == null || s == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.symmetric(vertical: 24),
              children: [
                Center(
                  child: Stack(children: [
                    Avatar(name: me.name, size: 140, photoPath: me.photoPath),
                    Positioned(
                      right: 4,
                      bottom: 4,
                      child: IconButton.filled(
                        tooltip: 'Change photo',
                        onPressed: () => _pickPhoto(context, ref, hasPhoto: me.photoPath != null),
                        icon: const Icon(Icons.photo_camera),
                      ),
                    ),
                  ]),
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 32),
                  child: Text(
                    'Your photo goes directly (P2P) to your friends\' phones, never to a server.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12, color: muted),
                  ),
                ),
                const SizedBox(height: 16),
                ListTile(
                  leading: const Icon(Icons.person_outline),
                  title: Text('Name', style: TextStyle(fontSize: 13, color: muted)),
                  subtitle: Text(me.name, style: const TextStyle(fontSize: 16)),
                  trailing: const Icon(Icons.edit_outlined),
                  onTap: () => _editText(context,
                      title: 'Name', initial: me.name, max: 40, save: s.directory.updateMyName),
                ),
                ListTile(
                  leading: const Icon(Icons.info_outline),
                  title: Text('About', style: TextStyle(fontSize: 13, color: muted)),
                  subtitle: Text(me.about?.isNotEmpty == true ? me.about! : 'Hey there! I am using RAABTA.',
                      style: const TextStyle(fontSize: 16)),
                  trailing: const Icon(Icons.edit_outlined),
                  onTap: () => _editText(context,
                      title: 'About', initial: me.about ?? '', max: 139, save: s.directory.updateMyAbout),
                ),
                ListTile(
                  leading: const Icon(Icons.phone_outlined),
                  title: Text('Phone', style: TextStyle(fontSize: 13, color: muted)),
                  subtitle: Text(me.phone == null ? '—' : PhoneNumbers.pretty(me.phone!),
                      style: const TextStyle(fontSize: 16)),
                  trailing: const Icon(Icons.edit_outlined),
                  onTap: () => _changeNumber(context, ref, me.phone),
                ),
              ],
            ),
    );
  }
}
