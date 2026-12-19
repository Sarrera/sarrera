import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/providers/preferences_provider.dart';
import '../../../core/services/ops_service.dart';
import '../../../core/theme/app_theme.dart';

/// Displays active global system notification banners published by admins.
class SystemBannersBar extends ConsumerStatefulWidget {
  const SystemBannersBar({super.key});

  @override
  ConsumerState<SystemBannersBar> createState() => _SystemBannersBarState();
}

class _SystemBannersBarState extends ConsumerState<SystemBannersBar> {
  final OpsService _ops = OpsService();
  List<Map<String, dynamic>> _banners = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final list = await _ops.listBanners(activeOnly: true);
      if (mounted) setState(() => _banners = list);
    } catch (_) {
      // Non-blocking: banners fail silently if auth endpoint is temporarily unavailable
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(preferencesProvider);
    final visible = _banners.where((b) {
      final id = b['id']?.toString() ?? '';
      return !prefs.dismissedBannerIds.contains(id);
    }).toList();
    if (visible.isEmpty) return const SizedBox.shrink();

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: visible.map((b) {
        final id = b['id']?.toString() ?? '';
        final sev = (b['severity']?.toString() ?? 'info').toLowerCase();
        final dismissible = b['dismissible'] != false;
        final color = sev == 'critical'
            ? AppTheme.error
            : (sev == 'warning' ? AppTheme.warning : AppTheme.primary);
        final icon = sev == 'critical'
            ? Icons.error_outline
            : (sev == 'warning' ? Icons.warning_amber_rounded : Icons.campaign_outlined);

        return Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.14),
            border: Border(bottom: BorderSide(color: color.withValues(alpha: 0.45))),
          ),
          child: Row(
            children: [
              Icon(icon, color: color, size: 18),
              const SizedBox(width: 10),
              Expanded(
                child: Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if ((b['title']?.toString() ?? '').isNotEmpty)
                      Text(
                        b['title'].toString(),
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: AppTheme.textPrimary),
                      ),
                    Text(
                      b['message']?.toString() ?? '',
                      style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                    ),
                  ],
                ),
              ),
              if (dismissible)
                TextButton.icon(
                  onPressed: () => ref.read(preferencesProvider.notifier).dismissBanner(id),
                  icon: Icon(Icons.close, size: 14, color: AppTheme.textSecondary),
                  label: Text(
                    'No mostrar',
                    style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                  ),
                ),
            ],
          ),
        );
      }).toList(),
    );
  }
}
