import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/constants/api_constants.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/theme/app_theme.dart';
import '../domain/node_model.dart';
import 'node_pools_tab.dart';
import '../../users/domain/user_model.dart';
import '../../users/domain/group_model.dart';
import '../../auth/presentation/login_dialog.dart';
// ignore: avoid_web_libraries_in_flutter
import 'dart:html' as html;

class NodesView extends ConsumerStatefulWidget {
  final int selectedTab;

  const NodesView({super.key, this.selectedTab = 0});

  @override
  ConsumerState<NodesView> createState() => _NodesViewState();
}

class _NodesViewState extends ConsumerState<NodesView> {
  final _aliasController = TextEditingController(text: 'basic-coder');
  final _backendController = TextEditingController(text: 'ollama/qwen2.5-coder:1.5b');
  final _hostController = TextEditingController(text: 'http://192.168.252.50:11434');
  final _rpmController = TextEditingController(text: '60');
  final _weightController = TextEditingController(text: '5');

  bool _isRegistering = false;
  bool _isPinging = false;
  String? _pingResult;
  String _accessSearchQuery = '';

  final Map<String, int?> _nodePings = {};
  final Map<String, bool> _nodePinging = {};

  @override
  void dispose() {
    _aliasController.dispose();
    _backendController.dispose();
    _hostController.dispose();
    _rpmController.dispose();
    _weightController.dispose();
    super.dispose();
  }

  Future<void> _pingNode() async {
    final host = _hostController.text.trim();
    if (host.isEmpty) return;

    setState(() {
      _isPinging = true;
      _pingResult = null;
    });

    final latency = await ref.read(nodeRepositoryProvider).pingNode(host);

    if (mounted) {
      setState(() {
        _isPinging = false;
        _pingResult = latency != null ? '✅ Reachable ($latency ms)' : '⚠️ Connection attempted / Host requires proxy';
      });
    }
  }

