import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/theme/app_theme.dart';

class SmartRouterView extends ConsumerStatefulWidget {
  final int selectedTab;

  const SmartRouterView({super.key, this.selectedTab = 0});

  @override
  ConsumerState<SmartRouterView> createState() => _SmartRouterViewState();
}

class _SmartRouterViewState extends ConsumerState<SmartRouterView> {
  bool _saving = false;
  Map<String, dynamic>? _draft;
  int _lastUpdatedAt = -1;

  // Bypass model input
  final _bypassCtrl = TextEditingController();
  final _ollamaBaseCtrl = TextEditingController();
  final _llmModelCtrl = TextEditingController();

  // Simulator state
  final _simPromptCtrl = TextEditingController();
  String _simModel = 'sarrera-auto';
  String _simTier = 'tier-premium';
  String _simModeOverride = '';
  String _simStrategyOverride = '';
  bool _simHasImage = false;
  bool _simHasTools = false;
  bool? _simUseLlm;
  bool _simRecordStats = false;
  bool _simulating = false;
  Map<String, dynamic>? _simResult;

  static const Map<String, Map<String, dynamic>> _modeMeta = {
    'auto_only': {
      'title': 'Modo A · Solo sarrera-auto',
      'short': 'SOLO AUTO',
      'icon': Icons.auto_awesome_outlined,
      'color': AppTheme.primary,
      'desc': 'Actúa solo cuando el cliente solicita `sarrera-auto` (o `auto`). Si elige un modelo explícito, se respeta sin modificarlo.',
    },
    'override': {
      'title': 'Modo B · Override Global',
      'short': 'OVERRIDE',
      'icon': Icons.alt_route_rounded,
      'color': AppTheme.warning,
      'desc': 'Analiza y redirige todas las peticiones al modelo óptimo para la tarea, salvo los incluidos en `bypass_models`.',
    },
    'load_balance_only': {
      'title': 'Modo C · Solo Balanceo',
      'short': 'BALANCEO',
      'icon': Icons.balance_rounded,
      'color': AppTheme.secondary,
      'desc': 'Omite la clasificación por contenido y reparte la carga entre los nodos sanos con más slots libres y VRAM caliente.',
    },
  };

  static const Map<String, Map<String, dynamic>> _strategyMeta = {
    'balanced': {
      'label': 'Equilibrado',
      'desc': 'Combina capacidad por categoría (56%), salud/slots (22%), VRAM caliente (11%) y eficiencia (11%).',
      'icon': Icons.tune_rounded,
    },
    'quality_first': {
      'label': 'Calidad Primero',
      'desc': 'Prioriza el modelo con mayor puntuación para la tarea (72%) sobre coste o velocidad.',
      'icon': Icons.workspace_premium_outlined,
    },
    'cost_speed': {
      'label': 'Coste & Velocidad',
      'desc': 'Maximiza modelos ligeros, rápidos y económicos (48% eficiencia) cuando cumplen la tarea.',
      'icon': Icons.bolt_rounded,
    },
    'vram_warm': {
      'label': 'VRAM Caliente',
      'desc': 'Prioriza modelos ya cargados en GPU/VRAM (45%) para evitar latencia de carga en frío.',
      'icon': Icons.local_fire_department_outlined,
    },
  };

  @override
  void dispose() {
    _bypassCtrl.dispose();
    _ollamaBaseCtrl.dispose();
    _llmModelCtrl.dispose();
    _simPromptCtrl.dispose();
    super.dispose();
  }

  Map<String, dynamic> _deepCopyMap(Map src) {
    final out = <String, dynamic>{};
    for (final e in src.entries) {
      final k = e.key.toString();
      final v = e.value;
      if (v is Map) {
        out[k] = _deepCopyMap(v);
      } else if (v is List) {
        out[k] = v.map((item) => item is Map ? _deepCopyMap(item) : item).toList();
      } else {
        out[k] = v;
      }
    }
    return out;
  }

  void _syncDraft(Map<String, dynamic> cfg) {
    final updatedAt = (cfg['updated_at'] as num?)?.toInt() ?? 0;
    if (_draft == null || updatedAt != _lastUpdatedAt) {
      _draft = _deepCopyMap(cfg);
      _lastUpdatedAt = updatedAt;
      final llm = (_draft!['llm_classifier'] as Map?) ?? {};
      _ollamaBaseCtrl.text = (llm['ollama_api_base'] ?? '').toString();
      _llmModelCtrl.text = (llm['model'] ?? 'basic-coder').toString();
    }
  }

