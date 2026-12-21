// ignore: avoid_web_libraries_in_flutter
import 'dart:html' as html;
import 'package:flutter/material.dart';
import '../../../core/constants/api_constants.dart';
import '../../../core/theme/app_theme.dart';
import '../data/workloads_repository.dart';
import '../domain/workload_models.dart';
import 'submit_workload_dialog.dart';
import 'workload_logs_dialog.dart';

class WorkloadsView extends StatefulWidget {
  final int selectedTab;

  const WorkloadsView({super.key, this.selectedTab = 0});

  @override
  State<WorkloadsView> createState() => _WorkloadsViewState();
}

class _WorkloadsViewState extends State<WorkloadsView> with SingleTickerProviderStateMixin {
  final _repo = WorkloadsRepository();
  late TabController _tabs;

  bool _loading = true;
  String? _error;
  String _kindFilter = '';
  Map<String, dynamic> _overview = const {};
  List<WorkloadItem> _workloads = const [];
  List<WorkloadProject> _projects = const [];
  List<WorkloadEnvironment> _environments = const [];
  List<ComputeProfile> _profiles = const [];
  List<DataSourceItem> _dataSources = const [];
  List<WorkloadTemplate> _templates = const [];
  List<WorkerNodeTelemetry> _workers = const [];

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 4, vsync: this, initialIndex: widget.selectedTab.clamp(0, 3));
    _load();
  }

  @override
  void didUpdateWidget(covariant WorkloadsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedTab != widget.selectedTab) {
      _tabs.animateTo(widget.selectedTab.clamp(0, 3));
    }
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await Future.wait([
        _repo.getOverview(refresh: true),
        _repo.listWorkloads(kind: _kindFilter.isEmpty ? null : _kindFilter),
        _repo.listProjects(),
        _repo.listEnvironments(),
        _repo.listComputeProfiles(),
        _repo.listDataSources(),
        _repo.listTemplates(),
        _repo.getWorkerTelemetry(refresh: true),
      ]);
      if (mounted) {
        setState(() {
          _overview = res[0] as Map<String, dynamic>;
          _workloads = res[1] as List<WorkloadItem>;
          _projects = res[2] as List<WorkloadProject>;
          _environments = res[3] as List<WorkloadEnvironment>;
          _profiles = res[4] as List<ComputeProfile>;
          _dataSources = res[5] as List<DataSourceItem>;
          _templates = res[6] as List<WorkloadTemplate>;
          _workers = res[7] as List<WorkerNodeTelemetry>;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  void _openSubmit([String? templateId]) {
    showDialog(
      context: context,
      builder: (_) => SubmitWorkloadDialog(
        projects: _projects,
        templates: _templates,
        environments: _environments,
        computeProfiles: _profiles,
        initialTemplateId: templateId,
        onSubmitted: () => Future.delayed(const Duration(milliseconds: 700), _load),
      ),
    );
  }

  Future<void> _action(WorkloadItem wl, String act) async {
    try {
      await _repo.workloadAction(wl.id, act);
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
      }
    }
  }

  Future<void> _runSchedulerTick() async {
    try {
      final res = await _repo.triggerSchedulerTick();
      final acts = (res['actions'] as List?)?.length ?? 0;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Scheduler tick complete ($acts action(s))')),
        );
      }
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  void _showProjectDialog([WorkloadProject? existing]) {
    final idCtrl = TextEditingController(text: existing?.id ?? '');
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final deptCtrl = TextEditingController(text: existing?.department ?? 'R&D');
    final deservedCtrl = TextEditingController(text: (existing?.deservedGpus ?? 1.0).toString());
    final limitCtrl = TextEditingController(text: (existing?.limitGpus ?? 2.0).toString());
    final weightCtrl = TextEditingController(text: (existing?.overQuotaWeight ?? 1.0).toString());

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(existing == null ? 'New Project' : 'Edit Project · ${existing.name}'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: idCtrl, enabled: existing == null, decoration: const InputDecoration(labelText: 'Project ID', border: OutlineInputBorder())),
              const SizedBox(height: 10),
              TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Display Name', border: OutlineInputBorder())),
              const SizedBox(height: 10),
              TextField(controller: deptCtrl, decoration: const InputDecoration(labelText: 'Department', border: OutlineInputBorder())),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: TextField(controller: deservedCtrl, decoration: const InputDecoration(labelText: 'Deserved GPUs', border: OutlineInputBorder()))),
                  const SizedBox(width: 8),
                  Expanded(child: TextField(controller: limitCtrl, decoration: const InputDecoration(labelText: 'Limit GPUs', border: OutlineInputBorder()))),
                ],
              ),
              const SizedBox(height: 10),
              TextField(controller: weightCtrl, decoration: const InputDecoration(labelText: 'Over-Quota Weight', border: OutlineInputBorder())),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              await _repo.saveProject({
                'id': idCtrl.text.trim(),
                'name': nameCtrl.text.trim(),
                'department': deptCtrl.text.trim(),
                'deserved_gpus': double.tryParse(deservedCtrl.text) ?? 1.0,
                'limit_gpus': double.tryParse(limitCtrl.text) ?? 2.0,
                'over_quota_weight': double.tryParse(weightCtrl.text) ?? 1.0,
              });
              if (ctx.mounted) Navigator.of(ctx).pop();
              await _load();
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  void _showWorkerDialog() {
    final nameCtrl = TextEditingController();
    final urlCtrl = TextEditingController(text: 'http://192.168.252.47:8006');
    final poolCtrl = TextEditingController(text: 'pool-gpu-premium');

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Text('Register Worker Node Agent'),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Node Name', hintText: 'sarrera-node-2', border: OutlineInputBorder())),
              const SizedBox(height: 10),
              TextField(controller: urlCtrl, decoration: const InputDecoration(labelText: 'Worker Agent URL', border: OutlineInputBorder())),
              const SizedBox(height: 10),
              TextField(controller: poolCtrl, decoration: const InputDecoration(labelText: 'Pool ID', border: OutlineInputBorder())),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              await _repo.saveWorker({
                'node_name': nameCtrl.text.trim(),
                'worker_url': urlCtrl.text.trim(),
                'pool_id': poolCtrl.text.trim(),
              });
              if (ctx.mounted) Navigator.of(ctx).pop();
              await _load();
            },
            child: const Text('Register'),
          ),
        ],
      ),
    );
  }

  Color _statusColor(String s) {
    switch (s) {
      case 'RUNNING':
      case 'BALANCED':
      case 'SUCCEEDED':
        return AppTheme.success;
      case 'QUEUED':
      case 'STARTING':
      case 'BORROWING':
        return AppTheme.warning;
      case 'PAUSED':
        return AppTheme.info;
      case 'FAILED':
      case 'STARVED':
      case 'PREEMPTED':
        return AppTheme.error;
      default:
        return AppTheme.textMuted;
    }
  }

  @override
  Widget build(BuildContext context) {
    final gpusTotal = _overview['gpus_total'] ?? 0;
    final gpusEmu = _overview['gpus_emulated'] ?? 0;
    final vramUsed = (_overview['vram_used_gb'] as num?)?.toDouble() ?? 0.0;
    final vramTotal = (_overview['vram_total_gb'] as num?)?.toDouble() ?? 0.0;
    final workersOnline = _overview['workers_online'] ?? 0;
    final workersTotal = _overview['workers_total'] ?? 0;

    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('AI Workloads & Workbench', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
                      const SizedBox(width: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: AppTheme.accent.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text('ZERO-K8S', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppTheme.accent)),
                      ),
                      if ((gpusEmu as int) > 0) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: AppTheme.warning.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text('$gpusEmu EMULATED GPU(S)', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppTheme.warning)),
                        ),
                      ],
                    ],
                  ),
                  Text(
                    'Run:ai-style Workspaces, batch Training (Fair-Share & Preemption), and self-service Inference over Docker.',
                    style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  OutlinedButton.icon(
                    onPressed: _runSchedulerTick,
                    icon: const Icon(Icons.sync, size: 16),
                    label: const Text('Run Scheduler Tick'),
                  ),
                  const SizedBox(width: 8),
                  IconButton(onPressed: _load, icon: const Icon(Icons.refresh), tooltip: 'Refresh'),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: () => _openSubmit(),
                    icon: const Icon(Icons.rocket_launch_outlined, size: 16),
                    label: const Text('New Workload'),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),
          // Summary KPIs
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              _kpi('Workers Online', '$workersOnline / $workersTotal', Icons.dns_outlined, AppTheme.info),
              _kpi('GPUs Available', '$gpusTotal (${gpusEmu} emu)', Icons.memory, AppTheme.warning),
              _kpi('VRAM Allocated', '${vramUsed.toStringAsFixed(1)} / ${vramTotal.toStringAsFixed(1)} GB', Icons.storage, AppTheme.accent),
              _kpi('Active Workloads', '${_overview['workloads_total'] ?? 0}', Icons.workspaces_outlined, AppTheme.success),
            ],
          ),
          const SizedBox(height: 16),
          TabBar(
            controller: _tabs,
            isScrollable: true,
            tabs: const [
              Tab(text: 'Workloads & Jobs', icon: Icon(Icons.workspaces_outlined, size: 16)),
              Tab(text: 'Projects & Quotas', icon: Icon(Icons.account_tree_outlined, size: 16)),
              Tab(text: 'Templates & Assets', icon: Icon(Icons.layers_outlined, size: 16)),
              Tab(text: 'Worker GPUs & Emulation', icon: Icon(Icons.developer_board, size: 16)),
            ],
          ),
          const SizedBox(height: 12),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(_error!, style: TextStyle(color: AppTheme.error)),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : TabBarView(
                    controller: _tabs,
                    children: [
                      _buildWorkloadsTab(),
                      _buildProjectsTab(),
                      _buildAssetsTab(),
                      _buildGpusTab(),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _kpi(String label, String value, IconData icon, Color color) => Container(
        width: 210,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppTheme.surfaceBorder),
        ),
        child: Row(
          children: [
            Icon(icon, color: color, size: 22),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
                  Text(value, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                ],
              ),
            ),
          ],
        ),
      );

  Widget _buildWorkloadsTab() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          children: [
            for (final pair in const [
              ('', 'All'),
              ('workspace', 'Workspaces'),
              ('training', 'Training'),
              ('inference', 'Inference'),
            ])
              ChoiceChip(
                selected: _kindFilter == pair.$1,
                label: Text(pair.$2),
                onSelected: (_) {
                  setState(() => _kindFilter = pair.$1);
                  _load();
                },
              ),
          ],
        ),
        const SizedBox(height: 12),
        Expanded(
          child: _workloads.isEmpty
              ? Center(
                  child: Text(
                    'No workloads yet. Click "New Workload" to launch a Workspace, Training job, or Inference endpoint.',
                    style: TextStyle(color: AppTheme.textSecondary),
                  ),
                )
              : ListView.separated(
                  itemCount: _workloads.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (_, idx) {
                    final wl = _workloads[idx];
                    final sc = _statusColor(wl.status);
                    return Card(
                      child: ListTile(
                        leading: Icon(
                          wl.kind == 'workspace'
                              ? Icons.laptop_chromebook
                              : (wl.kind == 'training' ? Icons.model_training : Icons.dns_outlined),
                          color: sc,
                        ),
                        title: Row(
                          children: [
                            Text(wl.name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(color: sc.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(4)),
                              child: Text(wl.status, style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: sc)),
                            ),
                            if (wl.emulatedGpu) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(color: AppTheme.warning.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(4)),
                                child: Text('EMULATED GPU', style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: AppTheme.warning)),
                              ),
                            ],
                          ],
                        ),
                        subtitle: Text(
                          '${wl.kind.toUpperCase()} · Project: ${wl.projectId} · ${wl.gpuFraction} GPU (${wl.vramGb.toStringAsFixed(0)} GB) · Node: ${wl.nodeName.isEmpty ? "pending" : wl.nodeName} · Reason: ${wl.statusReason}'
                          '${wl.modelAlias.isNotEmpty ? " · Model: ${wl.modelAlias}" : ""}'
                          '${wl.preemptionCount > 0 ? " · Preemptions: ${wl.preemptionCount}" : ""}',
                          style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                        ),
                        trailing: Wrap(
                          spacing: 6,
                          children: [
                            if (wl.kind == 'workspace' && wl.status == 'RUNNING')
                              FilledButton.tonalIcon(
                                onPressed: () => html.window.open(ApiConstants.workspaceOpenUrl(wl.id), '_blank'),
                                icon: const Icon(Icons.open_in_new, size: 14),
                                label: const Text('Open', style: TextStyle(fontSize: 11)),
                              ),
                            if (wl.status == 'RUNNING')
                              IconButton(tooltip: 'Pause', icon: const Icon(Icons.pause_circle_outline), onPressed: () => _action(wl, 'pause')),
                            if (wl.status == 'PAUSED' || wl.status == 'STOPPED' || wl.status == 'FAILED')
                              IconButton(tooltip: 'Resume', icon: const Icon(Icons.play_circle_outline), onPressed: () => _action(wl, 'resume')),
                            IconButton(
                              tooltip: 'Logs & Events',
                              icon: const Icon(Icons.terminal),
                              onPressed: () => showDialog(context: context, builder: (_) => WorkloadLogsDialog(workload: wl)),
                            ),
                            IconButton(tooltip: 'Delete', icon: Icon(Icons.delete_outline, color: AppTheme.error), onPressed: () => _action(wl, 'delete')),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildProjectsTab() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton.tonalIcon(
            onPressed: () => _showProjectDialog(),
            icon: const Icon(Icons.add, size: 16),
            label: const Text('New Project'),
          ),
        ),
        const SizedBox(height: 10),
        Expanded(
          child: Wrap(
            spacing: 12,
            runSpacing: 12,
            children: _projects.map((p) {
              final sc = _statusColor(p.status);
              final pct = p.limitGpus > 0 ? (p.allocatedGpus / p.limitGpus).clamp(0.0, 1.0) : 0.0;
              return Container(
                width: 340,
                padding: const EdgeInsets.all(16),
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
                        Expanded(child: Text(p.name, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold))),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(color: sc.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(4)),
                          child: Text(p.status, style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: sc)),
                        ),
                      ],
                    ),
                    Text('${p.department} · Pool: ${p.poolId} · Weight: ${p.overQuotaWeight}', style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
                    const SizedBox(height: 10),
                    Text('GPUs: ${p.allocatedGpus.toStringAsFixed(2)} allocated / ${p.deservedGpus.toStringAsFixed(2)} deserved / ${p.limitGpus.toStringAsFixed(2)} limit', style: const TextStyle(fontSize: 12)),
                    const SizedBox(height: 6),
                    LinearProgressIndicator(value: pct, minHeight: 6, borderRadius: BorderRadius.circular(4)),
                    const SizedBox(height: 8),
                    Text('Running: ${p.runningWorkloads} · Queued: ${p.queuedWorkloads}', style: TextStyle(fontSize: 11, color: AppTheme.textSecondary)),
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton(onPressed: () => _showProjectDialog(p), child: const Text('Edit')),
                        TextButton(
                          onPressed: () async {
                            await _repo.deleteProject(p.id);
                            await _load();
                          },
                          child: Text('Delete', style: TextStyle(color: AppTheme.error)),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            }).toList(),
          ),
        ),
      ],
    );
  }

  Widget _buildAssetsTab() {
    return ListView(
      children: [
        const Text('1-Click Templates', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: _templates.map((t) => Container(
            width: 300,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: AppTheme.surface, borderRadius: BorderRadius.circular(10), border: Border.all(color: AppTheme.surfaceBorder)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(t.name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                const SizedBox(height: 4),
                Text(t.description, style: TextStyle(fontSize: 11, color: AppTheme.textSecondary)),
                const SizedBox(height: 8),
                FilledButton.tonalIcon(
                  onPressed: () => _openSubmit(t.id),
                  icon: const Icon(Icons.play_arrow, size: 15),
                  label: const Text('Launch', style: TextStyle(fontSize: 11)),
                ),
              ],
            ),
          )).toList(),
        ),
        const SizedBox(height: 20),
        const Text('Environments', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        ..._environments.map((e) => Card(
          child: ListTile(
            dense: true,
            leading: const Icon(Icons.inventory_2_outlined, size: 18),
            title: Text('${e.name} (${e.kind})'),
            subtitle: Text('${e.image}${e.port > 0 ? " · port ${e.port}" : ""}'),
          ),
        )),
        const SizedBox(height: 20),
        const Text('Compute Profiles', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        ..._profiles.map((c) => Card(
          child: ListTile(
            dense: true,
            leading: const Icon(Icons.memory, size: 18),
            title: Text(c.name),
            subtitle: Text('${c.gpuFraction} GPU · ${c.vramGb} GB VRAM · ${c.cpuCores} vCPU · ${c.ramGb} GB RAM · ${c.sharingMode}'),
          ),
        )),
        const SizedBox(height: 20),
        const Text('Data Sources', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        ..._dataSources.map((d) => Card(
          child: ListTile(
            dense: true,
            leading: const Icon(Icons.folder_outlined, size: 18),
            title: Text('${d.name} (${d.kind})'),
            subtitle: Text('${d.uri} -> ${d.mountPath}${d.readOnly ? " (RO)" : " (RW)"}'),
          ),
        )),
      ],
    );
  }

  Widget _buildGpusTab() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton.tonalIcon(
            onPressed: _showWorkerDialog,
            icon: const Icon(Icons.add, size: 16),
            label: const Text('Register Worker Agent'),
          ),
        ),
        const SizedBox(height: 10),
        Expanded(
          child: _workers.isEmpty
              ? Center(child: Text('No worker-agent nodes registered yet.', style: TextStyle(color: AppTheme.textSecondary)))
              : ListView.separated(
                  itemCount: _workers.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 12),
                  itemBuilder: (_, idx) {
                    final w = _workers[idx];
                    return Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(w.reachable ? Icons.check_circle : Icons.error_outline, color: w.reachable ? AppTheme.success : AppTheme.error, size: 18),
                                const SizedBox(width: 8),
                                Text(w.nodeName, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                                const SizedBox(width: 8),
                                Text('${w.workerUrl} · ${w.poolId}', style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
                                const Spacer(),
                                if (w.emulatedGpuMode)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                    decoration: BoxDecoration(color: AppTheme.warning.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(4)),
                                    child: Text('EMULATED MODE', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppTheme.warning)),
                                  ),
                                IconButton(
                                  icon: Icon(Icons.delete_outline, size: 18, color: AppTheme.error),
                                  onPressed: () async {
                                    await _repo.deleteWorker(w.nodeName);
                                    await _load();
                                  },
                                ),
                              ],
                            ),
                            if (!w.reachable)
                              Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: Text('Unreachable: ${w.error}', style: TextStyle(fontSize: 11, color: AppTheme.error)),
                              )
                            else ...[
                              const SizedBox(height: 10),
                              Wrap(
                                spacing: 10,
                                runSpacing: 10,
                                children: w.gpus.map((g) {
                                  final usedPct = g.vramTotalMb > 0 ? (g.vramUsedMb / g.vramTotalMb).clamp(0.0, 1.0) : 0.0;
                                  return Container(
                                    width: 280,
                                    padding: const EdgeInsets.all(12),
                                    decoration: BoxDecoration(
                                      color: AppTheme.surfaceElevated,
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(color: g.emulated ? AppTheme.warning.withValues(alpha: 0.5) : AppTheme.surfaceBorder),
                                    ),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text('${g.id} · ${g.name}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                                        Text('Mode: ${g.sharingMode} · Alloc: ${(g.allocatedFraction * 100).toStringAsFixed(0)}%', style: TextStyle(fontSize: 10, color: AppTheme.textMuted)),
                                        const SizedBox(height: 6),
                                        LinearProgressIndicator(value: usedPct, minHeight: 6, borderRadius: BorderRadius.circular(4)),
                                        const SizedBox(height: 4),
                                        Text(
                                          'VRAM: ${(g.vramUsedMb / 1024).toStringAsFixed(1)} / ${(g.vramTotalMb / 1024).toStringAsFixed(1)} GB (${g.workloads.length} workload(s))',
                                          style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                                        ),
                                      ],
                                    ),
                                  );
                                }).toList(),
                              ),
                            ],
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
