import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/providers/app_providers.dart';
import '../../core/providers/preferences_provider.dart';
import '../../core/constants/api_constants.dart';
import '../../core/theme/app_theme.dart';
import '../auth/presentation/account_security_dialog.dart';
import '../auth/presentation/login_dialog.dart';
import 'widgets/guided_tour_dialog.dart';
import 'widgets/system_banners_bar.dart';
// ignore: avoid_web_libraries_in_flutter
import 'dart:html' as html;

class AppShell extends ConsumerStatefulWidget {
  final Widget child;

  const AppShell({super.key, required this.child});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  static const _expandablePaths = {
    '/users',
    '/nodes',
    '/router',
    '/agents',
    '/guardrails',
    '/certificates',
    '/settings',
  };

  final Set<String> _expandedGroups = {};
  String? _lastLocation;

  void _syncActiveGroup(String location) {
    if (_lastLocation == location) return;
    _lastLocation = location;
    for (final path in _expandablePaths) {
      if (location.startsWith(path)) {
        _expandedGroups.add(path);
        break;
      }
    }
  }

  void _toggleGroup(String groupPath) {
    setState(() {
      if (_expandedGroups.contains(groupPath)) {
        _expandedGroups.remove(groupPath);
      } else {
        _expandedGroups.add(groupPath);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final routerState = GoRouterState.of(context);
    final location = routerState.matchedLocation;
    final currentTab = routerState.uri.queryParameters['tab'];
    final auth = ref.watch(authProvider);
    final i18n = ref.watch(i18nProvider);

    _syncActiveGroup(location);

    return SelectionArea(
      child: Scaffold(
        body: Row(
        children: [
          // Sidebar
          Container(
            width: 260,
            decoration: BoxDecoration(
              color: AppTheme.surface,
              border: Border(right: BorderSide(color: AppTheme.surfaceBorder)),
            ),
            child: Column(
              children: [
                // Brand Header
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Image.asset(
                          'assets/sarrera-icon.png',
                          width: 38,
                          height: 38,
                          errorBuilder: (_, __, ___) => Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              gradient: AppTheme.primaryGradient,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(Icons.hub, color: Colors.white, size: 22),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    'Sarrera',
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: -0.5,
                                      color: AppTheme.textPrimary,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                InkWell(
                                  onTap: () => html.window.open(ApiConstants.changelogUrl, '_blank'),
                                  borderRadius: BorderRadius.circular(4),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                    decoration: BoxDecoration(
                                      color: AppTheme.primary.withValues(alpha: 0.15),
                                      borderRadius: BorderRadius.circular(4),
                                      border: Border.all(color: AppTheme.primary.withValues(alpha: 0.3)),
                                    ),
                                    child: Text(
                                      ApiConstants.appVersion,
                                      style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: AppTheme.accent),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            Text(
                              i18n.t('brand.subtitle'),
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: AppTheme.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Divider(color: AppTheme.surfaceBorder, height: 1),
                const SizedBox(height: 16),
                // Navigation Links
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    children: [
                      _NavItem(
                        title: i18n.t('nav.overview'),
                        icon: Icons.dashboard_outlined,
                        activeIcon: Icons.dashboard,
                        isSelected: location == '/admin' || location == '/admin/',
                        onTap: () => context.go('/admin'),
                      ),
                      _NavItem(
                        title: i18n.t('nav.tiers'),
                        icon: Icons.layers_outlined,
                        activeIcon: Icons.layers,
                        isSelected: location.startsWith('/tiers'),
                        onTap: () => context.go('/tiers'),
                      ),
                      _ExpandableNavGroup(
                        key: const ValueKey('nav_group_users'),
                        title: i18n.t('nav.users'),
                        icon: Icons.people_outline,
                        activeIcon: Icons.people,
                        isActiveSection: location.startsWith('/users'),
                        isExpanded: _expandedGroups.contains('/users'),
                        onToggle: () => _toggleGroup('/users'),
                        children: [
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_users_users'),
                            title: i18n.t('nav.users.users'),
                            icon: Icons.people_alt_outlined,
                            isSelected: location.startsWith('/users') &&
                                (currentTab == null || currentTab == 'users'),
                            onTap: () => context.go('/users?tab=users'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_users_groups'),
                            title: i18n.t('nav.users.groups'),
                            icon: Icons.corporate_fare,
                            isSelected: location.startsWith('/users') && currentTab == 'groups',
                            onTap: () => context.go('/users?tab=groups'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_users_billing'),
                            title: i18n.t('nav.users.billing'),
                            icon: Icons.analytics_outlined,
                            isSelected: location.startsWith('/users') && currentTab == 'billing',
                            onTap: () => context.go('/users?tab=billing'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_users_ldap'),
                            title: i18n.t('nav.users.ldap'),
                            icon: Icons.dns_outlined,
                            isSelected: location.startsWith('/users') && currentTab == 'ldap',
                            onTap: () => context.go('/users?tab=ldap'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_users_service_accounts'),
                            title: i18n.t('nav.users.service_accounts'),
                            icon: Icons.badge_outlined,
                            isSelected: location.startsWith('/users') && currentTab == 'service_accounts',
                            onTap: () => context.go('/users?tab=service_accounts'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_users_reports'),
                            title: i18n.t('nav.users.reports'),
                            icon: Icons.file_download_outlined,
                            isSelected: location.startsWith('/users') && currentTab == 'reports',
                            onTap: () => context.go('/users?tab=reports'),
                          ),
                        ],
                      ),
                      _NavItem(
                        title: i18n.t('nav.telemetry'),
                        icon: Icons.insights_outlined,
                        activeIcon: Icons.insights,
                        isSelected: location.startsWith('/telemetry'),
                        onTap: () => context.go('/telemetry'),
                      ),
                      _ExpandableNavGroup(
                        key: const ValueKey('nav_group_nodes'),
                        title: i18n.t('nav.nodes'),
                        icon: Icons.memory_outlined,
                        activeIcon: Icons.memory,
                        isActiveSection: location.startsWith('/nodes'),
                        isExpanded: _expandedGroups.contains('/nodes'),
                        onToggle: () => _toggleGroup('/nodes'),
                        children: [
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_nodes_hosts'),
                            title: i18n.t('nav.nodes.hosts'),
                            icon: Icons.computer_rounded,
                            isSelected: location.startsWith('/nodes') &&
                                (currentTab == null || currentTab == 'hosts'),
                            onTap: () => context.go('/nodes?tab=hosts'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_nodes_routes'),
                            title: i18n.t('nav.nodes.routes'),
                            icon: Icons.alt_route_rounded,
                            isSelected: location.startsWith('/nodes') && currentTab == 'routes',
                            onTap: () => context.go('/nodes?tab=routes'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_nodes_access'),
                            title: i18n.t('nav.nodes.access'),
                            icon: Icons.verified_user_outlined,
                            isSelected: location.startsWith('/nodes') && currentTab == 'access',
                            onTap: () => context.go('/nodes?tab=access'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_nodes_pools'),
                            title: i18n.t('nav.nodes.pools'),
                            icon: Icons.workspaces_outlined,
                            isSelected: location.startsWith('/nodes') && currentTab == 'pools',
                            onTap: () => context.go('/nodes?tab=pools'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_nodes_sizing'),
                            title: i18n.t('nav.nodes.sizing'),
                            icon: Icons.calculate_outlined,
                            isSelected: location.startsWith('/nodes') && currentTab == 'sizing',
                            onTap: () => context.go('/nodes?tab=sizing'),
                          ),
                        ],
                      ),
                      _NavItem(
                        title: i18n.t('nav.capacity'),
                        icon: Icons.speed_outlined,
                        activeIcon: Icons.speed,
                        isSelected: location.startsWith('/capacity'),
                        onTap: () => context.go('/capacity'),
                      ),
                      _ExpandableNavGroup(
                        key: const ValueKey('nav_group_router'),
                        title: i18n.t('nav.router'),
                        icon: Icons.auto_awesome_outlined,
                        activeIcon: Icons.auto_awesome,
                        isActiveSection: location.startsWith('/router'),
                        isExpanded: _expandedGroups.contains('/router'),
                        onToggle: () => _toggleGroup('/router'),
                        children: [
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_router_policy'),
                            title: i18n.t('nav.router.policy'),
                            icon: Icons.tune,
                            isSelected: location.startsWith('/router') &&
                                (currentTab == null || currentTab == 'policy'),
                            onTap: () => context.go('/router?tab=policy'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_router_models'),
                            title: i18n.t('nav.router.models'),
                            icon: Icons.model_training_outlined,
                            isSelected: location.startsWith('/router') && currentTab == 'models',
                            onTap: () => context.go('/router?tab=models'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_router_playground'),
                            title: i18n.t('nav.router.playground'),
                            icon: Icons.science_outlined,
                            isSelected: location.startsWith('/router') && currentTab == 'playground',
                            onTap: () => context.go('/router?tab=playground'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_router_history'),
                            title: i18n.t('nav.router.history'),
                            icon: Icons.analytics_outlined,
                            isSelected: location.startsWith('/router') && currentTab == 'history',
                            onTap: () => context.go('/router?tab=history'),
                          ),
                        ],
                      ),
                      _ExpandableNavGroup(
                        key: const ValueKey('nav_group_agents'),
                        title: i18n.t('nav.agents'),
                        icon: Icons.psychology_alt_outlined,
                        activeIcon: Icons.psychology_alt,
                        isActiveSection: location.startsWith('/agents'),
                        isExpanded: _expandedGroups.contains('/agents'),
                        onToggle: () => _toggleGroup('/agents'),
                        children: [
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_agents_agents'),
                            title: i18n.t('nav.agents.agents'),
                            icon: Icons.smart_toy_outlined,
                            isSelected: location.startsWith('/agents') &&
                                (currentTab == null || currentTab == 'agents'),
                            onTap: () => context.go('/agents?tab=agents'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_agents_approvals'),
                            title: i18n.t('nav.agents.approvals'),
                            icon: Icons.approval_outlined,
                            isSelected: location.startsWith('/agents') && currentTab == 'approvals',
                            onTap: () => context.go('/agents?tab=approvals'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_agents_runs'),
                            title: i18n.t('nav.agents.runs'),
                            icon: Icons.play_circle_outline,
                            isSelected: location.startsWith('/agents') && currentTab == 'runs',
                            onTap: () => context.go('/agents?tab=runs'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_agents_schedules'),
                            title: i18n.t('nav.agents.schedules'),
                            icon: Icons.schedule_outlined,
                            isSelected: location.startsWith('/agents') && currentTab == 'schedules',
                            onTap: () => context.go('/agents?tab=schedules'),
                          ),
                        ],
                      ),
                      _ExpandableNavGroup(
                        key: const ValueKey('nav_group_workloads'),
                        title: i18n.t('nav.workloads'),
                        icon: Icons.workspaces_outlined,
                        activeIcon: Icons.workspaces,
                        isActiveSection: location.startsWith('/workloads'),
                        isExpanded: _expandedGroups.contains('/workloads'),
                        onToggle: () => _toggleGroup('/workloads'),
                        children: [
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_workloads_list'),
                            title: i18n.t('nav.workloads.list'),
                            icon: Icons.laptop_chromebook_outlined,
                            isSelected: location.startsWith('/workloads') &&
                                (currentTab == null || currentTab == 'workloads'),
                            onTap: () => context.go('/workloads?tab=workloads'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_workloads_projects'),
                            title: i18n.t('nav.workloads.projects'),
                            icon: Icons.account_tree_outlined,
                            isSelected: location.startsWith('/workloads') && currentTab == 'projects',
                            onTap: () => context.go('/workloads?tab=projects'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_workloads_assets'),
                            title: i18n.t('nav.workloads.assets'),
                            icon: Icons.layers_outlined,
                            isSelected: location.startsWith('/workloads') && currentTab == 'assets',
                            onTap: () => context.go('/workloads?tab=assets'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_workloads_gpus'),
                            title: i18n.t('nav.workloads.gpus'),
                            icon: Icons.developer_board_outlined,
                            isSelected: location.startsWith('/workloads') && currentTab == 'gpus',
                            onTap: () => context.go('/workloads?tab=gpus'),
                          ),
                        ],
                      ),
                      _ExpandableNavGroup(
                        key: const ValueKey('nav_group_guardrails'),
                        title: i18n.t('nav.guardrails'),
                        icon: Icons.policy_outlined,
                        activeIcon: Icons.policy,
                        isActiveSection: location.startsWith('/guardrails'),
                        isExpanded: _expandedGroups.contains('/guardrails'),
                        onToggle: () => _toggleGroup('/guardrails'),
                        children: [
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_guardrails_global'),
                            title: i18n.t('nav.guardrails.global'),
                            icon: Icons.public,
                            isSelected: location.startsWith('/guardrails') &&
                                (currentTab == null || currentTab == 'global'),
                            onTap: () => context.go('/guardrails?tab=global'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_guardrails_scoped'),
                            title: i18n.t('nav.guardrails.scoped'),
                            icon: Icons.groups_outlined,
                            isSelected: location.startsWith('/guardrails') && currentTab == 'scoped',
                            onTap: () => context.go('/guardrails?tab=scoped'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_guardrails_playground'),
                            title: i18n.t('nav.guardrails.playground'),
                            icon: Icons.science_outlined,
                            isSelected: location.startsWith('/guardrails') && currentTab == 'playground',
                            onTap: () => context.go('/guardrails?tab=playground'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_guardrails_history'),
                            title: i18n.t('nav.guardrails.history'),
                            icon: Icons.history_outlined,
                            isSelected: location.startsWith('/guardrails') && currentTab == 'history',
                            onTap: () => context.go('/guardrails?tab=history'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_guardrails_policies'),
                            title: i18n.t('nav.guardrails.policies'),
                            icon: Icons.rule_folder_outlined,
                            isSelected: location.startsWith('/guardrails') && currentTab == 'policies',
                            onTap: () => context.go('/guardrails?tab=policies'),
                          ),
                        ],
                      ),
                      _ExpandableNavGroup(
                        key: const ValueKey('nav_group_certificates'),
                        title: i18n.t('nav.compliance'),
                        icon: Icons.verified_user_outlined,
                        activeIcon: Icons.verified_user,
                        isActiveSection: location.startsWith('/certificates'),
                        isExpanded: _expandedGroups.contains('/certificates'),
                        onToggle: () => _toggleGroup('/certificates'),
                        children: [
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_certificates_frameworks'),
                            title: i18n.t('nav.compliance.frameworks'),
                            icon: Icons.tune,
                            isSelected: location.startsWith('/certificates') &&
                                (currentTab == null || currentTab == 'frameworks'),
                            onTap: () => context.go('/certificates?tab=frameworks'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_certificates_siem'),
                            title: i18n.t('nav.compliance.siem'),
                            icon: Icons.fact_check_outlined,
                            isSelected: location.startsWith('/certificates') && currentTab == 'siem',
                            onTap: () => context.go('/certificates?tab=siem'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_certificates_sbom'),
                            title: i18n.t('nav.compliance.sbom'),
                            icon: Icons.inventory_2_outlined,
                            isSelected: location.startsWith('/certificates') && currentTab == 'sbom',
                            onTap: () => context.go('/certificates?tab=sbom'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_certificates_tls'),
                            title: i18n.t('nav.compliance.tls'),
                            icon: Icons.lock_outline,
                            isSelected: location.startsWith('/certificates') && currentTab == 'tls',
                            onTap: () => context.go('/certificates?tab=tls'),
                          ),
                        ],
                      ),
                      _ExpandableNavGroup(
                        key: const ValueKey('nav_group_settings'),
                        title: i18n.t('nav.settings'),
                        icon: Icons.settings_outlined,
                        activeIcon: Icons.settings,
                        isActiveSection: location.startsWith('/settings'),
                        isExpanded: _expandedGroups.contains('/settings'),
                        onToggle: () => _toggleGroup('/settings'),
                        children: [
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_settings_appearance'),
                            title: i18n.t('nav.settings.appearance'),
                            icon: Icons.palette_outlined,
                            isSelected: location.startsWith('/settings') &&
                                (currentTab == null || currentTab == 'appearance'),
                            onTap: () => context.go('/settings?tab=appearance'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_settings_notifications'),
                            title: i18n.t('nav.settings.notifications'),
                            icon: Icons.notifications_active_outlined,
                            isSelected: location.startsWith('/settings') && currentTab == 'notifications',
                            onTap: () => context.go('/settings?tab=notifications'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_settings_mcp'),
                            title: i18n.t('nav.settings.mcp'),
                            icon: Icons.hub_outlined,
                            isSelected: location.startsWith('/settings') && currentTab == 'mcp',
                            onTap: () => context.go('/settings?tab=mcp'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 24),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        child: Text(
                          i18n.t('nav.platform_services'),
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            color: AppTheme.textMuted,
                            letterSpacing: 0.05,
                          ),
                        ),
                      ),
                      _ExternalLinkItem(
                        title: 'Open WebUI (Chat)',
                        icon: Icons.chat_outlined,
                        url: ApiConstants.getChatUrl(),
                      ),
                      _ExternalLinkItem(
                        title: 'Langfuse Audit Suite',
                        icon: Icons.analytics_outlined,
                        url: ApiConstants.getAuditUrl(),
                      ),
                      _ExternalLinkItem(
                        title: 'Ollama Model Engine',
                        icon: Icons.memory_outlined,
                        url: ApiConstants.getOllamaUrl(),
                      ),
                      _ExternalLinkItem(
                        title: 'LiteLLM Gateway Proxy',
                        icon: Icons.tune_outlined,
                        url: ApiConstants.getGatewayUrl(),
                      ),
                      _ExternalLinkItem(
                        title: 'MinIO Storage Console',
                        icon: Icons.cloud_queue_outlined,
                        url: ApiConstants.getStorageUrl(),
                      ),
                      _ExternalLinkItem(
                        title: 'Prometheus Metrics',
                        icon: Icons.show_chart,
                        url: ApiConstants.getPrometheusUrl(),
                      ),
                      _ExternalLinkItem(
                        title: 'Prometheus Targets',
                        icon: Icons.track_changes_outlined,
                        url: ApiConstants.getPrometheusTargetsUrl(),
                      ),
                      _ExternalLinkItem(
                        title: 'Node Discovery',
                        icon: Icons.radar_outlined,
                        url: ApiConstants.getDiscoveryUrl(),
                      ),
                      _ExternalLinkItem(
                        title: 'Agent Substrate',
                        icon: Icons.psychology_alt_outlined,
                        url: ApiConstants.getAgentsUrl(),
                      ),
                      _ExternalLinkItem(
                        title: 'Documentation',
                        icon: Icons.menu_book_outlined,
                        url: ApiConstants.docsUrl,
                      ),
                    ],
                  ),
                ),
                // Footer / Admin Status
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: AppTheme.background,
                    border: Border(top: BorderSide(color: AppTheme.surfaceBorder)),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: auth.isAuthenticated ? AppTheme.success : AppTheme.warning,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 10),
                       Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              auth.isAuthenticated ? 'Admin (${auth.userId ?? "admin"})' : i18n.t('footer.guest'),
                              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                            ),
                            if (auth.isAuthenticated)
                              Text(
                                auth.mfaEnabled ? i18n.t('footer.mfa_on') : i18n.t('footer.mfa_off'),
                                style: TextStyle(
                                  fontSize: 10,
                                  color: auth.mfaEnabled ? AppTheme.success : AppTheme.textMuted,
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (auth.isAuthenticated)
                        IconButton(
                          icon: Icon(
                            auth.mfaEnabled ? Icons.verified_user : Icons.shield_outlined,
                            size: 18,
                            color: auth.mfaEnabled ? AppTheme.success : AppTheme.secondary,
                          ),
                          tooltip: i18n.t('footer.security_tooltip'),
                          onPressed: () => AccountSecurityDialog.show(context),
                        ),
                      IconButton(
                        icon: Icon(
                          auth.isAuthenticated ? Icons.logout : Icons.login,
                          size: 18,
                          color: AppTheme.textSecondary,
                        ),
                        tooltip: auth.isAuthenticated ? i18n.t('topbar.sign_out') : i18n.t('footer.sign_in_tooltip'),
                        onPressed: () {
                          if (auth.isAuthenticated) {
                            ref.read(authProvider.notifier).logout();
                          } else {
                            LoginDialog.show(context);
                          }
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          // Main Content View
          Expanded(
            child: Scaffold(
              backgroundColor: AppTheme.background,
              appBar: AppBar(
                backgroundColor: AppTheme.surface,
                elevation: 0,
                scrolledUnderElevation: 0,
                automaticallyImplyLeading: false,
                title: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: AppTheme.success.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: AppTheme.success.withValues(alpha: 0.4)),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.lock, size: 12, color: AppTheme.success),
                          const SizedBox(width: 6),
                          Text(
                            i18n.t('topbar.https_badge'),
                            style: TextStyle(
                              fontSize: 11,
                              color: AppTheme.success,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                actions: [
                  TextButton.icon(
                    onPressed: () => context.go('/'),
                    icon: Icon(Icons.home_outlined, size: 16, color: AppTheme.textSecondary),
                    label: Text(i18n.t('topbar.landing'), style: TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
                  ),
                  const SizedBox(width: 8),
                  if (!auth.isAuthenticated)
                    Padding(
                      padding: const EdgeInsets.only(right: 16),
                      child: ElevatedButton.icon(
                        onPressed: () => context.go('/login'),
                        icon: const Icon(Icons.security, size: 16),
                        label: Text(i18n.t('topbar.admin_sign_in')),
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        ),
                      ),
                    )
                  else ...[
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: OutlinedButton.icon(
                        onPressed: () => AccountSecurityDialog.show(context),
                        icon: Icon(
                          auth.mfaEnabled ? Icons.verified_user : Icons.shield_outlined,
                          size: 16,
                          color: auth.mfaEnabled ? AppTheme.success : AppTheme.secondary,
                        ),
                        label: Text(
                          auth.mfaEnabled ? i18n.t('topbar.mfa_active') : i18n.t('topbar.mfa_enable'),
                          style: const TextStyle(fontSize: 12),
                        ),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(right: 16),
                      child: OutlinedButton.icon(
                        onPressed: () {
                          ref.read(authProvider.notifier).logout();
                          context.go('/');
                        },
                        icon: const Icon(Icons.logout, size: 16),
                        label: Text(i18n.t('topbar.sign_out')),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        ),
                      ),
                    ),
                  ],
                  IconButton(
                    key: const ValueKey('topbar_settings_gear'),
                    icon: Icon(
                      location.startsWith('/settings') ? Icons.settings : Icons.settings_outlined,
                      size: 20,
                      color: location.startsWith('/settings') ? AppTheme.primary : AppTheme.textSecondary,
                    ),
                    tooltip: i18n.t('topbar.settings_tooltip'),
                    onPressed: () => context.go('/settings'),
                  ),
                  IconButton(
                    key: const ValueKey('topbar_guided_tour_btn'),
                    icon: const Icon(Icons.explore_outlined, size: 20),
                    tooltip: i18n.t('nav.guided_tour'),
                    onPressed: () => GuidedTourDialog.show(context),
                  ),
                  IconButton(
                    icon: const Icon(Icons.help_outline, size: 20),
                    tooltip: i18n.t('topbar.docs_tooltip'),
                    onPressed: () => html.window.open(ApiConstants.docsUrl, '_blank'),
                  ),
                  const SizedBox(width: 8),
                ],
              ),
              body: Column(
                children: [
                  const SystemBannersBar(),
                  Expanded(child: widget.child),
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

class _NavItem extends StatelessWidget {
  final String title;
  final IconData icon;
  final IconData activeIcon;
  final bool isSelected;
  final VoidCallback onTap;

  const _NavItem({
    super.key,
    required this.title,
    required this.icon,
    required this.activeIcon,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: isSelected ? AppTheme.primary.withValues(alpha: 0.15) : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: isSelected ? AppTheme.primary.withValues(alpha: 0.4) : Colors.transparent,
            ),
          ),
          child: Row(
            children: [
              Icon(
                isSelected ? activeIcon : icon,
                size: 20,
                color: isSelected ? AppTheme.primaryLight : AppTheme.textSecondary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  title,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                    color: isSelected ? AppTheme.textPrimary : AppTheme.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SubNavEntry {
  final Key? key;
  final String title;
  final IconData icon;
  final bool isSelected;
  final VoidCallback onTap;

  const _SubNavEntry({
    this.key,
    required this.title,
    required this.icon,
    required this.isSelected,
    required this.onTap,
  });
}

class _ExpandableNavGroup extends StatelessWidget {
  final String title;
  final IconData icon;
  final IconData activeIcon;
  final bool isActiveSection;
  final bool isExpanded;
  final VoidCallback onToggle;
  final List<_SubNavEntry> children;

  const _ExpandableNavGroup({
    super.key,
    required this.title,
    required this.icon,
    required this.activeIcon,
    required this.isActiveSection,
    required this.isExpanded,
    required this.onToggle,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    final highlightParent = isActiveSection && !isExpanded;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: onToggle,
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: highlightParent
                    ? AppTheme.primary.withValues(alpha: 0.15)
                    : isActiveSection
                        ? AppTheme.primary.withValues(alpha: 0.07)
                        : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: highlightParent
                      ? AppTheme.primary.withValues(alpha: 0.4)
                      : isActiveSection
                          ? AppTheme.primary.withValues(alpha: 0.2)
                          : Colors.transparent,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    isActiveSection ? activeIcon : icon,
                    size: 20,
                    color: isActiveSection ? AppTheme.primaryLight : AppTheme.textSecondary,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      title,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: isActiveSection ? FontWeight.bold : FontWeight.w500,
                        color: isActiveSection ? AppTheme.textPrimary : AppTheme.textSecondary,
                      ),
                    ),
                  ),
                  Tooltip(
                    message: isExpanded ? 'Recoger opciones' : 'Desplegar opciones',
                    child: AnimatedRotation(
                      turns: isExpanded ? 0.25 : 0.0,
                      duration: const Duration(milliseconds: 160),
                      curve: Curves.easeOut,
                      child: Icon(
                        Icons.arrow_right,
                        size: 20,
                        color: isActiveSection ? AppTheme.primaryLight : AppTheme.textMuted,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          ClipRect(
            child: AnimatedSize(
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOut,
              alignment: Alignment.topCenter,
              child: isExpanded
                  ? Container(
                      margin: const EdgeInsets.only(left: 20, top: 4, bottom: 4),
                      padding: const EdgeInsets.only(left: 8),
                      decoration: BoxDecoration(
                        border: Border(
                          left: BorderSide(color: AppTheme.surfaceBorder, width: 1.5),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: children
                            .map((entry) => _SubNavItem(key: entry.key, entry: entry))
                            .toList(),
                      ),
                    )
                  : const SizedBox(width: double.infinity, height: 0),
            ),
          ),
        ],
      ),
    );
  }
}

class _SubNavItem extends StatelessWidget {
  final _SubNavEntry entry;

  const _SubNavItem({super.key, required this.entry});

  @override
  Widget build(BuildContext context) {
    final isSelected = entry.isSelected;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: InkWell(
        onTap: entry.onTap,
        borderRadius: BorderRadius.circular(7),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: isSelected ? AppTheme.primary.withValues(alpha: 0.16) : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: isSelected ? AppTheme.primary.withValues(alpha: 0.4) : Colors.transparent,
            ),
          ),
          child: Row(
            children: [
              Icon(
                entry.icon,
                size: 15,
                color: isSelected ? AppTheme.primaryLight : AppTheme.textMuted,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  entry.title,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                    color: isSelected ? AppTheme.textPrimary : AppTheme.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ExternalLinkItem extends StatelessWidget {
  final String title;
  final IconData icon;
  final String url;

  const _ExternalLinkItem({
    required this.title,
    required this.icon,
    required this.url,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: InkWell(
        onTap: () => html.window.open(url, '_blank'),
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Icon(icon, size: 18, color: AppTheme.textMuted),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                ),
              ),
              Icon(Icons.north_east, size: 12, color: AppTheme.textMuted),
            ],
          ),
        ),
      ),
    );
  }
}
