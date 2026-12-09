import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

enum AppThemeMode {
  dark('dark'),
  light('light'),
  system('system'),
  midnight('midnight'),
  highContrast('high_contrast');

  final String id;
  const AppThemeMode(this.id);

  static AppThemeMode fromId(String? raw) {
    for (final m in AppThemeMode.values) {
      if (m.id == raw) return m;
    }
    return AppThemeMode.dark;
  }
}

class AppPalette {
  final String id;
  final Brightness brightness;
  final Color background;
  final Color surface;
  final Color surfaceElevated;
  final Color surfaceBorder;

  final Color primary;
  final Color primaryLight;
  final Color secondary;
  final Color accent;

  final Color success;
  final Color warning;
  final Color error;
  final Color info;

  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;

  final Color heroGradientStart;
  final Color heroGradientEnd;

  const AppPalette({
    required this.id,
    required this.brightness,
    required this.background,
    required this.surface,
    required this.surfaceElevated,
    required this.surfaceBorder,
    required this.primary,
    required this.primaryLight,
    required this.secondary,
    required this.accent,
    required this.success,
    required this.warning,
    required this.error,
    required this.info,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.heroGradientStart,
    required this.heroGradientEnd,
  });
}

class AppTheme {
  // 1. Sarrera Cyberpunk / Enterprise Datacenter Dark (Default)
  static const AppPalette darkPalette = AppPalette(
    id: 'dark',
    brightness: Brightness.dark,
    background: Color(0xFF0B0F19),
    surface: Color(0xFF111827),
    surfaceElevated: Color(0xFF1F2937),
    surfaceBorder: Color(0xFF374151),
    primary: Color(0xFF6366F1),
    primaryLight: Color(0xFF818CF8),
    secondary: Color(0xFF06B6D4),
    accent: Color(0xFF8B5CF6),
    success: Color(0xFF10B981),
    warning: Color(0xFFF59E0B),
    error: Color(0xFFEF4444),
    info: Color(0xFF3B82F6),
    textPrimary: Color(0xFFF8FAFC),
    textSecondary: Color(0xFF94A3B8),
    textMuted: Color(0xFF64748B),
    heroGradientStart: Color(0xFF1E1B4B),
    heroGradientEnd: Color(0xFF0B0F19),
  );

  // 2. Enterprise Light
  static const AppPalette lightPalette = AppPalette(
    id: 'light',
    brightness: Brightness.light,
    background: Color(0xFFF1F5F9),
    surface: Color(0xFFFFFFFF),
    surfaceElevated: Color(0xFFE2E8F0),
    surfaceBorder: Color(0xFFCBD5E1),
    primary: Color(0xFF4F46E5),
    primaryLight: Color(0xFF6366F1),
    secondary: Color(0xFF0891B2),
    accent: Color(0xFF7C3AED),
    success: Color(0xFF059669),
    warning: Color(0xFFD97706),
    error: Color(0xFFDC2626),
    info: Color(0xFF2563EB),
    textPrimary: Color(0xFF0F172A),
    textSecondary: Color(0xFF475569),
    textMuted: Color(0xFF64748B),
    heroGradientStart: Color(0xFFE0E7FF),
    heroGradientEnd: Color(0xFFF1F5F9),
  );

  // 3. Midnight Ocean
  static const AppPalette midnightPalette = AppPalette(
    id: 'midnight',
    brightness: Brightness.dark,
    background: Color(0xFF08111E),
    surface: Color(0xFF0F1D32),
    surfaceElevated: Color(0xFF172B47),
    surfaceBorder: Color(0xFF253F63),
    primary: Color(0xFF38BDF8),
    primaryLight: Color(0xFF7DD3FC),
    secondary: Color(0xFF2DD4BF),
    accent: Color(0xFF818CF8),
    success: Color(0xFF34D399),
    warning: Color(0xFFFBBF24),
    error: Color(0xFFF87171),
    info: Color(0xFF60A5FA),
    textPrimary: Color(0xFFF0F9FF),
    textSecondary: Color(0xFF93C5FD),
    textMuted: Color(0xFF64748B),
    heroGradientStart: Color(0xFF0C2442),
    heroGradientEnd: Color(0xFF08111E),
  );

