import 'dart:convert';
// ignore: avoid_web_libraries_in_flutter
import 'dart:html' as html;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/theme/app_theme.dart';

class AgentsView extends ConsumerStatefulWidget {
  final int selectedTab;

  const AgentsView({super.key, this.selectedTab = 0});

  @override
  ConsumerState<AgentsView> createState() => _AgentsViewState();
}

class _AgentsViewState extends ConsumerState<AgentsView> {
  bool _busy = false;

  // Global policy draft
  Map<String, dynamic>? _policyDraft;
  final _defaultModelCtrl = TextEditingController(text: 'sarrera-auto');

  // Playground & run inspection
  String _selectedAgentSlug = 'sarrera-analyst';
  final _promptCtrl = TextEditingController();
  bool _dryRun = true;
  Map<String, dynamic>? _selectedRun;

  // Approval notes per approval id
  final Map<String, TextEditingController> _approvalNotes = {};

  // Artifact collaborative editor
  String? _selectedArtifactId;
  int? _artifactExpectedVersion;
  bool _artifactSplitView = false;
  final _artTitleCtrl = TextEditingController();
  final _artContentCtrl = TextEditingController();
  final _artSummaryCtrl = TextEditingController();
  List<dynamic> _artifactVersions = const [];

  // Hybrid document search & SQL analytics console
  final _docSearchCtrl = TextEditingController();
  List<dynamic> _docSearchResults = const [];
  final _sqlCtrl = TextEditingController(
    text: 'SELECT node, tier, requests, avg_latency_ms FROM ds_sarrera_sla_metrics ORDER BY requests DESC',
  );
  Map<String, dynamic>? _sqlResult;

  // GDPR memory erasure subject
  final _eraseSubjectCtrl = TextEditingController();

  @override
  void dispose() {
    _defaultModelCtrl.dispose();
    _promptCtrl.dispose();
    _artTitleCtrl.dispose();
    _artContentCtrl.dispose();
    _artSummaryCtrl.dispose();
    _docSearchCtrl.dispose();
    _sqlCtrl.dispose();
    _eraseSubjectCtrl.dispose();
    for (final c in _approvalNotes.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _noteCtrl(String approvalId) {
    return _approvalNotes.putIfAbsent(approvalId, () => TextEditingController());
  }

  void _snack(String msg, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: isError ? AppTheme.error : AppTheme.success,
      ),
    );
  }

  Color _riskColor(String risk) {
    switch (risk.toLowerCase()) {
      case 'destructive':
        return AppTheme.error;
      case 'moderate':
        return AppTheme.warning;
      default:
        return AppTheme.success;
    }
  }

  Color _statusColor(String status) {
    switch (status.toLowerCase()) {
      case 'completed':
      case 'approved':
        return AppTheme.success;
      case 'waiting_approval':
      case 'pending':
        return AppTheme.warning;
      case 'failed':
      case 'rejected':
      case 'budget_exceeded':
        return AppTheme.error;
      default:
        return AppTheme.primary;
    }
  }

