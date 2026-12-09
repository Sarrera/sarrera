import 'package:flutter_riverpod/flutter_riverpod.dart';
// ignore: avoid_web_libraries_in_flutter
import 'dart:html' as html;
import '../i18n/app_localizations.dart';
import '../theme/app_theme.dart';

class AppPreferences {
  final AppThemeMode themeMode;
  final AppLanguage language;

  const AppPreferences({
    this.themeMode = AppThemeMode.dark,
    this.language = AppLanguage.es,
  });

  AppPreferences copyWith({
    AppThemeMode? themeMode,
    AppLanguage? language,
  }) {
    return AppPreferences(
      themeMode: themeMode ?? this.themeMode,
      language: language ?? this.language,
    );
  }
}

class PreferencesNotifier extends Notifier<AppPreferences> {
  static const String _themeKey = 'sarrera_ui_theme';
  static const String _langKey = 'sarrera_ui_lang';

  @override
  AppPreferences build() {
    String? storedTheme;
    String? storedLang;
    try {
      storedTheme = html.window.localStorage[_themeKey];
      storedLang = html.window.localStorage[_langKey];
    } catch (_) {}
    return AppPreferences(
      themeMode: AppThemeMode.fromId(storedTheme),
      language: AppLanguage.fromCode(storedLang),
    );
  }

  void setThemeMode(AppThemeMode mode) {
    state = state.copyWith(themeMode: mode);
    try {
      html.window.localStorage[_themeKey] = mode.id;
    } catch (_) {}
  }

  void setLanguage(AppLanguage language) {
    state = state.copyWith(language: language);
    try {
      html.window.localStorage[_langKey] = language.code;
    } catch (_) {}
  }

  void resetDefaults() {
    state = const AppPreferences();
    try {
      html.window.localStorage.remove(_themeKey);
      html.window.localStorage.remove(_langKey);
    } catch (_) {}
  }
}

final preferencesProvider = NotifierProvider<PreferencesNotifier, AppPreferences>(() {
  return PreferencesNotifier();
});

final i18nProvider = Provider<SarreraI18n>((ref) {
  final prefs = ref.watch(preferencesProvider);
  return SarreraI18n(prefs.language);
});
