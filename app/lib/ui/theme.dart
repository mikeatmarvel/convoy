// Convoy design system tokens (design/tokens.json) as Flutter values.
// Keep in sync with the design system; don't hard-code colours elsewhere.

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// Theme-dependent colours. Read with `ConvoyColors.of(context)`.
@immutable
class ConvoyColors extends ThemeExtension<ConvoyColors> {
  const ConvoyColors({
    required this.brand,
    required this.brandStrong,
    required this.onBrand,
    required this.brandTint,
    required this.surface,
    required this.surfaceRaised,
    required this.ink,
    required this.inkMuted,
    required this.border,
    required this.place,
    required this.placeInk,
    required this.pausedBg,
    required this.danger,
    required this.success,
  });

  final Color brand, brandStrong, onBrand, brandTint, surface, surfaceRaised, ink, inkMuted, border;
  final Color place, placeInk, pausedBg, danger, success;

  static const light = ConvoyColors(
    brand: Color(0xFF1A73E8),
    brandStrong: Color(0xFF1557B0),
    onBrand: Color(0xFFFFFFFF),
    brandTint: Color(0xFFE8F0FE),
    surface: Color(0xFFFFFFFF),
    surfaceRaised: Color(0xFFF6F7F9),
    ink: Color(0xFF1B1F24),
    inkMuted: Color(0xFF5F6368),
    border: Color(0xFFDADCE0),
    place: Color(0xFF7B61FF),
    placeInk: Color(0xFF5B45D6),
    pausedBg: Color(0xFFFEF7E0),
    danger: Color(0xFFC5221F),
    success: Color(0xFF188038),
  );

  static const dark = ConvoyColors(
    brand: Color(0xFF8AB4F8),
    brandStrong: Color(0xFFAECBFA),
    onBrand: Color(0xFF0B1F3A),
    brandTint: Color(0xFF1C2B45),
    surface: Color(0xFF121417),
    surfaceRaised: Color(0xFF1E2125),
    ink: Color(0xFFE8EAED),
    inkMuted: Color(0xFF9AA0A6),
    border: Color(0xFF3C4043),
    place: Color(0xFFA79BFF),
    placeInk: Color(0xFFA79BFF),
    pausedBg: Color(0xFF3A2F0B),
    danger: Color(0xFFF28B82),
    success: Color(0xFF81C995),
  );

  static ConvoyColors of(BuildContext context) => Theme.of(context).extension<ConvoyColors>()!;

  @override
  ConvoyColors copyWith() => this;

  @override
  ConvoyColors lerp(ConvoyColors? other, double t) => t < 0.5 ? this : (other ?? this);
}

/// Map pin colours: the same in both themes (pins always sit on a white ring).
abstract final class PinColors {
  static const me = Color(0xFF7B1FA2);
  static const person = Color(0xFF1A73E8);
  static const carMoving = Color(0xFF188038);
  static const carParked = Color(0xFFF29900);
  static const paused = Color(0xFF6B7075);
  static const ring = Color(0xFFFFFFFF);

  /// Text/icon on a pin colour: white everywhere except parked amber (ink, 7.4:1).
  static Color on(Color pin) => pin == carParked ? const Color(0xFF1B1F24) : Colors.white;

  static String hex(Color c) => '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
}

abstract final class Space {
  static const s1 = 4.0, s2 = 8.0, s3 = 12.0, s4 = 16.0, s5 = 20.0, s6 = 24.0, s8 = 32.0;
}

abstract final class Radii {
  static const sm = 8.0, md = 14.0, lg = 24.0, pill = 9999.0;
}

ThemeData convoyTheme(Brightness brightness) {
  final c = brightness == Brightness.light ? ConvoyColors.light : ConvoyColors.dark;
  final scheme = ColorScheme(
    brightness: brightness,
    primary: c.brand,
    onPrimary: c.onBrand,
    primaryContainer: c.brandTint,
    onPrimaryContainer: c.brandStrong,
    secondary: c.brand,
    onSecondary: c.onBrand,
    secondaryContainer: c.brandTint,
    onSecondaryContainer: c.brandStrong,
    tertiaryContainer: c.pausedBg,
    onTertiaryContainer: c.ink,
    error: c.danger,
    onError: brightness == Brightness.light ? Colors.white : const Color(0xFF121417),
    surface: c.surface,
    onSurface: c.ink,
    onSurfaceVariant: c.inkMuted,
    surfaceContainerLow: c.surfaceRaised,
    surfaceContainer: c.surfaceRaised,
    surfaceContainerHigh: c.surfaceRaised,
    outline: c.border,
    outlineVariant: c.border,
  );

  final base = ThemeData(colorScheme: scheme, useMaterial3: true, brightness: brightness);
  final text = GoogleFonts.plusJakartaSansTextTheme(base.textTheme).copyWith(
    headlineMedium: GoogleFonts.plusJakartaSans(fontSize: 34, height: 40 / 34, fontWeight: FontWeight.w800, letterSpacing: -0.5),
    headlineSmall: GoogleFonts.plusJakartaSans(fontSize: 24, height: 30 / 24, fontWeight: FontWeight.w700),
    titleMedium: GoogleFonts.plusJakartaSans(fontSize: 17, height: 24 / 17, fontWeight: FontWeight.w600),
    bodyLarge: GoogleFonts.plusJakartaSans(fontSize: 15, height: 22 / 15),
    bodyMedium: GoogleFonts.plusJakartaSans(fontSize: 13, height: 18 / 13),
    labelLarge: GoogleFonts.plusJakartaSans(fontSize: 14, height: 20 / 14, fontWeight: FontWeight.w600),
  ).apply(bodyColor: c.ink, displayColor: c.ink);

  final pill = RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.pill));
  return base.copyWith(
    textTheme: text,
    scaffoldBackgroundColor: c.surface,
    extensions: [c],
    listTileTheme: ListTileThemeData(
      contentPadding: const EdgeInsets.symmetric(horizontal: Space.s4),
      minVerticalPadding: Space.s3,
      titleTextStyle: text.titleMedium,
      subtitleTextStyle: text.bodyMedium?.copyWith(color: c.inkMuted),
    ),
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(shape: pill, minimumSize: const Size(48, 48))),
    outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(shape: pill, minimumSize: const Size(48, 48))),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(shape: pill, minimumSize: const Size(48, 48))),
    inputDecorationTheme: InputDecorationTheme(
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(Radii.sm)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.lg))),
    ),
    dividerTheme: DividerThemeData(color: c.border, thickness: 1),
  );
}

/// The PairingCode style: invite and car codes, readable aloud.
TextStyle codeStyle(BuildContext context) => GoogleFonts.plusJakartaSans(
      fontSize: 28, height: 34 / 28, fontWeight: FontWeight.w700, letterSpacing: 6, color: ConvoyColors.of(context).ink);
