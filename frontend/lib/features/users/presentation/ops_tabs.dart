import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// ignore: avoid_web_libraries_in_flutter
import 'dart:html' as html;
import '../../../core/constants/api_constants.dart';
import '../../../core/services/ops_service.dart';
import '../../../core/theme/app_theme.dart';

/// Tab 4 in UsersView: Machine-to-Machine Service Accounts (no MFA TOTP, rotatable tokens).
class ServiceAccountsTab extends StatefulWidget {
  const ServiceAccountsTab({super.key});

  @override
  State<ServiceAccountsTab> createState() => _ServiceAccountsTabState();
}

class _ServiceAccountsTabState extends State<ServiceAccountsTab> {
  final OpsService _ops = OpsService();
  List<Map<String, dynamic>> _accounts = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final data = await _ops.listServiceAccounts();
      final raw = data['service_accounts'];
      setState(() {
        _accounts = raw is List ? raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : [];
        _loading = false;
      });
    } catch (_) {
      setState(() => _loading = false);
    }
  }

  Future<void> _showOneTimeSecret(String name, String token) async {
    final mcpSnippet = '''{
  "mcpServers": {
    "sarrera": {
      "command": "python3",
      "args": ["services/mcp/server.py", "--transport", "stdio"],
      "env": {
        "SARRERA_BASE_URL": "${html.window.location.origin}",
        "SARRERA_API_TOKEN": "$token"
      }
    }
  }
}''';
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text('Token secreto de "$name" (solo visible una vez)'),
        content: SizedBox(
          width: 540,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Copia este token ahora. Sarrera solo guarda su hash SHA-256.', style: TextStyle(color: AppTheme.warning, fontSize: 12)),
              const SizedBox(height: 10),
              SelectableText(token, style: TextStyle(fontFamily: 'monospace', fontSize: 12, color: AppTheme.accent)),
              const SizedBox(height: 10),
              ElevatedButton.icon(
                onPressed: () => Clipboard.setData(ClipboardData(text: token)),
                icon: const Icon(Icons.copy, size: 15),
                label: const Text('Copiar token'),
              ),
              const Divider(height: 20),
              const Text('Snippet MCP (Claude Code / Cursor / Antigravity):', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(8)),
                child: SelectableText(mcpSnippet, style: const TextStyle(fontFamily: 'monospace', fontSize: 11)),
              ),
            ],
          ),
        ),
        actions: [
          ElevatedButton(onPressed: () => Navigator.pop(ctx), child: const Text('Entendido')),
        ],
      ),
    );
  }

  Future<void> _openCreateDialog() async {
    final nameCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final daysCtrl = TextEditingController(text: '90');
    String role = 'readonly';

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: const Text('Nueva Service Account (M2M)'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Nombre (ej. ci-mcp-readonly)')),
                const SizedBox(height: 10),
                TextField(controller: descCtrl, decoration: const InputDecoration(labelText: 'Descripción')),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: role,
                  decoration: const InputDecoration(labelText: 'Rol / Scopes por defecto'),
                  items: const [
                    DropdownMenuItem(value: 'readonly', child: Text('readonly (cluster, quotas, telemetry, reports, mcp:read)')),
                    DropdownMenuItem(value: 'operator', child: Text('operator (+ write:nodes, write:notifications, mcp:write)')),
                    DropdownMenuItem(value: 'admin', child: Text('admin (todos los scopes)')),
                  ],
                  onChanged: (v) => setLocal(() => role = v ?? 'readonly'),
                ),
                const SizedBox(height: 10),
                TextField(controller: daysCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Expiración (días, 0 = sin caducidad)')),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Crear')),
          ],
        ),
      ),
    );
    if (ok == true && nameCtrl.text.trim().isNotEmpty) {
      final res = await _ops.createServiceAccount({
        'name': nameCtrl.text.trim(),
        'description': descCtrl.text.trim(),
        'role': role,
        'expires_in_days': int.tryParse(daysCtrl.text.trim()) ?? 90,
      });
      await _load();
      if (mounted && res['token'] != null) {
        await _showOneTimeSecret(nameCtrl.text.trim(), res['token'].toString());
      }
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
                    Text('Service Accounts (Identidades M2M)', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
                    Text(
                      'Cuentas para CI/CD, bots y sarrera-mcp-server con scopes acotados y rotación de secretos (sin MFA TOTP).',
                      style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                    ),
                  ],
                ),
              ),
              IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
              const SizedBox(width: 8),
              ElevatedButton.icon(onPressed: _openCreateDialog, icon: const Icon(Icons.add, size: 16), label: const Text('Crear Cuenta')),
            ],
          ),
          const SizedBox(height: 16),
          if (_accounts.isEmpty)
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(color: AppTheme.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.surfaceBorder)),
              child: Text('No hay Service Accounts creadas todavía.', style: TextStyle(color: AppTheme.textMuted)),
            )
          else
            ..._accounts.map((acc) {
              final id = acc['id']?.toString() ?? '';
              final enabled = acc['enabled'] != false;
              final scopes = ((acc['scopes'] as List?) ?? []).map((e) => e.toString()).join(', ');
              return Card(
                color: AppTheme.surface,
                child: ListTile(
                  leading: Icon(Icons.badge_outlined, color: enabled ? AppTheme.primary : AppTheme.textMuted),
                  title: Text('${acc['name']} (${acc['role']})', style: TextStyle(fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
                  subtitle: Text(
                    'ID: $id · Prefijo: ${acc['token_prefix']} · Rotaciones: ${acc['rotations_count'] ?? 0}\nScopes: $scopes',
                    style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                  ),
                  isThreeLine: true,
                  trailing: Wrap(
                    spacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Switch(
                        value: enabled,
                        onChanged: (v) async {
                          await _ops.updateServiceAccount({'id': id, 'enabled': v});
                          await _load();
                        },
                      ),
                      IconButton(
                        tooltip: 'Rotar token',
                        icon: const Icon(Icons.autorenew, size: 18),
                        onPressed: () async {
                          final res = await _ops.rotateServiceAccount(id);
                          await _load();
                          if (mounted && res['token'] != null) {
                            await _showOneTimeSecret(acc['name']?.toString() ?? id, res['token'].toString());
                          }
                        },
                      ),
                      IconButton(
                        tooltip: 'Eliminar',
                        icon: Icon(Icons.delete_outline, size: 18, color: AppTheme.error),
                        onPressed: () async {
                          await _ops.deleteServiceAccount(id);
                          await _load();
                        },
                      ),
                    ],
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }
}

/// Tab 5 in UsersView: Asynchronous CSV Reports (Analytics -> Reports).
class AsyncReportsTab extends StatefulWidget {
  const AsyncReportsTab({super.key});

  @override
  State<AsyncReportsTab> createState() => _AsyncReportsTabState();
}

class _AsyncReportsTabState extends State<AsyncReportsTab> {
  final OpsService _ops = OpsService();
  List<Map<String, dynamic>> _reports = [];
  final Set<String> _selected = {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final data = await _ops.listReports();
      final raw = data['reports'];
      setState(() {
        _reports = raw is List ? raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : [];
        _selected.removeWhere((id) => !_reports.any((r) => r['id'] == id));
        _loading = false;
      });
    } catch (_) {
      setState(() => _loading = false);
    }
  }

  Future<void> _openCreateDialog() async {
    final nameCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final groupCtrl = TextEditingController();
    final startCtrl = TextEditingController();
    final endCtrl = TextEditingController();
    String reportType = 'token_consumption';
    String segmentBy = 'group';

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: const Text('Nuevo Informe CSV Asíncrono'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Nombre del informe')),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: reportType,
                    decoration: const InputDecoration(labelText: 'Tipo de informe'),
                    items: const [
                      DropdownMenuItem(value: 'token_consumption', child: Text('Consumo de Tokens (Langfuse)')),
                      DropdownMenuItem(value: 'efficiency_utilization', child: Text('Eficiencia y VRAM Ociosa')),
                      DropdownMenuItem(value: 'quota_fairness', child: Text('Equidad de Cuotas (Pools)')),
                      DropdownMenuItem(value: 'compliance_siem', child: Text('Auditoría SIEM SHA-256')),
                    ],
                    onChanged: (v) => setLocal(() => reportType = v ?? 'token_consumption'),
                  ),
                  const SizedBox(height: 10),
                  TextField(controller: descCtrl, decoration: const InputDecoration(labelText: 'Descripción (opcional)')),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(child: TextField(controller: groupCtrl, decoration: const InputDecoration(labelText: 'Filtro grupo/tier'))),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: segmentBy,
                          decoration: const InputDecoration(labelText: 'Segmentar por'),
                          items: const [
                            DropdownMenuItem(value: 'group', child: Text('Grupo')),
                            DropdownMenuItem(value: 'user', child: Text('Usuario')),
                          ],
                          onChanged: (v) => setLocal(() => segmentBy = v ?? 'group'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(child: TextField(controller: startCtrl, decoration: const InputDecoration(labelText: 'Fecha inicio (YYYY-MM-DD)'))),
                      const SizedBox(width: 10),
                      Expanded(child: TextField(controller: endCtrl, decoration: const InputDecoration(labelText: 'Fecha fin (YYYY-MM-DD)'))),
                    ],
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Generar Informe')),
          ],
        ),
      ),
    );
    if (ok == true && nameCtrl.text.trim().isNotEmpty) {
      await _ops.createReport({
        'name': nameCtrl.text.trim(),
        'report_type': reportType,
        'description': descCtrl.text.trim(),
        'group_filter': groupCtrl.text.trim(),
        'segment_by': segmentBy,
        'start_date': startCtrl.text.trim(),
        'end_date': endCtrl.text.trim(),
      });
      await Future.delayed(const Duration(milliseconds: 500));
      await _load();
    }
  }

  Color _statusColor(String st) {
    switch (st) {
      case 'ready':
        return AppTheme.success;
      case 'failed':
        return AppTheme.error;
      case 'processing':
        return AppTheme.warning;
      default:
        return AppTheme.primary;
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
                    Text('Informes CSV Asíncronos (Analytics)', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
                    Text(
                      'Exportaciones descargables de consumo, eficiencia VRAM, equidad de cuotas y cumplimiento SIEM.',
                      style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                    ),
                  ],
                ),
              ),
              if (_selected.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: () async {
                    await _ops.deleteReports(_selected.toList());
                    await _load();
                  },
                  icon: Icon(Icons.delete_outline, size: 16, color: AppTheme.error),
                  label: Text('Eliminar (${_selected.length})'),
                ),
              const SizedBox(width: 8),
              IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
              const SizedBox(width: 8),
              ElevatedButton.icon(onPressed: _openCreateDialog, icon: const Icon(Icons.add, size: 16), label: const Text('Nuevo Informe')),
            ],
          ),
          const SizedBox(height: 16),
          if (_reports.isEmpty)
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(color: AppTheme.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.surfaceBorder)),
              child: Text('No hay informes generados todavía.', style: TextStyle(color: AppTheme.textMuted)),
            )
          else
            ..._reports.map((r) {
              final id = r['id']?.toString() ?? '';
              final st = (r['status']?.toString() ?? 'pending').toLowerCase();
              final c = _statusColor(st);
              return Card(
                color: AppTheme.surface,
                child: CheckboxListTile(
                  value: _selected.contains(id),
                  onChanged: (v) {
                    setState(() {
                      if (v == true) {
                        _selected.add(id);
                      } else {
                        _selected.remove(id);
                      }
                    });
                  },
                  title: Row(
                    children: [
                      Expanded(child: Text(r['name']?.toString() ?? id, style: TextStyle(fontWeight: FontWeight.bold, color: AppTheme.textPrimary))),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(color: c.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(6)),
                        child: Text(st.toUpperCase(), style: TextStyle(color: c, fontWeight: FontWeight.bold, fontSize: 10)),
                      ),
                    ],
                  ),
                  subtitle: Text(
                    '${r['report_type']} · Filas: ${r['row_count'] ?? 0} · Creado: ${r['created_at_iso']} por ${r['created_by']}',
                    style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                  ),
                  secondary: IconButton(
                    tooltip: 'Descargar CSV',
                    icon: Icon(Icons.download_outlined, color: st == 'ready' ? AppTheme.accent : AppTheme.textMuted),
                    onPressed: st == 'ready'
                        ? () => html.AnchorElement(href: ApiConstants.reportDownloadUrl(id))
                          ..setAttribute('download', '')
                          ..click()
                        : null,
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }
}