  // 4. WCAG AAA High Contrast
  static const AppPalette highContrastPalette = AppPalette(
    id: 'high_contrast',
    brightness: Brightness.dark,
    background: Color(0xFF000000),
    surface: Color(0xFF0A0A0A),
    surfaceElevated: Color(0xFF1A1A1A),
    surfaceBorder: Color(0xFFA1A1AA),
    primary: Color(0xFF38BDF8),
    primaryLight: Color(0xFF7DD3FC),
    secondary: Color(0xFFFACC15),
    accent: Color(0xFFC084FC),
    success: Color(0xFF4ADE80),
    warning: Color(0xFFFACC15),
    error: Color(0xFFF87171),
    info: Color(0xFF60A5FA),
    textPrimary: Color(0xFFFFFFFF),
    textSecondary: Color(0xFFE5E7EB),
    textMuted: Color(0xFFD4D4D8),
    heroGradientStart: Color(0xFF111111),
    heroGradientEnd: Color(0xFF000000),
  );

  static AppPalette _active = darkPalette;

  static AppPalette get activePalette => _active;

  static void applyPalette(AppPalette palette) {
    _active = palette;
  }

  static AppPalette resolvePalette(AppThemeMode mode, Brightness platformBrightness) {
    switch (mode) {
      case AppThemeMode.dark:
        return darkPalette;
      case AppThemeMode.light:
        return lightPalette;
      case AppThemeMode.system:
        return platformBrightness == Brightness.light ? lightPalette : darkPalette;
      case AppThemeMode.midnight:
        return midnightPalette;
      case AppThemeMode.highContrast:
        return highContrastPalette;
    }
  }

  // Reactive palette color getters so existing `AppTheme.*` call sites adapt dynamically
  static Color get background => _active.background;
  static Color get surface => _active.surface;
  static Color get surfaceElevated => _active.surfaceElevated;
  static Color get surfaceBorder => _active.surfaceBorder;

  static Color get primary => _active.primary;
  static Color get primaryLight => _active.primaryLight;
  static Color get secondary => _active.secondary;
  static Color get accent => _active.accent;

  static Color get success => _active.success;
  static Color get warning => _active.warning;
  static Color get error => _active.error;
  static Color get info => _active.info;

  static Color get textPrimary => _active.textPrimary;
  static Color get textSecondary => _active.textSecondary;
  static Color get textMuted => _active.textMuted;

  static Color get heroGradientStart => _active.heroGradientStart;
  static Color get heroGradientEnd => _active.heroGradientEnd;

  static LinearGradient get primaryGradient => LinearGradient(
        colors: [_active.primary, _active.accent],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      );

  static LinearGradient get cyanGradient => LinearGradient(
        colors: [_active.secondary, _active.info],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      );

  static ThemeData get darkTheme => buildThemeData(darkPalette);

  static ThemeData buildThemeData(AppPalette p) {
    final isDark = p.brightness == Brightness.dark;
    final baseTextTheme = GoogleFonts.interTextTheme(
      isDark ? ThemeData.dark().textTheme : ThemeData.light().textTheme,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: p.brightness,
      scaffoldBackgroundColor: p.background,
      dividerColor: p.surfaceBorder,
      colorScheme: ColorScheme(
        brightness: p.brightness,
        primary: p.primary,
        onPrimary: Colors.white,
        secondary: p.secondary,
        onSecondary: isDark ? Colors.black : Colors.white,
        error: p.error,
        onError: Colors.white,
        surface: p.surface,
        onSurface: p.textPrimary,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: p.surface,
        foregroundColor: p.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          side: BorderSide(color: p.surfaceBorder, width: 1),
          borderRadius: BorderRadius.circular(14),
        ),
      ),
      cardTheme: CardThemeData(
        color: p.surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          side: BorderSide(color: p.surfaceBorder, width: 1),
          borderRadius: BorderRadius.circular(12),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.surfaceElevated,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: p.surfaceBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: p.surfaceBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: p.primary, width: 2),
        ),
        labelStyle: TextStyle(color: p.textSecondary),
        hintStyle: TextStyle(color: p.textMuted),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: p.primary,
          foregroundColor: Colors.white,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
          ),
          textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: p.textPrimary,
          side: BorderSide(color: p.surfaceBorder),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
          ),
        ),
      ),
      textTheme: baseTextTheme.copyWith(
        displayLarge: TextStyle(color: p.textPrimary, fontWeight: FontWeight.bold),
        displayMedium: TextStyle(color: p.textPrimary, fontWeight: FontWeight.bold),
        titleLarge: TextStyle(color: p.textPrimary, fontWeight: FontWeight.w700),
        titleMedium: TextStyle(color: p.textPrimary, fontWeight: FontWeight.w600),
        bodyLarge: TextStyle(color: p.textPrimary),
        bodyMedium: TextStyle(color: p.textSecondary),
        bodySmall: TextStyle(color: p.textMuted),
      ),
    );
  }
}
