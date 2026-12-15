import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

/// Brand palette taken from the RAABTA design canvas.
class RaabtaColors {
  RaabtaColors._();

  // Palette taken from the RAABTA logo (dark green + leaf green ribbon).
  static const teal = Color(0xFF006838); // primary (logo dark green)
  static const tealDark = Color(0xFF0B3D24); // deep green (call screen, headers)
  static const tealSoft = Color(0xFFE6F4EA);
  static const readTick = Color(0xFF1E88E5);
  static const marigold = Color(0xFF8CC63F); // leaf-green accent
  static const marigoldText = Color(0xFF4E7A12);
  static const peach = Color(0xFFB5DB7A);
  static const navyText = Color(0xFF0B4D2B); // "Raabta" wordmark colour
  static const ground = Color(0xFFF6F8F6);
  static const chatBg = Color(0xFFEEF3EE);
  static const outBubble = Color(0xFFDCF3D0);
  static const inBubble = Colors.white;
  static const ink = Color(0xFF17211B);
  static const muted = Color(0xFF5E6B63);
  static const danger = Color(0xFFB42318);
  static const online = Color(0xFF22A06B);
  static const warnBg = Color(0xFFFDF1EA);

  // Dark
  static const darkGround = Color(0xFF0F1A14);
  static const darkSurface = Color(0xFF16241C);
  static const darkInBubble = Color(0xFF1E2E25);
  static const darkOutBubble = Color(0xFF0E5A33);
  static const darkInk = Color(0xFFE8F0EA);
  static const darkMuted = Color(0xFF9DB0A4);
}

/// Per-theme chat colours, exposed as a ThemeExtension.
class ChatColors extends ThemeExtension<ChatColors> {
  const ChatColors({
    required this.background,
    required this.inBubble,
    required this.outBubble,
    required this.meta,
    required this.quote,
  });

  final Color background;
  final Color inBubble;
  final Color outBubble;
  final Color meta;
  final Color quote;

  static const light = ChatColors(
    background: RaabtaColors.chatBg,
    inBubble: RaabtaColors.inBubble,
    outBubble: RaabtaColors.outBubble,
    meta: Color(0xFF66756B),
    quote: Color(0xFFEAF3EC),
  );

  static const dark = ChatColors(
    background: RaabtaColors.darkGround,
    inBubble: RaabtaColors.darkInBubble,
    outBubble: RaabtaColors.darkOutBubble,
    meta: RaabtaColors.darkMuted,
    quote: Color(0xFF1F3A2A),
  );

  @override
  ChatColors copyWith({Color? background, Color? inBubble, Color? outBubble, Color? meta, Color? quote}) =>
      ChatColors(
        background: background ?? this.background,
        inBubble: inBubble ?? this.inBubble,
        outBubble: outBubble ?? this.outBubble,
        meta: meta ?? this.meta,
        quote: quote ?? this.quote,
      );

  @override
  ChatColors lerp(ThemeExtension<ChatColors>? other, double t) {
    if (other is! ChatColors) return this;
    return ChatColors(
      background: Color.lerp(background, other.background, t)!,
      inBubble: Color.lerp(inBubble, other.inBubble, t)!,
      outBubble: Color.lerp(outBubble, other.outBubble, t)!,
      meta: Color.lerp(meta, other.meta, t)!,
      quote: Color.lerp(quote, other.quote, t)!,
    );
  }
}

class RaabtaTheme {
  RaabtaTheme._();

  static ThemeData light() {
    final scheme = ColorScheme.fromSeed(
      seedColor: RaabtaColors.teal,
      primary: RaabtaColors.teal,
      secondary: RaabtaColors.marigold,
      surface: Colors.white,
      brightness: Brightness.light,
    );
    return _base(scheme).copyWith(
      scaffoldBackgroundColor: RaabtaColors.ground,
      extensions: const [ChatColors.light],
    );
  }

  static ThemeData dark() {
    final scheme = ColorScheme.fromSeed(
      seedColor: RaabtaColors.teal,
      primary: const Color(0xFF7DD89A),
      secondary: RaabtaColors.marigold,
      surface: RaabtaColors.darkSurface,
      brightness: Brightness.dark,
    );
    return _base(scheme).copyWith(
      scaffoldBackgroundColor: RaabtaColors.darkGround,
      extensions: const [ChatColors.dark],
    );
  }

  static ThemeData _base(ColorScheme scheme) {
    final isDark = scheme.brightness == Brightness.dark;
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      appBarTheme: AppBarTheme(
        backgroundColor: isDark ? RaabtaColors.darkSurface : Colors.white,
        foregroundColor: isDark ? RaabtaColors.darkInk : RaabtaColors.ink,
        elevation: 0,
        scrolledUnderElevation: 0.5,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isDark ? RaabtaColors.darkInBubble : Colors.white,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(52),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
      ),
      pageTransitionsTheme: const PageTransitionsTheme(builders: {
        TargetPlatform.android: CupertinoPageTransitionsBuilder(),
        TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
      }),
    );
  }
}

extension ChatColorsX on BuildContext {
  ChatColors get chatColors => Theme.of(this).extension<ChatColors>() ?? ChatColors.light;
}
