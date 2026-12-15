import 'dart:io';

import 'package:flutter/material.dart';

import '../core/format.dart';
import '../core/theme.dart';

const _avatarPalette = [
  (Color(0xFFF6D6CF), Color(0xFF7A2E1E)),
  (Color(0xFFD9E4F5), Color(0xFF1F3F73)),
  (Color(0xFFE7DDF3), Color(0xFF4B2A74)),
  (Color(0xFFF3E6C8), Color(0xFF8A3B22)),
  (Color(0xFFE6F4EA), Color(0xFF006838)),
  (Color(0xFFF2DDE6), Color(0xFF7A1F45)),
];

class Avatar extends StatelessWidget {
  const Avatar({
    super.key,
    required this.name,
    this.size = 48,
    this.online = false,
    this.group = false,
    this.photoPath,
  });

  final String name;
  final double size;
  final bool online;
  final bool group;

  /// Local file of the profile photo (received P2P), if any.
  final String? photoPath;

  @override
  Widget build(BuildContext context) {
    final pair = group
        ? (RaabtaColors.teal, Colors.white)
        : _avatarPalette[name.codeUnits.fold<int>(0, (a, b) => a + b) % _avatarPalette.length];
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(color: pair.$1, shape: BoxShape.circle),
            child: photoPath != null && File(photoPath!).existsSync()
                ? Image.file(
                    File(photoPath!),
                    width: size,
                    height: size,
                    fit: BoxFit.cover,
                    cacheWidth: (size * 3).round(),
                    errorBuilder: (_, __, ___) => _initials(pair.$2),
                  )
                : group
                    ? Icon(Icons.groups, color: pair.$2, size: size * 0.55)
                    : _initials(pair.$2),
          ),
          if (online)
            Positioned(
              right: 0,
              bottom: 0,
              child: Container(
                width: size * 0.26,
                height: size * 0.26,
                decoration: BoxDecoration(
                  color: RaabtaColors.online,
                  shape: BoxShape.circle,
                  border: Border.all(color: Theme.of(context).colorScheme.surface, width: 2),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

extension on Avatar {
  Widget _initials(Color color) => Text(
        initials(name),
        style: TextStyle(color: color, fontWeight: FontWeight.w600, fontSize: size * 0.32),
      );
}

/// Delivery indicator for outgoing messages.
class StatusTicks extends StatelessWidget {
  const StatusTicks({super.key, required this.status, this.size = 16, this.color});

  final String status;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final meta = color ?? context.chatColors.meta;
    return switch (status) {
      'pending' => Semantics(label: 'Pending', child: Icon(Icons.schedule, size: size - 2, color: meta)),
      'sent' => Semantics(label: 'Sent', child: Icon(Icons.done, size: size, color: meta)),
      'delivered' => Semantics(label: 'Delivered', child: Icon(Icons.done_all, size: size, color: meta)),
      'read' => Semantics(
          label: 'Read',
          child: Icon(Icons.done_all,
              size: size,
              color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF7DD89A) : RaabtaColors.readTick)),
      'failed' => Semantics(label: 'Failed', child: Icon(Icons.error_outline, size: size, color: RaabtaColors.danger)),
      _ => const SizedBox.shrink(),
    };
  }
}

class Wordmark extends StatelessWidget {
  const Wordmark({super.key, this.color = RaabtaColors.teal, this.size = 22});
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text('RAABTA',
            style: TextStyle(fontSize: size, fontWeight: FontWeight.w700, letterSpacing: size * 0.08, color: color)),
        const SizedBox(width: 8),
        Text('رابطہ',
            textDirection: TextDirection.rtl,
            style: TextStyle(fontSize: size * 0.75, color: RaabtaColors.marigold, fontWeight: FontWeight.w600)),
      ],
    );
  }
}

void showSnack(BuildContext context, String text, {bool error = false}) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(text),
      backgroundColor: error ? RaabtaColors.danger : null,
      behavior: SnackBarBehavior.floating,
    ));
}

/// App-wide snackbar that still shows after the current screen is replaced.
final rootMessengerKey = GlobalKey<ScaffoldMessengerState>();

void showGlobalSnack(String text, {bool error = false}) {
  rootMessengerKey.currentState
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(text),
      duration: Duration(seconds: error ? 10 : 4),
      backgroundColor: error ? RaabtaColors.danger : null,
      behavior: SnackBarBehavior.floating,
    ));
}
