import 'package:flutter/material.dart';
import '../../../core/theme/app_theme.dart';
import '../data/workloads_repository.dart';
import '../domain/workload_models.dart';

class WorkloadLogsDialog extends StatefulWidget {
  final WorkloadItem workload;

  const WorkloadLogsDialog({super.key, required this.workload});

  @override
  State<WorkloadLogsDialog> createState() => _WorkloadLogsDialogState();
}

class _WorkloadLogsDialogState extends State<WorkloadLogsDialog> {
  final _repo = WorkloadsRepository();
  String _logs = '';
  List<Map<String, dynamic>> _events = const [];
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
        _repo.getLogs(widget.workload.id, tail: 250),
        _repo.getEvents(widget.workload.id),
      ]);
      if (mounted) {
        setState(() {
          _logs = (results[0] as Map<String, dynamic>)['logs']?.toString() ?? '';
          _events = results[1] as List<Map<String, dynamic>>;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _logs = 'Error loading logs: $e';
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppTheme.surface,
      title: Row(
        children: [
          const Icon(Icons.terminal, size: 20),
          const SizedBox(width: 8),
          Expanded(child: Text('${widget.workload.name} · Logs & Events')),
          IconButton(icon: const Icon(Icons.refresh, size: 18), onPressed: _load),
        ],
      ),
      content: SizedBox(
        width: 720,
        height: 460,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : DefaultTabController(
                length: 2,
                child: Column(
                  children: [
                    const TabBar(
                      tabs: [
                        Tab(text: 'Container Logs'),
                        Tab(text: 'Lifecycle Events'),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: TabBarView(
                        children: [
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.45),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: AppTheme.surfaceBorder),
                            ),
                            child: SingleChildScrollView(
                              child: SelectableText(
                                _logs.isEmpty ? 'No logs available yet.' : _logs,
                                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                              ),
                            ),
                          ),
                          ListView.separated(
                            itemCount: _events.length,
                            separatorBuilder: (_, __) => const Divider(height: 1),
                            itemBuilder: (_, idx) {
                              final ev = _events[idx];
                              return ListTile(
                                dense: true,
                                leading: const Icon(Icons.bolt, size: 16),
                                title: Text('${ev['event_type']} · ${ev['message']}', style: const TextStyle(fontSize: 12)),
                                subtitle: Text('Actor: ${ev['actor']}', style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Close')),
      ],
    );
  }
}
