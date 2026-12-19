import 'package:flutter/material.dart';
import '../../../core/services/ops_service.dart';
import '../../../core/theme/app_theme.dart';

/// Run:ai-inspired Dashboard v2 section: Global Filter Bar, per-pool Cluster Health
/// verdicts (HEALTHY / DEGRADED / STUCK), Idle Loaded VRAM, and Tier Efficiency Ranking.
class DashboardEfficiencySection extends StatefulWidget {
  const DashboardEfficiencySection({super.key});

  @override
  State<DashboardEfficiencySection> createState() => _DashboardEfficiencySectionState();
}

class _DashboardEfficiencySectionState extends State<DashboardEfficiencySection> {
  final OpsService _ops = OpsService();
  String _timeRange = '24h';
  String _poolFilter = 'all';
  String _tierFilter = 'all';
  Map<String, dynamic>? _health;
  Map<String, dynamic>? _eff;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final results = await Future.wait([
        _ops.getClusterHealth(),
        _ops.getEfficiency(),
      ]);
      if (mounted) {
        setState(() {
          _health = results[0];
          _eff = results[1];
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Color _verdictColor(String v) {
    switch (v) {
      case 'HEALTHY':
      case 'WELL_UTILIZED':
        return AppTheme.success;
      case 'DEGRADED':
      case 'UNDER_UTILIZED':
        return AppTheme.warning;
      case 'STUCK':
        return AppTheme.error;
      default:
        return AppTheme.textMuted;
    }
  }

  @override
  Widget build(BuildContext context) {
    final allPools = ((_health?['pools'] as List?) ?? []).whereType<Map>().toList();
    final pools = _poolFilter == 'all'
        ? allPools
        : allPools.where((p) => p['pool_id']?.toString() == _poolFilter).toList();
    final poolOptions = ['all', ...allPools.map((p) => p['pool_id']?.toString() ?? '').where((e) => e.isNotEmpty)];

    final idleModels = ((_eff?['idle_models'] as List?) ?? []).whereType<Map>().where((m) {
      if (_poolFilter != 'all' && m['pool_id']?.toString() != _poolFilter) return false;
      return true;
    }).toList();

    final ranking = ((_eff?['org_unit_efficiency_ranking'] as List?) ?? []).whereType<Map>().where((r) {
      if (_tierFilter != 'all' && r['tier_id']?.toString() != _tierFilter) return false;
      return true;
    }).toList();

    final overallVerdict = _health?['verdict']?.toString() ?? 'HEALTHY';
    final overallColor = _verdictColor(overallVerdict);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Global Filter Bar
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: AppTheme.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppTheme.surfaceBorder),
          ),
          child: Wrap(
            spacing: 14,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.filter_list, size: 18, color: AppTheme.accent),
                  const SizedBox(width: 6),
                  Text('Filtros Globales', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: AppTheme.textPrimary)),
                ],
              ),
              DropdownButton<String>(
                value: _timeRange,
                underline: const SizedBox.shrink(),
                items: const ['1h', '24h', '7d', '30d'].map((t) => DropdownMenuItem(value: t, child: Text('Ventana: $t', style: const TextStyle(fontSize: 12)))).toList(),
                onChanged: (v) => setState(() => _timeRange = v ?? '24h'),
              ),
              DropdownButton<String>(
                value: poolOptions.contains(_poolFilter) ? _poolFilter : 'all',
                underline: const SizedBox.shrink(),
                items: poolOptions
                    .map((p) => DropdownMenuItem(value: p, child: Text(p == 'all' ? 'Pool: Todos' : 'Pool: $p', style: const TextStyle(fontSize: 12))))
                    .toList(),
                onChanged: (v) => setState(() => _poolFilter = v ?? 'all'),
              ),
              DropdownButton<String>(
                value: _tierFilter,
                underline: const SizedBox.shrink(),
                items: const ['all', 'tier-premium', 'tier-standard', 'tier-basic']
                    .map((t) => DropdownMenuItem(value: t, child: Text(t == 'all' ? 'Tier: Todos' : t, style: const TextStyle(fontSize: 12))))
                    .toList(),
                onChanged: (v) => setState(() => _tierFilter = v ?? 'all'),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(color: overallColor.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(6)),
                child: Text('CLÚSTER: $overallVerdict', style: TextStyle(color: overallColor, fontWeight: FontWeight.bold, fontSize: 11)),
              ),
              IconButton(onPressed: _load, icon: const Icon(Icons.refresh, size: 18), tooltip: 'Actualizar métricas de eficiencia'),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (_loading)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator()),
          )
        else ...[
          // Cluster Health Verdicts by Node Pool
          if (pools.isNotEmpty) ...[
            Text('Salud por Node Pool (HEALTHY / DEGRADED / STUCK)', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: pools.map((p) {
                final v = p['verdict']?.toString() ?? 'HEALTHY';
                final c = _verdictColor(v);
                return Container(
                  width: 290,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppTheme.surface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: c.withValues(alpha: 0.45)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Flexible(
                            child: Text(p['name']?.toString() ?? p['pool_id']?.toString() ?? '', overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
                          ),
                          Text(v, style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: c)),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Nodos: ${p['reachable_nodes']}/${p['total_nodes']} · Slots libres: ${p['free_slots']}/${p['total_slots']}',
                        style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                      ),
                      Text(
                        'Blocker: ${p['dominant_blocker'] ?? 'none'}',
                        style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
            const SizedBox(height: 16),
          ],
          // Idle Allocated VRAM + Efficiency Ranking side by side
          LayoutBuilder(
            builder: (ctx, constraints) {
              final narrow = constraints.maxWidth < 780;
              final idleCard = Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(color: AppTheme.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.surfaceBorder)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('VRAM Ociosa (Modelos Cargados sin Tráfico)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: AppTheme.textPrimary)),
                        Text(
                          '${_eff?['idle_vram_gb'] ?? 0} / ${_eff?['total_loaded_vram_gb'] ?? 0} GB (${_eff?['vram_waste_percent'] ?? 0}%)',
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.warning),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    if (idleModels.isEmpty)
                      Text('No hay modelos ociosos ocupando VRAM por encima del umbral.', style: TextStyle(fontSize: 12, color: AppTheme.success))
                    else
                      ...idleModels.take(5).map((m) => Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(child: Text('${m['node_name']} · ${m['model']}', style: const TextStyle(fontSize: 12), overflow: TextOverflow.ellipsis)),
                                Text('${m['vram_gb']} GB · ${m['idle_seconds']}s idle', style: TextStyle(fontSize: 11, color: AppTheme.warning, fontWeight: FontWeight.w600)),
                              ],
                            ),
                          )),
                  ],
                ),
              );

              final rankCard = Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(color: AppTheme.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.surfaceBorder)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Ranking de Eficiencia por Tier', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: AppTheme.textPrimary)),
                    const SizedBox(height: 10),
                    if (ranking.isEmpty)
                      Text('Sin datos de uso todavía.', style: TextStyle(fontSize: 12, color: AppTheme.textMuted))
                    else
                      ...ranking.map((r) {
                        final cls = r['classification']?.toString() ?? 'IDLE';
                        final c = _verdictColor(cls);
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            children: [
                              SizedBox(width: 110, child: Text(r['tier_id']?.toString() ?? '', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600))),
                              Expanded(
                                child: LinearProgressIndicator(
                                  value: ((double.tryParse((r['utilization_avg_pct'] ?? 0).toString()) ?? 0) / 100.0).clamp(0.0, 1.0),
                                  backgroundColor: AppTheme.surfaceBorder,
                                  color: c,
                                  minHeight: 6,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Text('${r['utilization_avg_pct']}% · $cls', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: c)),
                            ],
                          ),
                        );
                      }),
                  ],
                ),
              );

              if (narrow) {
                return Column(children: [idleCard, const SizedBox(height: 12), rankCard]);
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: idleCard),
                  const SizedBox(width: 14),
                  Expanded(child: rankCard),
                ],
              );
            },
          ),
        ],
      ],
    );
  }
}
