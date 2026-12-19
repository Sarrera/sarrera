import 'dart:convert';
import 'package:flutter/material.dart';
import '../../../core/services/ops_service.dart';
import '../../../core/theme/app_theme.dart';

/// Tab 4 in GuardrailsView: 3-Layer Governance Policies (Rules / Defaults / Imposed Assets).
class GovernancePoliciesTab extends StatefulWidget {
  const GovernancePoliciesTab({super.key});

  @override
  State<GovernancePoliciesTab> createState() => _GovernancePoliciesTabState();
}

class _GovernancePoliciesTabState extends State<GovernancePoliciesTab> {
  final OpsService _ops = OpsService();
  List<Map<String, dynamic>> _policies = [];
  bool _loading = true;

  final _evalUser = TextEditingController(text: 'alice');
  final _evalGroups = TextEditingController(text: 'finance');
  final _evalTier = TextEditingController(text: 'tier-standard');
  Map<String, dynamic>? _evalResult;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final data = await _ops.listPolicies();
      final raw = data['policies'];
      setState(() {
        _policies = raw is List ? raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : [];
        _loading = false;
      });
    } catch (_) {
      setState(() => _loading = false);
    }
  }

  Future<void> _evaluate() async {
    final res = await _ops.evaluatePolicy({
      'user_id': _evalUser.text.trim(),
      'group_ids': _evalGroups.text.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList(),
      'tier_id': _evalTier.text.trim(),
    });
    setState(() => _evalResult = res);
  }

  Future<void> _openDialog({Map<String, dynamic>? existing}) async {
    final rules = (existing?['rules'] as Map?) ?? {};
    final defs = (existing?['defaults'] as Map?) ?? {};
    final imp = (existing?['imposed_assets'] as Map?) ?? {};

    final nameCtrl = TextEditingController(text: existing?['name']?.toString() ?? '');
    final scopeCtrl = TextEditingController(text: existing?['scope']?.toString() ?? 'global');
    final maxTokCtrl = TextEditingController(text: (rules['max_tokens_cap'] ?? '').toString());
    final maxTempCtrl = TextEditingController(text: (rules['max_temperature'] ?? '').toString());
    final forbCtrl = TextEditingController(text: ((rules['forbidden_models'] as List?) ?? []).join(', '));
    final maxStepsCtrl = TextEditingController(text: (rules['max_agent_steps'] ?? '').toString());
    final defModelCtrl = TextEditingController(text: defs['default_model']?.toString() ?? '');
    final defTempCtrl = TextEditingController(text: (defs['default_temperature'] ?? '').toString());
    final defTokCtrl = TextEditingController(text: (defs['default_max_tokens'] ?? '').toString());
    final impSpCtrl = TextEditingController(text: imp['imposed_system_prompt']?.toString() ?? '');
    final impMcpCtrl = TextEditingController(text: ((imp['imposed_mcp_connectors'] as List?) ?? []).join(', '));
    final impDlpCtrl = TextEditingController(text: imp['imposed_dlp_preset']?.toString() ?? '');

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(existing == null ? 'Nueva Política (3 Capas)' : 'Editar Política'),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Nombre')),
                const SizedBox(height: 8),
                TextField(controller: scopeCtrl, decoration: const InputDecoration(labelText: 'Scope (global | group:<id> | tier:<id> | user:<id>)')),
                const Divider(height: 20),
                const Text('Capa 1 — Rules (Restricciones duras)', style: TextStyle(fontWeight: FontWeight.bold)),
                Row(
                  children: [
                    Expanded(child: TextField(controller: maxTokCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Max tokens cap'))),
                    const SizedBox(width: 8),
                    Expanded(child: TextField(controller: maxTempCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Max temperature'))),
                    const SizedBox(width: 8),
                    Expanded(child: TextField(controller: maxStepsCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Max agent steps'))),
                  ],
                ),
                TextField(controller: forbCtrl, decoration: const InputDecoration(labelText: 'Modelos prohibidos (coma)')),
                const Divider(height: 20),
                const Text('Capa 2 — Defaults (Valores sugeridos)', style: TextStyle(fontWeight: FontWeight.bold)),
                Row(
                  children: [
                    Expanded(child: TextField(controller: defModelCtrl, decoration: const InputDecoration(labelText: 'Default model'))),
                    const SizedBox(width: 8),
                    Expanded(child: TextField(controller: defTempCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Default temp'))),
                    const SizedBox(width: 8),
                    Expanded(child: TextField(controller: defTokCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Default tokens'))),
                  ],
                ),
                const Divider(height: 20),
                const Text('Capa 3 — Imposed Assets (Inyección obligatoria)', style: TextStyle(fontWeight: FontWeight.bold)),
                TextField(controller: impSpCtrl, maxLines: 2, decoration: const InputDecoration(labelText: 'System Prompt impuesto')),
                TextField(controller: impMcpCtrl, decoration: const InputDecoration(labelText: 'Conectores MCP impuestos (coma)')),
                TextField(controller: impDlpCtrl, decoration: const InputDecoration(labelText: 'Preset DLP impuesto (ej. strict_eu)')),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar')),
        ],
      ),
    );
    if (ok == true && nameCtrl.text.trim().isNotEmpty) {
      await _ops.savePolicy({
        if (existing?['id'] != null) 'id': existing!['id'],
        'name': nameCtrl.text.trim(),
        'scope': scopeCtrl.text.trim(),
        'enabled': true,
        'rules': {
          if (maxTokCtrl.text.trim().isNotEmpty) 'max_tokens_cap': int.tryParse(maxTokCtrl.text.trim()),
          if (maxTempCtrl.text.trim().isNotEmpty) 'max_temperature': double.tryParse(maxTempCtrl.text.trim()),
          if (maxStepsCtrl.text.trim().isNotEmpty) 'max_agent_steps': int.tryParse(maxStepsCtrl.text.trim()),
          'forbidden_models': forbCtrl.text.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList(),
        },
        'defaults': {
          'default_model': defModelCtrl.text.trim(),
          if (defTempCtrl.text.trim().isNotEmpty) 'default_temperature': double.tryParse(defTempCtrl.text.trim()),
          if (defTokCtrl.text.trim().isNotEmpty) 'default_max_tokens': int.tryParse(defTokCtrl.text.trim()),
        },
        'imposed_assets': {
          'imposed_system_prompt': impSpCtrl.text.trim(),
          'imposed_mcp_connectors': impMcpCtrl.text.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList(),
          'imposed_dlp_preset': impDlpCtrl.text.trim(),
        },
      });
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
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
                    Text('Políticas de Gobernanza en 3 Capas', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
                    Text(
                      'Rules (duras) · Defaults (modificables) · Imposed Assets (inyectados) aplicados en chat, IDEs, cURL y agentes.',
                      style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                    ),
                  ],
                ),
              ),
              IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
              const SizedBox(width: 8),
              ElevatedButton.icon(onPressed: () => _openDialog(), icon: const Icon(Icons.add, size: 16), label: const Text('Nueva Política')),
            ],
          ),
          const SizedBox(height: 16),
          ..._policies.map((p) {
            final rules = (p['rules'] as Map?) ?? {};
            final imp = (p['imposed_assets'] as Map?) ?? {};
            return Card(
              color: AppTheme.surface,
              child: ListTile(
                title: Row(
                  children: [
                    Text(p['name']?.toString() ?? '', style: TextStyle(fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(color: AppTheme.primary.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(6)),
                      child: Text(p['scope']?.toString() ?? 'global', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppTheme.accent)),
                    ),
                  ],
                ),
                subtitle: Text(
                  'max_tokens=${rules['max_tokens_cap'] ?? '-'} · max_temp=${rules['max_temperature'] ?? '-'} · prohibidos=${((rules['forbidden_models'] as List?) ?? []).join(",")} · dlp_impuesto=${imp['imposed_dlp_preset'] ?? '-'}',
                  style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                ),
                trailing: Wrap(
                  children: [
                    IconButton(icon: const Icon(Icons.edit_outlined, size: 18), onPressed: () => _openDialog(existing: p)),
                    IconButton(
                      icon: Icon(Icons.delete_outline, size: 18, color: AppTheme.error),
                      onPressed: () async {
                        await _ops.deletePolicy(p['id'].toString());
                        await _load();
                      },
                    ),
                  ],
                ),
              ),
            );
          }),
          const SizedBox(height: 20),
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(color: AppTheme.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.surfaceBorder)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Simulador de Política Efectiva (Dry-Run)', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(width: 160, child: TextField(controller: _evalUser, decoration: const InputDecoration(labelText: 'user_id', isDense: true))),
                    SizedBox(width: 200, child: TextField(controller: _evalGroups, decoration: const InputDecoration(labelText: 'groups (coma)', isDense: true))),
                    SizedBox(width: 160, child: TextField(controller: _evalTier, decoration: const InputDecoration(labelText: 'tier_id', isDense: true))),
                    ElevatedButton.icon(onPressed: _evaluate, icon: const Icon(Icons.play_arrow, size: 16), label: const Text('Evaluar')),
                  ],
                ),
                if (_evalResult != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(8)),
                    child: SelectableText(
                      const JsonEncoder.withIndent('  ').convert(_evalResult),
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
