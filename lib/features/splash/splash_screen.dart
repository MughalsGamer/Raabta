import 'package:flutter/material.dart';

import '../../core/brand.dart';
import '../../core/theme.dart';

/// In-app splash shown while Firebase/session start. Matches the native
/// Android splash (same background + R icon) so the hand-off is seamless,
/// then reveals the wordmark and tagline.
class SplashScreen extends StatelessWidget {
  const SplashScreen({super.key, this.status});
  final String? status;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final sub = dark ? const Color(0xFFD6EBDC) : RaabtaColors.muted;
    return Scaffold(
      body: Container(
        decoration: brandBackground(context),
        child: SafeArea(
          child: Column(
            children: [
              const Spacer(flex: 3),
              TweenAnimationBuilder<double>(
                tween: Tween(begin: 0.82, end: 1),
                duration: const Duration(milliseconds: 900),
                curve: Curves.easeOutBack,
                builder: (_, v, child) => Transform.scale(scale: v, child: child),
                child: const RaabtaMark(height: 130),
              ),
              const SizedBox(height: 28),
              TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: 1),
                duration: const Duration(milliseconds: 700),
                curve: Curves.easeOut,
                builder: (_, v, child) => Opacity(
                  opacity: v,
                  child: Transform.translate(offset: Offset(0, (1 - v) * 14), child: child),
                ),
                child: Column(children: [
                  const RaabtaWordmark(size: 44),
                  const SizedBox(height: 10),
                  Text(
                    'Hr Dil ka raabta',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w500,
                      color: dark ? RaabtaColors.peach : RaabtaColors.navyText.withValues(alpha: 0.85),
                    ),
                  ),
                ]),
              ),
              const Spacer(flex: 3),
              SizedBox(
                width: 140,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    minHeight: 3,
                    color: RaabtaColors.marigold,
                    backgroundColor: dark ? Colors.white12 : const Color(0xFFDCF3D0),
                  ),
                ),
              ),
              if (status != null) ...[
                const SizedBox(height: 12),
                Text(status!, style: TextStyle(color: sub, fontSize: 13)),
              ],
              const SizedBox(height: 28),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.lock_outline, size: 14, color: sub),
                  const SizedBox(width: 6),
                  Text('End-to-end encrypted · Media only on your phone', style: TextStyle(color: sub, fontSize: 12.5)),
                ],
              ),
              const SizedBox(height: 28),
            ],
          ),
        ),
      ),
    );
  }
}
