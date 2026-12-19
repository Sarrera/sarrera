import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// ignore: avoid_web_libraries_in_flutter
import 'dart:html' as html;
import '../../../core/services/ops_service.dart';
import '../../../core/theme/app_theme.dart';

/// Settings Tab 1: SMTP, Slack/Webhooks & Global System Banners.
class NotificationsBannersTab extends StatefulWidget {
  const NotificationsBannersTab({super.key});

  @override
  State<NotificationsBannersTab> createState() => _NotificationsBannersTabState();
}

class _NotificationsBannersTabState extends State<NotificationsBannersTab> {
  final OpsService _ops = OpsService();
  bool _loading = true;
  bool _smtpEnabled = false;
  bool _smtpTls = true;
  String _smtpAuth = 'login';
  final _smtpHost = TextEditingController();
  final _smtpPort = TextEditingController(text: '587');
  final _smtpUser = TextEditingController();
  final _smtpPass = TextEditingController();
  final _smtpFrom = TextEditingController(text: 'sarrera@sarrera.local');
  final _smtpRecipient = TextEditingController();
  String? _smtpResult;

  List<Map<String, dynamic>> _webhooks = [];
  List<Map<String, dynamic>> _banners = [];
  List<Map<String, dynamic>> _deliveryLog = [];

