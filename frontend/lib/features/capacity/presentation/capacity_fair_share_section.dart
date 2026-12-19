import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/services/ops_service.dart';
import '../../../core/theme/app_theme.dart';

/// Run:ai-inspired Capacity v2 section: P50/P95/P99 Queue Wait Distribution +
/// Fair-Share Quota Matrix (Deserved / Allocated / Limit, STARVED vs BORROWING & Reclaim).
class CapacityFairShareSection extends ConsumerStatefulWidget {
  const CapacityFairShareSection({super.key});

  @override
  ConsumerState<CapacityFairShareSection> createState() => _CapacityFairShareSectionState();
}

class _CapacityFairShareSectionState extends ConsumerState<CapacityFairShareSection> {
  final OpsService _ops = OpsService();
  Map<String, dynamic>? _eff;
  Map<String, dynamic>? _fairness;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final res = await Future.wait([
        _ops.getEfficiency(),
        _ops.getQuotaFairness(),
      ]);
      if (mounted) {
        setState(() {
          _eff = res[0];
          _fairness = res[1];
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Color _quotaColor(String status) {
    switch (status) {
      case 'STARVED':
        return AppTheme.error;
      case 'BORROWING':
        return AppTheme.warning;
      case 'BALANCED':
        return AppTheme.success;
      default:
        return AppTheme.textMuted;
    }
  }

  @override
  Widget build(BuildContext context) {
    final qosAsync = ref.watch(qosStatusProvider);
    final qosCfg = (qosAsync.value?['config'] as Map?) ?? {};
    final borrowingOn = qosCfg['enable_over_quota_borrowing'] != false;

    final waitGlobal = ((_eff?['wait_time_distribution'] as Map?)?['global'] as Map?) ?? {};
    final buckets = (waitGlobal['buckets'] as Map?) ?? {};
    final pools = ((_fairness?['pools'] as List?) ?? []).whereType<Map>().toList();
    final alerts = ((_fairness?['fairness_alerts'] as List?) ?? []).whereType<Map>().toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: 36),
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Fair-Share Borrowing, Reclaim & Percentiles de Cola', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
                  Text(
                    'Deserved vs Allocated vs Limit por Node Pool y tiempos reales de espera en cola (P50 / P95 / P99).',
                    style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                  ),
                ],
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Over-Quota Reclaim', style: TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
                Switch(
                  value: borrowingOn,
                  onChanged: (v) async {
                    await ref.read(qosStatusProvider.notifier).updateConfig({'enable_over_quota_borrowing': v});
                    await _load();
                  },
                ),
              ],
            ),
            IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
          ],
        ),
        const SizedBox(height: 14),
        if (_loading)
          const Center(child: CircularProgressIndicator())
        else ...[
          // P50 / P95 / P99 Wait Time Distribution Card
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(color: AppTheme.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.surfaceBorder)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 20,
                  runSpacing: 8,
                  children: [
                    Text('Muestras: ${waitGlobal['count'] ?? 0}', style: TextStyle(fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
                    Text('Avg: ${waitGlobal['avg_ms'] ?? 0} ms', style: TextStyle(color: AppTheme.textSecondary)),
                    Text('P50: ${waitGlobal['p50_ms'] ?? 0} ms', style: TextStyle(color: AppTheme.primary, fontWeight: FontWeight.bold)),
                    Text('P95: ${waitGlobal['p95_ms'] ?? 0} ms', style: TextStyle(color: AppTheme.warning, fontWeight: FontWeight.bold)),
                    Text('P99: ${waitGlobal['p99_ms'] ?? 0} ms', style: TextStyle(color: AppTheme.error, fontWeight: FontWeight.bold)),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: ['<1s', '1-5s', '5-15s', '15-60s', '>60s'].map((b) {
                    return Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(8)),
                      child: Text('$b: ${buckets[b] ?? 0}', style: TextStyle(fontSize: 12, color: AppTheme.textPrimary)),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
          if (alerts.isNotEmpty) ...[
            const SizedBox(height: 12),
            ...alerts.map((a) => Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppTheme.warning.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppTheme.warning.withValues(alpha: 0.45)),
                  ),
                  child: Text(
                    '⚠️ [${a['pool_name']}] ${a['recommendation']}',
                    style: TextStyle(fontSize: 12, color: AppTheme.textPrimary),
                  ),
                )),
          ],
          const SizedBox(height: 14),
          // Fair-Share Matrix per Pool
          ...pools.map((p) {
            final quotas = ((p['quotas'] as List?) ?? []).whereType<Map>().toList();
            return Card(
              color: AppTheme.surface,
              margin: const EdgeInsets.only(bottom: 12),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          '${p['name']} (${p['active_slots']}/${p['total_slots']} slots activos)',
                          style: TextStyle(fontWeight: FontWeight.bold, color: AppTheme.textPrimary),
                        ),
                        if (p['over_subscribed'] == true)
                          Text('OVER-SUBSCRIBED', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppTheme.error))
                        else
                          Text('Reclamables: ${p['reclaimable_slots'] ?? 0}', style: TextStyle(fontSize: 11, color: AppTheme.accent)),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      children: quotas.map((q) {
                        final st = q['status']?.toString() ?? 'IDLE';
                        final c = _quotaColor(st);
                        return Container(
                          width: 240,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.black12,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: c.withValues(alpha: 0.45)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(q['tier_id']?.toString() ?? '', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                                  Text(st, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 10, color: c)),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Deserved: ${q['deserved_slots']} · Alloc: ${q['allocated_slots']} · Limit: ${q['limit_slots']}',
                                style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                              ),
                              Text(
                                'Over: ${q['over_quota_used']} · Déficit: ${q['deficit']} · Cola: ${q['pending_requests']}',
                                style: TextStyle(fontSize: 10, color: AppTheme.textMuted),
                              ),
                            ],
                          ),
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
            );
          }),
        ],
      ],
    );
  }
}
