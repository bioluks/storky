import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'desktop.dart';

/// Stork web UI palette (PrimeNG Aura preset: Tailwind blue primary,
/// slate surfaces in light mode, zinc in dark mode).
abstract final class StorkColors {
  static const blue50 = Color(0xFFEFF6FF);
  static const blue100 = Color(0xFFDBEAFE);
  static const blue200 = Color(0xFFBFDBFE);
  static const blue300 = Color(0xFF93C5FD);
  static const blue400 = Color(0xFF60A5FA);
  static const blue500 = Color(0xFF3B82F6);
  static const blue600 = Color(0xFF2563EB);
  static const blue700 = Color(0xFF1D4ED8);
  static const blue800 = Color(0xFF1E40AF);
  static const blue900 = Color(0xFF1E3A8A);

  /// Logo gradient endpoints.
  static const logoCyan = Color(0xFF00BFFF);
  static const logoBlue = Color(0xFF0071FF);

  static const slate50 = Color(0xFFF8FAFC);
  static const slate100 = Color(0xFFF1F5F9);
  static const slate200 = Color(0xFFE2E8F0);
  static const slate300 = Color(0xFFCBD5E1);
  static const slate500 = Color(0xFF64748B);
  static const slate700 = Color(0xFF334155);
  static const slate900 = Color(0xFF0F172A);

  static const zinc700 = Color(0xFF3F3F46);
  static const zinc800 = Color(0xFF27272A);
  static const zinc900 = Color(0xFF18181B);
  static const zinc950 = Color(0xFF09090B);

  static const green = Color(0xFF22C55E);
  static const greenDark = Color(0xFF16A34A);
  static const orange = Color(0xFFF97316);
  static const amber = Color(0xFFF59E0B);
  static const red = Color(0xFFEF4444);
}

/// Semantic status colors used across screens.
@immutable
class StatusColors extends ThemeExtension<StatusColors> {
  const StatusColors({
    required this.ok,
    required this.warn,
    required this.error,
    required this.muted,
    required this.navbar,
    required this.onNavbar,
  });

  final Color ok;
  final Color warn;
  final Color error;
  final Color muted;
  final Color navbar;
  final Color onNavbar;

  static StatusColors of(BuildContext context) =>
      Theme.of(context).extension<StatusColors>()!;

  /// Utilization color as in the Stork dashboard (>80 % warn, >90 % error).
  Color utilization(num pct) => pct > 90 ? error : (pct > 80 ? warn : ok);

  @override
  StatusColors copyWith({Color? ok, Color? warn, Color? error, Color? muted, Color? navbar, Color? onNavbar}) =>
      StatusColors(
        ok: ok ?? this.ok,
        warn: warn ?? this.warn,
        error: error ?? this.error,
        muted: muted ?? this.muted,
        navbar: navbar ?? this.navbar,
        onNavbar: onNavbar ?? this.onNavbar,
      );

  @override
  StatusColors lerp(StatusColors? other, double t) {
    if (other == null) return this;
    return StatusColors(
      ok: Color.lerp(ok, other.ok, t)!,
      warn: Color.lerp(warn, other.warn, t)!,
      error: Color.lerp(error, other.error, t)!,
      muted: Color.lerp(muted, other.muted, t)!,
      navbar: Color.lerp(navbar, other.navbar, t)!,
      onNavbar: Color.lerp(onNavbar, other.onNavbar, t)!,
    );
  }
}

const _font = 'OpenSans';
const monoFamilyFallback = ['Menlo', 'Consolas', 'DejaVu Sans Mono', 'monospace'];

