import 'package:material_ui/material_ui.dart';

/// CareConnect's look. Light is the default; dark is opt-in through the sun/moon icon (see ThemeToggleButton).
/// Everything reads colours from the ColorScheme, so both themes stay consistent without per-screen colour code.
const _brand = Color(0xFF0B7F75); // deep teal: calm, clinical, not a hospital blue

/// The app's typeface (bundled in assets/fonts) and a compact type scale, about 12% smaller than Material's default.
/// Only sizes are set here; weights, spacing and colours come from Material's defaults. The phone's own font-size
/// setting still scales everything, so people who need larger text still get it.
const fontFamily = 'Inter';
const _textTheme = TextTheme(
  displaySmall: TextStyle(fontSize: 28),
  headlineMedium: TextStyle(fontSize: 22),
  headlineSmall: TextStyle(fontSize: 19),
  titleLarge: TextStyle(fontSize: 17),
  titleMedium: TextStyle(fontSize: 14),
  titleSmall: TextStyle(fontSize: 13),
  bodyLarge: TextStyle(fontSize: 14),
  bodyMedium: TextStyle(fontSize: 13),
  bodySmall: TextStyle(fontSize: 11.5),
  labelLarge: TextStyle(fontSize: 13),
  labelMedium: TextStyle(fontSize: 11),
  labelSmall: TextStyle(fontSize: 10.5),
);

ThemeData buildTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final scheme = ColorScheme.fromSeed(seedColor: _brand, brightness: brightness).copyWith(
    primary: dark ? const Color(0xFF6FD8CB) : _brand,
    onPrimary: dark ? const Color(0xFF00201C) : Colors.white,
  );
  final page = dark ? const Color(0xFF0E1413) : const Color(0xFFF4F8F7);
  final surface = dark ? const Color(0xFF172120) : Colors.white;
  final border = dark ? const Color(0xFF2A3735) : const Color(0xFFDCE6E4);
  final radius14 = RoundedRectangleBorder(borderRadius: BorderRadius.circular(14));

  OutlineInputBorder field(Color c, [double w = 1]) =>
      OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: c, width: w));

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    fontFamily: fontFamily,
    textTheme: _textTheme,
    colorScheme: scheme,
    scaffoldBackgroundColor: page,
    canvasColor: page,
    visualDensity: VisualDensity.standard,
    appBarTheme: AppBarTheme(
      backgroundColor: page,
      foregroundColor: scheme.onSurface,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(fontFamily: fontFamily, fontSize: 18, fontWeight: FontWeight.w600, color: scheme.onSurface),
    ),
    cardTheme: CardThemeData(
      color: surface,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18), side: BorderSide(color: border)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: surface,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      border: field(border),
      enabledBorder: field(border),
      focusedBorder: field(scheme.primary, 1.8),
      errorBorder: field(scheme.error),
      focusedErrorBorder: field(scheme.error, 1.8),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 50),
        shape: radius14,
        textStyle: const TextStyle(fontFamily: fontFamily, fontSize: 14.5, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(64, 50),
        shape: radius14,
        side: BorderSide(color: border),
        textStyle: const TextStyle(fontFamily: fontFamily, fontSize: 14.5, fontWeight: FontWeight.w600),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(shape: radius14, textStyle: const TextStyle(fontFamily: fontFamily, fontSize: 13.5, fontWeight: FontWeight.w600)),
    ),
    chipTheme: ChipThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      side: BorderSide(color: border),
      backgroundColor: surface,
      selectedColor: scheme.primaryContainer,
      labelStyle: TextStyle(fontFamily: fontFamily, fontSize: 13, color: scheme.onSurface, fontWeight: FontWeight.w500),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      height: 68,
      indicatorColor: scheme.primaryContainer,
      labelTextStyle: WidgetStateProperty.resolveWith(
        (s) => TextStyle(fontFamily: fontFamily, fontSize: 11.5, fontWeight: s.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w500),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: surface,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    dividerTheme: DividerThemeData(color: border, space: 1),
    tabBarTheme: TabBarThemeData(
      labelColor: scheme.primary,
      unselectedLabelColor: scheme.onSurfaceVariant,
      indicatorColor: scheme.primary,
      dividerColor: border,
      labelStyle: const TextStyle(fontFamily: fontFamily, fontSize: 13, fontWeight: FontWeight.w700),
    ),
  );
}

/// Colours that are not part of ColorScheme: the brand header gradient and soft tints.
extension BrandColors on ColorScheme {
  bool get isDark => brightness == Brightness.dark;

  LinearGradient get headerGradient => isDark
      ? const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFF0F3A36), Color(0xFF14524B)])
      : const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFF0B7F75), Color(0xFF16A394)]);

  /// Text/icons that sit on [headerGradient].
  Color get onHeader => isDark ? const Color(0xFFE3F6F3) : Colors.white;
}
