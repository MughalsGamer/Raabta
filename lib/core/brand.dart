import 'package:flutter/material.dart';

import 'theme.dart';

/// Brand assets (assets/images/).
///  * mark      — the "R" icon logo (app icon, splash, small places)
///  * wordmark  — the long "RAABTA" logo (inside the app: splash, login, home)
class BrandAssets {
  BrandAssets._();

  static const mark = 'assets/images/raabta_mark.png';
  static const markDark = 'assets/images/raabta_mark_dark.png';
  static const wordmark = 'assets/images/raabta_wordmark.png';
  static const wordmarkDark = 'assets/images/raabta_wordmark_dark.png';

  static bool _dark(BuildContext c) => Theme.of(c).brightness == Brightness.dark;
  static String markFor(BuildContext c) => _dark(c) ? markDark : mark;
  static String wordmarkFor(BuildContext c) => _dark(c) ? wordmarkDark : wordmark;
}

/// The "R" icon logo. Falls back to a letter if the asset is missing.
class RaabtaMark extends StatelessWidget {
  const RaabtaMark({super.key, this.height = 40});
  final double height;

  @override
  Widget build(BuildContext context) {
    return Image.asset(
      BrandAssets.markFor(context),
      height: height,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.medium,
      errorBuilder: (_, __, ___) => Text('R',
          style: TextStyle(fontSize: height * 0.8, fontWeight: FontWeight.w800, color: RaabtaColors.teal)),
    );
  }
}

/// The long "RAABTA" logo. [size] is roughly the cap height in the old text
/// wordmark, so existing call sites keep their proportions.
class RaabtaWordmark extends StatelessWidget {
  const RaabtaWordmark({super.key, this.size = 22, this.showMark = false});
  final double size;

  /// Also show the R icon in front (kept for older call sites).
  final bool showMark;

  @override
  Widget build(BuildContext context) {
    final logo = Image.asset(
      BrandAssets.wordmarkFor(context),
      height: size * 1.15,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.medium,
      errorBuilder: (_, __, ___) => Text('RAABTA',
          style: TextStyle(fontSize: size, fontWeight: FontWeight.w800, color: RaabtaColors.teal, letterSpacing: 1)),
    );
    if (!showMark) return logo;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      RaabtaMark(height: size * 1.3),
      SizedBox(width: size * 0.4),
      logo,
    ]);
  }
}

/// Soft brand background (white→mint in light, deep green in dark).
BoxDecoration brandBackground(BuildContext context) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  return BoxDecoration(
    gradient: LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: dark
          ? const [Color(0xFF0F1A14), Color(0xFF12221A), Color(0xFF0C150F)]
          : const [Color(0xFFFFFFFF), Color(0xFFF4FAF5), Color(0xFFE8F4EB)],
    ),
  );
}