ThemeData storkTheme(Brightness b) {
  final dark = b == Brightness.dark;
  final desktop = isDesktopPlatform(defaultTargetPlatform);
  final scheme = ColorScheme(
    brightness: b,
    primary: dark ? StorkColors.blue400 : StorkColors.blue600,
    onPrimary: dark ? StorkColors.slate900 : Colors.white,
    primaryContainer: dark ? StorkColors.blue900 : StorkColors.blue100,
    onPrimaryContainer: dark ? StorkColors.blue100 : StorkColors.blue900,
    secondary: dark ? StorkColors.blue300 : StorkColors.blue700,
    onSecondary: dark ? StorkColors.slate900 : Colors.white,
    secondaryContainer: dark ? const Color(0xFF1E2A44) : StorkColors.blue50,
    onSecondaryContainer: dark ? StorkColors.blue100 : StorkColors.blue800,
    tertiary: dark ? StorkColors.logoCyan : StorkColors.logoBlue,
    onTertiary: Colors.white,
    error: dark ? const Color(0xFFF87171) : const Color(0xFFDC2626),
    onError: Colors.white,
    errorContainer: dark ? const Color(0xFF450A0A) : const Color(0xFFFEE2E2),
    onErrorContainer: dark ? const Color(0xFFFECACA) : const Color(0xFF7F1D1D),
    surface: dark ? StorkColors.zinc900 : Colors.white,
    onSurface: dark ? const Color(0xFFF4F4F5) : StorkColors.slate700,
    onSurfaceVariant: dark ? const Color(0xFFA1A1AA) : StorkColors.slate500,
    surfaceContainerLowest: dark ? StorkColors.zinc950 : Colors.white,
    surfaceContainerLow: dark ? const Color(0xFF1C1C20) : StorkColors.slate50,
    surfaceContainer: dark ? StorkColors.zinc800 : StorkColors.slate100,
    surfaceContainerHigh: dark ? const Color(0xFF303036) : StorkColors.slate200,
    surfaceContainerHighest: dark ? StorkColors.zinc700 : StorkColors.slate300,
    outline: dark ? const Color(0xFF52525B) : StorkColors.slate300,
    outlineVariant: dark ? StorkColors.zinc800 : StorkColors.slate200,
    shadow: Colors.black,
    scrim: Colors.black,
    inverseSurface: dark ? const Color(0xFFF4F4F5) : StorkColors.slate900,
    onInverseSurface: dark ? StorkColors.zinc900 : Colors.white,
    inversePrimary: dark ? StorkColors.blue600 : StorkColors.blue300,
    surfaceTint: Colors.transparent,
  );

  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    fontFamily: desktop ? null : _font,
    visualDensity: desktop ? VisualDensity.compact : VisualDensity.standard,
    materialTapTargetSize: desktop ? MaterialTapTargetSize.shrinkWrap : MaterialTapTargetSize.padded,
    scaffoldBackgroundColor: dark ? StorkColors.zinc950 : StorkColors.slate50,
    splashFactory: desktop ? NoSplash.splashFactory : InkSparkle.splashFactory,
  );
  final radius = BorderRadius.circular(10);

  return base.copyWith(
    extensions: [
      StatusColors(
        ok: dark ? const Color(0xFF4ADE80) : StorkColors.greenDark,
        warn: StorkColors.orange,
        error: scheme.error,
        muted: scheme.onSurfaceVariant,
        navbar: dark ? StorkColors.zinc900 : StorkColors.blue600,
        onNavbar: dark ? const Color(0xFFF4F4F5) : Colors.white,
      ),
    ],
    appBarTheme: AppBarTheme(
      backgroundColor: desktop ? scheme.surface : (dark ? StorkColors.zinc900 : StorkColors.blue600),
      foregroundColor: desktop ? scheme.onSurface : (dark ? const Color(0xFFF4F4F5) : Colors.white),
      shape: desktop ? Border(bottom: BorderSide(color: scheme.outlineVariant)) : null,
      toolbarHeight: desktop ? 48 : null,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
          fontFamily: desktop ? null : _font, fontSize: desktop ? 16 : 19, fontWeight: FontWeight.w600),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: scheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant, space: 1, thickness: 1),
    listTileTheme: ListTileThemeData(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      iconColor: scheme.onSurfaceVariant,
      subtitleTextStyle: TextStyle(fontFamily: desktop ? null : _font, fontSize: 13, color: scheme.onSurfaceVariant),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: dark ? StorkColors.zinc800 : Colors.white,
      border: OutlineInputBorder(borderRadius: radius, borderSide: BorderSide(color: scheme.outline)),
      enabledBorder: OutlineInputBorder(borderRadius: radius, borderSide: BorderSide(color: scheme.outline)),
      focusedBorder: OutlineInputBorder(
          borderRadius: radius, borderSide: BorderSide(color: scheme.primary, width: 2)),
      contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: desktop ? 8 : 12),
      isDense: true,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: Size(64, desktop ? 32 : 44),
        shape: RoundedRectangleBorder(borderRadius: desktop ? BorderRadius.circular(6) : radius),
        textStyle: TextStyle(fontFamily: desktop ? null : _font, fontWeight: FontWeight.w600, fontSize: desktop ? 13 : 15),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: Size(64, desktop ? 32 : 44),
        shape: RoundedRectangleBorder(borderRadius: desktop ? BorderRadius.circular(6) : radius),
      ),
    ),
    chipTheme: base.chipTheme.copyWith(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      side: BorderSide(color: scheme.outlineVariant),
      labelStyle: TextStyle(fontFamily: _font, fontSize: 12.5, color: scheme.onSurface),
      padding: const EdgeInsets.symmetric(horizontal: 4),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: scheme.surface,
      indicatorColor: scheme.primaryContainer,
      height: 64,
      labelTextStyle: WidgetStatePropertyAll(
          TextStyle(fontFamily: _font, fontSize: 12, fontWeight: FontWeight.w600, color: scheme.onSurface)),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: scheme.surface,
      indicatorColor: scheme.primaryContainer,
    ),
    drawerTheme: DrawerThemeData(backgroundColor: scheme.surface),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: radius),
    ),
  );
}

const monoStyle = TextStyle(fontFamily: 'monospace', fontFamilyFallback: monoFamilyFallback, fontSize: 13);
