import 'package:flutter/material.dart';
import '../../../core/services/ops_service.dart';
import '../../../core/theme/app_theme.dart';

/// Tab 3 in NodesView: Node Pools & Deserved/Limit/Weight Tier Quotas.
class NodePoolsTab extends StatefulWidget {
  const NodePoolsTab({super.key});

  @override
  State<NodePoolsTab> createState() => _NodePoolsTabState();
}

class _NodePoolsTabState extends State<NodePoolsTab> {
  final OpsService _ops = OpsService();
  List<Map<String, dynamic>> _pools = [];
  List<Map<String, dynamic>> _availableHosts = [];
  List<Map<String, dynamic>> _unassignedHosts = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await _ops.listPools();
      final raw = data['pools'];
      final rawAvail = data['available_hosts'];
      final rawUnassigned = data['unassigned_hosts'];
      setState(() {
        _pools = raw is List ? raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : [];
        _availableHosts = rawAvail is List
            ? rawAvail.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
            : [];
        _unassignedHosts = rawUnassigned is List
            ? rawUnassigned.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
            : [];
        _loading = false;
      });
    } catch (e) {
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _openPoolDialog({Map<String, dynamic>? existing}) async {
    final idCtrl = TextEditingController(text: existing?['pool_id']?.toString() ?? '');
    final nameCtrl = TextEditingController(text: existing?['name']?.toString() ?? '');
    final descCtrl = TextEditingController(text: existing?['description']?.toString() ?? '');
    final vramCtrl = TextEditingController(text: (existing?['vram_per_node_gb'] ?? 24).toString());
    final hostsCtrl = TextEditingController(
      text: ((existing?['hosts'] as List?) ?? []).map((e) => e.toString()).join(', '),
    );
    String accel = existing?['accelerator_type']?.toString() ?? 'gpu';
    bool borrowing = existing?['enable_over_quota_borrowing'] != false;

    final rawQ = (existing?['tier_quotas'] as Map?) ?? {};
    int _qVal(String tid, String k, int def) {
      final m = rawQ[tid];
      if (m is Map && m[k] != null) return int.tryParse(m[k].toString()) ?? def;
      return def;
    }

    final premDes = TextEditingController(text: _qVal('tier-premium', 'deserved_slots', 4).toString());
    final premLim = TextEditingController(text: _qVal('tier-premium', 'limit_slots', 6).toString());
    final stdDes = TextEditingController(text: _qVal('tier-standard', 'deserved_slots', 2).toString());
    final stdLim = TextEditingController(text: _qVal('tier-standard', 'limit_slots', 4).toString());
    final basDes = TextEditingController(text: _qVal('tier-basic', 'deserved_slots', 0).toString());
    final basLim = TextEditingController(text: _qVal('tier-basic', 'limit_slots', 2).toString());

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: Text(existing == null ? 'Nuevo Node Pool' : 'Editar Node Pool'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: idCtrl,
                          enabled: existing == null,
                          decoration: const InputDecoration(labelText: 'Pool ID (ej. pool-rtx4090)'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          controller: nameCtrl,
                          decoration: const InputDecoration(labelText: 'Nombre'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: descCtrl,
                    decoration: const InputDecoration(labelText: 'Descripción'),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: accel,
                          decoration: const InputDecoration(labelText: 'Acelerador'),
                          items: const [
                            DropdownMenuItem(value: 'gpu', child: Text('GPU')),
                            DropdownMenuItem(value: 'cpu', child: Text('CPU')),
                            DropdownMenuItem(value: 'mixed', child: Text('Mixto')),
                          ],
                          onChanged: (v) => setLocal(() => accel = v ?? 'gpu'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          controller: vramCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'VRAM por nodo (GB)'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  if (_availableHosts.isNotEmpty) ...[
                    const Align(
                      alignment: Alignment.centerLeft,
                      child: Text('Seleccionar hosts descubiertos (clic para asignar)', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                    ),
                    const SizedBox(height: 6),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: _availableHosts.map((h) {
                          final hip = h['host']?.toString() ?? '';
                          final name = h['node_name']?.toString() ?? hip;
                          final online = h['reachable'] == true;
                          final currentList = hostsCtrl.text
                              .split(',')
                              .map((s) => s.trim())
                              .where((s) => s.isNotEmpty)
                              .toSet();
                          final selected = currentList.contains(hip);
                          return FilterChip(
                            selected: selected,
                            avatar: Icon(
                              Icons.circle,
                              size: 8,
                              color: online ? AppTheme.success : AppTheme.error,
                            ),
                            label: Text('$name ($hip)', style: const TextStyle(fontSize: 11)),
                            onSelected: (v) {
                              setLocal(() {
                                if (v) {
                                  currentList.add(hip);
                                } else {
                                  currentList.remove(hip);
                                }
                                hostsCtrl.text = currentList.join(', ');
                              });
                            },
                          );
                        }).toList(),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  TextField(
                    controller: hostsCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Hosts asignados (IPs separadas por coma)',
                      hintText: '192.168.252.47, 192.168.252.50',
                    ),
                  ),
                  const SizedBox(height: 10),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Permitir Over-Quota Borrowing y Reclaim'),
                    value: borrowing,
                    onChanged: (v) => setLocal(() => borrowing = v),
                  ),
                  const Divider(),
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: Text('Cuotas por Tier (Deserved / Limit slots)', style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
                  const SizedBox(height: 8),
                  _quotaRow('Tier Premium', premDes, premLim),
                  const SizedBox(height: 6),
                  _quotaRow('Tier Standard', stdDes, stdLim),
                  const SizedBox(height: 6),
                  _quotaRow('Tier Basic', basDes, basLim),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar')),
          ],
        ),
      ),
    );

    if (ok == true) {
      try {
        await _ops.savePool({
          'pool_id': idCtrl.text.trim(),
          'name': nameCtrl.text.trim(),
          'description': descCtrl.text.trim(),
          'accelerator_type': accel,
          'vram_per_node_gb': double.tryParse(vramCtrl.text.trim()) ?? 0.0,
          'hosts': hostsCtrl.text.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList(),
          'enable_over_quota_borrowing': borrowing,
          'tier_quotas': {
            'tier-premium': {
              'deserved_slots': int.tryParse(premDes.text.trim()) ?? 0,
              'limit_slots': int.tryParse(premLim.text.trim()) ?? 0,
              'over_quota_weight': 3.0,
            },
            'tier-standard': {
              'deserved_slots': int.tryParse(stdDes.text.trim()) ?? 0,
              'limit_slots': int.tryParse(stdLim.text.trim()) ?? 0,
              'over_quota_weight': 2.0,
            },
            'tier-basic': {
              'deserved_slots': int.tryParse(basDes.text.trim()) ?? 0,
              'limit_slots': int.tryParse(basLim.text.trim()) ?? 0,
              'over_quota_weight': 1.0,
            },
          },
        });
        await _load();
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Error guardando pool: $e'), backgroundColor: AppTheme.error),
          );
        }
      }
    }
  }

  Widget _quotaRow(String label, TextEditingController des, TextEditingController lim) {
    return Row(
      children: [
        SizedBox(width: 120, child: Text(label, style: TextStyle(fontSize: 13, color: AppTheme.textSecondary))),
        Expanded(
          child: TextField(
            controller: des,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Deserved', isDense: true),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: TextField(
            controller: lim,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Limit', isDense: true),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(child: Text('Error cargando Node Pools: $_error', style: TextStyle(color: AppTheme.error)));
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Node Pools & Cuotas Elásticas', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
                    Text(
                      'Agrupa hosts equivalentes y gestiona cuotas Deserved / Limit con préstamo Over-Quota y Reclaim.',
                      style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                    ),
                  ],
                ),
              ),
              IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
              const SizedBox(width: 8),
              ElevatedButton.icon(
                onPressed: () => _openPoolDialog(),
                icon: const Icon(Icons.add, size: 16),
                label: const Text('Nuevo Pool'),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Wrap(
            spacing: 16,
            runSpacing: 16,
            children: _pools.map((p) {
              final pid = p['pool_id']?.toString() ?? '';
              final accel = (p['accelerator_type']?.toString() ?? 'gpu').toUpperCase();
              final vram = p['vram_per_node_gb'] ?? 0;
              final hosts = ((p['hosts'] as List?) ?? []).map((e) => e.toString()).toList();
              final borrowing = p['enable_over_quota_borrowing'] != false;
              final tq = (p['tier_quotas'] as Map?) ?? {};
              final resolvedHosts = ((p['resolved_hosts'] as List?) ?? [])
                  .whereType<Map>()
                  .map((e) => Map<String, dynamic>.from(e))
                  .toList();
              return Container(
                width: 360,
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: AppTheme.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppTheme.surfaceBorder),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: (accel == 'GPU' ? AppTheme.primary : AppTheme.secondary).withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text('$accel · ${vram}GB', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppTheme.accent)),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            p['name']?.toString() ?? pid,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: AppTheme.textPrimary),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.edit_outlined, size: 18),
                          onPressed: () => _openPoolDialog(existing: p),
                        ),
                        IconButton(
                          icon: Icon(Icons.delete_outline, size: 18, color: AppTheme.error),
                          onPressed: () async {
                            await _ops.deletePool(pid);
                            await _load();
                          },
                        ),
                      ],
                    ),
                    Text(pid, style: TextStyle(fontSize: 11, color: AppTheme.textMuted, fontFamily: 'monospace')),
                    if ((p['description']?.toString() ?? '').isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(p['description'].toString(), style: TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
                    ],
                    const SizedBox(height: 10),
                    Text(
                      'Hosts en este pool (${resolvedHosts.length}) · ${hosts.isEmpty ? "Auto por rol" : "Asignación explícita"}:',
                      style: TextStyle(fontSize: 11, color: AppTheme.textSecondary, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 6),
                    if (resolvedHosts.isEmpty)
                      Text('Sin nodos activos asignados actualmente', style: TextStyle(fontSize: 11, color: AppTheme.textMuted))
                    else
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: resolvedHosts.map((rh) {
                          final online = rh['reachable'] == true;
                          final c = online ? AppTheme.success : AppTheme.error;
                          final mode = rh['explicit'] == true ? 'Explícito' : 'Auto';
                          return Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: c.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: c.withValues(alpha: 0.35)),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.circle, size: 7, color: c),
                                const SizedBox(width: 5),
                                Text(
                                  '${rh['node_name']} · ${rh['host']} · ${rh['models_count'] ?? 0} mod · $mode',
                                  style: TextStyle(fontSize: 10.5, color: AppTheme.textPrimary, fontWeight: FontWeight.w500),
                                ),
                              ],
                            ),
                          );
                        }).toList(),
                      ),
                    const SizedBox(height: 6),
                    Text(
                      'Over-Quota Borrowing: ${borrowing ? "Activo" : "Desactivado"}',
                      style: TextStyle(fontSize: 11, color: borrowing ? AppTheme.success : AppTheme.textMuted),
                    ),
                    const Divider(height: 18),
                    ...['tier-premium', 'tier-standard', 'tier-basic'].map((tid) {
                      final q = tq[tid] is Map ? tq[tid] as Map : {};
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(tid, style: TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
                            Text(
                              'Deserved ${q['deserved_slots'] ?? 0} / Limit ${q['limit_slots'] ?? 0}',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textPrimary),
                            ),
                          ],
                        ),
                      );
                    }),
                  ],
                ),
              );
            }).toList(),
          ),
          if (_unassignedHosts.isNotEmpty) ...[
            const SizedBox(height: 20),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppTheme.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppTheme.surfaceBorder),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Otros hosts detectados (Control Plane / Sin pool asignado)',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: AppTheme.textPrimary),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Nodos de gestión descubiertos sin motor Ollama/Magnitude activo. Puedes asignarlos explícitamente al editar un pool.',
                    style: TextStyle(fontSize: 11.5, color: AppTheme.textSecondary),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _unassignedHosts.map((uh) {
                      return Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: AppTheme.primary.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: AppTheme.primary.withValues(alpha: 0.35)),
                        ),
                        child: Text(
                          '${uh['node_name']} · ${uh['host']} · ${uh['role']}',
                          style: TextStyle(fontSize: 11.5, color: AppTheme.textPrimary, fontWeight: FontWeight.w600),
                        ),
                      );
                    }).toList(),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Tab 4 in NodesView: Model VRAM Sizing & Compatibility Calculator.
