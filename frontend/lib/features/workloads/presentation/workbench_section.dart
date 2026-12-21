// ignore: avoid_web_libraries_in_flutter
import 'dart:html' as html;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../core/constants/api_constants.dart';
import '../../../core/theme/app_theme.dart';
import '../data/workloads_repository.dart';
import '../domain/workload_models.dart';
import 'submit_workload_dialog.dart';
import 'workload_logs_dialog.dart';

class WorkbenchSection extends StatefulWidget {
  const WorkbenchSection({super.key});

  @override
  State<WorkbenchSection> createState() => _WorkbenchSectionState();
}

class _WorkbenchSectionState extends State<WorkbenchSection> {
  final _repo = WorkloadsRepository();
  bool _loading = true;
  String? _error;
  List<WorkloadItem> _workloads = const [];
  List<WorkloadProject> _projects = const [];
  List<WorkloadTemplate> _templates = const [];
  List<WorkloadEnvironment> _environments = const [];
  List<ComputeProfile> _profiles = const [];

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
      final res = await Future.wait([
        _repo.listWorkloads(),
        _repo.listProjects(),
        _repo.listTemplates(),
        _repo.listEnvironments(),
        _repo.listComputeProfiles(),
      ]);
      if (mounted) {
        setState(() {
          _workloads = res[0] as List<WorkloadItem>;
          _projects = res[1] as List<WorkloadProject>;
          _templates = res[2] as List<WorkloadTemplate>;
          _environments = res[3] as List<WorkloadEnvironment>;
          _profiles = res[4] as List<ComputeProfile>;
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
        onSubmitted: () => Future.delayed(const Duration(milliseconds: 600), _load),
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

  Color _statusColor(String s) {
    switch (s) {
      case 'RUNNING':
        return AppTheme.success;
      case 'QUEUED':
      case 'STARTING':
        return AppTheme.warning;
      case 'PAUSED':
        return AppTheme.info;
      case 'FAILED':
        return AppTheme.error;
      default:
        return AppTheme.textMuted;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.workspaces_outlined, color: AppTheme.accent, size: 20),
                    const SizedBox(width: 8),
                    const Text(
                      'AI Workbench · Workspaces, Training & Inference (Zero-K8s)',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(onPressed: _load, icon: const Icon(Icons.refresh, size: 18), tooltip: 'Refresh'),
                    FilledButton.icon(
                      onPressed: _loading ? null : () => _openSubmit(),
                      icon: const Icon(Icons.add, size: 16),
                      label: const Text('New Workload', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Launch interactive Python/Jupyter/VS Code labs, batch training jobs, or OpenAI inference endpoints on shared GPUs (no Kubernetes required).',
              style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
            ),
            const SizedBox(height: 12),
            if (_templates.isNotEmpty) ...[
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _templates.take(4).map((t) => ActionChip(
                  avatar: Icon(
                    t.kind == 'workspace'
                        ? Icons.laptop_chromebook
                        : (t.kind == 'training' ? Icons.model_training : Icons.dns_outlined),
                    size: 16,
                  ),
                  label: Text(t.name, style: const TextStyle(fontSize: 11)),
                  onPressed: () => _openSubmit(t.id),
                )).toList(),
              ),
              const SizedBox(height: 14),
            ],
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null)
              Text('Workbench unavailable: $_error', style: TextStyle(fontSize: 12, color: AppTheme.textMuted))
            else if (_workloads.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceElevated,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: AppTheme.surfaceBorder),
                ),
                child: Text(
                  'No active workloads yet. Click a quick template above to spin up your first workspace or job.',
                  style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                ),
              )
            else
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: _workloads.map((wl) {
                  final sc = _statusColor(wl.status);
                  return Container(
                    width: 310,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppTheme.surfaceElevated,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: sc.withValues(alpha: 0.4)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(wl.name, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: sc.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(wl.status, style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: sc)),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${wl.kind.toUpperCase()} · ${wl.gpuFraction} GPU (${wl.vramGb.toStringAsFixed(0)} GB)${wl.emulatedGpu ? " · EMU" : ""}',
                          style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                        ),
                        if (wl.nodeName.isNotEmpty)
                          Text('Node: ${wl.nodeName}', style: TextStyle(fontSize: 10, color: AppTheme.textMuted)),
                        if (wl.modelAlias.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          InkWell(
                            onTap: () {
                              Clipboard.setData(ClipboardData(text: wl.modelAlias));
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('Copied model alias: ${wl.modelAlias}')),
                              );
                            },
                            child: Text('Model: ${wl.modelAlias} (copy)', style: TextStyle(fontSize: 11, color: AppTheme.accent)),
                          ),
                        ],
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            if (wl.kind == 'workspace' && wl.status == 'RUNNING')
                              FilledButton.tonalIcon(
                                onPressed: () => html.window.open(ApiConstants.workspaceOpenUrl(wl.id), '_blank'),
                                icon: const Icon(Icons.open_in_new, size: 14),
                                label: const Text('Open', style: TextStyle(fontSize: 11)),
                              ),
                            if (wl.status == 'RUNNING')
                              OutlinedButton(
                                onPressed: () => _action(wl, 'pause'),
                                child: const Text('Pause', style: TextStyle(fontSize: 11)),
                              ),
                            if (wl.status == 'PAUSED' || wl.status == 'STOPPED')
                              OutlinedButton(
                                onPressed: () => _action(wl, 'resume'),
                                child: const Text('Resume', style: TextStyle(fontSize: 11)),
                              ),
                            IconButton(
                              tooltip: 'Logs & Events',
                              icon: const Icon(Icons.terminal, size: 16),
                              onPressed: () => showDialog(context: context, builder: (_) => WorkloadLogsDialog(workload: wl)),
                            ),
                            IconButton(
                              tooltip: 'Delete',
                              icon: Icon(Icons.delete_outline, size: 16, color: AppTheme.error),
                              onPressed: () => _action(wl, 'delete'),
                            ),
                          ],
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
  }
}
