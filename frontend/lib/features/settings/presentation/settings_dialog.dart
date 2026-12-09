import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/i18n/app_localizations.dart';
import '../../../core/providers/preferences_provider.dart';
import '../../../core/theme/app_theme.dart';

class SettingsDialog extends ConsumerWidget {
  const SettingsDialog({super.key});

  static Future<void> show(BuildContext context) {
    return showDialog<void>(
      context: context,
      builder: (_) => const SettingsDialog(),
    );
  }

  static const List<Map<String, dynamic>> _themeItems = [
    {'mode': AppThemeMode.dark, 'key': 'settings.theme.dark.name', 'icon': Icons.dark_mode_outlined},
    {'mode': AppThemeMode.light, 'key': 'settings.theme.light.name', 'icon': Icons.light_mode_outlined},
    {'mode': AppThemeMode.system, 'key': 'settings.theme.system.name', 'icon': Icons.brightness_auto_outlined},
    {'mode': AppThemeMode.midnight, 'key': 'settings.theme.midnight.name', 'icon': Icons.nights_stay_outlined},
    {'mode': AppThemeMode.highContrast, 'key': 'settings.theme.high_contrast.name', 'icon': Icons.contrast},
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final prefs = ref.watch(preferencesProvider);
    final i18n = ref.watch(i18nProvider);

    return AlertDialog(
      backgroundColor: AppTheme.surface,
      title: Row(
        children: [
          Icon(Icons.settings, color: AppTheme.primary, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              i18n.t('settings.title'),
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: AppTheme.textPrimary),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                i18n.t('settings.theme.section'),
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: AppTheme.textPrimary),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _themeItems.map((item) {
                  final mode = item['mode'] as AppThemeMode;
                  final selected = prefs.themeMode == mode;
                  return ChoiceChip(
                    key: ValueKey('dialog_theme_${mode.id}'),
                    avatar: Icon(item['icon'] as IconData, size: 16),
                    label: Text(i18n.t(item['key'] as String)),
                    selected: selected,
                    onSelected: (_) => ref.read(preferencesProvider.notifier).setThemeMode(mode),
                  );
                }).toList(),
              ),
              const SizedBox(height: 18),
              Text(
                i18n.t('settings.lang.section'),
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: AppTheme.textPrimary),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: AppLanguage.values.map((lang) {
                  final selected = prefs.language == lang;
                  return ChoiceChip(
                    key: ValueKey('dialog_lang_${lang.code}'),
                    label: Text('${lang.badge} · ${lang.nativeName}'),
                    selected: selected,
                    onSelected: (_) => ref.read(preferencesProvider.notifier).setLanguage(lang),
                  );
                }).toList(),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => ref.read(preferencesProvider.notifier).resetDefaults(),
          child: Text(i18n.t('settings.reset')),
        ),
        ElevatedButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(i18n.t('settings.close')),
        ),
      ],
    );
  }
}