class VramSizingTab extends StatefulWidget {
  const VramSizingTab({super.key});

  @override
  State<VramSizingTab> createState() => _VramSizingTabState();
}

class _VramSizingTabState extends State<VramSizingTab> {
  final OpsService _ops = OpsService();
  final _modelCtrl = TextEditingController(text: 'qwen2.5-coder:32b');
  final _paramsCtrl = TextEditingController();
  String _quant = 'AUTO';
  int _ctx = 8192;
  String _kvDtype = 'fp16';
  Map<String, dynamic>? _result;
  bool _loading = false;

  Future<void> _calculate() async {
    setState(() => _loading = true);
    try {
      final res = await _ops.estimateModelVram({
        'model_name': _modelCtrl.text.trim(),
        if (_paramsCtrl.text.trim().isNotEmpty) 'params_b': double.tryParse(_paramsCtrl.text.trim()),
        'quantization': _quant,
        'context_length': _ctx,
        'kv_cache_dtype': _kvDtype,
      });
      setState(() => _result = res);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error calculando VRAM: $e'), backgroundColor: AppTheme.error),
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _calculate();
  }

  Color _verdictColor(String v) {
    switch (v) {
      case 'FITS_PURE_VRAM':
        return AppTheme.success;
      case 'PARTIAL_CPU_OFFLOAD':
        return AppTheme.warning;
      case 'INSUFFICIENT_VRAM':
        return AppTheme.error;
      default:
        return AppTheme.textMuted;
    }
  }

  @override
  Widget build(BuildContext context) {
    final bd = (_result?['breakdown_gb'] as Map?) ?? {};
    final poolCompat = ((_result?['pool_compatibility'] as List?) ?? []).whereType<Map>().toList();
    final hostCompat = ((_result?['host_compatibility'] as List?) ?? []).whereType<Map>().toList();

    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Calculadora de Sizing VRAM', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
          Text(
            'Estima el consumo de memoria (pesos + KV Cache + overhead) antes de ejecutar ollama pull o publicar una ruta.',
            style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.surfaceBorder),
            ),
            child: Wrap(
              spacing: 12,
              runSpacing: 12,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 240,
                  child: TextField(
                    controller: _modelCtrl,
                    decoration: const InputDecoration(labelText: 'Modelo (ej. llama3.3:70b)', isDense: true),
                  ),
                ),
                SizedBox(
                  width: 130,
                  child: TextField(
                    controller: _paramsCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Params (B, opc.)', isDense: true),
                  ),
                ),
                SizedBox(
                  width: 140,
                  child: DropdownButtonFormField<String>(
                    value: _quant,
                    decoration: const InputDecoration(labelText: 'Cuantización', isDense: true),
                    items: const ['AUTO', 'Q4_K_M', 'Q5_K_M', 'Q6_K', 'Q8_0', 'FP16']
                        .map((q) => DropdownMenuItem(value: q, child: Text(q)))
                        .toList(),
                    onChanged: (v) => setState(() => _quant = v ?? 'AUTO'),
                  ),
                ),
                SizedBox(
                  width: 130,
                  child: DropdownButtonFormField<int>(
                    value: _ctx,
                    decoration: const InputDecoration(labelText: 'Contexto', isDense: true),
                    items: const [4096, 8192, 16384, 32768, 65536]
                        .map((c) => DropdownMenuItem(value: c, child: Text('${c ~/ 1024}K')))
                        .toList(),
                    onChanged: (v) => setState(() => _ctx = v ?? 8192),
                  ),
                ),
                SizedBox(
                  width: 130,
                  child: DropdownButtonFormField<String>(
                    value: _kvDtype,
                    decoration: const InputDecoration(labelText: 'KV Cache', isDense: true),
                    items: const ['fp16', 'fp8', 'q4']
                        .map((k) => DropdownMenuItem(value: k, child: Text(k.toUpperCase())))
                        .toList(),
                    onChanged: (v) => setState(() => _kvDtype = v ?? 'fp16'),
                  ),
                ),
                ElevatedButton.icon(
                  onPressed: _loading ? null : _calculate,
                  icon: const Icon(Icons.calculate_outlined, size: 16),
                  label: const Text('Calcular'),
                ),
              ],
            ),
          ),
          if (_result != null) ...[
            const SizedBox(height: 18),
            Wrap(
              spacing: 14,
              runSpacing: 14,
              children: [
                _metricCard('VRAM Total', '${bd['total_vram_gb'] ?? 0} GB', AppTheme.primary),
                _metricCard('Pesos (${_result!['quantization']})', '${bd['weights_gb'] ?? 0} GB', AppTheme.secondary),
                _metricCard('KV Cache (${_ctx ~/ 1024}K)', '${bd['kv_cache_gb'] ?? 0} GB', AppTheme.accent),
                _metricCard('Overhead CUDA', '${bd['overhead_gb'] ?? 0} GB', AppTheme.textMuted),
                _metricCard('Pool Recomendado', (_result!['recommended_pool']?.toString().isNotEmpty == true) ? _result!['recommended_pool'].toString() : 'Sin GPU suficiente', AppTheme.success),
              ],
            ),
            const SizedBox(height: 20),
            Text('Compatibilidad por Node Pool', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
            const SizedBox(height: 8),
            ...poolCompat.map((p) {
              final v = p['verdict']?.toString() ?? 'CPU_ONLY';
              final c = _verdictColor(v);
              return Card(
                color: AppTheme.surface,
                child: ListTile(
                  title: Text(p['name']?.toString() ?? '', style: TextStyle(color: AppTheme.textPrimary, fontWeight: FontWeight.w600)),
                  subtitle: Text('Capacidad: ${p['vram_per_node_gb']} GB/nodo · Margen: ${p['headroom_gb']} GB', style: TextStyle(color: AppTheme.textSecondary, fontSize: 12)),
                  trailing: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(color: c.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(6)),
                    child: Text(v, style: TextStyle(color: c, fontWeight: FontWeight.bold, fontSize: 11)),
                  ),
                ),
              );
            }),
            if (hostCompat.isNotEmpty) ...[
              const SizedBox(height: 16),
              Text('Compatibilidad por Host Descubierto', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
              const SizedBox(height: 8),
              ...hostCompat.map((h) {
                final v = h['verdict']?.toString() ?? 'CPU_ONLY';
                final c = _verdictColor(v);
                return Card(
                  color: AppTheme.surface,
                  child: ListTile(
                    title: Text('${h['node_name']} (${h['host']})', style: TextStyle(color: AppTheme.textPrimary)),
                    subtitle: Text('Pool: ${h['pool_id']} · ${h['available_vram_gb']} GB · Margen: ${h['headroom_gb']} GB', style: TextStyle(color: AppTheme.textSecondary, fontSize: 12)),
                    trailing: Text(v, style: TextStyle(color: c, fontWeight: FontWeight.bold, fontSize: 11)),
                  ),
                );
              }),
            ],
          ],
        ],
      ),
    );
  }

  Widget _metricCard(String label, String value, Color color) {
    return Container(
      width: 190,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
          const SizedBox(height: 4),
          Text(value, style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: color)),
        ],
      ),
    );
  }
}
