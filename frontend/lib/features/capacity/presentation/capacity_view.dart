import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/theme/app_theme.dart';

class CapacityView extends ConsumerStatefulWidget {
  const CapacityView({super.key});

  @override
  ConsumerState<CapacityView> createState() => _CapacityViewState();
}

class _CapacityViewState extends ConsumerState<CapacityView> {
  Timer? _pollTimer;
  bool _livePolling = true;
  bool _isSimulating = false;
  bool _isSaving = false;

  static const Map<String, Map<String, dynamic>> _policyCatalog = {
    'queue_notify': {
      'title': 'Cola Prioritaria + Aviso al Cliente (SSE)',
      'badge': 'RECOMENDADO',
      'icon': Icons.notifications_active_outlined,
      'color': AppTheme.primary,
      'description':
          'Encola las peticiones cuando no hay máquinas libres ordenándolas por Tier y envía al cliente (Open WebUI / IDE) su posición exacta en la cola en tiempo real.',
    },
    'overflow_fallback': {
      'title': 'Desbordamiento / Auto-Fallback de Nodo',
      'badge': 'ALTA DISPONIBILIDAD',
      'icon': Icons.alt_route,
      'color': AppTheme.success,
      'description':
          'Si las máquinas del modelo principal están al 100%, desvía automáticamente la inferencia a un nodo o modelo secundario con capacidad libre sin esperar.',
    },
    'queue_silent': {
      'title': 'Cola Silenciosa con Prioridad QoS',
      'badge': 'TRANSPARENTE',
      'icon': Icons.hourglass_top_outlined,
      'color': AppTheme.secondary,
      'description':
          'Mantiene la conexión HTTP en espera ordenada por prioridad de Tier sin inyectar avisos de estado en el stream del cliente.',
    },
    'fast_reject_429': {
      'title': 'Rechazo Inmediato HTTP 429',
      'badge': 'ESTRICTO',
      'icon': Icons.block_outlined,
      'color': AppTheme.warning,
      'description':
          'Cuando se alcanza el 100% de la capacidad concurrente, devuelve al instante HTTP 429 (RateLimitError) informando de la saturación.',
    },
  };

  @override
  void initState() {
    super.initState();
    _startPolling();
  }

