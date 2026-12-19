import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/providers/preferences_provider.dart';
import '../../../core/theme/app_theme.dart';

class _TourStep {
  final String title;
  final String subtitle;
  final String body;
  final IconData icon;
  final String route;

  const _TourStep({
    required this.title,
    required this.subtitle,
    required this.body,
    required this.icon,
    required this.route,
  });
}

/// Interactive 7-step onboarding walkthrough inspired by Run:ai's Guided Tour.
class GuidedTourDialog extends ConsumerStatefulWidget {
  const GuidedTourDialog({super.key});

  static Future<void> show(BuildContext context) {
    return showDialog(
      context: context,
      barrierDismissible: true,
      builder: (_) => const GuidedTourDialog(),
    );
  }

  @override
  ConsumerState<GuidedTourDialog> createState() => _GuidedTourDialogState();
}

class _GuidedTourDialogState extends ConsumerState<GuidedTourDialog> {
  static const List<_TourStep> _steps = [
    _TourStep(
      title: '1. Overview y Eficiencia Real',
      subtitle: 'Veredicto por pool + VRAM ociosa',
      body:
          'Distingue entre capacidad asignada y uso real. El Dashboard ahora muestra el estado HEALTHY / DEGRADED / STUCK por Node Pool, modelos ociosos en VRAM y ranking de eficiencia por tier.',
      icon: Icons.dashboard_outlined,
      route: '/admin',
    ),
    _TourStep(
      title: '2. Node Pools y Calculadora de VRAM',
      subtitle: 'Agrupación lógica y dimensionado previo',
      body:
          'Agrupa nodos en Node Pools (GPU Premium, GPU Entry, CPU) con cuotas Deserved/Limit y calcula si un modelo (7B, 32B, 70B, MoE) cabe en VRAM pura antes de descargarlo.',
      icon: Icons.memory_outlined,
      route: '/nodes?tab=pools',
    ),
    _TourStep(
      title: '3. QoS, Fair-Share y Cola P95',
      subtitle: 'Over-Quota Borrowing y Reclaim',
      body:
          'Cuando un tier supera su cuota garantizada y otro prioritario espera, Sarrera prioriza al tier STARVED para recuperar slots y mide percentiles P50/P95/P99 de espera en cola.',
      icon: Icons.speed_outlined,
      route: '/capacity',
    ),
    _TourStep(
      title: '4. Políticas de 3 Capas y Guardrails',
      subtitle: 'Rules · Defaults · Imposed Assets',
      body:
          'Define restricciones duras (modelos prohibidos, techo de tokens), defaults modificables e impuestos automáticos (system prompt, conectores MCP, preset DLP) para IDEs, chat y agentes.',
      icon: Icons.policy_outlined,
      route: '/guardrails?tab=policies',
    ),
    _TourStep(
      title: '5. Informes CSV y Service Accounts',
      subtitle: 'Gobernanza M2M y auditoría exportable',
      body:
          'Genera informes CSV asíncronos (consumo de tokens, eficiencia, equidad de cuotas, SIEM) y crea cuentas de servicio con tokens rotables y scopes granulares sin MFA TOTP.',
      icon: Icons.badge_outlined,
      route: '/users?tab=service_accounts',
    ),
    _TourStep(
      title: '6. Notificaciones Multi-Canal y Banners',
      subtitle: 'SMTP verificado, Slack/Webhooks y avisos UI',
      body:
          'Configura SMTP con verificación no destructiva, webhooks/Slack para alertas en tiempo real (DLP, QoS, aprobaciones HITL) y banners globales visibles para todos los usuarios.',
      icon: Icons.notifications_active_outlined,
      route: '/settings?tab=notifications',
    ),
    _TourStep(
      title: '7. MCP Server y Skills SRE',
      subtitle: 'Operación read-only asistida por IA',
      body:
          'Conecta Claude Code, Cursor o Antigravity a sarrera-mcp-server (solo lectura por defecto) y usa las 4 skills SRE integradas para auditar salud, cuotas, VRAM ociosa y errores.',
      icon: Icons.hub_outlined,
      route: '/settings?tab=mcp',
    ),
  ];

  int _index = 0;

  @override
  Widget build(BuildContext context) {
    final step = _steps[_index];
    final isLast = _index == _steps.length - 1;

    return Dialog(
      backgroundColor: AppTheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: AppTheme.surfaceBorder),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      gradient: AppTheme.primaryGradient,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(step.icon, color: Colors.white, size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          step.title,
                          style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: AppTheme.textPrimary),
                        ),
                        Text(
                          step.subtitle,
                          style: TextStyle(fontSize: 12, color: AppTheme.accent),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.close, color: AppTheme.textMuted),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              LinearProgressIndicator(
                value: (_index + 1) / _steps.length,
                backgroundColor: AppTheme.surfaceBorder,
                color: AppTheme.primary,
                minHeight: 4,
              ),
              const SizedBox(height: 18),
              Text(
                step.body,
                style: TextStyle(fontSize: 14, height: 1.5, color: AppTheme.textSecondary),
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  TextButton(
                    onPressed: () {
                      ref.read(preferencesProvider.notifier).setGuidedTourCompleted(true);
                      Navigator.of(context).pop();
                    },
                    child: Text('No mostrar al iniciar', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                  ),
                  const Spacer(),
                  OutlinedButton(
                    onPressed: () {
                      final target = step.route;
                      Navigator.of(context).pop();
                      context.go(target);
                    },
                    child: const Text('Ir a esta sección'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  TextButton.icon(
                    onPressed: _index > 0 ? () => setState(() => _index--) : null,
                    icon: const Icon(Icons.arrow_back, size: 16),
                    label: const Text('Anterior'),
                  ),
                  Text(
                    '${_index + 1} / ${_steps.length}',
                    style: TextStyle(fontSize: 12, color: AppTheme.textMuted, fontWeight: FontWeight.w600),
                  ),
                  ElevatedButton.icon(
                    onPressed: () {
                      if (isLast) {
                        ref.read(preferencesProvider.notifier).setGuidedTourCompleted(true);
                        Navigator.of(context).pop();
                      } else {
                        setState(() => _index++);
                      }
                    },
                    icon: Icon(isLast ? Icons.check : Icons.arrow_forward, size: 16),
                    label: Text(isLast ? 'Finalizar' : 'Siguiente'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