  Future<void> _pingSpecificNode(NodeModel node) async {
    setState(() {
      _nodePinging[node.id] = true;
    });

    final latency = await ref.read(nodeRepositoryProvider).pingNode(node.apiBase);

    if (mounted) {
      setState(() {
        _nodePinging[node.id] = false;
        _nodePings[node.id] = latency;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            latency != null
                ? '⚡ Node "${node.modelName}" reachable (${latency}ms)'
                : '⚠️ Node "${node.modelName}" ping timed out / host unreachable',
          ),
          backgroundColor: latency != null ? AppTheme.success : AppTheme.warning,
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  Future<void> _toggleNodeMaintenance(NodeModel node) async {
    final nextBlocked = !node.isBlocked;
    final actionName = nextBlocked ? 'Drain / Pause' : 'Resume';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(
              nextBlocked ? Icons.pause_circle_outline : Icons.play_circle_outline,
              color: nextBlocked ? AppTheme.warning : AppTheme.success,
            ),
            const SizedBox(width: 10),
            Text('$actionName Node Traffic'),
          ],
        ),
        content: Text(
          nextBlocked
              ? 'Are you sure you want to drain traffic from "${node.modelName}"? LiteLLM will immediately stop routing requests to this node so you can safely perform maintenance or reboots.'
              : 'Restore traffic to "${node.modelName}"? LiteLLM will resume load-balancing active inference requests to this node.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: nextBlocked ? AppTheme.warning : AppTheme.success,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(actionName),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      final success = await ref.read(nodesProvider.notifier).toggleBlockNode(node.id, nextBlocked);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              success
                  ? (nextBlocked ? '⏸️ Node "${node.modelName}" is now DRAINED (Maintenance mode)' : '▶️ Node "${node.modelName}" restored to active routing')
                  : '❌ Failed to update node maintenance state',
            ),
            backgroundColor: success ? (nextBlocked ? AppTheme.warning : AppTheme.success) : AppTheme.error,
          ),
        );
      }
    }
  }

  Future<void> _confirmDeleteNode(NodeModel node) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Unregister Compute Node'),
        content: Text('Are you sure you want to remove "${node.modelName}" (${node.backendModel}) from the cluster?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.error),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Remove Node'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      final success = await ref.read(nodesProvider.notifier).deleteNode(node.id);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(success ? 'Node "${node.modelName}" removed from cluster' : '❌ Failed to delete node'),
            backgroundColor: success ? AppTheme.success : AppTheme.error,
          ),
        );
      }
    }
  }

  void _showTerminalModal(BuildContext context, NodeModel node) {
    showDialog(
      context: context,
      builder: (ctx) => SelectionArea(
        child: Dialog(
          backgroundColor: AppTheme.surfaceElevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: AppTheme.surfaceBorder),
          ),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 620),
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: AppTheme.primary.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Icon(Icons.terminal, color: AppTheme.primary, size: 22),
                        ),
                        const SizedBox(width: 12),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Terminal & SSH: ${node.vmName}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                            Text('Host IP: ${node.hostIp} · Port 22 / Multipass CLI', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                          ],
                        ),
                      ],
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, size: 20),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                _buildCliSnippet(
                  title: '⚡ Fast Interactive Shell (Multipass CLI)',
                  description: 'Direct console access to the VM operating system without SSH keys',
                  command: 'multipass shell ${node.vmName}',
                ),
                const SizedBox(height: 12),
                _buildCliSnippet(
                  title: '🔑 Direct SSH Network Access',
                  description: 'Standard SSH connection using system terminal',
                  command: 'ssh ubuntu@${node.hostIp}',
                ),
                const SizedBox(height: 12),
                _buildCliSnippet(
                  title: '🐳 Docker Container Status Check',
                  description: 'Inspect Ollama, cAdvisor, and Node Exporter container states',
                  command: 'multipass exec ${node.vmName} -- sudo docker ps',
                ),
                const SizedBox(height: 12),
                _buildCliSnippet(
                  title: '🤖 Ollama Local Models Inspection',
                  description: 'Verify downloaded models inside the node engine',
                  command: 'multipass exec ${node.vmName} -- sudo docker exec ollama ollama list',
                ),
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    OutlinedButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: const Text('Close'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showOperationsModal(BuildContext context, NodeModel node) {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: AppTheme.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: AppTheme.surfaceBorder),
        ),
        child: SelectionArea(
          child: Container(
            constraints: const BoxConstraints(maxWidth: 620),
            padding: const EdgeInsets.all(24),
            child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: AppTheme.warning.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(Icons.restart_alt, color: AppTheme.warning, size: 22),
                      ),
                      const SizedBox(width: 12),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Node Operations & Reboot: ${node.vmName}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                          Text('Manage container lifecycle and VM restart for ${node.hostIp}', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                        ],
                      ),
                    ],
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: (node.isBlocked ? AppTheme.success : AppTheme.warning).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: (node.isBlocked ? AppTheme.success : AppTheme.warning).withValues(alpha: 0.3)),
                ),
                child: Row(
                  children: [
                    Icon(node.isBlocked ? Icons.check_circle_outline : Icons.shield_outlined,
                        color: node.isBlocked ? AppTheme.success : AppTheme.warning, size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        node.isBlocked
                            ? '✅ Node is DRAINED. Safe to restart services or reboot without dropping active user inference.'
                            : '⚠️ Pro Tip: Drain this node first before restarting so LiteLLM stops forwarding active traffic.',
                        style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              _buildCliSnippet(
                title: '🔄 Restart Ollama Inference Service',
                description: 'Restarts the Ollama daemon container (~2 seconds)',
                command: 'multipass exec ${node.vmName} -- sudo docker restart ollama',
              ),
              const SizedBox(height: 12),
              _buildCliSnippet(
                title: '📦 Restart Entire Docker Compose Stack',
                description: 'Restarts Ollama, cAdvisor, and Node Exporter services cleanly',
                command: 'multipass exec ${node.vmName} -- sudo docker compose -f /home/ubuntu/docker-compose.yml restart',
              ),
              const SizedBox(height: 12),
              _buildCliSnippet(
                title: '⚡ Reboot Virtual Machine Instance',
                description: 'Reboots the entire Ubuntu 24.04 instance via Multipass hypervisor',
                command: 'multipass restart ${node.vmName}',
              ),
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  TextButton.icon(
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      _toggleNodeMaintenance(node);
                    },
                    icon: Icon(node.isBlocked ? Icons.play_arrow : Icons.pause, size: 18),
                    label: Text(node.isBlocked ? 'Restore Traffic' : 'Drain Traffic First'),
                  ),
                  OutlinedButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    child: const Text('Close'),
                  ),
                ],
              ),
            ],
          ),
          ),
        ),
      ),
    );
  }

  Widget _buildCliSnippet({
    required String title,
    required String description,
    required String command,
  }) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.surfaceElevated.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppTheme.surfaceBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(title, style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 16,
                tooltip: 'Copy Command',
                icon: Icon(Icons.copy, color: AppTheme.primary),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: command));
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('📋 Copied: $command'),
                      backgroundColor: AppTheme.primary,
                      duration: const Duration(seconds: 2),
                    ),
                  );
                },
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(description, style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: AppTheme.surfaceBorder.withValues(alpha: 0.4)),
            ),
            child: SelectableText(
              command,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 12,
                color: AppTheme.secondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _registerNode() async {
    final auth = ref.read(authProvider);
    if (!auth.isAuthenticated) {
      LoginDialog.show(context);
      return;
    }

    final alias = _aliasController.text.trim();
    final backend = _backendController.text.trim();
    final host = _hostController.text.trim();
    final rpm = int.tryParse(_rpmController.text.trim()) ?? 60;
    final weight = int.tryParse(_weightController.text.trim());

    if (alias.isEmpty || backend.isEmpty || host.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Please fill in Model Alias, Backend Model and Host Address'), backgroundColor: AppTheme.error),
      );
      return;
    }

    setState(() => _isRegistering = true);

    final success = await ref.read(nodesProvider.notifier).registerNode(
          modelAlias: alias,
          backendModel: backend,
          apiBase: host,
          rpm: rpm,
          weight: weight,
        );

    if (mounted) {
      setState(() => _isRegistering = false);
      if (success) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('🚀 Node "$alias" registered successfully in LiteLLM'), backgroundColor: AppTheme.success),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('❌ Error registering node'), backgroundColor: AppTheme.error),
        );
      }
    }
  }

  void _refreshAll() {
    ref.read(hostsInventoryProvider.notifier).refresh();
    ref.read(nodesProvider.notifier).refresh();
    ref.read(usersProvider.notifier).refresh();
    ref.read(groupsProvider.notifier).refresh();
  }

  @override
  Widget build(BuildContext context) {
    final nodesAsync = ref.watch(nodesProvider);
    final hostsAsync = ref.watch(hostsInventoryProvider);
    final usersAsync = ref.watch(usersProvider);
    final groupsAsync = ref.watch(groupsProvider);
    final auth = ref.watch(authProvider);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Gestor de Nodos / Hosts, Modelos Ollama & Permisos de Acceso',
                      style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: AppTheme.textPrimary,
                          ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Inspecciona qué modelos Ollama tiene instalados cada máquina física/VM, descarga nuevos modelos por host, publícalos en el router LiteLLM y define qué Usuarios o Grupos pueden usar cada Nodo y cada Modelo.',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  OutlinedButton.icon(
                    onPressed: _refreshAll,
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('Actualizar Todo'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      html.window.open(ApiConstants.getPrometheusUrl(), '_blank');
                    },
                    icon: Icon(Icons.show_chart, size: 18, color: AppTheme.secondary),
                    label: const Text('Prometheus'),
                  ),
                  ElevatedButton.icon(
                    onPressed: () {
                      if (!auth.isAuthenticated) {
                        LoginDialog.show(context);
                        return;
                      }
                      _showRegisterHostDialog(context);
                    },
                    icon: const Icon(Icons.dns_outlined, size: 18),
                    label: const Text('+ Añadir Host / Máquina'),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 20),
          _buildArchitectureFlowBanner(),
          const SizedBox(height: 24),
          if (!auth.isAuthenticated)
            _buildAuthRequiredCard()
          else if (widget.selectedTab == 0)
            _buildHostsInventoryTab(hostsAsync, nodesAsync.value ?? const [])
          else if (widget.selectedTab == 1)
            LayoutBuilder(
              builder: (context, constraints) {
                final isWide = constraints.maxWidth > 900;
                if (isWide) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 3, child: _buildNodesTable(nodesAsync)),
                      const SizedBox(width: 24),
                      Expanded(flex: 2, child: _buildRegisterForm()),
                    ],
                  );
                }
                return Column(
                  children: [
                    _buildNodesTable(nodesAsync),
                    const SizedBox(height: 24),
                    _buildRegisterForm(),
                  ],
                );
              },
            )
          else if (widget.selectedTab == 2)
            _buildAccessControlTab(
              hosts: hostsAsync.value ?? const [],
              nodes: nodesAsync.value ?? const [],
              usersAsync: usersAsync,
              groupsAsync: groupsAsync,
            )
          else if (widget.selectedTab == 3)
            const NodePoolsTab()
          else
            const VramSizingTab(),
        ],
      ),
    );
  }

  Widget _buildNodesTable(AsyncValue<List<NodeModel>> nodesAsync) {
    final auth = ref.watch(authProvider);

    if (!auth.isAuthenticated) {
      return _buildAuthRequiredCard();
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Active Inference Models & Nodes', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: AppTheme.success.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.circle, color: AppTheme.success, size: 8),
                      SizedBox(width: 6),
                      Text('Prometheus Scraper Active', style: TextStyle(fontSize: 11, color: AppTheme.success, fontWeight: FontWeight.bold)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            nodesAsync.when(
              loading: () => const Center(child: Padding(padding: EdgeInsets.all(32), child: CircularProgressIndicator())),
              error: (err, _) => _buildErrorCard(err.toString()),
              data: (nodes) {
                if (nodes.isEmpty) {
                  return const Center(child: Padding(padding: EdgeInsets.all(24), child: Text('No nodes registered.')));
                }

                return ListView.separated(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: nodes.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 14),
                  itemBuilder: (context, index) {
                    final node = nodes[index];
                    return _buildNodeCard(node);
                  },
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAuthRequiredCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: AppTheme.primary.withValues(alpha: 0.15),
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.shield_outlined, size: 42, color: AppTheme.primary),
              ),
              const SizedBox(height: 18),
              const Text(
                'Administrator Authentication Required',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              Text(
                'To inspect compute nodes, monitor hardware utilization (CPU, RAM, Disk, GPU),\nor register new upstream models, please sign in with your Administrator Master Key.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: AppTheme.textMuted),
              ),
              const SizedBox(height: 24),
              ElevatedButton.icon(
                onPressed: () => LoginDialog.show(context),
                icon: const Icon(Icons.vpn_key_outlined, size: 18),
                label: const Text('Sign in as Administrator'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildErrorCard(String errorMsg) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppTheme.error.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.error.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.error_outline, color: AppTheme.error, size: 24),
              const SizedBox(width: 10),
              Text('Failed to load compute nodes', style: TextStyle(fontWeight: FontWeight.bold, color: AppTheme.error)),
            ],
          ),
          const SizedBox(height: 8),
          Text(errorMsg, style: TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
          const SizedBox(height: 16),
          Row(
            children: [
              ElevatedButton.icon(
                onPressed: () => LoginDialog.show(context),
                icon: const Icon(Icons.login, size: 16),
                label: const Text('Sign in with Master Key'),
              ),
              const SizedBox(width: 12),
              OutlinedButton.icon(
                onPressed: () => ref.read(nodesProvider.notifier).refresh(),
                icon: const Icon(Icons.refresh, size: 16),
                label: const Text('Retry'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildNodeCard(NodeModel node) {
    final metrics = node.metrics;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.surfaceElevated.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: node.isBlocked ? AppTheme.warning.withValues(alpha: 0.5) : AppTheme.surfaceBorder,
          width: node.isBlocked ? 1.5 : 1.0,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: (node.isBlocked ? AppTheme.warning : AppTheme.primary).withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  node.isBlocked ? Icons.pause_circle_outline : Icons.dns_rounded,
                  color: node.isBlocked ? AppTheme.warning : AppTheme.primary,
                  size: 20,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        Text(node.modelName, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                        if (node.isBlocked)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: AppTheme.warning.withValues(alpha: 0.18),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(color: AppTheme.warning.withValues(alpha: 0.35)),
                            ),
                            child: Text('DRAINED / PAUSED', style: TextStyle(fontSize: 10, color: AppTheme.warning, fontWeight: FontWeight.bold)),
                          )
                        else
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: AppTheme.success.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(color: AppTheme.success.withValues(alpha: 0.3)),
                            ),
                            child: Text('ROUTING ACTIVE', style: TextStyle(fontSize: 10, color: AppTheme.success, fontWeight: FontWeight.bold)),
                          ),
                        if (node.isDynamic)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: AppTheme.secondary.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text('Dynamic Node', style: TextStyle(fontSize: 10, color: AppTheme.secondary, fontWeight: FontWeight.w600)),
                          )
                        else
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: AppTheme.surfaceElevated,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text('Static (yaml)', style: TextStyle(fontSize: 10, color: AppTheme.textMuted)),
                          ),
                        if (_nodePings.containsKey(node.id))
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: (_nodePings[node.id] != null ? AppTheme.success : AppTheme.error).withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              _nodePings[node.id] != null ? '⚡ ${_nodePings[node.id]}ms' : '⚠️ Offline',
                              style: TextStyle(
                                fontSize: 10,
                                color: _nodePings[node.id] != null ? AppTheme.success : AppTheme.error,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${node.backendModel} · ${node.apiBase}',
                      style: TextStyle(color: AppTheme.textMuted, fontSize: 11, fontFamily: 'monospace'),
                    ),
                  ],
                ),
              ),
              if (node.weight != null)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  margin: const EdgeInsets.only(right: 6),
                  decoration: BoxDecoration(
                    color: AppTheme.surfaceBorder.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text('Weight: ${node.weight}', style: TextStyle(fontSize: 11, color: AppTheme.textSecondary)),
                ),
              if (node.rpm != null)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  margin: const EdgeInsets.only(right: 6),
                  decoration: BoxDecoration(
                    color: AppTheme.surfaceBorder.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text('${node.rpm} RPM', style: TextStyle(fontSize: 11, color: AppTheme.textSecondary)),
                ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: _nodePinging[node.id] == true
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : Icon(Icons.network_ping, size: 18, color: AppTheme.secondary),
                    tooltip: 'Probe Ping Latency',
                    onPressed: _nodePinging[node.id] == true ? null : () => _pingSpecificNode(node),
                  ),
                  if (node.cadvisorUrl != null)
                    IconButton(
                      icon: Icon(Icons.insights_outlined, size: 18, color: AppTheme.primary),
                      tooltip: 'Open cAdvisor Live Dashboard (${node.hostIp}:8080)',
                      onPressed: () => html.window.open(node.cadvisorUrl!, '_blank'),
                    ),
                  IconButton(
                    icon: Icon(Icons.terminal, size: 18, color: AppTheme.textPrimary),
                    tooltip: 'Terminal & SSH Access (${node.vmName})',
                    onPressed: () => _showTerminalModal(context, node),
                  ),
                  IconButton(
                    icon: Icon(
                      node.isBlocked ? Icons.play_arrow_rounded : Icons.pause_circle_outline,
                      size: 19,
                      color: node.isBlocked ? AppTheme.success : AppTheme.warning,
                    ),
                    tooltip: node.isBlocked ? 'Resume Routing (Unblock)' : 'Drain Traffic (Maintenance)',
                    onPressed: () => _toggleNodeMaintenance(node),
                  ),
                  IconButton(
                    icon: Icon(Icons.restart_alt, size: 19, color: AppTheme.secondary),
                    tooltip: 'Node Operations & Service Reboot',
                    onPressed: () => _showOperationsModal(context, node),
                  ),
                  if (node.isDynamic)
                    IconButton(
                      icon: Icon(Icons.delete_outline, size: 18, color: AppTheme.error),
                      tooltip: 'Remove Node from Cluster',
                      onPressed: () => _confirmDeleteNode(node),
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (metrics != null && metrics.isLive) ...[
            Row(
              children: [
                _buildMetricBar('CPU', metrics.cpuPercent, Icons.memory, _getLoadColor(metrics.cpuPercent)),
                const SizedBox(width: 8),
                _buildMetricBar('RAM', metrics.memoryPercent, Icons.storage, _getLoadColor(metrics.memoryPercent)),
                const SizedBox(width: 8),
                _buildMetricBar('DISK', metrics.diskPercent, Icons.pie_chart_outline, _getLoadColor(metrics.diskPercent)),
                const SizedBox(width: 8),
                _buildGpuBadge(metrics),
              ],
            ),
          ] else ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: AppTheme.surfaceElevated.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: AppTheme.surfaceBorder.withValues(alpha: 0.5)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.info_outline, size: 13, color: AppTheme.textMuted),
                  SizedBox(width: 6),
                  Text('Telemetry: Host metrics pending Prometheus scrape or mock alias', style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Color _getLoadColor(double percent) {
    if (percent > 85) return AppTheme.error;
    if (percent > 65) return AppTheme.warning;
    return AppTheme.success;
  }

  Widget _buildMetricBar(String label, double percent, IconData icon, Color color) {
    final clamped = (percent / 100.0).clamp(0.0, 1.0);
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: AppTheme.surfaceElevated.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppTheme.surfaceBorder.withValues(alpha: 0.5)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Icon(icon, size: 13, color: color),
                    const SizedBox(width: 4),
                    Text(label, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
                  ],
                ),
                Text(
                  '${percent.toStringAsFixed(1)}%',
                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: color),
                ),
              ],
            ),
            const SizedBox(height: 5),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: clamped,
                minHeight: 4,
                backgroundColor: AppTheme.surfaceBorder,
                valueColor: AlwaysStoppedAnimation<Color>(color),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGpuBadge(NodeHardwareMetrics metrics) {
    final hasGpu = metrics.gpuPercent != null;
    final color = hasGpu ? AppTheme.secondary : AppTheme.primary;
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: AppTheme.surfaceElevated.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppTheme.surfaceBorder.withValues(alpha: 0.5)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Icon(Icons.speed, size: 13, color: color),
                    const SizedBox(width: 4),
                    Text('ACCEL', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
                  ],
                ),
                Flexible(
                  child: Text(
                    metrics.gpuLabel,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: color),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 5),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: hasGpu ? ((metrics.gpuPercent! / 100.0).clamp(0.0, 1.0)) : 0.05,
                minHeight: 4,
                backgroundColor: AppTheme.surfaceBorder,
                valueColor: AlwaysStoppedAnimation<Color>(color),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRegisterForm() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('+ Dynamic Node Registration', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Text('Registers upstream model without container restart',
                style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
            const SizedBox(height: 20),
            TextField(
              controller: _aliasController,
              decoration: const InputDecoration(labelText: 'Exposed Model Alias (e.g. multipass-node)'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _backendController,
              decoration: const InputDecoration(labelText: 'Backend Engine / Model (e.g. ollama/qwen2.5-coder:0.5b)'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _hostController,
              decoration: InputDecoration(
                labelText: 'Node API Host Address',
                suffixIcon: IconButton(
                  icon: _isPinging
                      ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.network_ping, size: 18),
                  tooltip: 'Ping Node Connectivity',
                  onPressed: _isPinging ? null : _pingNode,
                ),
              ),
            ),
            if (_pingResult != null) ...[
              const SizedBox(height: 6),
              Text(_pingResult!, style: TextStyle(fontSize: 11, color: AppTheme.success, fontWeight: FontWeight.w600)),
            ],
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _rpmController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'RPM Limit'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _weightController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Load Weight'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _isRegistering ? null : _registerNode,
                child: _isRegistering
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : const Text('Save Node to Cluster'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildArchitectureFlowBanner() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.primary.withValues(alpha: 0.25)),
      ),
      child: Wrap(
        spacing: 16,
        runSpacing: 12,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _buildFlowStepBadge(
            step: '1',
            title: 'Máquina / Host de Inferencia',
            subtitle: 'Cada servidor o VM (ej. sarrera-node-1/2/3) sirve modelos en Ollama (:11434) o Magnitude (:10100 · GPU+RAM+NVMe).',
            icon: Icons.dns_rounded,
            color: AppTheme.secondary,
          ),
          Icon(Icons.arrow_forward_rounded, size: 18, color: AppTheme.textMuted),
          _buildFlowStepBadge(
            step: '2',
            title: 'Publicación en LiteLLM',
            subtitle: 'Publica un modelo de esa máquina como alias compartido (balanceo) o alias exclusivo del nodo.',
            icon: Icons.alt_route_rounded,
            color: AppTheme.primary,
          ),
          Icon(Icons.arrow_forward_rounded, size: 18, color: AppTheme.textMuted),
          _buildFlowStepBadge(
            step: '3',
            title: 'Permisos por Usuario y Grupo',
            subtitle: 'Asigna qué Modelos y qué Nodos/Hosts puede utilizar cada Usuario o cada Grupo.',
            icon: Icons.verified_user_outlined,
            color: AppTheme.success,
          ),
        ],
      ),
    );
  }

  Widget _buildFlowStepBadge({
    required String step,
    required String title,
    required String subtitle,
    required IconData icon,
    required Color color,
  }) {
    return Container(
      constraints: const BoxConstraints(maxWidth: 340),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppTheme.surfaceElevated.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, size: 18, color: color),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$step. $title',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: color),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHostsInventoryTab(AsyncValue<List<HostModel>> hostsAsync, List<NodeModel> allRoutes) {
    return hostsAsync.when(
      loading: () => const Center(
        child: Padding(padding: EdgeInsets.all(48), child: CircularProgressIndicator()),
      ),
      error: (err, _) => _buildErrorCard(err.toString()),
      data: (hosts) {
        if (hosts.isEmpty) {
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Center(
                child: Column(
                  children: [
                    Icon(Icons.dns_outlined, size: 42, color: AppTheme.textMuted),
                    const SizedBox(height: 12),
                    const Text(
                      'No se encontraron máquinas registradas en el inventario',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    ElevatedButton.icon(
                      onPressed: () => _showRegisterHostDialog(context),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('+ Añadir Host / Máquina Ollama'),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (int i = 0; i < hosts.length; i++) ...[
              if (i > 0) const SizedBox(height: 18),
              _buildHostInventoryCard(hosts[i], allRoutes),
            ],
          ],
        );
      },
    );
  }

  Widget _buildHostInventoryCard(HostModel host, List<NodeModel> allRoutes) {
    final metrics = host.metrics;
    final statusColor = host.reachable ? AppTheme.success : AppTheme.error;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Host Header
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: statusColor.withValues(alpha: 0.35)),
                  ),
                  child: Icon(
                    host.reachable ? Icons.computer_rounded : Icons.portable_wifi_off,
                    color: statusColor,
                    size: 24,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            host.nodeName,
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: AppTheme.textPrimary),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: statusColor.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: statusColor.withValues(alpha: 0.35)),
                            ),
                            child: Text(
                              host.reachable
                                  ? 'ONLINE · ${host.latencyMs ?? 0}ms · ${host.engineLabel} v${host.version}'
                                  : 'OFFLINE / UNREACHABLE',
                              style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: statusColor),
                            ),
                          ),
                          if (host.isMagnitude)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: AppTheme.secondary.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: AppTheme.secondary.withValues(alpha: 0.4)),
                              ),
                              child: Text(
                                'MAGNITUDE · GPU+RAM+NVMe',
                                style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppTheme.secondary),
                              ),
                            ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: AppTheme.primary.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              host.role.toUpperCase(),
                              style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppTheme.primary),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: AppTheme.surfaceElevated,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: AppTheme.surfaceBorder),
                            ),
                            child: Text(
                              '${host.models.length} modelo(s) en disco · ${host.litellmRoutes.length} ruta(s) LiteLLM',
                              style: TextStyle(fontSize: 10, color: AppTheme.textSecondary, fontWeight: FontWeight.w600),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      SelectableText(
                        'Host IP: ${host.host}  ·  ${host.engineLabel} API: ${host.apiBase}',
                        style: TextStyle(fontFamily: 'monospace', fontSize: 12, color: AppTheme.textMuted),
                      ),
                    ],
                  ),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ElevatedButton.icon(
                      onPressed: () => host.isMagnitude
                          ? _showMagnitudeInfoDialog(context, host)
                          : _showPullModelDialog(context, host),
                      icon: Icon(host.isMagnitude ? Icons.bolt_rounded : Icons.download_rounded, size: 16),
                      label: Text(host.isMagnitude ? 'Gestionar en Magnitude (:10100)' : '+ Descargar Modelo (Pull)'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () {
                        _showPublishDefaultRouteForHost(host);
                      },
                      icon: Icon(Icons.alt_route_rounded, size: 16, color: AppTheme.secondary),
                      label: const Text('Asignar / Publicar en LiteLLM'),
                    ),
                    if (host.source == 'custom')
                      IconButton(
                        tooltip: 'Eliminar este Host personalizado',
                        icon: Icon(Icons.delete_outline, color: AppTheme.error, size: 18),
                        onPressed: () async {
                          await ref.read(hostsInventoryProvider.notifier).deleteHost(host.host);
                        },
                      ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 14),

            // Hardware Telemetry Bars
            if (metrics != null && metrics.isLive) ...[
              Row(
                children: [
                  _buildMetricBar('CPU', metrics.cpuPercent, Icons.memory, _getLoadColor(metrics.cpuPercent)),
                  const SizedBox(width: 8),
                  _buildMetricBar('RAM', metrics.memoryPercent, Icons.storage, _getLoadColor(metrics.memoryPercent)),
                  const SizedBox(width: 8),
                  _buildMetricBar('DISK', metrics.diskPercent, Icons.pie_chart_outline, _getLoadColor(metrics.diskPercent)),
                  const SizedBox(width: 8),
                  _buildGpuBadge(metrics),
                ],
              ),
              const SizedBox(height: 16),
            ],

            // Active Pulls progress
            if (host.activePulls.isNotEmpty) ...[
              for (final pull in host.activePulls)
                Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: AppTheme.secondary.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppTheme.secondary.withValues(alpha: 0.3)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.downloading_rounded, size: 18, color: AppTheme.secondary),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Descarga en este Host (${pull['model']}): ${pull['status']} (${pull['percent'] ?? 0}%)',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textPrimary),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () => ref.read(hostsInventoryProvider.notifier).refresh(),
                        icon: const Icon(Icons.refresh, size: 14),
                        label: const Text('Actualizar estado', style: TextStyle(fontSize: 11)),
                      ),
                    ],
                  ),
                ),
            ],

            // Installed Models on this Host
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppTheme.surfaceElevated.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppTheme.surfaceBorder),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.layers_outlined, size: 16, color: AppTheme.secondary),
                          const SizedBox(width: 8),
                          Text(
                            'Modelos Ollama Instalados en ${host.nodeName} (${host.models.length})',
                            style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: AppTheme.textPrimary),
                          ),
                        ],
                      ),
                      if (host.runningModels.isNotEmpty)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: AppTheme.success.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            '🔥 En memoria VRAM/RAM ahora: ${host.runningModels.join(", ")}',
                            style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppTheme.success),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (host.modelsDetail.isEmpty && host.models.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        host.reachable
                            ? 'Esta máquina no tiene modelos instalados todavía. Pulsa "+ Descargar Modelo (Pull)" para instalar uno.'
                            : 'No se pudo consultar /api/tags en ${host.apiBase} (${host.error ?? "sin conexión"}).',
                        style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                      ),
                    )
                  else
                    Column(
                      children: [
                        for (final modelDetail in (host.modelsDetail.isNotEmpty
                            ? host.modelsDetail
                            : host.models.map((m) => OllamaModelDetail(name: m)).toList()))
                          _buildHostModelRow(host, modelDetail),
                      ],
                    ),
                ],
              ),
            ),

            // Published LiteLLM Routes pointing to this Host
            if (host.litellmRoutes.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    'Rutas LiteLLM activas hacia esta máquina:',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.textMuted),
                  ),
                  for (final r in host.litellmRoutes)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: AppTheme.primary.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: AppTheme.primary.withValues(alpha: 0.3)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.route, size: 12, color: AppTheme.primary),
                          const SizedBox(width: 5),
                          Text(
                            '${r.modelName} → ${r.backendModel} (Weight ${r.weight})',
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textPrimary),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _showPublishDefaultRouteForHost(HostModel host) {
    final defaultModel = host.models.isNotEmpty ? host.models.first : 'qwen2.5-coder:1.5b';
    _showPublishModelToLiteLLMDialog(context, host, defaultModel);
  }

  Widget _buildHostModelRow(HostModel host, OllamaModelDetail model) {
    final isRunning = host.runningModels.contains(model.name);
    final matchingRoutes = host.litellmRoutes
        .where((r) => r.backendModel == model.name || r.rawModel.endsWith(model.name))
        .toList();

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppTheme.surface.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: matchingRoutes.isNotEmpty
              ? AppTheme.primary.withValues(alpha: 0.35)
              : AppTheme.surfaceBorder,
        ),
      ),
      child: Row(
        children: [
          Icon(
            isRunning ? Icons.bolt_rounded : Icons.smart_toy_outlined,
            size: 18,
            color: isRunning ? AppTheme.success : AppTheme.secondary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  model.name,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    color: AppTheme.textPrimary,
                  ),
                ),
                if (model.formattedSize.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: AppTheme.surfaceElevated,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(model.formattedSize, style: TextStyle(fontSize: 10, color: AppTheme.textSecondary)),
                  ),
                if (model.parameterSize.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: AppTheme.secondary.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      '${model.parameterSize}${model.quantizationLevel.isNotEmpty ? " · ${model.quantizationLevel}" : ""}',
                      style: TextStyle(fontSize: 10, color: AppTheme.secondary, fontWeight: FontWeight.w600),
                    ),
                  ),
                if (isRunning)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: AppTheme.success.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text('EN VRAM/RAM', style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: AppTheme.success)),
                  ),
                if (matchingRoutes.isNotEmpty)
                  for (final r in matchingRoutes)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: AppTheme.primary.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(color: AppTheme.primary.withValues(alpha: 0.35)),
                      ),
                      child: Text(
                        'Publicado en LiteLLM: ${r.modelName}',
                        style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppTheme.primary),
                      ),
                    )
                else
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: AppTheme.warning.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      'No publicado aún en LiteLLM',
                      style: TextStyle(fontSize: 10, color: AppTheme.warning, fontWeight: FontWeight.w600),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton.icon(
            onPressed: () => _showPublishModelToLiteLLMDialog(context, host, model.name),
            icon: Icon(Icons.publish_rounded, size: 15, color: AppTheme.primary),
            label: const Text('Asignar a LiteLLM', style: TextStyle(fontSize: 11)),
          ),
          const SizedBox(width: 6),
          IconButton(
            tooltip: 'Eliminar modelo ${model.name} de ${host.nodeName}',
            icon: Icon(Icons.delete_outline, size: 17, color: AppTheme.error),
            onPressed: () => _confirmDeleteModelFromHost(host, model.name),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDeleteModelFromHost(HostModel host, String modelName) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('¿Eliminar modelo de la máquina?'),
        content: Text(
          'Se eliminará el modelo "$modelName" del disco de ${host.nodeName} (${host.apiBase}).',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Eliminar del Host'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    try {
      final ok = await ref.read(hostsInventoryProvider.notifier).deleteModelOnHost(
            apiBase: host.apiBase,
            modelName: modelName,
          );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(ok ? '🗑️ Modelo $modelName eliminado de ${host.nodeName}' : 'No se pudo eliminar el modelo'),
            backgroundColor: ok ? AppTheme.success : AppTheme.error,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error: $e'), backgroundColor: AppTheme.error),
        );
      }
    }
  }

  void _showMagnitudeInfoDialog(BuildContext context, HostModel host) {
    final webUi = (host.capabilities['web_ui'] ?? 'http://${host.host}:10100').toString();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(Icons.bolt_rounded, color: AppTheme.secondary),
            const SizedBox(width: 10),
            Expanded(child: Text('Motor Magnitude en ${host.nodeName}')),
          ],
        ),
        content: SizedBox(
          width: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Magnitude ejecuta modelos MoE distribuidos entre GPU + RAM + NVMe con caché de prefijo compartida y auto-tuning por chip.',
                style: TextStyle(fontSize: 13, color: AppTheme.textSecondary),
              ),
              const SizedBox(height: 12),
              Text('Web UI / Descargas GGUF:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
              const SizedBox(height: 4),
              SelectableText(webUi, style: TextStyle(fontFamily: 'monospace', fontSize: 12, color: AppTheme.secondary)),
              const SizedBox(height: 12),
              Text('CLI (contenedor local):', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
              const SizedBox(height: 4),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppTheme.background,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: AppTheme.surfaceBorder),
                ),
                child: const SelectableText(
                  'docker exec ai-magnitude-local magnitude pull <model>',
                  style: TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ),
            ],
          ),
        ),
        actions: [
          ElevatedButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cerrar')),
        ],
      ),
    );
  }

  void _showRegisterHostDialog(BuildContext context) {
    final nameCtrl = TextEditingController(text: 'sarrera-node-4');
    final apiBaseCtrl = TextEditingController(text: 'http://192.168.252.60:11434');
    String engine = 'ollama';
    String role = 'gpu-worker';
    bool saving = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          title: Row(
            children: [
              Icon(Icons.dns_rounded, color: AppTheme.primary),
              SizedBox(width: 10),
              Text('Añadir Nueva Máquina / Host de Inferencia'),
            ],
          ),
          content: SizedBox(
            width: 500,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Registra cualquier servidor físico, Mac/PC o VM con Ollama (:11434) o Magnitude (:10100 · GPU+RAM+NVMe) para descubrir sus modelos y enrutarlos con sarrera-auto.',
                  style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  initialValue: engine,
                  decoration: const InputDecoration(labelText: 'Motor de Inferencia Nativo'),
                  items: const [
                    DropdownMenuItem(value: 'ollama', child: Text('Ollama (:11434)')),
                    DropdownMenuItem(value: 'magnitude', child: Text('Magnitude (:10100 · GPU+RAM+NVMe + Prefix Cache)')),
                  ],
                  onChanged: (v) {
                    if (v != null) {
                      setModalState(() {
                        engine = v;
                        if (v == 'magnitude') {
                          role = 'magnitude-worker';
                          if (apiBaseCtrl.text.contains(':11434')) {
                            apiBaseCtrl.text = apiBaseCtrl.text.replaceAll(':11434', ':10100/inference/v1');
                          }
                        } else {
                          if (role == 'magnitude-worker') role = 'gpu-worker';
                          if (apiBaseCtrl.text.contains(':10100')) {
                            apiBaseCtrl.text = apiBaseCtrl.text.replaceAll(':10100/inference/v1', ':11434').replaceAll(':10100', ':11434');
                          }
                        }
                      });
                    }
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Nombre del Nodo / Host (ej. sarrera-node-4 o mac-studio-magnitude)',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: apiBaseCtrl,
                  decoration: InputDecoration(
                    labelText: engine == 'magnitude'
                        ? 'URL de Magnitude API (ej. http://192.168.252.60:10100/inference/v1)'
                        : 'URL de Ollama API en esa máquina (ej. http://192.168.252.60:11434)',
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: role,
                  decoration: const InputDecoration(labelText: 'Rol del Host en el Clúster'),
                  items: const [
                    DropdownMenuItem(value: 'gpu-worker', child: Text('GPU Worker Node')),
                    DropdownMenuItem(value: 'cpu-worker', child: Text('CPU Worker Node')),
                    DropdownMenuItem(value: 'gpu-premium', child: Text('GPU High-VRAM / Premium')),
                    DropdownMenuItem(value: 'magnitude-worker', child: Text('Magnitude MoE Worker (GPU+RAM+NVMe)')),
                    DropdownMenuItem(value: 'control-plane', child: Text('Control Plane + Local Inference')),
                  ],
                  onChanged: (v) {
                    if (v != null) setModalState(() => role = v);
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(ctx),
              child: const Text('Cancelar'),
            ),
            ElevatedButton.icon(
              onPressed: saving
                  ? null
                  : () async {
                      setModalState(() => saving = true);
                      try {
                        final res = await ref.read(hostsInventoryProvider.notifier).registerHost(
                              nodeName: nameCtrl.text.trim(),
                              apiBase: apiBaseCtrl.text.trim(),
                              role: role,
                              engine: engine,
                            );
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (mounted) {
                          final reachable = res['probe'] is Map && res['probe']['reachable'] == true;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                reachable
                                    ? '✅ Host ${nameCtrl.text.trim()} ($engine) conectado y modelos inventariados'
                                    : '⚠️ Host registrado ($engine aún no responde en ${apiBaseCtrl.text.trim()})',
                              ),
                              backgroundColor: reachable ? AppTheme.success : AppTheme.warning,
                            ),
                          );
                        }
                      } catch (e) {
                        setModalState(() => saving = false);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Error: $e'), backgroundColor: AppTheme.error),
                          );
                        }
                      }
                    },
              icon: const Icon(Icons.save_outlined, size: 16),
              label: Text(saving ? 'Conectando...' : 'Registrar Host'),
            ),
          ],
        ),
      ),
    );
  }

  void _showPullModelDialog(BuildContext context, HostModel host) {
    final modelCtrl = TextEditingController(text: 'qwen2.5-coder:1.5b');
    bool pulling = false;
    const presetModels = [
      'qwen2.5-coder:1.5b',
      'qwen2.5-coder:7b',
      'deepseek-r1:1.5b',
      'deepseek-r1:8b',
      'llama3.2:3b',
      'codellama:7b',
      'nomic-embed-text',
    ];

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          title: Row(
            children: [
              Icon(Icons.download_rounded, color: AppTheme.secondary),
              const SizedBox(width: 10),
              Expanded(child: Text('Descargar Modelo en ${host.nodeName} (${host.host})')),
            ],
          ),
          content: SizedBox(
            width: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Se enviará una orden "POST /api/pull" directamente al motor Ollama de ${host.nodeName} (${host.apiBase}).',
                  style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                ),
                const SizedBox(height: 14),
                const Text('Modelos recomendados (clic rápido):', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final pm in presetModels)
                      ActionChip(
                        label: Text(pm, style: const TextStyle(fontSize: 11, fontFamily: 'monospace')),
                        onPressed: () => setModalState(() => modelCtrl.text = pm),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: modelCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Nombre del modelo en Ollama Library (ej. qwen2.5-coder:7b)',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: pulling ? null : () => Navigator.pop(ctx),
              child: const Text('Cancelar'),
            ),
            ElevatedButton.icon(
              onPressed: pulling
                  ? null
                  : () async {
                      final mName = modelCtrl.text.trim();
                      if (mName.isEmpty) return;
                      setModalState(() => pulling = true);
                      try {
                        await ref.read(hostsInventoryProvider.notifier).pullModelOnHost(
                              apiBase: host.apiBase,
                              modelName: mName,
                            );
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('⬇️ Descarga de "$mName" iniciada en ${host.nodeName}. Pulsa Actualizar para ver el progreso.'),
                              backgroundColor: AppTheme.success,
                            ),
                          );
                        }
                      } catch (e) {
                        setModalState(() => pulling = false);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Error al iniciar pull: $e'), backgroundColor: AppTheme.error),
                          );
                        }
                      }
                    },
              icon: const Icon(Icons.cloud_download_outlined, size: 16),
              label: Text(pulling ? 'Iniciando Pull...' : 'Iniciar Descarga en Host'),
            ),
          ],
        ),
      ),
    );
  }

  void _showPublishModelToLiteLLMDialog(BuildContext context, HostModel host, String ollamaModelName) {
    final prefix = host.isMagnitude ? 'openai' : 'ollama';
    final cleanBackend = (ollamaModelName.startsWith('ollama/') || ollamaModelName.startsWith('openai/'))
        ? ollamaModelName
        : '$prefix/$ollamaModelName';
    final aliasCtrl = TextEditingController(text: 'basic-coder');
    final backendCtrl = TextEditingController(text: cleanBackend);
    final rpmCtrl = TextEditingController(text: '120');
    final weightCtrl = TextEditingController(text: '5');
    bool publishing = false;

    final suggestedAliases = <String>{
      'basic-coder',
      'premium-coder',
      'reasoning-pro',
      '${host.nodeName}-${ollamaModelName.split(":").first}',
      host.nodeName,
    }.toList();

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          title: Row(
            children: [
              Icon(Icons.alt_route_rounded, color: AppTheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text('Asignar / Publicar Modelo de ${host.nodeName} en LiteLLM'),
              ),
            ],
          ),
          content: SizedBox(
            width: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Conecta el modelo "$ollamaModelName" alojado en ${host.nodeName} (${host.apiBase}) al router de LiteLLM. Puedes sumarlo a un pool compartido (ej. basic-coder) o crear un alias exclusivo para esta máquina.',
                  style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                ),
                const SizedBox(height: 14),
                const Text('Alias sugeridos (clic para elegir):', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final sa in suggestedAliases)
                      ActionChip(
                        label: Text(sa, style: const TextStyle(fontSize: 11, fontFamily: 'monospace')),
                        onPressed: () => setModalState(() => aliasCtrl.text = sa),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: aliasCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Alias Público en LiteLLM (el nombre que verán los usuarios/IDEs)',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: backendCtrl,
                  decoration: InputDecoration(
                    labelText: host.isMagnitude
                        ? 'Modelo Backend en Magnitude (prefijo openai/)'
                        : 'Modelo Backend en Ollama (prefijo ollama/)',
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: rpmCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'Límite RPM'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: weightCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'Peso de Balanceo (Weight)'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: publishing ? null : () => Navigator.pop(ctx),
              child: const Text('Cancelar'),
            ),
            ElevatedButton.icon(
              onPressed: publishing
                  ? null
                  : () async {
                      setModalState(() => publishing = true);
                      final ok = await ref.read(nodesProvider.notifier).registerNode(
                            modelAlias: aliasCtrl.text.trim(),
                            backendModel: backendCtrl.text.trim(),
                            apiBase: host.apiBase,
                            rpm: int.tryParse(rpmCtrl.text.trim()) ?? 120,
                            weight: int.tryParse(weightCtrl.text.trim()) ?? 5,
                          );
                      if (ctx.mounted) Navigator.pop(ctx);
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              ok
                                  ? '🚀 Modelo publicado como "${aliasCtrl.text.trim()}" apuntando a ${host.nodeName}'
                                  : '❌ Error al publicar ruta en LiteLLM',
                            ),
                            backgroundColor: ok ? AppTheme.success : AppTheme.error,
                          ),
                        );
                      }
                    },
              icon: const Icon(Icons.publish_rounded, size: 16),
              label: Text(publishing ? 'Publicando...' : 'Publicar en LiteLLM'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAccessControlTab({
    required List<HostModel> hosts,
    required List<NodeModel> nodes,
    required AsyncValue<List<UserModel>> usersAsync,
    required AsyncValue<List<GroupModel>> groupsAsync,
  }) {
    final availableModels = <String>{
      'basic-coder',
      'premium-coder',
      'reasoning-pro',
      ...nodes.map((n) => n.modelName),
      for (final h in hosts) ...h.litellmRoutes.map((r) => r.modelName),
    }.where((s) => s.isNotEmpty).toList()
      ..sort();

    final availableHostNames = <String>{
      'sarrera-node-1',
      'sarrera-node-2',
      'sarrera-node-3',
      ...hosts.map((h) => h.nodeName),
    }.where((s) => s.isNotEmpty).toList()
      ..sort();

    final users = usersAsync.value ?? const [];
    final groups = groupsAsync.value ?? const [];
    final q = _accessSearchQuery.trim().toLowerCase();

    final filteredGroups = groups.where((g) {
      if (q.isEmpty) return true;
      return g.groupId.toLowerCase().contains(q) ||
          g.groupAlias.toLowerCase().contains(q) ||
          g.company.toLowerCase().contains(q);
    }).toList();

    final filteredUsers = users.where((u) {
      if (q.isEmpty) return true;
      return u.userId.toLowerCase().contains(q) ||
          (u.userAlias?.toLowerCase().contains(q) ?? false) ||
          (u.userEmail?.toLowerCase().contains(q) ?? false) ||
          u.company.toLowerCase().contains(q);
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Matriz de Permisos RBAC: ¿Qué Usuarios y Grupos pueden usar qué Portales, Nodos y Modelos?',
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: AppTheme.textPrimary),
                          ),
                          SizedBox(height: 4),
                          Text(
                            'Autoriza o restringe uno a uno los Portales Web (con Single Sign-On), modelos de LiteLLM y máquinas/hosts para cada Grupo o Usuario.',
                            style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(
                      width: 300,
                      child: TextField(
                        onChanged: (v) => setState(() => _accessSearchQuery = v),
                        decoration: const InputDecoration(
                          prefixIcon: Icon(Icons.search, size: 18),
                          hintText: 'Filtrar usuario, grupo o empresa...',
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),

                // GROUPS ACCESS SECTION
                Text(
                  'Grupos / Equipos (${filteredGroups.length})',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: AppTheme.secondary),
                ),
                const SizedBox(height: 10),
                if (filteredGroups.isEmpty)
                  Padding(
                    padding: EdgeInsets.all(12),
                    child: Text('No hay grupos que coincidan con el filtro.', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                  )
                else
                  for (final g in filteredGroups)
                    _buildAccessRowCard(
                      title: '${g.groupAlias} (${g.groupId})',
                      subtitle: 'Empresa: ${g.company} · Tier: ${g.tier} · Miembros: ${g.memberCount}',
                      icon: Icons.groups_rounded,
                      accentColor: AppTheme.secondary,
                      allowedModels: g.allowedModels,
                      allowedNodes: g.allowedNodes,
                      allowedPortals: g.allowedPortals,
                      onEdit: () => _showEntityAccessDialog(
                        context: context,
                        title: 'Permisos RBAC de Grupo: ${g.groupAlias}',
                        initialModels: g.allowedModels,
                        initialNodes: g.allowedNodes,
                        initialPortals: g.allowedPortals,
                        availableModels: availableModels,
                        availableNodes: availableHostNames,
                        onSave: (models, nodesList, portalsList) async {
                          return ref.read(groupsProvider.notifier).updateGroupModelAndNodeAccess(
                                groupId: g.groupId,
                                allowedModels: models,
                                allowedNodes: nodesList,
                                allowedPortals: portalsList,
                                existingMetadata: g.metadata,
                              );
                        },
                      ),
                    ),

                const SizedBox(height: 24),
                // USERS ACCESS SECTION
                Text(
                  'Usuarios Individuales y Miembros (${filteredUsers.length})',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: AppTheme.primary),
                ),
                const SizedBox(height: 10),
                if (filteredUsers.isEmpty)
                  Padding(
                    padding: EdgeInsets.all(12),
                    child: Text('No hay usuarios que coincidan con el filtro.', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                  )
                else
                  for (final u in filteredUsers)
                    _buildAccessRowCard(
                      title: '${u.userAlias?.isNotEmpty == true ? u.userAlias : u.userId} (@${u.userId})',
                      subtitle: 'Empresa: ${u.company} · Rol: ${u.roleLabel} · ${u.isGroupMember ? "Grupo: ${u.assignedGroupId}" : "Solo (${u.primaryTier})"}',
                      icon: Icons.person_outline,
                      accentColor: AppTheme.primary,
                      allowedModels: u.allowedModels,
                      allowedNodes: u.allowedNodes,
                      allowedPortals: u.allowedPortals,
                      onEdit: () => _showEntityAccessDialog(
                        context: context,
                        title: 'Permisos RBAC de Usuario: @${u.userId}',
                        initialModels: u.allowedModels,
                        initialNodes: u.allowedNodes,
                        initialPortals: u.allowedPortals,
                        availableModels: availableModels,
                        availableNodes: availableHostNames,
                        onSave: (models, nodesList, portalsList) async {
                          return ref.read(usersProvider.notifier).updateUserModelAndNodeAccess(
                                userId: u.userId,
                                allowedModels: models,
                                allowedNodes: nodesList,
                                allowedPortals: portalsList,
                                existingMetadata: u.metadata,
                              );
                        },
                      ),
                    ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildAccessRowCard({
    required String title,
    required String subtitle,
    required IconData icon,
    required Color accentColor,
    required List<String> allowedModels,
    required List<String> allowedNodes,
    required List<String> allowedPortals,
    required VoidCallback onEdit,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.surfaceElevated.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTheme.surfaceBorder),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: accentColor.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, color: accentColor, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
                const SizedBox(height: 2),
                Text(subtitle, style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 4,
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppTheme.accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: AppTheme.accent.withValues(alpha: 0.35)),
                  ),
                  child: Text(
                    'Portales (${allowedPortals.length}): ${allowedPortals.join(", ")}',
                    style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: AppTheme.accent),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppTheme.primary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: AppTheme.primary.withValues(alpha: 0.3)),
                  ),
                  child: Text(
                    allowedModels.isEmpty
                        ? 'Modelos: Todos los del Tier'
                        : 'Modelos (${allowedModels.length}): ${allowedModels.join(", ")}',
                    style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: AppTheme.primary),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppTheme.secondary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: AppTheme.secondary.withValues(alpha: 0.3)),
                  ),
                  child: Text(
                    allowedNodes.isEmpty
                        ? 'Nodos/Hosts: Todos los del Clúster'
                        : 'Nodos (${allowedNodes.length}): ${allowedNodes.join(", ")}',
                    style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: AppTheme.secondary),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          OutlinedButton.icon(
            onPressed: onEdit,
            icon: const Icon(Icons.tune_rounded, size: 15),
            label: const Text('Portales / Nodos / Modelos', style: TextStyle(fontSize: 11)),
          ),
        ],
      ),
    );
  }

  void _showEntityAccessDialog({
    required BuildContext context,
    required String title,
    required List<String> initialModels,
    required List<String> initialNodes,
    required List<String> initialPortals,
    required List<String> availableModels,
    required List<String> availableNodes,
    required Future<bool> Function(List<String> models, List<String> nodes, List<String> portals) onSave,
  }) {
    final selectedModels = Set<String>.from(initialModels);
    final selectedNodes = Set<String>.from(initialNodes);
    final selectedPortals = Set<String>.from(initialPortals);
    bool saving = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          title: Row(
            children: [
              Icon(Icons.verified_user_outlined, color: AppTheme.primary),
              const SizedBox(width: 10),
              Expanded(child: Text(title)),
            ],
          ),
          content: SizedBox(
            width: 580,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '1. Portales Web Autorizados (RBAC + Single Sign-On)',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: AppTheme.accent),
                      ),
                      Row(
                        children: [
                          TextButton(
                            onPressed: () => setModalState(() {
                              selectedPortals
                                ..clear()
                                ..addAll(ApiConstants.allPortalIds);
                            }),
                            child: const Text('Todos', style: TextStyle(fontSize: 11)),
                          ),
                          TextButton(
                            onPressed: () => setModalState(() {
                              selectedPortals
                                ..clear()
                                ..add('chat');
                            }),
                            child: const Text('Solo Chat', style: TextStyle(fontSize: 11)),
                          ),
                        ],
                      ),
                    ],
                  ),
                  Text(
                    'Marca uno a uno los portales a los que tiene acceso autenticado con SSO (Chat, Langfuse, LiteLLM, Ollama, MinIO, Prometheus, Discovery):',
                    style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final p in ApiConstants.portalCatalog.entries)
                        FilterChip(
                          label: Text(
                            p.value,
                            style: const TextStyle(fontSize: 11),
                          ),
                          selected: selectedPortals.contains(p.key),
                          selectedColor: AppTheme.accent.withValues(alpha: 0.25),
                          checkmarkColor: AppTheme.accent,
                          onSelected: (val) {
                            setModalState(() {
                              if (val) {
                                selectedPortals.add(p.key);
                              } else {
                                selectedPortals.remove(p.key);
                              }
                            });
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  const Divider(),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '2. Modelos LiteLLM Permitidos',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: AppTheme.primary),
                      ),
                      TextButton(
                        onPressed: () => setModalState(() => selectedModels.clear()),
                        child: const Text('Permitir todos (por defecto)', style: TextStyle(fontSize: 11)),
                      ),
                    ],
                  ),
                  Text(
                    'Selecciona qué modelos o rutas puede invocar. Si no marcas ninguno, podrá usar todos los modelos incluidos en su Tier/Grupo.',
                    style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final m in availableModels)
                        FilterChip(
                          label: Text(m, style: const TextStyle(fontSize: 11, fontFamily: 'monospace')),
                          selected: selectedModels.contains(m),
                          selectedColor: AppTheme.primary.withValues(alpha: 0.25),
                          checkmarkColor: AppTheme.primary,
                          onSelected: (val) {
                            setModalState(() {
                              if (val) {
                                selectedModels.add(m);
                              } else {
                                selectedModels.remove(m);
                              }
                            });
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  const Divider(),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '3. Nodos / Máquinas Físicas Permitidas',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: AppTheme.secondary),
                      ),
                      TextButton(
                        onPressed: () => setModalState(() => selectedNodes.clear()),
                        child: const Text('Permitir todos los hosts', style: TextStyle(fontSize: 11)),
                      ),
                    ],
                  ),
                  Text(
                    'Selecciona en qué máquinas del clúster puede ejecutar inferencia. Si no marcas ninguna, podrá balancear en cualquier nodo activo.',
                    style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final n in availableNodes)
                        FilterChip(
                          label: Text(n, style: const TextStyle(fontSize: 11, fontFamily: 'monospace')),
                          selected: selectedNodes.contains(n),
                          selectedColor: AppTheme.secondary.withValues(alpha: 0.25),
                          checkmarkColor: AppTheme.secondary,
                          onSelected: (val) {
                            setModalState(() {
                              if (val) {
                                selectedNodes.add(n);
                              } else {
                                selectedNodes.remove(n);
                              }
                            });
                          },
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(ctx),
              child: const Text('Cancelar'),
            ),
            ElevatedButton.icon(
              onPressed: saving
                  ? null
                  : () async {
                      setModalState(() => saving = true);
                      try {
                        final ok = await onSave(
                          selectedModels.toList(),
                          selectedNodes.toList(),
                          selectedPortals.toList(),
                        );
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(ok ? '✅ Permisos RBAC de Portales, Modelos y Nodos actualizados' : '❌ Error al guardar permisos'),
                              backgroundColor: ok ? AppTheme.success : AppTheme.error,
                            ),
                          );
                        }
                      } catch (e) {
                        setModalState(() => saving = false);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Error: $e'), backgroundColor: AppTheme.error),
                          );
                        }
                      }
                    },
              icon: const Icon(Icons.save_outlined, size: 16),
              label: Text(saving ? 'Guardando...' : 'Guardar Permisos RBAC'),
            ),
          ],
        ),
      ),
    );
  }
}