  void _startPolling() {
    _pollTimer?.cancel();
    if (_livePolling) {
      _pollTimer = Timer.periodic(const Duration(milliseconds: 2500), (_) {
        if (mounted && _livePolling) {
          ref.read(qosStatusProvider.notifier).silentRefresh();
        }
      });
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Color _utilizationColor(double pct) {
    if (pct >= 95.0) return AppTheme.error;
    if (pct >= 70.0) return AppTheme.warning;
    return AppTheme.success;
  }

  Color _tierColor(String tierId) {
    switch (tierId) {
      case 'tier-premium':
        return AppTheme.accent;
      case 'tier-standard':
        return AppTheme.primary;
      case 'tier-basic':
      default:
        return AppTheme.secondary;
    }
  }

  Future<void> _applyGlobalPolicy(String mode, Map<String, dynamic> currentCfg) async {
    setState(() => _isSaving = true);
    try {
      final rawTierPols = (currentCfg['tier_policies'] as Map?)?.cast<String, dynamic>() ?? {};
      final updatedTiers = <String, dynamic>{};
      for (final entry in rawTierPols.entries) {
        if (entry.value is Map) {
          final m = Map<String, dynamic>.from(entry.value as Map);
          m['saturation_policy'] = mode;
          m['notify_client'] = (mode == 'queue_notify' || mode == 'overflow_fallback');
          updatedTiers[entry.key] = m;
        }
      }
      await ref.read(qosStatusProvider.notifier).updateConfig({
        'active_mode': mode,
        'notify_client_on_queue': mode == 'queue_notify' || mode == 'overflow_fallback',
        'enable_overflow_fallback': mode == 'overflow_fallback' || currentCfg['enable_overflow_fallback'] == true,
        'tier_policies': updatedTiers,
      });
      if (mounted) {
        final label = _policyCatalog[mode]?['title'] ?? mode;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('✅ Política de espera actualizada: $label'),
            backgroundColor: AppTheme.success,
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _toggleFeatureFlag(String key, bool value) async {
    setState(() => _isSaving = true);
    try {
      await ref.read(qosStatusProvider.notifier).updateConfig({key: value});
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _updateNodeMaxSlots(String hostIp, int newMaxSlots) async {
    if (newMaxSlots < 1 || newMaxSlots > 64) return;
    await ref.read(qosStatusProvider.notifier).updateConfig({
      'node_limits': {hostIp: newMaxSlots},
    });
  }

  Future<void> _triggerSimulation() async {
    setState(() => _isSimulating = true);
    try {
      await ref.read(qosStatusProvider.notifier).simulateBurst(durationSec: 14);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              '🚀 Ráfaga de 8 peticiones lanzada (Basic + Standard + Premium VIP). Observa en vivo el uso de máquinas y la prioridad en cola.',
            ),
            backgroundColor: AppTheme.primary,
            duration: Duration(seconds: 4),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSimulating = false);
    }
  }

  Future<void> _showEditTierQosDialog(Map<String, dynamic> tierData) async {
    final tierId = tierData['tier_id']?.toString() ?? 'tier-basic';
    final label = tierData['label']?.toString() ?? tierId;
    final maxConcCtrl = TextEditingController(text: '${tierData['max_concurrent'] ?? 4}');
    final maxQueueCtrl = TextEditingController(text: '${tierData['max_queue_size'] ?? 20}');
    final priorityCtrl = TextEditingController(text: '${tierData['priority'] ?? 10}');
    final timeoutCtrl = TextEditingController(text: '${tierData['queue_timeout_sec'] ?? 60}');
    final fallbackCtrl = TextEditingController(text: tierData['fallback_model']?.toString() ?? '');
    String selectedPolicy = tierData['saturation_policy']?.toString() ?? 'queue_notify';
    bool notifyClient = tierData['notify_client'] == true;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: Row(
            children: [
              Icon(Icons.tune, color: _tierColor(tierId)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Configurar Capacidad y Cola · ${tierId.toUpperCase()}',
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(color: AppTheme.textSecondary, fontSize: 13),
                  ),
                  const SizedBox(height: 18),
                  const Text(
                    'Política cuando no hay máquinas libres para este Tier:',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    value: _policyCatalog.containsKey(selectedPolicy) ? selectedPolicy : 'queue_notify',
                    dropdownColor: AppTheme.surfaceElevated,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    ),
                    items: _policyCatalog.entries.map((e) {
                      return DropdownMenuItem<String>(
                        value: e.key,
                        child: Text(e.value['title'] as String, style: const TextStyle(fontSize: 13)),
                      );
                    }).toList(),
                    onChanged: (v) {
                      if (v != null) setDialogState(() => selectedPolicy = v);
                    },
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: maxConcCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Slots Concurrentes Máx.',
                            helperText: 'Peticiones simultáneas',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          controller: maxQueueCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Tamaño Máx. de Cola',
                            helperText: 'En espera para este Tier',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: priorityCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Peso de Prioridad QoS',
                            helperText: 'Mayor valor = adelanta en cola',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          controller: timeoutCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Timeout de Espera (seg)',
                            helperText: 'Máx. segundos en cola',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: fallbackCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Modelo de Desbordamiento (Fallback)',
                      hintText: 'Ej: basic-coder (vacío para desactivar en este Tier)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'Avisar al cliente final cuando entra en cola (SSE)',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                    subtitle: const Text(
                      'Envía mensajes de posición en cola y asignación de máquina a Open WebUI / IDEs.',
                      style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                    ),
                    value: notifyClient,
                    activeColor: AppTheme.primary,
                    onChanged: (v) => setDialogState(() => notifyClient = v),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancelar'),
            ),
            ElevatedButton.icon(
              icon: const Icon(Icons.save_outlined, size: 16),
              label: const Text('Guardar Política del Tier'),
              onPressed: () async {
                Navigator.of(ctx).pop();
                await ref.read(qosStatusProvider.notifier).updateConfig({
                  'tier_policies': {
                    tierId: {
                      'saturation_policy': selectedPolicy,
                      'max_concurrent': int.tryParse(maxConcCtrl.text.trim()) ?? 4,
                      'max_queue_size': int.tryParse(maxQueueCtrl.text.trim()) ?? 20,
                      'priority': int.tryParse(priorityCtrl.text.trim()) ?? 10,
                      'queue_timeout_sec': int.tryParse(timeoutCtrl.text.trim()) ?? 60,
                      'fallback_model': fallbackCtrl.text.trim(),
                      'notify_client': notifyClient,
                    },
                  },
                });
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('✅ Configuración QoS guardada para ${tierId.toUpperCase()}'),
                      backgroundColor: AppTheme.success,
                    ),
                  );
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final qosAsync = ref.watch(qosStatusProvider);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header Row
          Wrap(
            spacing: 16,
            runSpacing: 16,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Capacidad en Tiempo Real, Colas y QoS por Tier',
                        style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                              color: AppTheme.textPrimary,
                            ),
                      ),
                      const SizedBox(width: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: (_livePolling ? AppTheme.success : AppTheme.textMuted).withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: (_livePolling ? AppTheme.success : AppTheme.textMuted).withValues(alpha: 0.4),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                color: _livePolling ? AppTheme.success : AppTheme.textMuted,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              _livePolling ? 'EN VIVO (2.5s)' : 'PAUSADO',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: _livePolling ? AppTheme.success : AppTheme.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Supervisa en todo momento la capacidad máxima de cada máquina, las inferencias en vuelo, la cola de espera priorizada y elige cómo actúa Sarrera ante saturación.',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ],
              ),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilterChip(
                    selected: _livePolling,
                    label: Text(_livePolling ? 'Auto-Refresh: Activo' : 'Auto-Refresh: Pausado'),
                    avatar: Icon(
                      _livePolling ? Icons.sync : Icons.pause,
                      size: 15,
                      color: _livePolling ? AppTheme.success : AppTheme.textMuted,
                    ),
                    onSelected: (v) {
                      setState(() => _livePolling = v);
                      _startPolling();
                    },
                  ),
                  ElevatedButton.icon(
                    onPressed: _isSimulating ? null : _triggerSimulation,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.accent,
                      foregroundColor: Colors.black,
                    ),
                    icon: _isSimulating
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black),
                          )
                        : const Icon(Icons.bolt, size: 18),
                    label: const Text(
                      'Simular Ráfaga Multi-Tier (Test Cola)',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => ref.read(qosStatusProvider.notifier).clearQueue(resetHistory: false),
                    icon: const Icon(Icons.cleaning_services_outlined, size: 16),
                    label: const Text('Vaciar Cola'),
                  ),
                  IconButton(
                    tooltip: 'Actualizar ahora',
                    onPressed: () => ref.read(qosStatusProvider.notifier).silentRefresh(),
                    icon: const Icon(Icons.refresh),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 24),

          qosAsync.when(
            loading: () => const Center(
              child: Padding(
                padding: EdgeInsets.all(60),
                child: CircularProgressIndicator(),
              ),
            ),
            error: (err, _) => Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: AppTheme.error.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppTheme.error.withValues(alpha: 0.3)),
              ),
              child: Text('Error al cargar el estado de capacidad y colas: $err'),
            ),
            data: (data) {
              if (data.isEmpty) {
                return const Center(
                  child: Padding(
                    padding: EdgeInsets.all(40),
                    child: Text('Esperando telemetría del servicio de Capacidad y QoS...'),
                  ),
                );
              }

              final cfg = (data['config'] as Map?)?.cast<String, dynamic>() ?? {};
              final cluster = (data['cluster'] as Map?)?.cast<String, dynamic>() ?? {};
              final nodes = (data['nodes'] as List?) ?? [];
              final tiers = (data['tiers'] as List?) ?? [];
              final queue = (data['queue'] as List?) ?? [];
              final activeReqs = (data['active_requests'] as List?) ?? [];
              final history = (data['recent_history'] as List?) ?? [];
              final counters = (data['counters'] as Map?)?.cast<String, dynamic>() ?? {};

              final totalSlots = (cluster['total_capacity_slots'] as num?)?.toInt() ?? 4;
              final activeSlots = (cluster['total_active_slots'] as num?)?.toInt() ?? 0;
              final freeSlots = (cluster['free_capacity_slots'] as num?)?.toInt() ?? 0;
              final globalUtil = (cluster['global_utilization_percent'] as num?)?.toDouble() ?? 0.0;
              final totalQueued = (cluster['total_queued'] as num?)?.toInt() ?? 0;
              final maxGlobalQueue = (cluster['max_global_queue_size'] as num?)?.toInt() ?? 40;
              final totalRpm = (cluster['total_rpm_capacity'] as num?)?.toInt() ?? 0;
              final avgWaitMs = (cluster['avg_queue_wait_ms'] as num?)?.toInt() ?? 0;
              final reachableNodes = (cluster['reachable_nodes'] as num?)?.toInt() ?? 0;
              final totalNodes = (cluster['total_nodes'] as num?)?.toInt() ?? 0;

              final activeMode = cfg['active_mode']?.toString() ?? 'queue_notify';
              final enablePriority = cfg['enable_tier_priority'] != false;
              final notifyClient = cfg['notify_client_on_queue'] != false;
              final enableOverflow = cfg['enable_overflow_fallback'] != false;

              final utilColor = _utilizationColor(globalUtil);

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // ============================================================
                  // 1. MASTER CLUSTER CAPACITY GAUGE & KPI ROW
                  // ============================================================
                  Container(
                    padding: const EdgeInsets.all(24),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          utilColor.withValues(alpha: 0.14),
                          AppTheme.surface,
                        ],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: utilColor.withValues(alpha: 0.45), width: 1.5),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  globalUtil >= 100.0
                                      ? Icons.warning_amber_rounded
                                      : Icons.speed_rounded,
                                  color: utilColor,
                                  size: 28,
                                ),
                                const SizedBox(width: 12),
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'ESTADO DE USO Y CAPACIDAD MÁXIMA DEL CLÚSTER EN TIEMPO REAL',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold,
                                        color: utilColor,
                                        letterSpacing: 0.6,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      totalQueued > 0
                                          ? '⚠️ Máquinas al 100% — Gestionando $totalQueued peticiones en cola según política activa (${_policyCatalog[activeMode]?['title'] ?? activeMode})'
                                          : '✅ Capacidad disponible — $freeSlots de $totalSlots slots de inferencia libres en $reachableNodes/$totalNodes máquinas activas',
                                      style: const TextStyle(
                                        fontSize: 13,
                                        color: AppTheme.textPrimary,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                              decoration: BoxDecoration(
                                color: utilColor.withValues(alpha: 0.18),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: utilColor.withValues(alpha: 0.5)),
                              ),
                              child: Text(
                                '$activeSlots / $totalSlots SLOTS (${globalUtil.toStringAsFixed(0)}%)',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                  color: utilColor,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: LinearProgressIndicator(
                            value: (globalUtil / 100.0).clamp(0.0, 1.0),
                            minHeight: 14,
                            backgroundColor: AppTheme.background,
                            valueColor: AlwaysStoppedAnimation<Color>(utilColor),
                          ),
                        ),
                        const SizedBox(height: 18),
                        LayoutBuilder(
                          builder: (ctx, constraints) {
                            final isWide = constraints.maxWidth > 860;
                            final w = isWide
                                ? (constraints.maxWidth - 48) / 4
                                : (constraints.maxWidth - 16) / 2;
                            return Wrap(
                              spacing: 16,
                              runSpacing: 16,
                              children: [
                                _MiniKpiBox(
                                  width: w,
                                  title: 'INFERENCIAS EN VUELO',
                                  value: '$activeSlots / $totalSlots',
                                  subtitle: '$freeSlots slots libres ahora mismo',
                                  icon: Icons.bolt_outlined,
                                  color: utilColor,
                                ),
                                _MiniKpiBox(
                                  width: w,
                                  title: 'PETICIONES EN COLA',
                                  value: '$totalQueued / $maxGlobalQueue',
                                  subtitle: 'Espera media: ${(avgWaitMs / 1000.0).toStringAsFixed(1)}s',
                                  icon: Icons.queue_play_next,
                                  color: totalQueued > 0 ? AppTheme.warning : AppTheme.primary,
                                ),
                                _MiniKpiBox(
                                  width: w,
                                  title: 'CAPACIDAD CAUDAL (RPM)',
                                  value: '$totalRpm req/min',
                                  subtitle: '$reachableNodes de $totalNodes máquinas online',
                                  icon: Icons.memory_outlined,
                                  color: AppTheme.secondary,
                                ),
                                _MiniKpiBox(
                                  width: w,
                                  title: 'ACCIONES QoS ACUMULADAS',
                                  value:
                                      '${counters['completed'] ?? 0} OK · ${counters['queued_count'] ?? 0} Cola',
                                  subtitle:
                                      '${counters['notified_count'] ?? 0} Avisos SSE · ${counters['overflow_count'] ?? 0} Fallback · ${counters['rejected_429_count'] ?? 0} Rechazos',
                                  icon: Icons.verified_outlined,
                                  color: AppTheme.accent,
                                ),
                              ],
                            );
                          },
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 28),