  Future<void> _saveDraft({Map<String, dynamic>? overridePatch}) async {
    final payload = overridePatch ?? _draft;
    if (payload == null) return;
    setState(() => _saving = true);
    try {
      await ref.read(routerStatusProvider.notifier).updateConfig(payload);
      _lastUpdatedAt = -1;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Configuración de Smart Model Router guardada y aplicada en caliente'),
            backgroundColor: AppTheme.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$e'), backgroundColor: AppTheme.error),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _applyPreset(String presetId) async {
    setState(() => _saving = true);
    try {
      await ref.read(routerStatusProvider.notifier).applyPreset(presetId);
      _lastUpdatedAt = -1;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Preset "$presetId" aplicado correctamente'),
            backgroundColor: AppTheme.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$e'), backgroundColor: AppTheme.error),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _runSimulation() async {
    setState(() => _simulating = true);
    try {
      final res = await ref.read(routerStatusProvider.notifier).testRouting(
            prompt: _simPromptCtrl.text,
            model: _simModel,
            tierId: _simTier,
            hasImage: _simHasImage,
            hasTools: _simHasTools,
            overrideMode: _simModeOverride.isEmpty ? null : _simModeOverride,
            overrideStrategy: _simStrategyOverride.isEmpty ? null : _simStrategyOverride,
            useLlmClassifier: _simUseLlm,
            recordStats: _simRecordStats,
          );
      if (mounted) setState(() => _simResult = res);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$e'), backgroundColor: AppTheme.error),
        );
      }
    } finally {
      if (mounted) setState(() => _simulating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final asyncSnap = ref.watch(routerStatusProvider);

    return asyncSnap.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (err, _) => Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.error_outline, color: AppTheme.error, size: 42),
            const SizedBox(height: 12),
            Text('Error cargando Smart Model Router: $err'),
            const SizedBox(height: 12),
            ElevatedButton(
              onPressed: () => ref.read(routerStatusProvider.notifier).refresh(),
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
                const Icon(Icons.auto_awesome_outlined, size: 48, color: AppTheme.textMuted),
                const SizedBox(height: 12),
                const Text('No se pudo obtener el estado del Smart Model Router'),
                const SizedBox(height: 12),
                ElevatedButton(
                  onPressed: () => ref.read(routerStatusProvider.notifier).refresh(),
                  child: const Text('Reintentar'),
                ),
              ],
            ),
          );
        }

        final cfg = (snap['config'] as Map?)?.cast<String, dynamic>() ?? {};
        _syncDraft(cfg);
        final draft = _draft!;
        final enabled = draft['enabled'] == true;
        final mode = (draft['routing_mode'] ?? 'auto_only').toString();
        final virtualId = (draft['virtual_model_id'] ?? 'sarrera-auto').toString();

        return Column(
          children: [
            // Header
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 20),
              decoration: const BoxDecoration(
                color: AppTheme.surface,
                border: Border(bottom: BorderSide(color: AppTheme.surfaceBorder)),
              ),
              child: Wrap(
                spacing: 16,
                runSpacing: 12,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          gradient: AppTheme.primaryGradient,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(Icons.auto_awesome, color: Colors.white, size: 22),
                      ),
                      const SizedBox(width: 14),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Text(
                                'Smart Model Router',
                                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: AppTheme.textPrimary),
                              ),
                              const SizedBox(width: 10),
                              _StatusBadge(
                                label: enabled ? 'ACTIVO' : 'INACTIVO',
                                color: enabled ? AppTheme.success : AppTheme.textMuted,
                              ),
                              const SizedBox(width: 8),
                              _StatusBadge(
                                label: (_modeMeta[mode]?['short'] ?? mode).toString(),
                                color: (_modeMeta[mode]?['color'] as Color?) ?? AppTheme.primary,
                              ),
                              const SizedBox(width: 8),
                              _StatusBadge(
                                label: virtualId,
                                color: AppTheme.accent,
                              ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          const Text(
                            'Selección inteligente de modelo por intención, capacidad de tier, salud de nodos y VRAM caliente',
                            style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                          ),
                        ],
                      ),
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => context.go('/router?tab=playground'),
                        icon: const Icon(Icons.science_outlined, size: 16),
                        label: const Text('Simulador'),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        tooltip: 'Actualizar estado',
                        onPressed: () => ref.read(routerStatusProvider.notifier).refresh(),
                        icon: const Icon(Icons.refresh),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton.icon(
                        onPressed: _saving ? null : () => _saveDraft(),
                        icon: _saving
                            ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.save_outlined, size: 16),
                        label: const Text('Guardar cambios'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            // Tab Body
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: _buildTabBody(widget.selectedTab, snap, draft),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildTabBody(int tab, Map<String, dynamic> snap, Map<String, dynamic> draft) {
    switch (tab) {
      case 1:
        return _buildModelsTab(snap, draft);
      case 2:
        return _buildPlaygroundTab(snap, draft);
      case 3:
        return _buildHistoryTab(snap);
      case 0:
      default:
        return _buildPolicyTab(snap, draft);
    }
  }

  // ============================================================================
  // TAB 0: POLICY, MODES, STRATEGY & CATEGORY RULES
  // ============================================================================
  Widget _buildPolicyTab(Map<String, dynamic> snap, Map<String, dynamic> draft) {
    final presets = (snap['presets'] as List?) ?? [];
    final categories = (snap['categories'] as List?) ?? [];
    final catalog = (snap['models_catalog'] as List?) ?? [];
    final modelNames = catalog
        .map((m) => (m as Map)['model_name']?.toString() ?? '')
        .where((s) => s.isNotEmpty)
        .toList();
    if (modelNames.isEmpty) {
      modelNames.addAll(['premium-coder', 'premium-reasoning', 'basic-coder']);
    }

    final enabled = draft['enabled'] == true;
    final activeMode = (draft['routing_mode'] ?? 'auto_only').toString();
    final activeStrategy = (draft['strategy'] ?? 'balanced').toString();
    final llmCfg = ((draft['llm_classifier'] as Map?)?.cast<String, dynamic>()) ?? {};
    final catRules = ((draft['category_rules'] as Map?)?.cast<String, dynamic>()) ?? {};

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Master Switch + Presets
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: const [
                          Text(
                            'Activación del Smart Model Router',
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                          ),
                          SizedBox(height: 4),
                          Text(
                            'Evalúa las peticiones tras Guardrails DLP y antes de la cola QoS para asignar el modelo óptimo.',
                            style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      value: enabled,
                      activeThumbColor: AppTheme.success,
                      onChanged: (v) {
                        setState(() => draft['enabled'] = v);
                        _saveDraft(overridePatch: {'enabled': v});
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                const Divider(color: AppTheme.surfaceBorder),
                const SizedBox(height: 12),
                const Text(
                  'Perfiles rápidos (1-Click Presets)',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppTheme.textSecondary),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: presets.map((p) {
                    final pm = (p as Map).cast<String, dynamic>();
                    return OutlinedButton.icon(
                      onPressed: _saving ? null : () => _applyPreset(pm['id'].toString()),
                      icon: const Icon(Icons.flash_on, size: 15, color: AppTheme.accent),
                      label: Text(pm['name']?.toString() ?? pm['id'].toString()),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 20),

        // 3 Routing Modes Selector (A / B / C)
        const Text(
          '1. Modo de Actuación (A · B · Solo Balanceo)',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, constraints) {
            final isWide = constraints.maxWidth >= 900;
            final cards = _modeMeta.entries.map((entry) {
              final mKey = entry.key;
              final meta = entry.value;
              final selected = activeMode == mKey;
              final color = meta['color'] as Color;
              return InkWell(
                onTap: () => setState(() => draft['routing_mode'] = mKey),
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: selected ? color.withValues(alpha: 0.12) : AppTheme.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: selected ? color : AppTheme.surfaceBorder,
                      width: selected ? 1.8 : 1,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(meta['icon'] as IconData, color: color, size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              meta['title'].toString(),
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                                color: selected ? AppTheme.textPrimary : AppTheme.textSecondary,
                              ),
                            ),
                          ),
                          if (selected)
                            Icon(Icons.check_circle, color: color, size: 18),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        meta['desc'].toString(),
                        style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary, height: 1.4),
                      ),
                    ],
                  ),
                ),
              );
            }).toList();

            if (isWide) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: cards[0]),
                  const SizedBox(width: 12),
                  Expanded(child: cards[1]),
                  const SizedBox(width: 12),
                  Expanded(child: cards[2]),
                ],
              );
            }
            return Column(
              children: [
                cards[0],
                const SizedBox(height: 12),
                cards[1],
                const SizedBox(height: 12),
                cards[2],
              ],
            );
          },
        ),
        if (activeMode == 'load_balance_only') ...[
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  const Icon(Icons.balance, color: AppTheme.secondary, size: 18),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'Alcance de Solo Balanceo: aplicar a todas las peticiones o únicamente a `sarrera-auto`',
                      style: TextStyle(fontSize: 13),
                    ),
                  ),
                  DropdownButton<String>(
                    value: (draft['lb_scope'] ?? 'all').toString(),
                    items: const [
                      DropdownMenuItem(value: 'all', child: Text('Todas las peticiones')),
                      DropdownMenuItem(value: 'auto_only', child: Text('Solo sarrera-auto')),
                    ],
                    onChanged: (v) {
                      if (v != null) setState(() => draft['lb_scope'] = v);
                    },
                  ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 20),

        // 2. Optimization Strategy
        const Text(
          '2. Estrategia de Optimización',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: _strategyMeta.entries.map((entry) {
            final sKey = entry.key;
            final meta = entry.value;
            final selected = activeStrategy == sKey;
            return SizedBox(
              width: 260,
              child: InkWell(
                onTap: () => setState(() => draft['strategy'] = sKey),
                borderRadius: BorderRadius.circular(10),
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: selected ? AppTheme.primary.withValues(alpha: 0.14) : AppTheme.surface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: selected ? AppTheme.primary : AppTheme.surfaceBorder,
                      width: selected ? 1.6 : 1,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(meta['icon'] as IconData, size: 18, color: selected ? AppTheme.primaryLight : AppTheme.textSecondary),
                          const SizedBox(width: 8),
                          Text(meta['label'].toString(), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(meta['desc'].toString(), style: const TextStyle(fontSize: 11.5, color: AppTheme.textSecondary)),
                    ],
                  ),
                ),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 20),

        // 3. Hybrid Mini-LLM Classifier + Client Transparency
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.psychology_alt, color: AppTheme.accent, size: 20),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              'Clasificador Híbrido (Heurístico + Mini-LLM Local)',
                              style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                            ),
                          ),
                          Switch(
                            value: llmCfg['enabled'] == true,
                            activeThumbColor: AppTheme.accent,
                            onChanged: (v) {
                              setState(() {
                                llmCfg['enabled'] = v;
                                draft['llm_classifier'] = llmCfg;
                              });
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        'Las reglas heurísticas clasifican en <2 ms. Si la confianza es inferior al umbral, un Mini-LLM local resuelve la ambigüedad (con fallback seguro si hay timeout).',
                        style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Expanded(
                            child: DropdownButtonFormField<String>(
                              initialValue: (llmCfg['endpoint_mode'] ?? 'litellm').toString(),
                              decoration: const InputDecoration(labelText: 'Backend Clasificador', isDense: true),
                              items: const [
                                DropdownMenuItem(value: 'litellm', child: Text('LiteLLM Proxy')),
                                DropdownMenuItem(value: 'ollama', child: Text('Ollama Directo')),
                              ],
                              onChanged: (v) {
                                if (v != null) {
                                  setState(() {
                                    llmCfg['endpoint_mode'] = v;
                                    draft['llm_classifier'] = llmCfg;
                                  });
                                }
                              },
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextField(
                              controller: _llmModelCtrl,
                              decoration: const InputDecoration(labelText: 'Modelo Clasificador', isDense: true),
                              onChanged: (v) {
                                llmCfg['model'] = v.trim();
                                draft['llm_classifier'] = llmCfg;
                              },
                            ),
                          ),
                        ],
                      ),
                      if ((llmCfg['endpoint_mode'] ?? 'litellm') == 'ollama') ...[
                        const SizedBox(height: 10),
                        TextField(
                          controller: _ollamaBaseCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Ollama API Base (ej. http://192.168.252.47:11434)',
                            isDense: true,
                          ),
                          onChanged: (v) {
                            llmCfg['ollama_api_base'] = v.trim();
                            draft['llm_classifier'] = llmCfg;
                          },
                        ),
                      ],
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Umbral confianza Mini-LLM: ${(((llmCfg['confidence_threshold'] as num?) ?? 0.72) * 100).round()}%',
                                  style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                                ),
                                Slider(
                                  value: ((llmCfg['confidence_threshold'] as num?)?.toDouble() ?? 0.72).clamp(0.5, 0.95),
                                  min: 0.50,
                                  max: 0.95,
                                  divisions: 9,
                                  onChanged: (v) {
                                    setState(() {
                                      llmCfg['confidence_threshold'] = double.parse(v.toStringAsFixed(2));
                                      draft['llm_classifier'] = llmCfg;
                                    });
                                  },
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Timeout máximo: ${((llmCfg['timeout_sec'] as num?) ?? 2.5).toStringAsFixed(1)}s',
                                  style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                                ),
                                Slider(
                                  value: ((llmCfg['timeout_sec'] as num?)?.toDouble() ?? 2.5).clamp(0.5, 5.0),
                                  min: 0.5,
                                  max: 5.0,
                                  divisions: 9,
                                  onChanged: (v) {
                                    setState(() {
                                      llmCfg['timeout_sec'] = double.parse(v.toStringAsFixed(1));
                                      draft['llm_classifier'] = llmCfg;
                                    });
                                  },
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(Icons.notifications_active_outlined, color: AppTheme.secondary, size: 20),
                          SizedBox(width: 8),
                          Text(
                            'Transparencia al Cliente, RBAC & Auditoría',
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Notificar al usuario en el stream SSE', style: TextStyle(fontSize: 13)),
                        subtitle: const Text('Muestra qué modelo, categoría, confianza y nodo fueron elegidos.', style: TextStyle(fontSize: 11)),
                        value: draft['notify_client_on_route'] == true,
                        onChanged: (v) => setState(() => draft['notify_client_on_route'] = v),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Incluir datos completos en el banner SSE', style: TextStyle(fontSize: 13)),
                        subtitle: const Text('Incluye % confianza, clasificador, estrategia, VRAM y ms.', style: TextStyle(fontSize: 11)),
                        value: draft['include_details_in_banner'] == true,
                        onChanged: (v) => setState(() => draft['include_details_in_banner'] = v),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Inyectar metadatos en Langfuse', style: TextStyle(fontSize: 13)),
                        subtitle: const Text('Adjunta `metadata.sarrera_router` en cada traza enviada.', style: TextStyle(fontSize: 11)),
                        value: draft['inject_langfuse_metadata'] == true,
                        onChanged: (v) => setState(() => draft['inject_langfuse_metadata'] = v),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Exponer `sarrera-auto` en GET /v1/models', style: TextStyle(fontSize: 13)),
                        value: draft['expose_virtual_model'] == true,
                        onChanged: (v) => setState(() => draft['expose_virtual_model'] = v),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Respetar límites de Tier y RBAC (`allowed_models`)', style: TextStyle(fontSize: 13)),
                        value: draft['respect_tier_limits'] == true && draft['respect_allowed_models'] == true,
                        onChanged: (v) => setState(() {
                          draft['respect_tier_limits'] = v;
                          draft['respect_allowed_models'] = v;
                        }),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),

        // 4. Category -> Model Matrix
        const Text(
          '3. Reglas por Categoría de Tarea (Preferido & Fallback)',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 10),
        Card(
          child: ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: categories.length,
            separatorBuilder: (_, _) => const Divider(color: AppTheme.surfaceBorder, height: 1),
            itemBuilder: (context, idx) {
              final cat = (categories[idx] as Map).cast<String, dynamic>();
              final cid = cat['id'].toString();
              final rule = ((catRules[cid] as Map?)?.cast<String, dynamic>()) ??
                  {
                    'enabled': true,
                    'preferred_model': cat['default_preferred_model'],
                    'fallback_model': cat['default_fallback_model'],
                  };
              final pref = rule['preferred_model']?.toString() ?? modelNames.first;
              final fb = rule['fallback_model']?.toString() ?? modelNames.first;
              final allChoices = {...modelNames, pref, fb}.toList();

              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: Row(
                  children: [
                    Switch(
                      value: rule['enabled'] != false,
                      onChanged: (v) {
                        setState(() {
                          rule['enabled'] = v;
                          catRules[cid] = rule;
                          draft['category_rules'] = catRules;
                        });
                      },
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 3,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(cat['name'].toString(), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                          Text(cat['description'].toString(), style: const TextStyle(fontSize: 11.5, color: AppTheme.textSecondary)),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 2,
                      child: DropdownButtonFormField<String>(
                        initialValue: pref,
                        isDense: true,
                        decoration: const InputDecoration(labelText: 'Modelo Preferido', isDense: true),
                        items: allChoices.map((m) => DropdownMenuItem(value: m, child: Text(m))).toList(),
                        onChanged: (v) {
                          if (v != null) {
                            setState(() {
                              rule['preferred_model'] = v;
                              catRules[cid] = rule;
                              draft['category_rules'] = catRules;
                            });
                          }
                        },
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 2,
                      child: DropdownButtonFormField<String>(
                        initialValue: fb,
                        isDense: true,
                        decoration: const InputDecoration(labelText: 'Fallback', isDense: true),
                        items: allChoices.map((m) => DropdownMenuItem(value: m, child: Text(m))).toList(),
                        onChanged: (v) {
                          if (v != null) {
                            setState(() {
                              rule['fallback_model'] = v;
                              catRules[cid] = rule;
                              draft['category_rules'] = catRules;
                            });
                          }
                        },
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  // ============================================================================
  // TAB 1: MODELS & CAPABILITY PROFILES + BYPASS LIST
  // ============================================================================
  Widget _buildModelsTab(Map<String, dynamic> snap, Map<String, dynamic> draft) {
    final catalog = (snap['models_catalog'] as List?) ?? [];
    final profiles = ((draft['model_profiles'] as Map?)?.cast<String, dynamic>()) ?? {};
    final bypassList = List<String>.from((draft['bypass_models'] as List?) ?? []);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Modelos Descubiertos en LiteLLM & Perfiles de Capacidad',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 6),
        const Text(
          'Ajusta el Tier mínimo requerido, coste relativo o habilitación de cada modelo. Pulsa Guardar cambios tras editar.',
          style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 14,
          runSpacing: 14,
          children: catalog.map((item) {
            final m = (item as Map).cast<String, dynamic>();
            final mName = m['model_name'].toString();
            final tele = ((m['telemetry'] as Map?)?.cast<String, dynamic>()) ?? {};
            final profOverride = ((profiles[mName] as Map?)?.cast<String, dynamic>()) ?? {};
            final isEnabled = profOverride.containsKey('enabled') ? (profOverride['enabled'] == true) : (m['enabled'] != false);
            final minTier = (profOverride['min_tier'] ?? m['min_tier'] ?? 'tier-basic').toString();
            final costTier = ((profOverride['cost_tier'] ?? m['cost_tier'] ?? 1) as num).toInt();
            final isWarm = tele['is_vram_warm'] == true;
            final healthy = tele['healthy'] == true;
            final caps = (m['capabilities'] as Map?) ?? {};

            return SizedBox(
              width: 370,
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(mName, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                          ),
                          if (isWarm)
                            const _StatusBadge(label: 'VRAM CALIENTE', color: AppTheme.warning),
                          const SizedBox(width: 6),
                          _StatusBadge(
                            label: healthy ? '${tele['free_slots'] ?? 0}/${tele['max_slots'] ?? 0} SLOTS' : 'OFFLINE',
                            color: healthy ? AppTheme.success : AppTheme.error,
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Backend: ${(m['backend_models'] as List?)?.join(', ') ?? m['backend_model']} · Nodo: ${tele['best_node_name'] ?? '-'}',
                        style: const TextStyle(fontSize: 11.5, color: AppTheme.textSecondary),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: DropdownButtonFormField<String>(
                              initialValue: minTier,
                              isDense: true,
                              decoration: const InputDecoration(labelText: 'Tier mínimo', isDense: true),
                              items: const [
                                DropdownMenuItem(value: 'tier-basic', child: Text('tier-basic')),
                                DropdownMenuItem(value: 'tier-standard', child: Text('tier-standard')),
                                DropdownMenuItem(value: 'tier-premium', child: Text('tier-premium')),
                              ],
                              onChanged: (v) {
                                if (v != null) {
                                  setState(() {
                                    profOverride['min_tier'] = v;
                                    profiles[mName] = profOverride;
                                    draft['model_profiles'] = profiles;
                                  });
                                }
                              },
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: DropdownButtonFormField<int>(
                              initialValue: costTier.clamp(1, 3),
                              isDense: true,
                              decoration: const InputDecoration(labelText: 'Coste (1-3)', isDense: true),
                              items: const [
                                DropdownMenuItem(value: 1, child: Text('1 · Bajo')),
                                DropdownMenuItem(value: 2, child: Text('2 · Medio')),
                                DropdownMenuItem(value: 3, child: Text('3 · Alto')),
                              ],
                              onChanged: (v) {
                                if (v != null) {
                                  setState(() {
                                    profOverride['cost_tier'] = v;
                                    profiles[mName] = profOverride;
                                    draft['model_profiles'] = profiles;
                                  });
                                }
                              },
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: caps.entries.map((ce) {
                          final pct = (((ce.value as num?)?.toDouble() ?? 0) * 100).round();
                          return Chip(
                            label: Text('${ce.key}: $pct%', style: const TextStyle(fontSize: 10.5)),
                            visualDensity: VisualDensity.compact,
                            backgroundColor: AppTheme.surfaceElevated,
                          );
                        }).toList(),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text('Elegible por el Router', style: TextStyle(fontSize: 12)),
                          Switch(
                            value: isEnabled,
                            onChanged: (v) {
                              setState(() {
                                profOverride['enabled'] = v;
                                profiles[mName] = profOverride;
                                draft['model_profiles'] = profiles;
                              });
                            },
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 20),

        // Bypass Models Card
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Modelos en Bypass (Excluidos de Override y Balanceo)',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Cuando el cliente solicite explícitamente alguno de estos modelos, el router nunca lo reescribirá.',
                  style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    SizedBox(
                      width: 280,
                      child: TextField(
                        controller: _bypassCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Nombre del modelo (ej. premium-reasoning)',
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    ElevatedButton.icon(
                      onPressed: () {
                        final txt = _bypassCtrl.text.trim();
                        if (txt.isNotEmpty && !bypassList.contains(txt)) {
                          setState(() {
                            bypassList.add(txt);
                            draft['bypass_models'] = bypassList;
                            _bypassCtrl.clear();
                          });
                        }
                      },
                      icon: const Icon(Icons.add, size: 16),
                      label: const Text('Añadir'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (bypassList.isEmpty)
                  const Text('Ningún modelo en bypass.', style: TextStyle(fontSize: 12, color: AppTheme.textMuted))
                else
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: bypassList.map((m) {
                      return InputChip(
                        label: Text(m),
                        onDeleted: () {
                          setState(() {
                            bypassList.remove(m);
                            draft['bypass_models'] = bypassList;
                          });
                        },
                      );
                    }).toList(),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // ============================================================================
  // TAB 2: LIVE ROUTING SIMULATOR (PLAYGROUND)
  // ============================================================================
  Widget _buildPlaygroundTab(Map<String, dynamic> snap, Map<String, dynamic> draft) {
    final samples = <Map<String, dynamic>>[
      {
        'label': 'Código Complejo',
        'prompt': 'Refactoriza este microservicio FastAPI con asyncio para evitar race conditions en PostgreSQL y añade tests pytest.',
        'img': false,
        'tools': false,
      },
      {
        'label': 'Razonamiento / Arquitectura',
        'prompt': 'Analiza paso a paso los trade-offs entre CQRS y Event Sourcing para un gateway financiero y demuestra la consistencia eventual.',
        'img': false,
        'tools': false,
      },
      {
        'label': 'Consulta Rápida',
        'prompt': 'Hola, ¿puedes redactar un breve mensaje de bienvenida para un nuevo desarrollador?',
        'img': false,
        'tools': false,
      },
      {
        'label': 'Prompt Ambiguo (Mini-LLM)',
        'prompt': 'Tengo un comportamiento extraño en la plataforma antes de la auditoría del jueves y necesito preparar el enfoque para resolverlo cuanto antes con el equipo.',
        'img': false,
        'tools': false,
      },
      {
        'label': 'Visión / Multimodal',
        'prompt': 'Extrae la tabla de costes de esta captura de pantalla y resúmela.',
        'img': true,
        'tools': false,
      },
      {
        'label': 'Tool Calling / Agente',
        'prompt': 'Consulta el estado de los nodos y reinicia el worker si supera el 90%.',
        'img': false,
        'tools': true,
      },
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Simulador de Enrutamiento en Vivo',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Prueba cómo clasifica y puntúa Sarrera cada petición contra la salud real del clúster antes de cambiar la configuración.',
                  style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: samples.map((s) {
                    return ActionChip(
                      avatar: const Icon(Icons.play_arrow, size: 15, color: AppTheme.primaryLight),
                      label: Text(s['label'].toString(), style: const TextStyle(fontSize: 12)),
                      onPressed: () {
                        setState(() {
                          _simPromptCtrl.text = s['prompt'].toString();
                          _simHasImage = s['img'] == true;
                          _simHasTools = s['tools'] == true;
                        });
                      },
                    );
                  }).toList(),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _simPromptCtrl,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    labelText: 'Prompt de prueba',
                    hintText: 'Escribe o selecciona un ejemplo arriba...',
                  ),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    SizedBox(
                      width: 190,
                      child: DropdownButtonFormField<String>(
                        initialValue: _simModel,
                        isDense: true,
                        decoration: const InputDecoration(labelText: 'Modelo solicitado', isDense: true),
                        items: const [
                          DropdownMenuItem(value: 'sarrera-auto', child: Text('sarrera-auto')),
                          DropdownMenuItem(value: 'basic-coder', child: Text('basic-coder')),
                          DropdownMenuItem(value: 'premium-coder', child: Text('premium-coder')),
                          DropdownMenuItem(value: 'premium-reasoning', child: Text('premium-reasoning')),
                        ],
                        onChanged: (v) {
                          if (v != null) setState(() => _simModel = v);
                        },
                      ),
                    ),
                    SizedBox(
                      width: 170,
                      child: DropdownButtonFormField<String>(
                        initialValue: _simTier,
                        isDense: true,
                        decoration: const InputDecoration(labelText: 'Tier simulado', isDense: true),
                        items: const [
                          DropdownMenuItem(value: 'tier-premium', child: Text('tier-premium')),
                          DropdownMenuItem(value: 'tier-standard', child: Text('tier-standard')),
                          DropdownMenuItem(value: 'tier-basic', child: Text('tier-basic')),
                        ],
                        onChanged: (v) {
                          if (v != null) setState(() => _simTier = v);
                        },
                      ),
                    ),
                    SizedBox(
                      width: 210,
                      child: DropdownButtonFormField<String>(
                        initialValue: _simModeOverride,
                        isDense: true,
                        decoration: const InputDecoration(labelText: 'Modo (override test)', isDense: true),
                        items: const [
                          DropdownMenuItem(value: '', child: Text('Usar modo activo')),
                          DropdownMenuItem(value: 'auto_only', child: Text('Modo A · auto_only')),
                          DropdownMenuItem(value: 'override', child: Text('Modo B · override')),
                          DropdownMenuItem(value: 'load_balance_only', child: Text('Modo C · Solo balanceo')),
                        ],
                        onChanged: (v) {
                          if (v != null) setState(() => _simModeOverride = v);
                        },
                      ),
                    ),
                    SizedBox(
                      width: 190,
                      child: DropdownButtonFormField<String>(
                        initialValue: _simStrategyOverride,
                        isDense: true,
                        decoration: const InputDecoration(labelText: 'Estrategia (override)', isDense: true),
                        items: const [
                          DropdownMenuItem(value: '', child: Text('Usar estrategia activa')),
                          DropdownMenuItem(value: 'balanced', child: Text('Equilibrado')),
                          DropdownMenuItem(value: 'quality_first', child: Text('Calidad primero')),
                          DropdownMenuItem(value: 'cost_speed', child: Text('Coste & Velocidad')),
                          DropdownMenuItem(value: 'vram_warm', child: Text('VRAM Caliente')),
                        ],
                        onChanged: (v) {
                          if (v != null) setState(() => _simStrategyOverride = v);
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 16,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilterChip(
                      label: const Text('Simular imagen'),
                      selected: _simHasImage,
                      onSelected: (v) => setState(() => _simHasImage = v),
                    ),
                    FilterChip(
                      label: const Text('Simular tools/agentes'),
                      selected: _simHasTools,
                      onSelected: (v) => setState(() => _simHasTools = v),
                    ),
                    FilterChip(
                      label: const Text('Forzar Mini-LLM'),
                      selected: _simUseLlm == true,
                      onSelected: (v) => setState(() => _simUseLlm = v ? true : null),
                    ),
                    FilterChip(
                      label: const Text('Registrar en analítica'),
                      selected: _simRecordStats,
                      onSelected: (v) => setState(() => _simRecordStats = v),
                    ),
                    ElevatedButton.icon(
                      onPressed: _simulating ? null : _runSimulation,
                      icon: _simulating
                          ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.rocket_launch_outlined, size: 16),
                      label: const Text('Evaluar Enrutamiento'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (_simResult != null) ...[
          const SizedBox(height: 18),
          _buildSimResultCard(_simResult!),
        ],
      ],
    );
  }

  Widget _buildSimResultCard(Map<String, dynamic> res) {
    final candidates = (res['candidates'] as List?) ?? [];
    final headers = (res['headers'] as Map?) ?? {};
    final banner = (res['notify_banner'] ?? '').toString();
    final confPct = (((res['confidence'] as num?)?.toDouble() ?? 0.0) * 100).round();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Icon(Icons.check_circle, color: AppTheme.success, size: 22),
                Text(
                  'Modelo elegido: ${res['selected_model']}',
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                ),
                _StatusBadge(label: res['decision'].toString().toUpperCase(), color: AppTheme.primary),
                _StatusBadge(label: '${res['category_label']} ($confPct%)', color: AppTheme.accent),
                _StatusBadge(label: 'Clasificador: ${res['classifier']}', color: AppTheme.secondary),
                _StatusBadge(label: 'Nodo: ${res['best_node_name']}', color: AppTheme.success),
                _StatusBadge(label: '${res['latency_ms']} ms', color: AppTheme.info),
              ],
            ),
            const SizedBox(height: 8),
            Text(res['reason']?.toString() ?? '', style: const TextStyle(fontSize: 12.5, color: AppTheme.textSecondary)),
            if (banner.isNotEmpty) ...[
              const SizedBox(height: 14),
              const Text('Vista previa de notificación SSE al cliente:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppTheme.background,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: AppTheme.surfaceBorder),
                ),
                child: Text(banner.trim(), style: const TextStyle(fontFamily: 'monospace', fontSize: 12, color: AppTheme.secondary)),
              ),
            ],
            if (candidates.isNotEmpty) ...[
              const SizedBox(height: 16),
              const Text('Ranking completo de candidatos:', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: DataTable(
                  headingRowHeight: 36,
                  dataRowMinHeight: 36,
                  columns: const [
                    DataColumn(label: Text('Modelo')),
                    DataColumn(label: Text('Elegible')),
                    DataColumn(label: Text('Score')),
                    DataColumn(label: Text('Capacidad')),
                    DataColumn(label: Text('Salud/Slots')),
                    DataColumn(label: Text('VRAM')),
                    DataColumn(label: Text('Nodo')),
                    DataColumn(label: Text('Motivo / Exclusión')),
                  ],
                  rows: candidates.map((c) {
                    final cm = (c as Map).cast<String, dynamic>();
                    final elig = cm['eligible'] == true;
                    return DataRow(cells: [
                      DataCell(Text(cm['model_name'].toString(), style: const TextStyle(fontWeight: FontWeight.bold))),
                      DataCell(Icon(elig ? Icons.check : Icons.block, size: 16, color: elig ? AppTheme.success : AppTheme.error)),
                      DataCell(Text(elig ? cm['score'].toString() : '-')),
                      DataCell(Text('${(((cm['capability_score'] as num?) ?? 0) * 100).round()}%')),
                      DataCell(Text('${cm['free_slots']}/${cm['max_slots']}')),
                      DataCell(Text(cm['is_vram_warm'] == true ? 'Caliente' : 'Fría')),
                      DataCell(Text(cm['best_node_name'].toString())),
                      DataCell(Text(elig ? 'Apto' : cm['rejection_reason'].toString(), style: const TextStyle(fontSize: 11.5))),
                    ]);
                  }).toList(),
                ),
              ),
            ],
            if (headers.isNotEmpty) ...[
              const SizedBox(height: 14),
              const Text('Cabeceras HTTP X-Sarrera-Router-*:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppTheme.background,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: AppTheme.surfaceBorder),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: headers.entries
                      .map((e) => Text('${e.key}: ${e.value}', style: const TextStyle(fontFamily: 'monospace', fontSize: 11, color: AppTheme.textSecondary)))
                      .toList(),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ============================================================================
  // TAB 3: ANALYTICS & ROUTING HISTORY
  // ============================================================================
  Widget _buildHistoryTab(Map<String, dynamic> snap) {
    final counters = ((snap['counters'] as Map?)?.cast<String, dynamic>()) ?? {};
    final history = (snap['history'] as List?) ?? [];
    final byCat = ((counters['by_category'] as Map?)?.cast<String, dynamic>()) ?? {};
    final byModel = ((counters['by_selected_model'] as Map?)?.cast<String, dynamic>()) ?? {};

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            _KpiTile(title: 'Total Evaluadas', value: '${counters['total_evaluated'] ?? 0}', color: AppTheme.primary),
            _KpiTile(title: 'Enrutadas IA', value: '${counters['routed'] ?? 0}', color: AppTheme.accent),
            _KpiTile(title: 'Solo Balanceo', value: '${counters['load_balanced'] ?? 0}', color: AppTheme.secondary),
            _KpiTile(title: 'Passthrough', value: '${counters['passthrough'] ?? 0}', color: AppTheme.textSecondary),
            _KpiTile(title: 'Hits Mini-LLM', value: '${counters['llm_classifier_hits'] ?? 0}', color: AppTheme.warning),
            _KpiTile(title: 'Latencia Media', value: '${counters['avg_latency_ms'] ?? 0} ms', color: AppTheme.success),
          ],
        ),
        const SizedBox(height: 18),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: _DistributionCard(title: 'Distribución por Categoría', counts: byCat, color: AppTheme.accent)),
            const SizedBox(width: 16),
            Expanded(child: _DistributionCard(title: 'Distribución por Modelo Seleccionado', counts: byModel, color: AppTheme.secondary)),
          ],
        ),
        const SizedBox(height: 18),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text('Historial de Decisiones Recientes', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => ref.read(routerStatusProvider.notifier).clearHistory(resetCounters: false),
                      icon: const Icon(Icons.cleaning_services_outlined, size: 15),
                      label: const Text('Limpiar historial'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: () => ref.read(routerStatusProvider.notifier).clearHistory(resetCounters: true),
                      icon: const Icon(Icons.restart_alt, size: 15, color: AppTheme.error),
                      label: const Text('Resetear KPIs'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (history.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 20),
                    child: Center(child: Text('Sin decisiones registradas aún. Envía peticiones a `sarrera-auto` o usa el Simulador.', style: TextStyle(color: AppTheme.textMuted))),
                  )
                else
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: DataTable(
                      headingRowHeight: 36,
                      dataRowMinHeight: 36,
                      columns: const [
                        DataColumn(label: Text('Usuario / Tier')),
                        DataColumn(label: Text('Modo')),
                        DataColumn(label: Text('Original -> Elegido')),
                        DataColumn(label: Text('Categoría')),
                        DataColumn(label: Text('Clasificador')),
                        DataColumn(label: Text('Nodo')),
                        DataColumn(label: Text('Latencia')),
                      ],
                      rows: history.map((item) {
                        final row = (item as Map).cast<String, dynamic>();
                        return DataRow(cells: [
                          DataCell(Text('${row['user']} (${row['tier']})')),
                          DataCell(Text(row['mode'].toString())),
                          DataCell(Text('${row['original_model']} -> ${row['selected_model']}', style: const TextStyle(fontWeight: FontWeight.bold))),
                          DataCell(Text(row['category_label'].toString())),
                          DataCell(Text('${row['classifier']} (${(((row['confidence'] as num?) ?? 0) * 100).round()}%)')),
                          DataCell(Text(row['best_node_name'].toString())),
                          DataCell(Text('${row['latency_ms']} ms')),
                        ]);
                      }).toList(),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _StatusBadge extends StatelessWidget {
  final String label;
  final Color color;

  const _StatusBadge({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(label, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: color)),
    );
  }
}

class _KpiTile extends StatelessWidget {
  final String title;
  final String value;
  final Color color;

  const _KpiTile({required this.title, required this.value, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 175,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTheme.surfaceBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: const TextStyle(fontSize: 11.5, color: AppTheme.textSecondary)),
          const SizedBox(height: 6),
          Text(value, style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: color)),
        ],
      ),
    );
  }
}

class _DistributionCard extends StatelessWidget {
  final String title;
  final Map<String, dynamic> counts;
  final Color color;

  const _DistributionCard({required this.title, required this.counts, required this.color});

  @override
  Widget build(BuildContext context) {
    final total = counts.values.fold<int>(0, (acc, v) => acc + ((v as num?)?.toInt() ?? 0));
    final entries = counts.entries.toList()
      ..sort((a, b) => ((b.value as num?)?.toInt() ?? 0).compareTo((a.value as num?)?.toInt() ?? 0));

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),
            if (entries.isEmpty)
              const Text('Sin datos aún.', style: TextStyle(fontSize: 12, color: AppTheme.textMuted))
            else
              ...entries.map((e) {
                final cnt = (e.value as num?)?.toInt() ?? 0;
                final ratio = total > 0 ? cnt / total : 0.0;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(e.key, style: const TextStyle(fontSize: 12)),
                          Text('$cnt (${(ratio * 100).round()}%)', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                        ],
                      ),
                      const SizedBox(height: 4),
                      LinearProgressIndicator(
                        value: ratio,
                        minHeight: 6,
                        backgroundColor: AppTheme.surfaceElevated,
                        valueColor: AlwaysStoppedAnimation<Color>(color),
                      ),
                    ],
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }
}
