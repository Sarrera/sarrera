import 'package:flutter/material.dart';
import '../../../core/theme/app_theme.dart';
import '../data/workloads_repository.dart';
import '../domain/workload_models.dart';

class SubmitWorkloadDialog extends StatefulWidget {
  final List<WorkloadProject> projects;
  final List<WorkloadTemplate> templates;
  final List<WorkloadEnvironment> environments;
  final List<ComputeProfile> computeProfiles;
  final String? initialTemplateId;
  final VoidCallback onSubmitted;

  const SubmitWorkloadDialog({
    super.key,
    required this.projects,
    required this.templates,
    required this.environments,
    required this.computeProfiles,
    this.initialTemplateId,
    required this.onSubmitted,
  });

  @override
  State<SubmitWorkloadDialog> createState() => _SubmitWorkloadDialogState();
}

class _SubmitWorkloadDialogState extends State<SubmitWorkloadDialog> {
  final _repo = WorkloadsRepository();
  final _nameCtrl = TextEditingController();
  final _aliasCtrl = TextEditingController();
  final _gitCtrl = TextEditingController();
  final _cmdCtrl = TextEditingController();
  late bool _useTemplate;
  String? _selectedTemplateId;
  String _kind = 'workspace';
  String? _selectedProjectId;
  String? _selectedEnvId;
  String? _selectedComputeId;
  int _idleTimeoutMin = 30;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _useTemplate = true;
    _selectedTemplateId = widget.initialTemplateId ?? (widget.templates.isNotEmpty ? widget.templates.first.id : null);
    _selectedProjectId = widget.projects.isNotEmpty ? widget.projects.first.id : 'proj-ai-research';
    _selectedEnvId = widget.environments.isNotEmpty ? widget.environments.first.id : null;
    _selectedComputeId = widget.computeProfiles.isNotEmpty ? widget.computeProfiles.first.id : null;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _aliasCtrl.dispose();
    _gitCtrl.dispose();
    _cmdCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final payload = <String, dynamic>{
        'name': _nameCtrl.text.trim().isEmpty ? null : _nameCtrl.text.trim(),
        'project_id': _selectedProjectId,
        'idle_timeout_min': _idleTimeoutMin,
      };
      if (_useTemplate && _selectedTemplateId != null) {
        payload['template_id'] = _selectedTemplateId;
      } else {
        payload['kind'] = _kind;
        payload['environment_id'] = _selectedEnvId;
        payload['compute_profile_id'] = _selectedComputeId;
        if (_cmdCtrl.text.trim().isNotEmpty) {
          payload['command'] = _cmdCtrl.text.trim();
        }
      }
      if (_aliasCtrl.text.trim().isNotEmpty) payload['model_alias'] = _aliasCtrl.text.trim();
      if (_gitCtrl.text.trim().isNotEmpty) payload['git_repo'] = _gitCtrl.text.trim();
      payload.removeWhere((k, v) => v == null);

      await _repo.submitWorkload(payload);
      widget.onSubmitted();
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tpl = widget.templates.where((t) => t.id == _selectedTemplateId).firstOrNull;
    final showAlias = (_useTemplate && tpl?.kind == 'inference') || (!_useTemplate && _kind == 'inference');

    return AlertDialog(
      backgroundColor: AppTheme.surface,
      title: const Row(
        children: [
          Icon(Icons.rocket_launch_outlined, size: 20),
          SizedBox(width: 8),
          Text('New AI Workload'),
        ],
      ),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: true, label: Text('Quick Template'), icon: Icon(Icons.auto_awesome, size: 16)),
                  ButtonSegment(value: false, label: Text('Custom'), icon: Icon(Icons.tune, size: 16)),
                ],
                selected: {_useTemplate},
                onSelectionChanged: (s) => setState(() => _useTemplate = s.first),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _nameCtrl,
                decoration: const InputDecoration(
                  labelText: 'Workload Name (optional)',
                  hintText: 'e.g. my-research-lab',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: _selectedProjectId,
                decoration: const InputDecoration(labelText: 'Project (GPU Quota)', border: OutlineInputBorder()),
                items: widget.projects
                    .map((p) => DropdownMenuItem(
                          value: p.id,
                          child: Text('${p.name} (${p.allocatedGpus}/${p.deservedGpus} deserved · max ${p.limitGpus} GPU)'),
                        ))
                    .toList(),
                onChanged: (v) => setState(() => _selectedProjectId = v),
              ),
              const SizedBox(height: 12),
              if (_useTemplate) ...[
                const Text('Select Template (1-click)', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: widget.templates.map((t) {
                    final sel = t.id == _selectedTemplateId;
                    return ChoiceChip(
                      selected: sel,
                      label: Text(t.name, style: const TextStyle(fontSize: 12)),
                      onSelected: (_) => setState(() => _selectedTemplateId = t.id),
                    );
                  }).toList(),
                ),
                if (tpl != null) ...[
                  const SizedBox(height: 8),
                  Text(tpl.description, style: TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
                ],
              ] else ...[
                DropdownButtonFormField<String>(
                  value: _kind,
                  decoration: const InputDecoration(labelText: 'Workload Type', border: OutlineInputBorder()),
                  items: const [
                    DropdownMenuItem(value: 'workspace', child: Text('Workspace (Interactive, non-preemptible)')),
                    DropdownMenuItem(value: 'training', child: Text('Training (Batch, preemptible)')),
                    DropdownMenuItem(value: 'inference', child: Text('Inference (OpenAI endpoint -> LiteLLM)')),
                  ],
                  onChanged: (v) => setState(() => _kind = v ?? 'workspace'),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: _selectedEnvId,
                  decoration: const InputDecoration(labelText: 'Environment', border: OutlineInputBorder()),
                  items: widget.environments
                      .map((e) => DropdownMenuItem(value: e.id, child: Text('${e.name} (${e.kind})')))
                      .toList(),
                  onChanged: (v) => setState(() => _selectedEnvId = v),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: _selectedComputeId,
                  decoration: const InputDecoration(labelText: 'Compute Profile (GPU/VRAM)', border: OutlineInputBorder()),
                  items: widget.computeProfiles
                      .map((c) => DropdownMenuItem(value: c.id, child: Text('${c.name} · ${c.sharingMode}')))
                      .toList(),
                  onChanged: (v) => setState(() => _selectedComputeId = v),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _cmdCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Command Override (optional)',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
              if (showAlias) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _aliasCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Gateway Model Alias (LiteLLM)',
                    hintText: 'e.g. my-finetuned-qwen',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _gitCtrl,
                decoration: const InputDecoration(
                  labelText: 'Git Repository URL (optional)',
                  hintText: 'https://github.com/org/repo.git',
                  border: OutlineInputBorder(),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: TextStyle(color: AppTheme.error, fontSize: 12)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton.icon(
          onPressed: _submitting ? null : _submit,
          icon: _submitting
              ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.play_arrow, size: 18),
          label: const Text('Launch'),
        ),
      ],
    );
  }
}