                  // ============================================================
                  // 2. SELECTABLE SATURATION & QUEUE POLICIES (ALL 4 + TOGGLES)
                  // ============================================================
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Modo de Gestión de Espera y Saturación (A Elegir)',
                            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                          ),
                          SizedBox(height: 4),
                          Text(
                            'Selecciona cómo debe responder Sarrera cuando entran más peticiones que máquinas libres, o combina varias funciones a la vez:',
                            style: TextStyle(fontSize: 13, color: AppTheme.textSecondary),
                          ),
                        ],
                      ),
                      if (_isSaving)
                        const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  LayoutBuilder(
                    builder: (ctx, constraints) {
                      final isWide = constraints.maxWidth > 900;
                      final cardW = isWide
                          ? (constraints.maxWidth - 48) / 4
                          : (constraints.maxWidth - 16) / 2;
                      return Wrap(
                        spacing: 16,
                        runSpacing: 16,
                        children: _policyCatalog.entries.map((entry) {
                          final key = entry.key;
                          final meta = entry.value;
                          final isSelected = activeMode == key;
                          final color = meta['color'] as Color;

                          return InkWell(
                            onTap: () => _applyGlobalPolicy(key, cfg),
                            borderRadius: BorderRadius.circular(12),
                            child: Container(
                              width: cardW,
                              padding: const EdgeInsets.all(18),
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? color.withValues(alpha: 0.14)
                                    : AppTheme.surface,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: isSelected
                                      ? color
                                      : AppTheme.surfaceBorder,
                                  width: isSelected ? 2 : 1,
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Icon(meta['icon'] as IconData, color: color, size: 22),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: color.withValues(alpha: 0.2),
                                          borderRadius: BorderRadius.circular(4),
                                        ),
                                        child: Text(
                                          isSelected ? 'ACTIVO' : (meta['badge'] as String),
                                          style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.bold,
                                            color: color,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    meta['title'] as String,
                                    style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.bold,
                                      color: AppTheme.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    meta['description'] as String,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: AppTheme.textSecondary,
                                      height: 1.35,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        }).toList(),
                      );
                    },
                  ),
                  const SizedBox(height: 14),
                  // Combinable Feature Switches Bar
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    decoration: BoxDecoration(
                      color: AppTheme.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppTheme.surfaceBorder),
                    ),
                    child: Wrap(
                      spacing: 28,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Switch(
                              value: enablePriority,
                              activeColor: AppTheme.accent,
                              onChanged: (v) => _toggleFeatureFlag('enable_tier_priority', v),
                            ),
                            const SizedBox(width: 6),
                            const Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Prioridad QoS por Tier en Cola',
                                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                                ),
                                Text(
                                  'Premium (100) adelanta a Standard (50) y Basic (10)',
                                  style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                                ),
                              ],
                            ),
                          ],
                        ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Switch(
                              value: notifyClient,
                              activeColor: AppTheme.primary,
                              onChanged: (v) => _toggleFeatureFlag('notify_client_on_queue', v),
                            ),
                            const SizedBox(width: 6),
                            const Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Aviso en Vivo al Cliente Final (SSE)',
                                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                                ),
                                Text(
                                  'Muestra posición en cola y nodo asignado en el chat/IDE',
                                  style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                                ),
                              ],
                            ),
                          ],
                        ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Switch(
                              value: enableOverflow,
                              activeColor: AppTheme.success,
                              onChanged: (v) => _toggleFeatureFlag('enable_overflow_fallback', v),
                            ),
                            const SizedBox(width: 6),
                            const Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Desbordamiento Automático (Overflow Fallback)',
                                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                                ),
                                Text(
                                  'Salta a modelo/nodo secundario libre antes de encolar',
                                  style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 32),

                  // ============================================================
                  // 3. PER-MACHINE / NODE CAPACITY & LIVE SLOTS
                  // ============================================================
                  const Text(
                    'Capacidad Máxima y Uso Actual por Máquina Física (Nodos)',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Ajusta con [-] / [+] cuántas inferencias simultáneas (slots) puede ejecutar cada máquina antes de encolar o desbordar.',
                    style: TextStyle(fontSize: 13, color: AppTheme.textSecondary),
                  ),
                  const SizedBox(height: 16),
                  LayoutBuilder(
                    builder: (ctx, constraints) {
                      final isWide = constraints.maxWidth > 900;
                      final cardW = isWide
                          ? (constraints.maxWidth - 32) / 3
                          : constraints.maxWidth;
                      return Wrap(
                        spacing: 16,
                        runSpacing: 16,
                        children: nodes.whereType<Map>().map((rawNode) {
                          final n = rawNode.cast<String, dynamic>();
                          final host = n['host']?.toString() ?? '';
                          final nodeName = n['node_name']?.toString() ?? host;
                          final role = n['role']?.toString() ?? 'worker';
                          final reachable = n['reachable'] == true;
                          final latency = n['latency_ms'];
                          final actSlots = (n['active_slots'] as num?)?.toInt() ?? 0;
                          final maxSlots = (n['max_slots'] as num?)?.toInt() ?? 2;
                          final utilPct = (n['utilization_percent'] as num?)?.toDouble() ?? 0.0;
                          final rpmCap = (n['rpm_capacity'] as num?)?.toInt() ?? 0;
                          final runningModels = (n['running_models'] as List?) ?? [];
                          final activeReqsOnNode = (n['active_requests_detail'] as List?) ?? [];

                          final nColor = !reachable
                              ? AppTheme.textMuted
                              : _utilizationColor(utilPct);

                          return Container(
                            width: cardW,
                            padding: const EdgeInsets.all(20),
                            decoration: BoxDecoration(
                              color: AppTheme.surface,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: actSlots >= maxSlots && reachable
                                    ? AppTheme.error.withValues(alpha: 0.6)
                                    : AppTheme.surfaceBorder,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Row(
                                      children: [
                                        Icon(Icons.dns_outlined, color: nColor, size: 20),
                                        const SizedBox(width: 8),
                                        Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              nodeName,
                                              style: const TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 15,
                                              ),
                                            ),
                                            Text(
                                              '$host · $role',
                                              style: const TextStyle(
                                                fontSize: 11,
                                                color: AppTheme.textMuted,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                      decoration: BoxDecoration(
                                        color: nColor.withValues(alpha: 0.15),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        !reachable
                                            ? 'OFFLINE'
                                            : (actSlots >= maxSlots
                                                ? 'SATURADO (100%)'
                                                : '${utilPct.toStringAsFixed(0)}% EN USO'),
                                        style: TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.bold,
                                          color: nColor,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 16),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      'Uso Concurrente: $actSlots / $maxSlots slots',
                                      style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    Row(
                                      children: [
                                        const Text(
                                          'Capacidad Máx:',
                                          style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                                        ),
                                        const SizedBox(width: 4),
                                        IconButton(
                                          visualDensity: VisualDensity.compact,
                                          iconSize: 16,
                                          padding: EdgeInsets.zero,
                                          constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                                          icon: const Icon(Icons.remove_circle_outline),
                                          onPressed: maxSlots > 1
                                              ? () => _updateNodeMaxSlots(host, maxSlots - 1)
                                              : null,
                                        ),
                                        Text(
                                          '$maxSlots',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.bold,
                                            fontSize: 13,
                                          ),
                                        ),
                                        IconButton(
                                          visualDensity: VisualDensity.compact,
                                          iconSize: 16,
                                          padding: EdgeInsets.zero,
                                          constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                                          icon: const Icon(Icons.add_circle_outline),
                                          onPressed: () => _updateNodeMaxSlots(host, maxSlots + 1),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(6),
                                  child: LinearProgressIndicator(
                                    value: (utilPct / 100.0).clamp(0.0, 1.0),
                                    minHeight: 10,
                                    backgroundColor: AppTheme.background,
                                    valueColor: AlwaysStoppedAnimation<Color>(nColor),
                                  ),
                                ),
                                const SizedBox(height: 12),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      'Caudal RPM: $rpmCap req/min',
                                      style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                                    ),
                                    Text(
                                      latency != null ? 'Latencia: ${latency}ms' : 'Sin ping',
                                      style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                                    ),
                                  ],
                                ),
                                if (runningModels.isNotEmpty) ...[
                                  const SizedBox(height: 10),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: runningModels.whereType<Map>().map((rm) {
                                      final rmName = rm['name']?.toString() ?? 'model';
                                      return Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                        decoration: BoxDecoration(
                                          color: AppTheme.primary.withValues(alpha: 0.15),
                                          borderRadius: BorderRadius.circular(4),
                                        ),
                                        child: Text(
                                          'VRAM: $rmName',
                                          style: const TextStyle(
                                            fontSize: 10,
                                            color: AppTheme.primaryLight,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      );
                                    }).toList(),
                                  ),
                                ],
                                if (activeReqsOnNode.isNotEmpty) ...[
                                  const SizedBox(height: 12),
                                  const Divider(height: 1, color: AppTheme.surfaceBorder),
                                  const SizedBox(height: 8),
                                  const Text(
                                    'Ejecutando ahora mismo:',
                                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.textSecondary),
                                  ),
                                  const SizedBox(height: 6),
                                  ...activeReqsOnNode.whereType<Map>().map((req) {
                                    final rTier = req['tier']?.toString() ?? '';
                                    final rUser = req['user']?.toString() ?? '';
                                    final rModel = req['model']?.toString() ?? '';
                                    final rElapsed = req['elapsed_seconds'] ?? 0;
                                    return Padding(
                                      padding: const EdgeInsets.only(bottom: 4),
                                      child: Row(
                                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                        children: [
                                          Expanded(
                                            child: Text(
                                              '• [$rTier] $rUser → $rModel',
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: _tierColor(rTier),
                                                fontWeight: FontWeight.w600,
                                              ),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                          Text(
                                            '${rElapsed}s',
                                            style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                                          ),
                                        ],
                                      ),
                                    );
                                  }),
                                ],
                              ],
                            ),
                          );
                        }).toList(),
                      );
                    },
                  ),

                  const SizedBox(height: 32),

                  // ============================================================
                  // 4. PER-TIER CAPACITY, PRIORITY & SATURATION RULES
                  // ============================================================
                  const Text(
                    'Capacidad Concurrente y Estado de Cola por Tier',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Cada Tier dispone de su propio cupo de concurrencia, peso de prioridad en cola y política de espera personalizable.',
                    style: TextStyle(fontSize: 13, color: AppTheme.textSecondary),
                  ),
                  const SizedBox(height: 16),
                  LayoutBuilder(
                    builder: (ctx, constraints) {
                      final isWide = constraints.maxWidth > 900;
                      final cardW = isWide
                          ? (constraints.maxWidth - 32) / 3
                          : constraints.maxWidth;
                      return Wrap(
                        spacing: 16,
                        runSpacing: 16,
                        children: tiers.whereType<Map>().map((rawTier) {
                          final t = rawTier.cast<String, dynamic>();
                          final tid = t['tier_id']?.toString() ?? 'tier-basic';
                          final label = t['label']?.toString() ?? tid;
                          final prio = (t['priority'] as num?)?.toInt() ?? 10;
                          final actReq = (t['active_requests'] as num?)?.toInt() ?? 0;
                          final maxConc = (t['max_concurrent'] as num?)?.toInt() ?? 4;
                          final utilPct = (t['utilization_percent'] as num?)?.toDouble() ?? 0.0;
                          final qReq = (t['queued_requests'] as num?)?.toInt() ?? 0;
                          final maxQ = (t['max_queue_size'] as num?)?.toInt() ?? 20;
                          final pol = t['saturation_policy']?.toString() ?? 'queue_notify';
                          final fb = t['fallback_model']?.toString() ?? '';
                          final stats = (t['stats'] as Map?)?.cast<String, dynamic>() ?? {};
                          final tColor = _tierColor(tid);

                          return Container(
                            width: cardW,
                            padding: const EdgeInsets.all(20),
                            decoration: BoxDecoration(
                              color: AppTheme.surface,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: tColor.withValues(alpha: 0.4)),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                      decoration: BoxDecoration(
                                        color: tColor.withValues(alpha: 0.15),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        tid.toUpperCase(),
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.bold,
                                          color: tColor,
                                        ),
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: AppTheme.surfaceElevated,
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        'Prioridad QoS: $prio',
                                        style: const TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.bold,
                                          color: AppTheme.textSecondary,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  label,
                                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                                ),
                                const SizedBox(height: 14),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      'Slots en uso: $actReq / $maxConc',
                                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                                    ),
                                    Text(
                                      'En cola: $qReq / $maxQ',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold,
                                        color: qReq > 0 ? AppTheme.warning : AppTheme.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(6),
                                  child: LinearProgressIndicator(
                                    value: (utilPct / 100.0).clamp(0.0, 1.0),
                                    minHeight: 8,
                                    backgroundColor: AppTheme.background,
                                    valueColor: AlwaysStoppedAnimation<Color>(tColor),
                                  ),
                                ),
                                const SizedBox(height: 14),
                                Text(
                                  'Política: ${_policyCatalog[pol]?['title'] ?? pol}',
                                  style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                                ),
                                Text(
                                  'Fallback: ${fb.isEmpty ? "Desactivado" : fb}',
                                  style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  'Histórico: ${stats['completed'] ?? 0} OK · ${stats['queued'] ?? 0} Encoladas · ${stats['overflowed'] ?? 0} Fallback · ${stats['rejected'] ?? 0} 429',
                                  style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                                ),
                                const SizedBox(height: 14),
                                SizedBox(
                                  width: double.infinity,
                                  child: OutlinedButton.icon(
                                    onPressed: () => _showEditTierQosDialog(t),
                                    icon: const Icon(Icons.settings_outlined, size: 15),
                                    label: const Text('Personalizar QoS del Tier'),
                                  ),
                                ),
                              ],
                            ),
                          );
                        }).toList(),
                      );
                    },
                  ),

                  const SizedBox(height: 32),

                  // ============================================================
                  // 5. LIVE PRIORITY QUEUE & RECENT ACTIVITY MONITOR
                  // ============================================================
                  LayoutBuilder(
                    builder: (ctx, constraints) {
                      final isWide = constraints.maxWidth > 950;
                      final boxW = isWide ? (constraints.maxWidth - 20) / 2 : constraints.maxWidth;
                      return Wrap(
                        spacing: 20,
                        runSpacing: 20,
                        children: [
                          // Live Waiting Queue Box
                          Container(
                            width: boxW,
                            padding: const EdgeInsets.all(20),
                            decoration: BoxDecoration(
                              color: AppTheme.surface,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: AppTheme.surfaceBorder),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    const Row(
                                      children: [
                                        Icon(Icons.queue_play_next, color: AppTheme.warning, size: 20),
                                        SizedBox(width: 8),
                                        Text(
                                          'Cola de Espera en Vivo (Ordenada por Prioridad)',
                                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                                        ),
                                      ],
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: (queue.isNotEmpty ? AppTheme.warning : AppTheme.success)
                                            .withValues(alpha: 0.15),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        '${queue.length} EN ESPERA',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.bold,
                                          color: queue.isNotEmpty ? AppTheme.warning : AppTheme.success,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                if (queue.isEmpty)
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.all(24),
                                    decoration: BoxDecoration(
                                      color: AppTheme.background,
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: const Column(
                                      children: [
                                        Icon(Icons.check_circle_outline, color: AppTheme.success, size: 28),
                                        SizedBox(height: 8),
                                        Text(
                                          'No hay peticiones esperando en cola ahora mismo.',
                                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                                        ),
                                        SizedBox(height: 4),
                                        Text(
                                          'Pulsa "Simular Ráfaga Multi-Tier" arriba para ver cómo las peticiones VIP adelantan en vivo.',
                                          style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                                          textAlign: TextAlign.center,
                                        ),
                                      ],
                                    ),
                                  )
                                else
                                  ...queue.whereType<Map>().map((qRaw) {
                                    final q = qRaw.cast<String, dynamic>();
                                    final pos = q['position'] ?? 1;
                                    final qTier = q['tier']?.toString() ?? 'tier-basic';
                                    final qPrio = q['priority'] ?? 10;
                                    final qUser = q['user']?.toString() ?? 'client';
                                    final qModel = q['model']?.toString() ?? '';
                                    final qWait = q['wait_seconds'] ?? 0;
                                    final notified = q['notify_client'] == true;
                                    final tCol = _tierColor(qTier);

                                    return Container(
                                      margin: const EdgeInsets.only(bottom: 8),
                                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                      decoration: BoxDecoration(
                                        color: AppTheme.background,
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(color: tCol.withValues(alpha: 0.45)),
                                      ),
                                      child: Row(
                                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                        children: [
                                          Row(
                                            children: [
                                              Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                                decoration: BoxDecoration(
                                                  color: tCol.withValues(alpha: 0.2),
                                                  borderRadius: BorderRadius.circular(6),
                                                ),
                                                child: Text(
                                                  '#$pos',
                                                  style: TextStyle(
                                                    fontWeight: FontWeight.bold,
                                                    fontSize: 12,
                                                    color: tCol,
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 10),
                                              Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    '$qUser · $qModel',
                                                    style: const TextStyle(
                                                      fontWeight: FontWeight.bold,
                                                      fontSize: 12,
                                                    ),
                                                  ),
                                                  Text(
                                                    '${qTier.toUpperCase()} (Prio $qPrio) · ${notified ? "🔔 Cliente avisado (SSE)" : "Cola silenciosa"}',
                                                    style: TextStyle(fontSize: 11, color: tCol),
                                                  ),
                                                ],
                                              ),
                                            ],
                                          ),
                                          Text(
                                            '⏳ ${qWait}s',
                                            style: const TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 12,
                                              color: AppTheme.warning,
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  }),
                              ],
                            ),
                          ),

                          // Recent QoS Audit Log Box
                          Container(
                            width: boxW,
                            padding: const EdgeInsets.all(20),
                            decoration: BoxDecoration(
                              color: AppTheme.surface,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: AppTheme.surfaceBorder),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    const Row(
                                      children: [
                                        Icon(Icons.history, color: AppTheme.primaryLight, size: 20),
                                        SizedBox(width: 8),
                                        Text(
                                          'Últimas Decisiones del Planificador QoS',
                                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                                        ),
                                      ],
                                    ),
                                    TextButton(
                                      onPressed: () =>
                                          ref.read(qosStatusProvider.notifier).clearQueue(resetHistory: true),
                                      child: const Text('Limpiar historial', style: TextStyle(fontSize: 11)),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                if (history.isEmpty && activeReqs.isEmpty)
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.all(24),
                                    decoration: BoxDecoration(
                                      color: AppTheme.background,
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: const Text(
                                      'Aún no se han registrado eventos de saturación o encolado en esta sesión.',
                                      style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                                      textAlign: TextAlign.center,
                                    ),
                                  )
                                else
                                  ...history.take(8).whereType<Map>().map((hRaw) {
                                    final h = hRaw.cast<String, dynamic>();
                                    final st = h['status']?.toString() ?? 'completed';
                                    final hTier = h['tier']?.toString() ?? '';
                                    final hUser = h['user']?.toString() ?? '';
                                    final hNode = h['node_name']?.toString() ?? '-';
                                    final waitedMs = (h['waited_ms'] as num?)?.toInt() ?? 0;
                                    final overflow = h['overflow_used'] == true;
                                    final notified = h['client_notified'] == true;

                                    Color stColor = AppTheme.success;
                                    String stLabel = 'COMPLETADA';
                                    if (st.contains('429')) {
                                      stColor = AppTheme.error;
                                      stLabel = 'RECHAZO 429';
                                    } else if (st == 'timeout') {
                                      stColor = AppTheme.warning;
                                      stLabel = 'TIMEOUT';
                                    } else if (overflow) {
                                      stColor = AppTheme.accent;
                                      stLabel = 'FALLBACK AUTO';
                                    } else if (waitedMs > 0) {
                                      stColor = AppTheme.primaryLight;
                                      stLabel = 'COLA (${(waitedMs / 1000.0).toStringAsFixed(1)}s)';
                                    }

                                    return Container(
                                      margin: const EdgeInsets.only(bottom: 6),
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                      decoration: BoxDecoration(
                                        color: AppTheme.background,
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Row(
                                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                        children: [
                                          Expanded(
                                            child: Text(
                                              '[${hTier.replaceFirst("tier-", "").toUpperCase()}] $hUser → $hNode ${notified ? "· 🔔 Avisado" : ""}',
                                              style: const TextStyle(fontSize: 12),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: stColor.withValues(alpha: 0.15),
                                              borderRadius: BorderRadius.circular(4),
                                            ),
                                            child: Text(
                                              stLabel,
                                              style: TextStyle(
                                                fontSize: 10,
                                                fontWeight: FontWeight.bold,
                                                color: stColor,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  }),
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _MiniKpiBox extends StatelessWidget {
  final double width;
  final String title;
  final String value;
  final String subtitle;
  final IconData icon;
  final Color color;

  const _MiniKpiBox({
    required this.width,
    required this.title,
    required this.value,
    required this.subtitle,
    required this.icon,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.background.withValues(alpha: 0.75),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTheme.surfaceBorder),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, color: color, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                    color: AppTheme.textMuted,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: AppTheme.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
