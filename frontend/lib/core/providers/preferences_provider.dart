import 'package:flutter_riverpod/flutter_riverpod.dart';
// ignore: avoid_web_libraries_in_flutter
import 'dart:html' as html;
import '../i18n/app_localizations.dart';
import '../theme/app_theme.dart';

class AppPreferences {
  final AppThemeMode themeMode;
  final AppLanguage language;
  final Set<String> dismissedBannerIds;
  final bool guidedTourCompleted;

  const AppPreferences({
    this.themeMode = AppThemeMode.dark,
    this.language = AppLanguage.es,
    this.dismissedBannerIds = const {},
    this.guidedTourCompleted = false,
  });

  AppPreferences copyWith({
    AppThemeMode? themeMode,
    AppLanguage? language,
    Set<String>? dismissedBannerIds,
    bool? guidedTourCompleted,
  }) {
    return AppPreferences(
      themeMode: themeMode ?? this.themeMode,
      language: language ?? this.language,
      dismissedBannerIds: dismissedBannerIds ?? this.dismissedBannerIds,
      guidedTourCompleted: guidedTourCompleted ?? this.guidedTourCompleted,
    );
  }
}

class PreferencesNotifier extends Notifier<AppPreferences> {
  static const String _themeKey = 'sarrera_ui_theme';
  static const String _langKey = 'sarrera_ui_lang';
  static const String _dismissedBannersKey = 'sarrera_dismissed_banners';
  static const String _tourDoneKey = 'sarrera_guided_tour_done';

  @override
  AppPreferences build() {
    String? storedTheme;
    String? storedLang;
    Set<String> dismissed = {};
    bool tourDone = false;
    try {
      storedTheme = html.window.localStorage[_themeKey];
      storedLang = html.window.localStorage[_langKey];
      final rawDismissed = html.window.localStorage[_dismissedBannersKey] ?? '';
      if (rawDismissed.isNotEmpty) {
        dismissed = rawDismissed.split(',').where((e) => e.isNotEmpty).toSet();
      }
      tourDone = html.window.localStorage[_tourDoneKey] == '1';
    } catch (_) {}
    return AppPreferences(
      themeMode: AppThemeMode.fromId(storedTheme),
      language: AppLanguage.fromCode(storedLang),
      dismissedBannerIds: dismissed,
      guidedTourCompleted: tourDone,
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

  void dismissBanner(String bannerId) {
    if (bannerId.isEmpty) return;
    final next = {...state.dismissedBannerIds, bannerId};
    state = state.copyWith(dismissedBannerIds: next);
    try {
      html.window.localStorage[_dismissedBannersKey] = next.join(',');
    } catch (_) {}
  }

  void setGuidedTourCompleted(bool completed) {
    state = state.copyWith(guidedTourCompleted: completed);
    try {
      html.window.localStorage[_tourDoneKey] = completed ? '1' : '0';
    } catch (_) {}
  }

  void resetDefaults() {
    state = const AppPreferences();
    try {
      html.window.localStorage.remove(_themeKey);
      html.window.localStorage.remove(_langKey);
      html.window.localStorage.remove(_dismissedBannersKey);
      html.window.localStorage.remove(_tourDoneKey);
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