  final _bnrTitle = TextEditingController();
  final _bnrMsg = TextEditingController();
  final _bnrHours = TextEditingController(text: '24');
  String _bnrSev = 'info';
  bool _bnrDismiss = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final cfg = await _ops.getNotificationsConfig();
      final smtp = (cfg['smtp'] as Map?) ?? {};
      _smtpEnabled = smtp['enabled'] == true;
      _smtpTls = smtp['use_tls'] != false;
      _smtpAuth = smtp['auth_type']?.toString() ?? 'login';
      _smtpHost.text = smtp['host']?.toString() ?? '';
      _smtpPort.text = (smtp['port'] ?? 587).toString();
      _smtpUser.text = smtp['username']?.toString() ?? '';
      _smtpFrom.text = smtp['from_email']?.toString() ?? 'sarrera@sarrera.local';
      _webhooks = ((cfg['webhooks'] as List?) ?? []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      _deliveryLog = ((cfg['delivery_log'] as List?) ?? []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      _banners = await _ops.listBanners(activeOnly: false);
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _saveSmtp() async {
    await _ops.saveSmtp({
      'enabled': _smtpEnabled,
      'host': _smtpHost.text.trim(),
      'port': int.tryParse(_smtpPort.text.trim()) ?? 587,
      'auth_type': _smtpAuth,
      'use_tls': _smtpTls,
      'username': _smtpUser.text.trim(),
      if (_smtpPass.text.isNotEmpty) 'password': _smtpPass.text,
      'from_email': _smtpFrom.text.trim(),
    });
    _smtpPass.clear();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: const Text('Configuración SMTP guardada'), backgroundColor: AppTheme.success),
      );
    }
  }

  Future<void> _verifySmtp() async {
    final res = await _ops.verifySmtp({
      'host': _smtpHost.text.trim(),
      'port': int.tryParse(_smtpPort.text.trim()) ?? 587,
      'auth_type': _smtpAuth,
      'use_tls': _smtpTls,
      'username': _smtpUser.text.trim(),
      if (_smtpPass.text.isNotEmpty) 'password': _smtpPass.text,
      'from_email': _smtpFrom.text.trim(),
      'recipient': _smtpRecipient.text.trim(),
    });
    setState(() => _smtpResult = '${res['ok'] == true ? "OK" : "ERROR"} (${res['latency_ms'] ?? 0}ms): ${res['detail']}');
  }

  Future<void> _addWebhookDialog() async {
    final nameCtrl = TextEditingController();
    final urlCtrl = TextEditingController();
    final eventsCtrl = TextEditingController(text: 'qos_saturated,dlp_block,agent_approval_pending');
    String kind = 'slack';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: const Text('Añadir Canal Slack / Webhook'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Nombre')),
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  value: kind,
                  decoration: const InputDecoration(labelText: 'Tipo'),
                  items: const [
                    DropdownMenuItem(value: 'slack', child: Text('Slack Incoming Webhook')),
                    DropdownMenuItem(value: 'webhook', child: Text('Generic JSON Webhook')),
                  ],
                  onChanged: (v) => setLocal(() => kind = v ?? 'slack'),
                ),
                const SizedBox(height: 8),
                TextField(controller: urlCtrl, decoration: const InputDecoration(labelText: 'URL (https://...)')),
                const SizedBox(height: 8),
                TextField(controller: eventsCtrl, decoration: const InputDecoration(labelText: 'Eventos (coma o *)')),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar')),
          ],
        ),
      ),
    );
    if (ok == true && nameCtrl.text.trim().isNotEmpty && urlCtrl.text.trim().isNotEmpty) {
      await _ops.saveWebhook({
        'name': nameCtrl.text.trim(),
        'kind': kind,
        'url': urlCtrl.text.trim(),
        'events': eventsCtrl.text.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList(),
        'enabled': true,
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
          // 1. SMTP
          _sectionCard(
            'Servidor SMTP (Email Alerts)',
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Activar notificaciones por email'),
                  value: _smtpEnabled,
                  onChanged: (v) => setState(() => _smtpEnabled = v),
                ),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    SizedBox(width: 240, child: TextField(controller: _smtpHost, decoration: const InputDecoration(labelText: 'SMTP Host', isDense: true))),
                    SizedBox(width: 100, child: TextField(controller: _smtpPort, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Puerto', isDense: true))),
                    SizedBox(
                      width: 130,
                      child: DropdownButtonFormField<String>(
                        value: _smtpAuth,
                        decoration: const InputDecoration(labelText: 'Auth', isDense: true),
                        items: const ['none', 'plain', 'login'].map((a) => DropdownMenuItem(value: a, child: Text(a))).toList(),
                        onChanged: (v) => setState(() => _smtpAuth = v ?? 'login'),
                      ),
                    ),
                    SizedBox(width: 180, child: TextField(controller: _smtpUser, decoration: const InputDecoration(labelText: 'Usuario', isDense: true))),
                    SizedBox(width: 180, child: TextField(controller: _smtpPass, obscureText: true, decoration: const InputDecoration(labelText: 'Password (dejar vacío para mantener)', isDense: true))),
                    SizedBox(width: 210, child: TextField(controller: _smtpFrom, decoration: const InputDecoration(labelText: 'From email', isDense: true))),
                    SizedBox(width: 210, child: TextField(controller: _smtpRecipient, decoration: const InputDecoration(labelText: 'Destinatario de verificación', isDense: true))),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  children: [
                    ElevatedButton.icon(onPressed: _saveSmtp, icon: const Icon(Icons.save, size: 15), label: const Text('Guardar SMTP')),
                    OutlinedButton.icon(onPressed: _verifySmtp, icon: const Icon(Icons.verified_outlined, size: 15), label: const Text('Verificar conexión')),
                  ],
                ),
                if (_smtpResult != null) ...[
                  const SizedBox(height: 8),
                  Text(_smtpResult!, style: TextStyle(fontSize: 12, color: _smtpResult!.startsWith('OK') ? AppTheme.success : AppTheme.error)),
                ],
              ],
            ),
          ),
          const SizedBox(height: 18),
          // 2. Slack / Webhooks
          _sectionCard(
            'Canales Slack & Webhooks',
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Align(
                  alignment: Alignment.centerRight,
                  child: ElevatedButton.icon(onPressed: _addWebhookDialog, icon: const Icon(Icons.add, size: 15), label: const Text('Añadir Canal')),
                ),
                if (_webhooks.isEmpty)
                  Text('Sin webhooks configurados.', style: TextStyle(color: AppTheme.textMuted))
                else
                  ..._webhooks.map((w) => ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text('${w['name']} (${w['kind']})', style: TextStyle(color: AppTheme.textPrimary, fontWeight: FontWeight.w600)),
                        subtitle: Text('${w['url']} · eventos: ${((w['events'] as List?) ?? []).join(", ")}', style: TextStyle(fontSize: 11, color: AppTheme.textSecondary)),
                        trailing: Wrap(
                          children: [
                            TextButton(
                              onPressed: () async {
                                final r = await _ops.testWebhook({'id': w['id']});
                                if (mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text('Test: ${r['ok'] == true ? "OK" : "ERROR"} (${r['detail']})')),
                                  );
                                }
                                await _load();
                              },
                              child: const Text('Probar'),
                            ),
                            IconButton(
                              icon: Icon(Icons.delete_outline, size: 18, color: AppTheme.error),
                              onPressed: () async {
                                await _ops.deleteWebhook(w['id'].toString());
                                await _load();
                              },
                            ),
                          ],
                        ),
                      )),
              ],
            ),
          ),
          const SizedBox(height: 18),
          // 3. System Banners
          _sectionCard(
            'System Notification Banners (Globales en UI)',
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(width: 220, child: TextField(controller: _bnrTitle, decoration: const InputDecoration(labelText: 'Título', isDense: true))),
                    SizedBox(width: 320, child: TextField(controller: _bnrMsg, decoration: const InputDecoration(labelText: 'Mensaje para todos los usuarios', isDense: true))),
                    SizedBox(
                      width: 120,
                      child: DropdownButtonFormField<String>(
                        value: _bnrSev,
                        decoration: const InputDecoration(labelText: 'Severidad', isDense: true),
                        items: const ['info', 'warning', 'critical'].map((s) => DropdownMenuItem(value: s, child: Text(s))).toList(),
                        onChanged: (v) => setState(() => _bnrSev = v ?? 'info'),
                      ),
                    ),
                    SizedBox(width: 100, child: TextField(controller: _bnrHours, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Horas (0=∞)', isDense: true))),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Checkbox(value: _bnrDismiss, onChanged: (v) => setState(() => _bnrDismiss = v ?? true)),
                        const Text('Permitir ocultar', style: TextStyle(fontSize: 12)),
                      ],
                    ),
                    ElevatedButton.icon(
                      onPressed: () async {
                        if (_bnrTitle.text.trim().isEmpty && _bnrMsg.text.trim().isEmpty) return;
                        await _ops.saveBanner({
                          'title': _bnrTitle.text.trim(),
                          'message': _bnrMsg.text.trim(),
                          'severity': _bnrSev,
                          'dismissible': _bnrDismiss,
                          'active': true,
                          'expires_in_hours': double.tryParse(_bnrHours.text.trim()) ?? 0,
                        });
                        _bnrTitle.clear();
                        _bnrMsg.clear();
                        await _load();
                      },
                      icon: const Icon(Icons.campaign_outlined, size: 16),
                      label: const Text('Publicar Banner'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                ..._banners.map((b) => ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text('[${(b['severity'] ?? 'info').toString().toUpperCase()}] ${b['title']}', style: TextStyle(color: AppTheme.textPrimary, fontWeight: FontWeight.w600)),
                      subtitle: Text('${b['message']} · Expira: ${(b['expires_at_iso']?.toString().isNotEmpty == true) ? b['expires_at_iso'] : "Nunca"}', style: TextStyle(fontSize: 11, color: AppTheme.textSecondary)),
                      trailing: IconButton(
                        icon: Icon(Icons.delete_outline, size: 18, color: AppTheme.error),
                        onPressed: () async {
                          await _ops.deleteBanner(b['id'].toString());
                          await _load();
                        },
                      ),
                    )),
              ],
            ),
          ),
          if (_deliveryLog.isNotEmpty) ...[
            const SizedBox(height: 18),
            _sectionCard(
              'Últimas entregas de notificaciones',
              Column(
                children: _deliveryLog.take(10).map((e) {
                  final ok = e['ok'] == true;
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(ok ? Icons.check_circle_outline : Icons.error_outline, color: ok ? AppTheme.success : AppTheme.error, size: 16),
                    title: Text('${e['channel']} · ${e['event_type']} -> ${e['target']}', style: const TextStyle(fontSize: 12)),
                    subtitle: Text('${e['timestamp']} · ${e['detail']}', style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
                  );
                }).toList(),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _sectionCard(String title, Widget child) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.surfaceBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }
}

/// Settings Tab 2: Sarrera MCP Server & SRE Operational Agent Skills.
class McpServerSkillsTab extends StatelessWidget {
  const McpServerSkillsTab({super.key});

  static const List<Map<String, String>> _readTools = [
    {'name': 'get_cluster_health_summary', 'desc': 'Veredicto HEALTHY/DEGRADED/STUCK por Node Pool.'},
    {'name': 'audit_quota_fairness', 'desc': 'Auditoría Deserved/Allocated/Limit y slots reclamables.'},
    {'name': 'get_vram_utilization_overview', 'desc': 'Modelos ociosos en VRAM, P50/P95/P99 y ranking.'},
    {'name': 'list_node_pools', 'desc': 'Listado de Node Pools y cuotas por tier.'},
    {'name': 'list_hosts_inventory', 'desc': 'Inventario Ollama/Magnitude y modelos cargados.'},
    {'name': 'estimate_model_vram', 'desc': 'Sizing de VRAM y compatibilidad por host/pool.'},
    {'name': 'evaluate_governance_policy', 'desc': 'Evalúa políticas efectivas de 3 capas.'},
    {'name': 'get_qos_status', 'desc': 'Estado en vivo de cola QoS y slots activos.'},
    {'name': 'get_guardrails_status', 'desc': 'Estado DLP, reglas y bloqueos recientes.'},
    {'name': 'get_compliance_posture', 'desc': 'Postura regulatoria UE (NIS2/DORA/CRA/RGPD/ENS).'},
    {'name': 'list_reports', 'desc': 'Listado de informes CSV asíncronos.'},
    {'name': 'list_service_accounts', 'desc': 'Metadata de cuentas de servicio M2M.'},
  ];

  static const List<Map<String, String>> _writeTools = [
    {'name': 'create_consumption_report', 'desc': 'Dispara un informe CSV asíncrono.'},
    {'name': 'publish_system_banner', 'desc': 'Publica un banner global en el portal.'},
    {'name': 'simulate_qos_burst', 'desc': 'Ejecuta una simulación de ráfaga QoS.'},
  ];

  static const List<Map<String, String>> _skills = [
    {'id': 'sarrera-cluster-health-summary', 'desc': 'Separa un pool saturado de un scheduler atascado o nodos caídos.'},
    {'id': 'sarrera-audit-quota-fairness', 'desc': 'Detecta pares STARVED + BORROWING y sobre-suscripción de cuotas.'},
    {'id': 'sarrera-vram-utilization-overview', 'desc': 'Localiza VRAM desperdiciada por modelos cargados sin tráfico.'},
    {'id': 'sarrera-diagnose-failed-request', 'desc': 'Correlaciona Políticas, DLP Guardrails, QoS y salud de nodos.'},
  ];

  @override
  Widget build(BuildContext context) {
    final origin = html.window.location.origin;
    final configJson = '''{
  "mcpServers": {
    "sarrera": {
      "command": "python3",
      "args": ["services/mcp/server.py", "--transport", "stdio"],
      "env": {
        "SARRERA_BASE_URL": "$origin",
        "SARRERA_API_TOKEN": "<tu-service-account-token>"
      }
    }
  }
}''';

    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.success.withValues(alpha: 0.45)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.hub_outlined, color: AppTheme.success),
                    const SizedBox(width: 8),
                    Text('sarrera-mcp-server', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
                    const SizedBox(width: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(color: AppTheme.success.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(6)),
                      child: Text('READ-ONLY BY DEFAULT', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppTheme.success)),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Endpoint HTTP: $origin/admin/mcp (protegido por forward_auth + Bearer Service Account) · Flag opt-in de escritura: --allow-write-tools / SARRERA_ALLOW_WRITE_TOOLS=true',
                  style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Text('Configuración Claude Code / Cursor / Antigravity', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(10), border: Border.all(color: AppTheme.surfaceBorder)),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: SelectableText(configJson, style: const TextStyle(fontFamily: 'monospace', fontSize: 12))),
                IconButton(
                  tooltip: 'Copiar JSON',
                  icon: const Icon(Icons.copy, size: 18),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: configJson));
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Configuración MCP copiada')));
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          Text('Skills SRE Operacionales (skills/)', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: _skills.map((s) => Container(
                  width: 310,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(color: AppTheme.surface, borderRadius: BorderRadius.circular(10), border: Border.all(color: AppTheme.surfaceBorder)),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(s['id']!, style: TextStyle(fontFamily: 'monospace', fontSize: 12, fontWeight: FontWeight.bold, color: AppTheme.accent)),
                      const SizedBox(height: 4),
                      Text(s['desc']!, style: TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
                    ],
                  ),
                )).toList(),
          ),
          const SizedBox(height: 20),
          Text('Catálogo de Herramientas (${_readTools.length} Read-Only + ${_writeTools.length} Opt-in Write)', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
          const SizedBox(height: 8),
          ..._readTools.map((t) => ListTile(
                dense: true,
                leading: Icon(Icons.visibility_outlined, size: 16, color: AppTheme.success),
                title: Text(t['name']!, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
                subtitle: Text(t['desc']!, style: TextStyle(fontSize: 11, color: AppTheme.textSecondary)),
              )),
          ..._writeTools.map((t) => ListTile(
                dense: true,
                leading: Icon(Icons.edit_outlined, size: 16, color: AppTheme.warning),
                title: Text('${t['name']!} [WRITE OPT-IN]', style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
                subtitle: Text(t['desc']!, style: TextStyle(fontSize: 11, color: AppTheme.textSecondary)),
              )),
        ],
      ),
    );
  }
}