  Future<void> _savePolicy() async {
    if (_policyDraft == null) return;
    setState(() => _busy = true);
    try {
      final patch = Map<String, dynamic>.from(_policyDraft!)
        ..['default_model'] = _defaultModelCtrl.text.trim().isEmpty
            ? 'sarrera-auto'
            : _defaultModelCtrl.text.trim();
      await ref.read(agentsRepositoryProvider).updatePolicy(patch);
      await ref.read(agentsStatusProvider.notifier).refresh();
      _policyDraft = null;
      _snack('Política global de Agent Substrate guardada');
    } catch (e) {
      _snack('$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runPlayground() async {
    final prompt = _promptCtrl.text.trim();
    if (prompt.isEmpty) {
      _snack('Introduce un prompt para ejecutar el agente', isError: true);
      return;
    }
    setState(() => _busy = true);
    try {
      final res = await ref.read(agentsRepositoryProvider).startRun(
            agentSlug: _selectedAgentSlug,
            prompt: prompt,
            dryRun: _dryRun,
          );
      final run = (res['run'] as Map?)?.cast<String, dynamic>();
      setState(() => _selectedRun = run);
      await ref.read(agentsStatusProvider.notifier).silentRefresh();
      if (run?['status'] == 'waiting_approval') {
        _snack('Ejecución pausada: pendiente de aprobación humana');
      } else {
        _snack('Ejecución completada (${run?['status']})');
      }
    } catch (e) {
      _snack('$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _decideApproval(String approvalId, String decision) async {
    setState(() => _busy = true);
    try {
      final note = _noteCtrl(approvalId).text.trim();
      final res = await ref.read(agentsRepositoryProvider).decideApproval(
            approvalId,
            decision: decision,
            note: note,
          );
      if (res['run'] is Map) {
        setState(() => _selectedRun = (res['run'] as Map).cast<String, dynamic>());
      }
      await ref.read(agentsStatusProvider.notifier).refresh();
      _snack(decision == 'approved'
          ? 'Acción aprobada y ejecución reanudada'
          : 'Acción rechazada y ejecución detenida');
    } catch (e) {
      _snack('$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loadArtifact(String artifactId) async {
    setState(() => _busy = true);
    try {
      final art = await ref.read(agentsRepositoryProvider).getArtifact(artifactId);
      setState(() {
        _selectedArtifactId = art['id']?.toString();
        _artifactExpectedVersion = (art['current_version'] as num?)?.toInt();
        _artTitleCtrl.text = (art['title'] ?? '').toString();
        _artContentCtrl.text = (art['content'] ?? '').toString();
        _artSummaryCtrl.clear();
        _artifactVersions = (art['versions'] as List?) ?? const [];
      });
    } catch (e) {
      _snack('$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveHumanArtifact() async {
    if (_artContentCtrl.text.trim().isEmpty) {
      _snack('El contenido del artefacto no puede estar vacío', isError: true);
      return;
    }
    setState(() => _busy = true);
    try {
      final res = await ref.read(agentsRepositoryProvider).saveArtifact(
            id: _selectedArtifactId,
            title: _artTitleCtrl.text.trim(),
            content: _artContentCtrl.text,
            expectedVersion: _artifactExpectedVersion,
            summary: _artSummaryCtrl.text.trim(),
          );
      final art = (res['artifact'] as Map?)?.cast<String, dynamic>() ?? {};
      setState(() {
        _selectedArtifactId = art['id']?.toString();
        _artifactExpectedVersion = (art['current_version'] as num?)?.toInt();
        _artifactVersions = (art['versions'] as List?) ?? const [];
        _artSummaryCtrl.clear();
      });
      await ref.read(agentsStatusProvider.notifier).silentRefresh();
      _snack('Artefacto guardado (v$_artifactExpectedVersion)');
    } catch (e) {
      _snack('$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openAgentDialog(List<dynamic> tools, {Map<String, dynamic>? existing}) async {
    final nameCtrl = TextEditingController(text: (existing?['name'] ?? '').toString());
    final slugCtrl = TextEditingController(text: (existing?['slug'] ?? '').toString());
    final modelCtrl = TextEditingController(text: (existing?['model'] ?? 'sarrera-auto').toString());
    final promptCtrl = TextEditingController(text: (existing?['system_prompt'] ?? '').toString());
    final stepsCtrl = TextEditingController(text: (existing?['max_steps'] ?? 8).toString());
    final tokensCtrl = TextEditingController(text: (existing?['max_tokens_per_run'] ?? 32000).toString());
    String threshold = (existing?['approval_threshold'] ?? 'destructive').toString();
    final selectedTools = <String>{
      ...((existing?['allowed_tools'] as List?)?.map((e) => e.toString()) ?? ['calculator', 'document_outline']),
    };

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: Text(existing == null ? 'Nuevo Agente Gobernado' : 'Editar Agente'),
          content: SizedBox(
            width: 560,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: nameCtrl,
                          decoration: const InputDecoration(labelText: 'Nombre'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          controller: slugCtrl,
                          decoration: const InputDecoration(labelText: 'Slug (ej. sarrera-auditor)'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: modelCtrl,
                          decoration: const InputDecoration(labelText: 'Modelo (ej. sarrera-auto)'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          initialValue: threshold,
                          decoration: const InputDecoration(labelText: 'Umbral de aprobación HITL'),
                          items: const [
                            DropdownMenuItem(value: 'destructive', child: Text('Destructivas')),
                            DropdownMenuItem(value: 'moderate', child: Text('Moderadas + Destructivas')),
                            DropdownMenuItem(value: 'all', child: Text('Todas las herramientas')),
                            DropdownMenuItem(value: 'never', child: Text('Nunca (solo SAFE/autónomo)')),
                          ],
                          onChanged: (v) => setModal(() => threshold = v ?? 'destructive'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: stepsCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'Max Steps'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          controller: tokensCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'Max Tokens / Run'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: promptCtrl,
                    maxLines: 2,
                    decoration: const InputDecoration(labelText: 'System Instructions'),
                  ),
                  const SizedBox(height: 12),
                  Text('Herramientas Permitidas (ToolRisk)', style: TextStyle(fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: tools.map((t) {
                      final m = (t as Map).cast<String, dynamic>();
                      final name = m['name'].toString();
                      final risk = m['risk'].toString();
                      final active = selectedTools.contains(name);
                      return FilterChip(
                        selected: active,
                        label: Text('$name (${risk.toUpperCase()})'),
                        selectedColor: _riskColor(risk).withValues(alpha: 0.2),
                        onSelected: (v) => setModal(() {
                          if (v) {
                            selectedTools.add(name);
                          } else {
                            selectedTools.remove(name);
                          }
                        }),
                      );
                    }).toList(),
                  ),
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
      setState(() => _busy = true);
      try {
        await ref.read(agentsRepositoryProvider).saveAgent({
          if (existing != null) 'id': existing['id'],
          'name': nameCtrl.text.trim(),
          'slug': slugCtrl.text.trim(),
          'model': modelCtrl.text.trim(),
          'system_prompt': promptCtrl.text.trim(),
          'approval_threshold': threshold,
          'max_steps': int.tryParse(stepsCtrl.text.trim()) ?? 8,
          'max_tokens_per_run': int.tryParse(tokensCtrl.text.trim()) ?? 32000,
          'allowed_tools': selectedTools.toList(),
        });
        await ref.read(agentsStatusProvider.notifier).refresh();
        _snack('Agente guardado correctamente');
      } catch (e) {
        _snack('$e', isError: true);
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }
  }

  Future<void> _openConnectorDialog() async {
    final nameCtrl = TextEditingController();
    final urlCtrl = TextEditingController(text: 'https://mcp.corp.example/rpc');
    final authCtrl = TextEditingController();
    String risk = 'moderate';

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: const Text('Nuevo Conector MCP / HTTP'),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Nombre (ej. Jira MCP)')),
                const SizedBox(height: 10),
                TextField(controller: urlCtrl, decoration: const InputDecoration(labelText: 'Endpoint URL (https://...)')),
                const SizedBox(height: 10),
                TextField(controller: authCtrl, decoration: const InputDecoration(labelText: 'Authorization Header (opcional)')),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: risk,
                  decoration: const InputDecoration(labelText: 'Nivel de Riesgo (ToolRisk)'),
                  items: const [
                    DropdownMenuItem(value: 'safe', child: Text('SAFE')),
                    DropdownMenuItem(value: 'moderate', child: Text('MODERATE')),
                    DropdownMenuItem(value: 'destructive', child: Text('DESTRUCTIVE')),
                  ],
                  onChanged: (v) => setModal(() => risk = v ?? 'moderate'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Registrar')),
          ],
        ),
      ),
    );

    if (ok == true) {
      setState(() => _busy = true);
      try {
        await ref.read(agentsRepositoryProvider).saveConnector({
          'name': nameCtrl.text.trim(),
          'base_url': urlCtrl.text.trim(),
          'auth_header': authCtrl.text.trim(),
          'risk': risk,
        });
        await ref.read(agentsStatusProvider.notifier).refresh();
        _snack('Conector MCP registrado (SSRF verificado)');
      } catch (e) {
        _snack('$e', isError: true);
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }
  }

  Future<void> _openDocumentDialog() async {
    final titleCtrl = TextEditingController();
    final contentCtrl = TextEditingController(text: '# Política Interna\n\n## 1. Requisitos\nContenido estructurado...\n');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Text('Añadir Documento Navegable (OKF Outline)'),
        content: SizedBox(
          width: 500,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: titleCtrl, decoration: const InputDecoration(labelText: 'Título del documento')),
              const SizedBox(height: 10),
              TextField(
                controller: contentCtrl,
                maxLines: 6,
                decoration: const InputDecoration(labelText: 'Contenido Markdown'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Indexar')),
        ],
      ),
    );
    if (ok == true) {
      setState(() => _busy = true);
      try {
        await ref.read(agentsRepositoryProvider).addDocument(
              title: titleCtrl.text.trim(),
              content: contentCtrl.text,
            );
        await ref.read(agentsStatusProvider.notifier).refresh();
        _snack('Documento indexado por secciones');
      } catch (e) {
        _snack('$e', isError: true);
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }
  }

  Future<void> _openScheduleDialog(List<dynamic> agents) async {
    final nameCtrl = TextEditingController();
    final promptCtrl = TextEditingController();
    final minCtrl = TextEditingController(text: '60');
    String agentSlug = agents.isNotEmpty ? (agents.first['slug'] ?? 'sarrera-analyst').toString() : 'sarrera-analyst';

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: const Text('Nueva Tarea Programada (Scheduled Run)'),
          content: SizedBox(
            width: 480,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Nombre de la tarea')),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: agentSlug,
                  decoration: const InputDecoration(labelText: 'Agente'),
                  items: agents
                      .map((a) => DropdownMenuItem<String>(
                            value: a['slug'].toString(),
                            child: Text('${a['name']} (${a['slug']})'),
                          ))
                      .toList(),
                  onChanged: (v) => setModal(() => agentSlug = v ?? agentSlug),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: minCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Intervalo (minutos)'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: promptCtrl,
                  maxLines: 3,
                  decoration: const InputDecoration(labelText: 'Prompt de ejecución'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Programar')),
          ],
        ),
      ),
    );
    if (ok == true) {
      setState(() => _busy = true);
      try {
        await ref.read(agentsRepositoryProvider).saveSchedule({
          'name': nameCtrl.text.trim(),
          'agent_id': agentSlug,
          'prompt': promptCtrl.text.trim(),
          'interval_minutes': int.tryParse(minCtrl.text.trim()) ?? 60,
        });
        await ref.read(agentsStatusProvider.notifier).refresh();
        _snack('Tarea programada guardada');
      } catch (e) {
        _snack('$e', isError: true);
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final asyncSnap = ref.watch(agentsStatusProvider);

    return asyncSnap.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (err, _) => Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.error_outline, color: AppTheme.error, size: 42),
            const SizedBox(height: 12),
            Text('Error cargando Agent Substrate: $err'),
            const SizedBox(height: 12),
            ElevatedButton(
              onPressed: () => ref.read(agentsStatusProvider.notifier).refresh(),
              child: const Text('Reintentar'),
            ),
          ],
        ),
      ),
      data: (snap) {
        if (snap.isEmpty) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.hub_outlined, size: 48, color: AppTheme.textMuted),
                const SizedBox(height: 12),
                const Text('No se pudo conectar con ai-agents (:8003)'),
                const SizedBox(height: 12),
                ElevatedButton(
                  onPressed: () => ref.read(agentsStatusProvider.notifier).refresh(),
                  child: const Text('Reintentar'),
                ),
              ],
            ),
          );
        }

        final policy = (snap['policy'] as Map?)?.cast<String, dynamic>() ?? {};
        if (_policyDraft == null) {
          _policyDraft = Map<String, dynamic>.from(policy);
          _defaultModelCtrl.text = (policy['default_model'] ?? 'sarrera-auto').toString();
        }
        final stats = (snap['stats'] as Map?)?.cast<String, dynamic>() ?? {};
        final agents = (snap['agents'] as List?) ?? const [];
        final tools = (snap['tools'] as List?) ?? const [];
        final connectors = (snap['connectors'] as List?) ?? const [];
        final approvals = (snap['approvals'] as List?) ?? const [];
        final runs = (snap['runs'] as List?) ?? const [];
        final artifacts = (snap['artifacts'] as List?) ?? const [];
        final documents = (snap['documents'] as List?) ?? const [];
        final memories = (snap['memories'] as List?) ?? const [];
        final schedules = (snap['schedules'] as List?) ?? const [];
        final datasets = (snap['datasets'] as List?) ?? const [];

        return Column(
          children: [
            _buildHeader(stats),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: _buildActiveSection(
                  policy: policy,
                  stats: stats,
                  agents: agents,
                  tools: tools,
                  connectors: connectors,
                  approvals: approvals,
                  runs: runs,
                  artifacts: artifacts,
                  documents: documents,
                  memories: memories,
                  schedules: schedules,
                  datasets: datasets,
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildHeader(Map<String, dynamic> stats) {
    final pending = (stats['pending_approvals'] as num?)?.toInt() ?? 0;
    final tabNames = ['Agentes & Conectores MCP', 'Bandeja de Aprobaciones (HITL)', 'Runs, Playground & Artefactos', 'Tareas, Docs & Memoria RGPD'];
    final activeName = tabNames[widget.selectedTab.clamp(0, tabNames.length - 1)];

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 18),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        border: Border(bottom: BorderSide(color: AppTheme.surfaceBorder)),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppTheme.primary.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(Icons.psychology_alt_outlined, color: AppTheme.primary, size: 24),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Agent Substrate · $activeName',
                  style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold, color: AppTheme.textPrimary),
                ),
                Text(
                  'Runtime duradero con Effect Journal, ToolRisk, aprobaciones humanas y Zero-Bypass vía discovery:8001/v1',
                  style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                ),
              ],
            ),
          ),
          if (pending > 0)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: ActionChip(
                avatar: Icon(Icons.pending_actions, color: AppTheme.warning, size: 16),
                label: Text('$pending aprobaciones pendientes', style: TextStyle(color: AppTheme.warning, fontWeight: FontWeight.bold, fontSize: 12)),
                backgroundColor: AppTheme.warning.withValues(alpha: 0.14),
                onPressed: () => context.go('/agents?tab=approvals'),
              ),
            ),
          IconButton(
            tooltip: 'Actualizar estado',
            onPressed: _busy ? null : () => ref.read(agentsStatusProvider.notifier).refresh(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
    );
  }

  Widget _buildActiveSection({
    required Map<String, dynamic> policy,
    required Map<String, dynamic> stats,
    required List<dynamic> agents,
    required List<dynamic> tools,
    required List<dynamic> connectors,
    required List<dynamic> approvals,
    required List<dynamic> runs,
    required List<dynamic> artifacts,
    required List<dynamic> documents,
    required List<dynamic> memories,
    required List<dynamic> schedules,
    required List<dynamic> datasets,
  }) {
    switch (widget.selectedTab) {
      case 1:
        return _buildApprovalsTab(approvals);
      case 2:
        return _buildRunsAndArtifactsTab(agents, runs, artifacts);
      case 3:
        return _buildSchedulesDocsMemoryTab(agents, schedules, documents, memories, datasets);
      case 0:
      default:
        return _buildAgentsAndConnectorsTab(stats, agents, tools, connectors);
    }
  }

  Widget _buildAgentsAndConnectorsTab(
    Map<String, dynamic> stats,
    List<dynamic> agents,
    List<dynamic> tools,
    List<dynamic> connectors,
  ) {
    final draft = _policyDraft ?? {};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // KPI row
        Wrap(
          spacing: 14,
          runSpacing: 14,
          children: [
            _KpiCard(title: 'Agentes Activos', value: '${stats['agents_enabled'] ?? 0} / ${stats['agents_total'] ?? 0}', icon: Icons.smart_toy_outlined, color: AppTheme.primary),
            _KpiCard(title: 'Aprobaciones Pendientes', value: '${stats['pending_approvals'] ?? 0}', icon: Icons.verified_user_outlined, color: AppTheme.warning),
            _KpiCard(title: 'Ejecuciones (Runs)', value: '${stats['runs_total'] ?? 0}', icon: Icons.play_circle_outline, color: AppTheme.secondary),
            _KpiCard(title: 'Artefactos Versionados', value: '${stats['artifacts_total'] ?? 0}', icon: Icons.description_outlined, color: AppTheme.success),
            _KpiCard(title: 'Datasets SQL', value: '${stats['datasets_total'] ?? 0}', icon: Icons.table_chart_outlined, color: AppTheme.primary),
            _KpiCard(title: 'Open WebUI & IDE /v1', value: 'agent/* activo', icon: Icons.hub_outlined, color: AppTheme.accent),
          ],
        ),
        const SizedBox(height: 12),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: AppTheme.primary.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppTheme.primary.withValues(alpha: 0.3)),
          ),
          child: Row(
            children: [
              Icon(Icons.check_circle_outline, color: AppTheme.primary, size: 18),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Integración Open WebUI & IDEs activa: los modelos agent/<slug> se exponen automáticamente en GET /v1/models y se ejecutan tras Guardrails DLP en discovery:8001.',
                  style: TextStyle(fontSize: 12, color: AppTheme.textPrimary),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 22),

        // Global Policy Card
        _PanelCard(
          title: 'Política Global del Sustrato',
          subtitle: 'Gobernanza transversal, cuotas máximas y trazabilidad SIEM SHA-256 (CEF:0)',
          trailing: ElevatedButton.icon(
            onPressed: _busy ? null : _savePolicy,
            icon: const Icon(Icons.save_outlined, size: 16),
            label: const Text('Guardar Política'),
          ),
          child: Wrap(
            spacing: 20,
            runSpacing: 14,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 240,
                child: SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Sustrato Habilitado'),
                  value: draft['enabled'] == true,
                  onChanged: (v) => setState(() => draft['enabled'] = v),
                ),
              ),
              SizedBox(
                width: 240,
                child: SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Eventos SIEM CEF:0'),
                  value: draft['siem_enabled'] == true,
                  onChanged: (v) => setState(() => draft['siem_enabled'] = v),
                ),
              ),
              SizedBox(
                width: 220,
                child: TextField(
                  controller: _defaultModelCtrl,
                  decoration: const InputDecoration(labelText: 'Modelo por defecto'),
                ),
              ),
              SizedBox(
                width: 240,
                child: DropdownButtonFormField<String>(
                  initialValue: (draft['default_approval_threshold'] ?? 'destructive').toString(),
                  decoration: const InputDecoration(labelText: 'Umbral HITL por defecto'),
                  items: const [
                    DropdownMenuItem(value: 'destructive', child: Text('Destructivas')),
                    DropdownMenuItem(value: 'moderate', child: Text('Moderadas + Destructivas')),
                    DropdownMenuItem(value: 'all', child: Text('Todas')),
                    DropdownMenuItem(value: 'never', child: Text('Nunca')),
                  ],
                  onChanged: (v) => setState(() => draft['default_approval_threshold'] = v ?? 'destructive'),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 22),

        // Agent Roster
        _PanelCard(
          title: 'Catálogo de Agentes Gobernados',
          subtitle: 'Cada agente respeta permisos de herramientas (ToolRisk), budgets y rutas de Smart Model Router',
          trailing: ElevatedButton.icon(
            onPressed: _busy ? null : () => _openAgentDialog(tools),
            icon: const Icon(Icons.add, size: 16),
            label: const Text('Nuevo Agente'),
          ),
          child: Column(
            children: agents.map((raw) {
              final a = (raw as Map).cast<String, dynamic>();
              final allowedTools = (a['allowed_tools'] as List?) ?? const [];
              return Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppTheme.background,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppTheme.surfaceBorder),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.smart_toy, color: AppTheme.primary),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text('${a['name']}', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: AppTheme.textPrimary)),
                              _TagChip(label: 'agent/${a['slug']}', color: AppTheme.primary),
                              _TagChip(label: 'model: ${a['model']}', color: AppTheme.secondary),
                              _TagChip(label: 'HITL: ${a['approval_threshold']}', color: AppTheme.warning),
                              _TagChip(label: '${a['max_steps']} steps · ${a['max_tokens_per_run']} tok', color: AppTheme.textMuted),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text('${a['description']}', style: TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: allowedTools.map((t) => _TagChip(label: '$t', color: AppTheme.accent)).toList(),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Probar en Playground',
                      icon: Icon(Icons.play_arrow_rounded, color: AppTheme.success),
                      onPressed: () {
                        setState(() => _selectedAgentSlug = a['slug'].toString());
                        context.go('/agents?tab=runs');
                      },
                    ),
                    IconButton(
                      tooltip: 'Editar agente',
                      icon: const Icon(Icons.edit_outlined),
                      onPressed: () => _openAgentDialog(tools, existing: a),
                    ),
                    IconButton(
                      tooltip: 'Eliminar agente',
                      icon: Icon(Icons.delete_outline, color: AppTheme.error),
                      onPressed: _busy
                          ? null
                          : () async {
                              await ref.read(agentsRepositoryProvider).deleteAgent(a['id'].toString());
                              await ref.read(agentsStatusProvider.notifier).refresh();
                            },
                    ),
                  ],
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 22),

        // MCP Connectors
        _PanelCard(
          title: 'Conectores MCP / HTTP (Protección Anti-SSRF Activa)',
          subtitle: 'Solo esquemas http/https públicos o corporativos; bloquea localhost, loopback y metadatos cloud (169.254.169.254)',
          trailing: ElevatedButton.icon(
            onPressed: _busy ? null : _openConnectorDialog,
            icon: const Icon(Icons.link, size: 16),
            label: const Text('Registrar Conector'),
          ),
          child: connectors.isEmpty
              ? Text('No hay conectores externos registrados todavía.', style: TextStyle(color: AppTheme.textMuted))
              : Column(
                  children: connectors.map((raw) {
                    final c = (raw as Map).cast<String, dynamic>();
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.extension_outlined, color: _riskColor(c['risk'].toString())),
                      title: Text('${c['name']} (${c['base_url']})'),
                      subtitle: Text('Tipo: ${c['kind']} · Riesgo: ${c['risk']}'),
                      trailing: IconButton(
                        icon: Icon(Icons.delete_outline, color: AppTheme.error),
                        onPressed: () async {
                          await ref.read(agentsRepositoryProvider).deleteConnector(c['id'].toString());
                          await ref.read(agentsStatusProvider.notifier).refresh();
                        },
                      ),
                    );
                  }).toList(),
                ),
        ),
      ],
    );
  }

  Widget _buildApprovalsTab(List<dynamic> approvals) {
    final pending = approvals.where((a) => (a as Map)['status'] == 'pending').toList();
    final history = approvals.where((a) => (a as Map)['status'] != 'pending').toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _PanelCard(
          title: 'Aprobaciones Human-in-the-Loop Pendientes (${pending.length})',
          subtitle: 'Las acciones clasificadas por encima del umbral ToolRisk quedan suspendidas hasta autorización humana con registro SIEM CEF:0',
          child: pending.isEmpty
              ? Text('No hay ejecuciones esperando aprobación humana en este momento.', style: TextStyle(color: AppTheme.textMuted))
              : Column(
                  children: pending.map((raw) {
                    final a = (raw as Map).cast<String, dynamic>();
                    final id = a['id'].toString();
                    final risk = (a['risk'] ?? 'destructive').toString();
                    return Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: AppTheme.background,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: _riskColor(risk).withValues(alpha: 0.6)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              _TagChip(label: risk.toUpperCase(), color: _riskColor(risk)),
                              Text('${a['tool_name']}', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: AppTheme.textPrimary)),
                              _TagChip(label: 'agent/${a['agent_slug']}', color: AppTheme.primary),
                              _TagChip(label: 'actor: ${a['actor']}', color: AppTheme.textMuted),
                              _TagChip(label: 'run: ${a['run_id']}', color: AppTheme.secondary),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text('Argumentos: ${a['args_preview']}', style: TextStyle(fontFamily: 'monospace', fontSize: 12, color: AppTheme.textSecondary)),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _noteCtrl(id),
                                  decoration: const InputDecoration(
                                    labelText: 'Nota de auditoría (opcional)',
                                    isDense: true,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              OutlinedButton.icon(
                                onPressed: _busy ? null : () => _decideApproval(id, 'rejected'),
                                icon: Icon(Icons.close, color: AppTheme.error, size: 16),
                                label: Text('Rechazar', style: TextStyle(color: AppTheme.error)),
                              ),
                              const SizedBox(width: 8),
                              ElevatedButton.icon(
                                onPressed: _busy ? null : () => _decideApproval(id, 'approved'),
                                icon: const Icon(Icons.check, size: 16),
                                label: const Text('Aprobar y Reanudar'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                ),
        ),
        const SizedBox(height: 22),
        _PanelCard(
          title: 'Historial de Decisiones (${history.length})',
          subtitle: 'Auditoría de aprobaciones y rechazos previos',
          child: history.isEmpty
              ? Text('Sin decisiones resueltas todavía.', style: TextStyle(color: AppTheme.textMuted))
              : Column(
                  children: history.map((raw) {
                    final a = (raw as Map).cast<String, dynamic>();
                    final st = a['status'].toString();
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(st == 'approved' ? Icons.check_circle : Icons.cancel, color: _statusColor(st)),
                      title: Text('${a['tool_name']} · ${a['agent_slug']} (${st.toUpperCase()})'),
                      subtitle: Text('Actor: ${a['actor']} · Decidido por: ${a['decided_by'] ?? '-'} · Nota: ${a['decision_note'] ?? '-'}'),
                    );
                  }).toList(),
                ),
        ),
      ],
    );
  }

  Widget _buildRunsAndArtifactsTab(List<dynamic> agents, List<dynamic> runs, List<dynamic> artifacts) {
    final agentSlugs = agents.map((a) => (a as Map)['slug'].toString()).toList();
    if (agentSlugs.isNotEmpty && !agentSlugs.contains(_selectedAgentSlug)) {
      _selectedAgentSlug = agentSlugs.first;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _PanelCard(
          title: 'Playground de Agentes (Zero-Bypass)',
          subtitle: 'Ejecuta el bucle ReAct en modo simulación determinista o en vivo a través de discovery:8001/v1',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 240,
                    child: DropdownButtonFormField<String>(
                      initialValue: agentSlugs.contains(_selectedAgentSlug) ? _selectedAgentSlug : null,
                      decoration: const InputDecoration(labelText: 'Agente'),
                      items: agentSlugs
                          .map((s) => DropdownMenuItem(value: s, child: Text('agent/$s')))
                          .toList(),
                      onChanged: (v) => setState(() => _selectedAgentSlug = v ?? _selectedAgentSlug),
                    ),
                  ),
                  SizedBox(
                    width: 240,
                    child: SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Modo Simulación (Dry-Run)'),
                      value: _dryRun,
                      onChanged: (v) => setState(() => _dryRun = v),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  ActionChip(
                    label: const Text('Cálculo AST (SAFE)'),
                    onPressed: () => setState(() {
                      _selectedAgentSlug = 'sarrera-analyst';
                      _promptCtrl.text = 'Calcula (1250 * 21) + 450 para el presupuesto mensual';
                    }),
                  ),
                  ActionChip(
                    label: const Text('Esquema Documento (OKF)'),
                    onPressed: () => setState(() {
                      _selectedAgentSlug = 'sarrera-analyst';
                      _promptCtrl.text = 'Obtén el outline del documento runbook corporativo';
                    }),
                  ),
                  ActionChip(
                    label: const Text('Artefacto Colaborativo'),
                    onPressed: () => setState(() {
                      _selectedAgentSlug = 'sarrera-coder';
                      _promptCtrl.text = 'Genera un artefacto informe técnico de arquitectura Sarrera';
                    }),
                  ),
                  ActionChip(
                    label: const Text('Acción Destructiva (Gate HITL)'),
                    onPressed: () => setState(() {
                      _selectedAgentSlug = 'sarrera-ops';
                      _promptCtrl.text = 'Necesito desplegar reload de workers en sarrera-node-2';
                    }),
                  ),
                  ActionChip(
                    label: const Text('Python Sandbox (MODERATE)'),
                    onPressed: () => setState(() {
                      _selectedAgentSlug = 'sarrera-coder';
                      _promptCtrl.text = 'Ejecuta un cálculo estadístico en python sandbox';
                    }),
                  ),
                  ActionChip(
                    label: const Text('SQL Analytics (SAFE)'),
                    onPressed: () => setState(() {
                      _selectedAgentSlug = 'sarrera-analyst';
                      _promptCtrl.text = 'Consulta SQL del dataset SLA por nodo';
                    }),
                  ),
                  ActionChip(
                    label: const Text('Orquestación Supervisor'),
                    onPressed: () => setState(() {
                      _selectedAgentSlug = 'sarrera-supervisor';
                      _promptCtrl.text = 'Orquestar y delegar análisis SQL de SLA al analista';
                    }),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _promptCtrl,
                      maxLines: 2,
                      decoration: const InputDecoration(labelText: 'Prompt del usuario'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  ElevatedButton.icon(
                    onPressed: _busy ? null : _runPlayground,
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('Ejecutar'),
                  ),
                ],
              ),
              if (_selectedRun != null) ...[
                const SizedBox(height: 16),
                _buildRunDetailBox(_selectedRun!),
              ],
            ],
          ),
        ),
        const SizedBox(height: 22),

        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _PanelCard(
                title: 'Historial de Ejecuciones (${runs.length})',
                subtitle: 'Pulsa una ejecución para inspeccionar su Effect Journal',
                child: runs.isEmpty
                    ? Text('Aún no hay ejecuciones registradas.', style: TextStyle(color: AppTheme.textMuted))
                    : Column(
                        children: runs.take(12).map((raw) {
                          final r = (raw as Map).cast<String, dynamic>();
                          final st = r['status'].toString();
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.circle, size: 12, color: _statusColor(st)),
                            title: Text('${r['agent_slug']} · ${r['prompt']}', maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text('${r['id']} · $st · ${r['step_count']} pasos · ${r['tool_call_count']} tools'),
                            onTap: () async {
                              final full = await ref.read(agentsRepositoryProvider).getRun(r['id'].toString());
                              if (mounted && full.isNotEmpty) setState(() => _selectedRun = full);
                            },
                          );
                        }).toList(),
                      ),
              ),
            ),
            const SizedBox(width: 20),
            Expanded(
              child: _PanelCard(
                title: 'Artefactos Colaborativos (${artifacts.length})',
                subtitle: 'Edición concurrente Humano + Agente con control de versión optimista (HTTP 409)',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (artifacts.isNotEmpty)
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: artifacts.map((raw) {
                          final art = (raw as Map).cast<String, dynamic>();
                          return ChoiceChip(
                            label: Text('${art['title']} (v${art['current_version']})'),
                            selected: _selectedArtifactId == art['id'],
                            onSelected: (_) => _loadArtifact(art['id'].toString()),
                          );
                        }).toList(),
                      ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(controller: _artTitleCtrl, decoration: const InputDecoration(labelText: 'Título del artefacto')),
                        ),
                        const SizedBox(width: 10),
                        FilterChip(
                          label: const Text('Split Editor | Vista Previa'),
                          selected: _artifactSplitView,
                          onSelected: (v) => setState(() => _artifactSplitView = v),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (_artifactSplitView)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _artContentCtrl,
                              maxLines: 8,
                              onChanged: (_) => setState(() {}),
                              decoration: const InputDecoration(labelText: 'Editor Markdown / Código'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Container(
                              height: 190,
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: AppTheme.background,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: AppTheme.surfaceBorder),
                              ),
                              child: SingleChildScrollView(
                                child: SelectableText(
                                  _artContentCtrl.text.isEmpty ? '(Vista previa vacía)' : _artContentCtrl.text,
                                  style: TextStyle(fontSize: 12, color: AppTheme.textPrimary, height: 1.45),
                                ),
                              ),
                            ),
                          ),
                        ],
                      )
                    else
                      TextField(
                        controller: _artContentCtrl,
                        maxLines: 6,
                        decoration: const InputDecoration(labelText: 'Contenido Markdown / Código'),
                      ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _artSummaryCtrl,
                            decoration: InputDecoration(
                              labelText: _artifactExpectedVersion != null
                                  ? 'Resumen de cambio (base v$_artifactExpectedVersion)'
                                  : 'Resumen de nueva versión',
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        ElevatedButton.icon(
                          onPressed: _busy ? null : _saveHumanArtifact,
                          icon: const Icon(Icons.save, size: 16),
                          label: const Text('Guardar Versión Humana'),
                        ),
                      ],
                    ),
                    if (_artifactVersions.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text('Linaje de versiones (pulsa Restaurar para cargar una versión):', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: AppTheme.textSecondary)),
                      ..._artifactVersions.take(6).map((v) {
                        final vm = (v as Map).cast<String, dynamic>();
                        return Row(
                          children: [
                            Expanded(
                              child: Text(
                                '• v${vm['version']} (${vm['author_type']}:${vm['author_id']}) — ${vm['summary']}',
                                style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                              ),
                            ),
                            TextButton(
                              onPressed: () => setState(() {
                                _artContentCtrl.text = (vm['content'] ?? '').toString();
                                _artSummaryCtrl.text = 'Restaurado desde v${vm['version']}';
                              }),
                              child: const Text('Restaurar', style: TextStyle(fontSize: 11)),
                            ),
                          ],
                        );
                      }),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _openForkDialog(Map<String, dynamic> run) async {
    final forkPromptCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text('Ramificar Hilo (Fork ${run['id']})'),
        content: SizedBox(
          width: 480,
          child: TextField(
            controller: forkPromptCtrl,
            maxLines: 3,
            decoration: const InputDecoration(labelText: 'Nuevo prompt sobre la conversación actual'),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Crear Rama')),
        ],
      ),
    );
    if (ok == true && forkPromptCtrl.text.trim().isNotEmpty) {
      setState(() => _busy = true);
      try {
        final res = await ref.read(agentsRepositoryProvider).forkRun(
              run['id'].toString(),
              forkPromptCtrl.text.trim(),
              dryRun: _dryRun,
            );
        if (res['run'] is Map) {
          setState(() => _selectedRun = (res['run'] as Map).cast<String, dynamic>());
        }
        await ref.read(agentsStatusProvider.notifier).refresh();
        _snack('Rama creada desde ${run['thread_id']}');
      } catch (e) {
        _snack('$e', isError: true);
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }
  }

  Future<void> _pickAndUploadBinaryDocument() async {
    final input = html.FileUploadInputElement()
      ..accept = '.pdf,.docx,.xlsx,.pptx,.odt,.html,.htm,.csv,.md,.txt';
    input.click();
    await input.onChange.first;
    final file = (input.files != null && input.files!.isNotEmpty) ? input.files!.first : null;
    if (file == null) return;
    final reader = html.FileReader();
    reader.readAsArrayBuffer(file);
    await reader.onLoadEnd.first;
    final result = reader.result;
    if (result is! ByteBuffer && result is! Uint8List) return;
    final bytes = result is Uint8List ? result : (result as ByteBuffer).asUint8List();
    setState(() => _busy = true);
    try {
      final res = await ref.read(agentsRepositoryProvider).uploadBinaryDocument(
            filename: file.name,
            contentB64: base64Encode(bytes),
          );
      final doc = (res['document'] as Map?) ?? {};
      await ref.read(agentsStatusProvider.notifier).refresh();
      _snack('Archivo "${file.name}" indexado (${doc['chunk_count'] ?? 0} chunks)');
    } catch (e) {
      _snack('$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openDatasetDialog() async {
    final nameCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final csvCtrl = TextEditingController(text: 'service,region,uptime_pct,incidents\nauth,eu-west,99.98,0\ndiscovery,eu-west,99.95,1\n');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Text('Importar Dataset CSV para SQL Solo Lectura'),
        content: SizedBox(
          width: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Nombre (ej. Q4 Incidents)')),
              const SizedBox(height: 8),
              TextField(controller: descCtrl, decoration: const InputDecoration(labelText: 'Descripción')),
              const SizedBox(height: 8),
              TextField(controller: csvCtrl, maxLines: 5, decoration: const InputDecoration(labelText: 'Contenido CSV')),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Importar')),
        ],
      ),
    );
    if (ok == true) {
      setState(() => _busy = true);
      try {
        await ref.read(agentsRepositoryProvider).importDataset(
              name: nameCtrl.text.trim(),
              content: csvCtrl.text,
              description: descCtrl.text.trim(),
            );
        await ref.read(agentsStatusProvider.notifier).refresh();
        _snack('Dataset SQL importado correctamente');
      } catch (e) {
        _snack('$e', isError: true);
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }
  }

  Widget _buildRunDetailBox(Map<String, dynamic> run) {
    final st = (run['status'] ?? '').toString();
    final journal = (run['journal'] as List?) ?? const [];
    final events = (run['events'] as List?) ?? const [];
    final parentTid = run['parent_thread_id']?.toString();
    final parentRunId = run['parent_run_id']?.toString();
    final estCost = (run['estimated_cost_usd'] as num?)?.toDouble() ?? 0.0;
    final compactions = (run['compaction_count'] as num?)?.toInt() ?? 0;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.background,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _statusColor(st).withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    _TagChip(label: st.toUpperCase(), color: _statusColor(st)),
                    _TagChip(label: '${run['id']}', color: AppTheme.primary),
                    _TagChip(label: 'tokens: ${run['total_tokens'] ?? 0}', color: AppTheme.secondary),
                    _TagChip(label: 'coste: \$${estCost.toStringAsFixed(4)}', color: AppTheme.success),
                    if (compactions > 0)
                      _TagChip(label: 'compactaciones: $compactions', color: AppTheme.warning),
                    if (parentRunId != null && parentRunId.isNotEmpty)
                      _TagChip(label: 'subagente de $parentRunId', color: AppTheme.accent),
                    if (parentTid != null && parentTid.isNotEmpty)
                      _TagChip(label: 'fork de $parentTid', color: AppTheme.accent),
                  ],
                ),
              ),
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _openForkDialog(run),
                icon: const Icon(Icons.call_split, size: 15),
                label: const Text('Ramificar Hilo'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text('${run['output']}', style: TextStyle(color: AppTheme.textPrimary)),
          if (journal.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text('Effect Journal (idempotencia SHA-256):', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: AppTheme.textSecondary)),
            ...journal.map((e) {
              final jm = (e as Map).cast<String, dynamic>();
              return Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '[Step ${jm['step_idx']}] ${jm['effect_id']} · ${jm['tool_name']} (${jm['risk']}) -> ${jm['result']}',
                  style: TextStyle(fontFamily: 'monospace', fontSize: 11, color: AppTheme.textMuted),
                ),
              );
            }),
          ],
          if (events.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text('Event Log Append-Only (run_events):', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: AppTheme.textSecondary)),
            ...events.take(8).map((ev) {
              final em = (ev as Map).cast<String, dynamic>();
              final tsVal = (em['ts'] as num?)?.toInt() ?? 0;
              final tsStr = tsVal > 0
                  ? DateTime.fromMillisecondsSinceEpoch(tsVal * 1000).toIso8601String().substring(11, 19)
                  : '-';
              return Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(
                  '#${em['seq']} [$tsStr] ${em['kind']} · ${em['payload']}',
                  style: TextStyle(fontFamily: 'monospace', fontSize: 11, color: AppTheme.textMuted),
                ),
              );
            }),
          ],
        ],
      ),
    );
  }

  Widget _buildSchedulesDocsMemoryTab(
    List<dynamic> agents,
    List<dynamic> schedules,
    List<dynamic> documents,
    List<dynamic> memories,
    List<dynamic> datasets,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _PanelCard(
          title: 'Tareas Programadas (Scheduled Runs)',
          subtitle: 'Ejecución periódica automática bajo identidad y presupuestos del propietario',
          trailing: ElevatedButton.icon(
            onPressed: _busy ? null : () => _openScheduleDialog(agents),
            icon: const Icon(Icons.schedule, size: 16),
            label: const Text('Nueva Tarea'),
          ),
          child: schedules.isEmpty
              ? Text('No hay tareas programadas.', style: TextStyle(color: AppTheme.textMuted))
              : Column(
                  children: schedules.map((raw) {
                    final s = (raw as Map).cast<String, dynamic>();
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.schedule_rounded, color: AppTheme.primary),
                      title: Text('${s['name']} · cada ${s['interval_minutes']} min'),
                      subtitle: Text('Prompt: ${s['prompt']} · Último estado: ${s['last_status'] ?? 'pendiente'}'),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          TextButton.icon(
                            onPressed: _busy
                                ? null
                                : () async {
                                    await ref.read(agentsRepositoryProvider).triggerSchedule(s['id'].toString(), dryRun: true);
                                    await ref.read(agentsStatusProvider.notifier).refresh();
                                    _snack('Tarea ejecutada en modo simulación');
                                  },
                            icon: const Icon(Icons.play_arrow, size: 16),
                            label: const Text('Ejecutar ahora'),
                          ),
                          IconButton(
                            icon: Icon(Icons.delete_outline, color: AppTheme.error),
                            onPressed: () async {
                              await ref.read(agentsRepositoryProvider).deleteSchedule(s['id'].toString());
                              await ref.read(agentsStatusProvider.notifier).refresh();
                            },
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                ),
        ),
        const SizedBox(height: 22),

        _PanelCard(
          title: 'Documentos Binarios & Búsqueda Híbrida RRF (${documents.length})',
          subtitle: 'Extracción automática de PDF, DOCX, XLSX, PPTX, ODT, HTML y CSV con archivo opcional en MinIO S3',
          trailing: Wrap(
            spacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _busy ? null : _pickAndUploadBinaryDocument,
                icon: const Icon(Icons.upload_file, size: 16),
                label: const Text('Subir PDF / Office'),
              ),
              ElevatedButton.icon(
                onPressed: _busy ? null : _openDocumentDialog,
                icon: const Icon(Icons.note_add_outlined, size: 16),
                label: const Text('Añadir Markdown'),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _docSearchCtrl,
                      decoration: const InputDecoration(labelText: 'Búsqueda Híbrida (Léxica + Vector 3-gram RRF)', isDense: true),
                    ),
                  ),
                  const SizedBox(width: 10),
                  ElevatedButton.icon(
                    onPressed: _busy
                        ? null
                        : () async {
                            final q = _docSearchCtrl.text.trim();
                            if (q.isEmpty) return;
                            final res = await ref.read(agentsRepositoryProvider).hybridSearchDocuments(q);
                            setState(() => _docSearchResults = res);
                          },
                    icon: const Icon(Icons.search, size: 16),
                    label: const Text('Buscar'),
                  ),
                ],
              ),
              if (_docSearchResults.isNotEmpty) ...[
                const SizedBox(height: 10),
                ..._docSearchResults.map((raw) {
                  final r = (raw as Map).cast<String, dynamic>();
                  return Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppTheme.background,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppTheme.surfaceBorder),
                    ),
                    child: Text(
                      '[RRF ${r['score']}] ${r['document_title']} › ${r['section_title']}: ${r['snippet']}',
                      style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                    ),
                  );
                }),
              ],
              const SizedBox(height: 10),
              ...documents.map((raw) {
                final d = (raw as Map).cast<String, dynamic>();
                final outline = (d['outline'] as List?) ?? const [];
                final s3Uri = (d['s3_uri'] ?? '').toString();
                final needsOcr = d['needs_ocr'] == true;
                return ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: Text('${d['title']} (${d['filename']})'),
                  subtitle: Text(
                    '${outline.length} secciones · ${d['char_count']} chars'
                    '${s3Uri.isNotEmpty ? ' · $s3Uri' : ''}'
                    '${needsOcr ? ' · ⚠️ needs_ocr' : ''}',
                  ),
                  trailing: IconButton(
                    icon: Icon(Icons.delete_outline, color: AppTheme.error),
                    onPressed: () async {
                      await ref.read(agentsRepositoryProvider).deleteDocument(d['id'].toString());
                      await ref.read(agentsStatusProvider.notifier).refresh();
                    },
                  ),
                  children: outline
                      .map((sec) {
                        final sm = (sec as Map).cast<String, dynamic>();
                        return ListTile(
                          dense: true,
                          title: Text('[#${sm['index']}] ${sm['title']}'),
                          subtitle: Text('Líneas ${sm['start_line']}..${sm['end_line']}'),
                        );
                      })
                      .toList(),
                );
              }),
            ],
          ),
        ),
        const SizedBox(height: 22),

        _PanelCard(
          title: 'Datasets SQL Gobernados · Solo Lectura (${datasets.length})',
          subtitle: 'Tablas analíticas consultables por los agentes mediante PRAGMA query_only = ON (máx. 200 filas)',
          trailing: ElevatedButton.icon(
            onPressed: _busy ? null : _openDatasetDialog,
            icon: const Icon(Icons.add_chart, size: 16),
            label: const Text('Importar CSV'),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ...datasets.map((raw) {
                final ds = (raw as Map).cast<String, dynamic>();
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.table_chart_outlined, color: AppTheme.primary),
                  title: Text('${ds['name']} (${ds['table_name']})'),
                  subtitle: Text('${ds['row_count']} filas · columnas: ${(ds['columns'] as List?)?.join(', ') ?? ''}'),
                  trailing: IconButton(
                    icon: Icon(Icons.delete_outline, color: AppTheme.error),
                    onPressed: () async {
                      await ref.read(agentsRepositoryProvider).deleteDataset(ds['id'].toString());
                      await ref.read(agentsStatusProvider.notifier).refresh();
                    },
                  ),
                );
              }),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _sqlCtrl,
                      decoration: const InputDecoration(labelText: 'Consola SQL Solo Lectura (SELECT / WITH)', isDense: true),
                    ),
                  ),
                  const SizedBox(width: 10),
                  ElevatedButton.icon(
                    onPressed: _busy
                        ? null
                        : () async {
                            try {
                              final res = await ref.read(agentsRepositoryProvider).queryDatasetSql(_sqlCtrl.text.trim());
                              setState(() => _sqlResult = res);
                            } catch (e) {
                              _snack('$e', isError: true);
                            }
                          },
                    icon: const Icon(Icons.play_arrow, size: 16),
                    label: const Text('Consultar'),
                  ),
                ],
              ),
              if (_sqlResult != null) ...[
                const SizedBox(height: 8),
                Text(
                  'Columnas: ${_sqlResult!['columns']} · Filas (${_sqlResult!['row_count']}): ${_sqlResult!['rows']}',
                  style: TextStyle(fontFamily: 'monospace', fontSize: 11, color: AppTheme.textSecondary),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 22),

        _PanelCard(
          title: 'Memoria de Largo Plazo & Borrado RGPD Art. 17 (${memories.length})',
          subtitle: 'Hechos persistentes por sujeto con derecho de supresión auditado en SIEM SHA-256',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _eraseSubjectCtrl,
                      decoration: const InputDecoration(labelText: 'Sujeto / Email para borrado RGPD Art. 17'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  OutlinedButton.icon(
                    onPressed: _busy
                        ? null
                        : () async {
                            final subj = _eraseSubjectCtrl.text.trim();
                            if (subj.isEmpty) return;
                            final res = await ref.read(agentsRepositoryProvider).eraseSubjectMemories(subj);
                            await ref.read(agentsStatusProvider.notifier).refresh();
                            _snack('Eliminados ${res['erased_count'] ?? 0} hechos de memoria para $subj (SIEM CEF:0 registrado)');
                          },
                    icon: Icon(Icons.delete_forever, color: AppTheme.error),
                    label: Text('Borrar Memoria RGPD', style: TextStyle(color: AppTheme.error)),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (memories.isEmpty)
                Text('No hay hechos almacenados en memoria.', style: TextStyle(color: AppTheme.textMuted))
              else
                ...memories.take(15).map((raw) {
                  final m = (raw as Map).cast<String, dynamic>();
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.memory, size: 18, color: AppTheme.secondary),
                    title: Text('${m['fact']}'),
                    subtitle: Text('Sujeto: ${m['subject']} · Categoría: ${m['category']}'),
                  );
                }),
            ],
          ),
        ),
      ],
    );
  }
}

class _KpiCard extends StatelessWidget {
  final String title;
  final String value;
  final IconData icon;
  final Color color;

  const _KpiCard({
    required this.title,
    required this.value,
    required this.icon,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 210,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.surfaceBorder),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, color: color, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(value, style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
                Text(title, style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PanelCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final Widget? trailing;
  final Widget child;

  const _PanelCard({
    required this.title,
    required this.subtitle,
    this.trailing,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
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
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
                    const SizedBox(height: 2),
                    Text(subtitle, style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                  ],
                ),
              ),
              if (trailing != null) trailing!,
            ],
          ),
          const SizedBox(height: 16),
          child,
        ],
      ),
    );
  }
}

class _TagChip extends StatelessWidget {
  final String label;
  final Color color;

  const _TagChip({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color)),
    );
  }
}
