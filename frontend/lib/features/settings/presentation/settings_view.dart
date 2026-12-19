import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/i18n/app_localizations.dart';
import '../../../core/providers/preferences_provider.dart';
import '../../../core/theme/app_theme.dart';
import '../../shell/widgets/guided_tour_dialog.dart';
import 'notifications_mcp_tabs.dart';

class SettingsView extends ConsumerWidget {
  final int selectedTab;

  const SettingsView({super.key, this.selectedTab = 0});

  static const List<Map<String, dynamic>> _themeSpecs = [
    {
      'mode': AppThemeMode.dark,
      'nameKey': 'settings.theme.dark.name',
      'descKey': 'settings.theme.dark.desc',
      'icon': Icons.dark_mode_outlined,
      'palette': AppTheme.darkPalette,
    },
    {
      'mode': AppThemeMode.light,
      'nameKey': 'settings.theme.light.name',
      'descKey': 'settings.theme.light.desc',
      'icon': Icons.light_mode_outlined,
      'palette': AppTheme.lightPalette,
    },
    {
      'mode': AppThemeMode.system,
      'nameKey': 'settings.theme.system.name',
      'descKey': 'settings.theme.system.desc',
      'icon': Icons.brightness_auto_outlined,
      'palette': null,
    },
    {
      'mode': AppThemeMode.midnight,
      'nameKey': 'settings.theme.midnight.name',
      'descKey': 'settings.theme.midnight.desc',
      'icon': Icons.nights_stay_outlined,
      'palette': AppTheme.midnightPalette,
    },
    {
      'mode': AppThemeMode.highContrast,
      'nameKey': 'settings.theme.high_contrast.name',
      'descKey': 'settings.theme.high_contrast.desc',
      'icon': Icons.contrast,
      'palette': AppTheme.highContrastPalette,
    },
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final prefs = ref.watch(preferencesProvider);
    final i18n = ref.watch(i18nProvider);
    final activeSpec = _themeSpecs.firstWhere(
      (s) => s['mode'] == prefs.themeMode,
      orElse: () => _themeSpecs.first,
    );

    return Column(
      children: [
        // Header
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 20),
          decoration: BoxDecoration(
            color: AppTheme.surface,
            border: Border(bottom: BorderSide(color: AppTheme.surfaceBorder)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  gradient: AppTheme.primaryGradient,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.settings, color: Colors.white, size: 22),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          i18n.t('settings.title'),
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: AppTheme.textPrimary,
                          ),
                        ),
                        _PillBadge(
                          label: i18n.t(activeSpec['nameKey'] as String),
                          color: AppTheme.primary,
                        ),
                        _PillBadge(
                          label: '${prefs.language.badge} · ${prefs.language.nativeName}',
                          color: AppTheme.secondary,
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      i18n.t('settings.subtitle'),
                      style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              OutlinedButton.icon(
                onPressed: () => GuidedTourDialog.show(context),
                icon: const Icon(Icons.explore_outlined, size: 16),
                label: Text(i18n.t('nav.guided_tour')),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                key: const ValueKey('settings_reset_btn'),
                onPressed: () => ref.read(preferencesProvider.notifier).resetDefaults(),
                icon: const Icon(Icons.restart_alt, size: 16),
                label: Text(i18n.t('settings.reset')),
              ),
            ],
          ),
        ),
        // Body
        if (selectedTab == 1)
          const Expanded(child: NotificationsBannersTab())
        else if (selectedTab == 2)
          const Expanded(child: McpServerSkillsTab())
        else
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 1. Themes
                Text(
                  i18n.t('settings.theme.section'),
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                    color: AppTheme.textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  i18n.t('settings.theme.subtitle'),
                  style: TextStyle(fontSize: 12.5, color: AppTheme.textSecondary),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 14,
                  runSpacing: 14,
                  children: _themeSpecs.map((spec) {
                    final mode = spec['mode'] as AppThemeMode;
                    final isSelected = prefs.themeMode == mode;
                    final previewPalette = (spec['palette'] as AppPalette?) ??
                        AppTheme.resolvePalette(
                          mode,
                          WidgetsBinding.instance.platformDispatcher.platformBrightness,
                        );
                    return SizedBox(
                      width: 280,
                      child: InkWell(
                        key: ValueKey('theme_card_${mode.id}'),
                        onTap: () => ref.read(preferencesProvider.notifier).setThemeMode(mode),
                        borderRadius: BorderRadius.circular(12),
                        child: Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? AppTheme.primary.withValues(alpha: 0.12)
                                : AppTheme.surface,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isSelected ? AppTheme.primary : AppTheme.surfaceBorder,
                              width: isSelected ? 1.8 : 1,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    spec['icon'] as IconData,
                                    size: 20,
                                    color: isSelected ? AppTheme.primary : AppTheme.textSecondary,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      i18n.t(spec['nameKey'] as String),
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 14,
                                        color: AppTheme.textPrimary,
                                      ),
                                    ),
                                  ),
                                  if (isSelected)
                                    Icon(Icons.check_circle, size: 18, color: AppTheme.primary),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Text(
                                i18n.t(spec['descKey'] as String),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: AppTheme.textSecondary,
                                  height: 1.35,
                                ),
                              ),
                              const SizedBox(height: 12),
                              // Mini Palette Swatch Bar
                              Container(
                                padding: const EdgeInsets.all(6),
                                decoration: BoxDecoration(
                                  color: previewPalette.background,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: previewPalette.surfaceBorder),
                                ),
                                child: Row(
                                  children: [
                                    _SwatchDot(color: previewPalette.surface, border: previewPalette.surfaceBorder),
                                    const SizedBox(width: 6),
                                    _SwatchDot(color: previewPalette.primary),
                                    const SizedBox(width: 6),
                                    _SwatchDot(color: previewPalette.secondary),
                                    const SizedBox(width: 6),
                                    _SwatchDot(color: previewPalette.accent),
                                    const Spacer(),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: previewPalette.surfaceElevated,
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Text(
                                        'Aa',
                                        style: TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.bold,
                                          color: previewPalette.textPrimary,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 28),

                // 2. Languages
                Text(
                  i18n.t('settings.lang.section'),
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                    color: AppTheme.textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  i18n.t('settings.lang.subtitle'),
                  style: TextStyle(fontSize: 12.5, color: AppTheme.textSecondary),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 14,
                  runSpacing: 14,
                  children: AppLanguage.values.map((lang) {
                    final isSelected = prefs.language == lang;
                    return SizedBox(
                      width: 240,
                      child: InkWell(
                        key: ValueKey('lang_card_${lang.code}'),
                        onTap: () => ref.read(preferencesProvider.notifier).setLanguage(lang),
                        borderRadius: BorderRadius.circular(12),
                        child: Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? AppTheme.secondary.withValues(alpha: 0.12)
                                : AppTheme.surface,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isSelected ? AppTheme.secondary : AppTheme.surfaceBorder,
                              width: isSelected ? 1.8 : 1,
                            ),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 38,
                                height: 38,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: isSelected
                                      ? AppTheme.secondary.withValues(alpha: 0.2)
                                      : AppTheme.surfaceElevated,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: isSelected ? AppTheme.secondary : AppTheme.surfaceBorder,
                                  ),
                                ),
                                child: Text(
                                  lang.badge,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    color: isSelected ? AppTheme.secondary : AppTheme.textPrimary,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      lang.nativeName,
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 14,
                                        color: AppTheme.textPrimary,
                                      ),
                                    ),
                                    Text(
                                      lang.subtitle,
                                      style: TextStyle(fontSize: 11.5, color: AppTheme.textSecondary),
                                    ),
                                  ],
                                ),
                              ),
                              if (isSelected)
                                Icon(Icons.check_circle, size: 18, color: AppTheme.secondary),
                            ],
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 28),

                // 3. Live Preview Card
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.visibility_outlined, size: 20, color: AppTheme.accent),
                            const SizedBox(width: 8),
                            Text(
                              i18n.t('settings.preview.title'),
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                                color: AppTheme.textPrimary,
                              ),
                            ),
                            const Spacer(),
                            _PillBadge(label: i18n.t('settings.preview.badge_ok'), color: AppTheme.success),
                            const SizedBox(width: 8),
                            _PillBadge(label: i18n.t('settings.preview.badge_mode'), color: AppTheme.primary),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          i18n.t('settings.preview.desc'),
                          style: TextStyle(fontSize: 12.5, color: AppTheme.textSecondary),
                        ),
                        const SizedBox(height: 16),
                        Wrap(
                          spacing: 12,
                          runSpacing: 12,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            ElevatedButton.icon(
                              onPressed: () {},
                              icon: const Icon(Icons.auto_awesome, size: 16),
                              label: Text(i18n.t('settings.preview.btn_primary')),
                            ),
                            OutlinedButton.icon(
                              onPressed: () {},
                              icon: const Icon(Icons.tune, size: 16),
                              label: Text(i18n.t('settings.preview.btn_secondary')),
                            ),
                            SizedBox(
                              width: 280,
                              child: TextField(
                                readOnly: true,
                                decoration: InputDecoration(
                                  isDense: true,
                                  labelText: i18n.t('settings.preview.input_label'),
                                  hintText: i18n.t('settings.preview.input_hint'),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _PillBadge extends StatelessWidget {
  final String label;
  final Color color;

  const _PillBadge({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: color),
      ),
    );
  }
}

class _SwatchDot extends StatelessWidget {
  final Color color;
  final Color? border;

  const _SwatchDot({required this.color, this.border});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 14,
      height: 14,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: border != null ? Border.all(color: border!) : null,
      ),
    );
  }
}
