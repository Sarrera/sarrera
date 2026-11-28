import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fl_chart/fl_chart.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/constants/api_constants.dart';
import '../../../core/theme/app_theme.dart';
import '../../users/domain/user_model.dart';
// ignore: avoid_web_libraries_in_flutter
import 'dart:html' as html;

class TelemetryView extends ConsumerWidget {
  const TelemetryView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tiersAsync = ref.watch(tiersProvider);
    final usersAsync = ref.watch(usersProvider);
    final consumptionAsync = ref.watch(consumptionProvider);
    final summary = ref.watch(telemetrySummaryProvider);

    final Map<String, dynamic> liveUsers =
        (consumptionAsync.value?['users'] as Map?)?.cast<String, dynamic>() ?? const {};

    return SingleChildScrollView(
      padding: const EdgeInsets.all(32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Telemetry & Token Consumption Observability',
                    style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: AppTheme.textPrimary,
                        ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Real-time token metering, group & user token quotas, and trace performance aggregated from Langfuse & LiteLLM.',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ],
              ),
              Row(
                children: [
                  OutlinedButton.icon(
                    onPressed: () {
                      ref.read(consumptionProvider.notifier).refresh();
                      ref.read(usersProvider.notifier).refresh();
                    },
                    icon: const Icon(Icons.refresh, size: 16),
                    label: const Text('Sync Langfuse'),
                  ),
                  const SizedBox(width: 12),
                  ElevatedButton.icon(
                    onPressed: () {
                      html.window.open(ApiConstants.getAuditUrl(), '_blank');
                    },
                    icon: const Icon(Icons.open_in_new, size: 16),
                    label: const Text('Open Langfuse Audit Suite'),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 28),
          LayoutBuilder(
            builder: (context, constraints) {
              final isWide = constraints.maxWidth > 900;
              final cardWidth = isWide ? (constraints.maxWidth - 48) / 4 : (constraints.maxWidth - 16) / 2;
              return Wrap(
                spacing: 16,
                runSpacing: 16,
                children: [
                  _KpiCard(
                    title: 'TOTAL TOKENS CONSUMED',
                    value: UserModel.formatTokens(summary.totalUsedTokens),
                    subtitle: 'Cap: ${UserModel.formatTokens(summary.totalAllocatedTokens)}',
                    icon: Icons.token_outlined,
                    color: AppTheme.primary,
                    width: cardWidth,
                  ),
                  _KpiCard(
                    title: 'TOKEN QUOTA UTILIZATION',
                    value: '${summary.quotaUtilizationPercentage.toStringAsFixed(1)}%',
                    subtitle: 'Pooled token capacity',
                    icon: Icons.pie_chart_outline,
                    color: summary.quotaUtilizationPercentage > 85 ? AppTheme.error : AppTheme.secondary,
                    width: cardWidth,
                  ),
                  _KpiCard(
                    title: 'ONBOARDED USERS',
                    value: '${summary.totalUsers}',
                    subtitle: 'Active user accounts',
                    icon: Icons.people_alt_outlined,
                    color: AppTheme.success,
                    width: cardWidth,
                  ),
                  _KpiCard(
                    title: 'VIRTUAL API KEYS',
                    value: '${summary.totalKeys}',
                    subtitle: 'Bound to token quotas',
                    icon: Icons.key_outlined,
                    color: AppTheme.warning,
                    width: cardWidth,
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: 28),
          LayoutBuilder(
            builder: (context, constraints) {
              final isWide = constraints.maxWidth > 850;
              if (isWide) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 3, child: _TierTokensChartCard(tiersAsync: tiersAsync)),
                    const SizedBox(width: 24),
                    Expanded(flex: 2, child: _HardwareLatencyCard()),
                  ],
                );
              }
              return Column(
                children: [
                  _TierTokensChartCard(tiersAsync: tiersAsync),
                  const SizedBox(height: 24),
                  _HardwareLatencyCard(),
                ],
              );
            },
          ),
          const SizedBox(height: 28),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Developer Token Consumption Leaderboard (Langfuse)',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                      ),
                      TextButton.icon(
                        onPressed: () {
                          ref.read(usersProvider.notifier).refresh();
                          ref.read(consumptionProvider.notifier).refresh();
                        },
                        icon: const Icon(Icons.refresh, size: 16),
                        label: const Text('Update'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  usersAsync.when(
                    loading: () => const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator())),
                    error: (err, _) => Text('Error loading leaderboard: $err'),
                    data: (users) {
                      if (users.isEmpty) {
                        return const Center(child: Text('No users recorded.'));
                      }
                      return ListView.separated(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: users.length,
                        separatorBuilder: (_, __) => const Divider(color: AppTheme.surfaceBorder, height: 16),
                        itemBuilder: (context, index) {
                          final u = users[index];
                          final lfEntry = liveUsers[u.userId] as Map?;
                          final usedTok = (lfEntry?['total_tokens'] as num?)?.toInt() ?? u.usedTokens;
                          final quotaTok = u.tokenQuota;
                          final progress = (usedTok / (quotaTok > 0 ? quotaTok : 1)).clamp(0.0, 1.0);
                          return Row(
                            children: [
                              CircleAvatar(
                                radius: 16,
                                backgroundColor: AppTheme.surfaceElevated,
                                child: Text('${index + 1}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                flex: 3,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(u.userAlias ?? u.userId, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                                    Text('${u.company} · ${u.assignedGroupId ?? u.primaryTier}',
                                        style: const TextStyle(color: AppTheme.textMuted, fontSize: 11)),
                                  ],
                                ),
                              ),
                              Expanded(
                                flex: 4,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                      children: [
                                        Text(UserModel.formatTokens(usedTok),
                                            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                                        Text('Cap: ${UserModel.formatTokens(quotaTok)}',
                                            style: const TextStyle(fontSize: 10, color: AppTheme.textMuted)),
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    LinearProgressIndicator(
                                      value: progress,
                                      backgroundColor: AppTheme.surfaceElevated,
                                      valueColor: AlwaysStoppedAnimation<Color>(
                                        progress > 0.9 ? AppTheme.error : AppTheme.primary,
                                      ),
                                      minHeight: 4,
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          );
                        },
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _KpiCard extends StatelessWidget {
  final String title;
  final String value;
  final String subtitle;
  final IconData icon;
  final Color color;
  final double width;

  const _KpiCard({
    required this.title,
    required this.value,
    required this.subtitle,
    required this.icon,
    required this.color,
    required this.width,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(title, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.textMuted, letterSpacing: 0.05)),
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(icon, color: color, size: 18),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(value, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              Text(subtitle, style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
            ],
          ),
        ),
      ),
    );
  }
}

class _TierTokensChartCard extends StatelessWidget {
  final AsyncValue<List<dynamic>> tiersAsync;

  const _TierTokensChartCard({required this.tiersAsync});

  @override
  Widget build(BuildContext context) {
    double basicQuotaM = 1.5;
    double standardQuotaM = 5.0;
    double premiumQuotaM = 10.0;
    double basicUsedM = 0;
    double standardUsedM = 0;
    double premiumUsedM = 0;

    tiersAsync.whenData((tiers) {
      for (final dynamic t in tiers) {
        final String id = (t.teamId ?? '').toString();
        final double qM = ((t.tokenQuota as num?)?.toDouble() ?? 0.0) / 1000000.0;
        final double uM = ((t.usedTokens as num?)?.toDouble() ?? 0.0) / 1000000.0;
        if (id == 'tier-basic') {
          if (qM > 0) basicQuotaM = qM;
          basicUsedM = uM;
        } else if (id == 'tier-standard') {
          if (qM > 0) standardQuotaM = qM;
          standardUsedM = uM;
        } else if (id == 'tier-premium') {
          if (qM > 0) premiumQuotaM = qM;
          premiumUsedM = uM;
        }
      }
    });

    final maxCap = [basicQuotaM, standardQuotaM, premiumQuotaM, 10.0].reduce((a, b) => a > b ? a : b) * 1.2;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Token Quota Allocation & Consumption by Tier',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 4),
            const Text('Monthly token quota caps vs consumed tokens across tiers (Millions of tokens)',
                style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
            const SizedBox(height: 24),
            SizedBox(
              height: 200,
              child: BarChart(
                BarChartData(
                  alignment: BarChartAlignment.spaceAround,
                  maxY: maxCap,
                  barTouchData: BarTouchData(enabled: true),
                  titlesData: FlTitlesData(
                    show: true,
                    bottomTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        getTitlesWidget: (val, meta) {
                          switch (val.toInt()) {
                            case 0:
                              return Text('Basic (${basicUsedM.toStringAsFixed(1)}M tok)', style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary));
                            case 1:
                              return Text('Standard (${standardUsedM.toStringAsFixed(1)}M tok)', style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary));
                            case 2:
                              return Text('Premium (${premiumUsedM.toStringAsFixed(1)}M tok)', style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary));
                            default:
                              return const SizedBox();
                          }
                        },
                      ),
                    ),
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 42,
                        getTitlesWidget: (val, _) => Text('${val.toInt()}M', style: const TextStyle(fontSize: 10, color: AppTheme.textMuted)),
                      ),
                    ),
                    topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                    rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                  ),
                  gridData: const FlGridData(show: false),
                  borderData: FlBorderData(show: false),
                  barGroups: [
                    BarChartGroupData(x: 0, barRods: [
                      BarChartRodData(toY: basicQuotaM, color: AppTheme.secondary, width: 22, borderRadius: BorderRadius.circular(4)),
                      BarChartRodData(toY: basicUsedM, color: AppTheme.success, width: 10, borderRadius: BorderRadius.circular(4)),
                    ]),
                    BarChartGroupData(x: 1, barRods: [
                      BarChartRodData(toY: standardQuotaM, color: AppTheme.primary, width: 22, borderRadius: BorderRadius.circular(4)),
                      BarChartRodData(toY: standardUsedM, color: AppTheme.success, width: 10, borderRadius: BorderRadius.circular(4)),
                    ]),
                    BarChartGroupData(x: 2, barRods: [
                      BarChartRodData(toY: premiumQuotaM, color: AppTheme.accent, width: 22, borderRadius: BorderRadius.circular(4)),
                      BarChartRodData(toY: premiumUsedM, color: AppTheme.success, width: 10, borderRadius: BorderRadius.circular(4)),
                    ]),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HardwareLatencyCard extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Hardware & Latency Metrics',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 4),
            const Text('Average inference performance across nodes',
                style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
            const SizedBox(height: 20),
            const _MetricRow(label: 'Avg Time-To-First-Token (TTFT)', value: '~180 ms', color: AppTheme.success),
            const Divider(color: AppTheme.surfaceBorder, height: 20),
            const _MetricRow(label: 'Autocomplete Completion Latency', value: '~420 ms', color: AppTheme.primary),
            const Divider(color: AppTheme.surfaceBorder, height: 20),
            const _MetricRow(label: 'Routing Policy Latency Overhead', value: '< 10 ms', color: AppTheme.secondary),
            const Divider(color: AppTheme.surfaceBorder, height: 20),
            const _MetricRow(label: 'Least-Busy Queue Balancing', value: 'Active (least-busy)', color: AppTheme.accent),
          ],
        ),
      ),
    );
  }
}

class _MetricRow extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const _MetricRow({required this.label, required this.value, required this.color});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
        Text(value, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: color)),
      ],
    );
  }
}
