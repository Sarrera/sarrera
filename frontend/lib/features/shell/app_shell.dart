import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/providers/app_providers.dart';
import '../../core/constants/api_constants.dart';
import '../../core/theme/app_theme.dart';
import '../auth/presentation/account_security_dialog.dart';
import '../auth/presentation/login_dialog.dart';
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
    '/guardrails',
    '/certificates',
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

    _syncActiveGroup(location);

    return SelectionArea(
      child: Scaffold(
        body: Row(
        children: [
          // Sidebar
          Container(
            width: 260,
            decoration: const BoxDecoration(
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
                                const Flexible(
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
                                    child: const Text(
                                      ApiConstants.appVersion,
                                      style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: AppTheme.accent),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const Text(
                              'AI Inference Gateway',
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
                const Divider(color: AppTheme.surfaceBorder, height: 1),
                const SizedBox(height: 16),
                // Navigation Links
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    children: [
                      _NavItem(
                        title: 'Overview',
                        icon: Icons.dashboard_outlined,
                        activeIcon: Icons.dashboard,
                        isSelected: location == '/admin' || location == '/admin/',
                        onTap: () => context.go('/admin'),
                      ),
                      _NavItem(
                        title: 'Tiers & Quotas',
                        icon: Icons.layers_outlined,
                        activeIcon: Icons.layers,
                        isSelected: location.startsWith('/tiers'),
                        onTap: () => context.go('/tiers'),
                      ),
                      _ExpandableNavGroup(
                        key: const ValueKey('nav_group_users'),
                        title: 'Users & Keys',
                        icon: Icons.people_outline,
                        activeIcon: Icons.people,
                        isActiveSection: location.startsWith('/users'),
                        isExpanded: _expandedGroups.contains('/users'),
                        onToggle: () => _toggleGroup('/users'),
                        children: [
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_users_users'),
                            title: 'Usuarios & Keys',
                            icon: Icons.people_alt_outlined,
                            isSelected: location.startsWith('/users') &&
                                (currentTab == null || currentTab == 'users'),
                            onTap: () => context.go('/users?tab=users'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_users_groups'),
                            title: 'Grupos & Empresas',
                            icon: Icons.corporate_fare,
                            isSelected: location.startsWith('/users') && currentTab == 'groups',
                            onTap: () => context.go('/users?tab=groups'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_users_billing'),
                            title: 'Billing & Rollup (Langfuse)',
                            icon: Icons.analytics_outlined,
                            isSelected: location.startsWith('/users') && currentTab == 'billing',
                            onTap: () => context.go('/users?tab=billing'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_users_ldap'),
                            title: 'AD / LDAP Directorios',
                            icon: Icons.dns_outlined,
                            isSelected: location.startsWith('/users') && currentTab == 'ldap',
                            onTap: () => context.go('/users?tab=ldap'),
                          ),
                        ],
                      ),
                      _NavItem(
                        title: 'Telemetry & Spend',
                        icon: Icons.insights_outlined,
                        activeIcon: Icons.insights,
                        isSelected: location.startsWith('/telemetry'),
                        onTap: () => context.go('/telemetry'),
                      ),
                      _ExpandableNavGroup(
                        key: const ValueKey('nav_group_nodes'),
                        title: 'Compute Nodes',
                        icon: Icons.memory_outlined,
                        activeIcon: Icons.memory,
                        isActiveSection: location.startsWith('/nodes'),
                        isExpanded: _expandedGroups.contains('/nodes'),
                        onToggle: () => _toggleGroup('/nodes'),
                        children: [
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_nodes_hosts'),
                            title: 'Hosts & Modelos',
                            icon: Icons.computer_rounded,
                            isSelected: location.startsWith('/nodes') &&
                                (currentTab == null || currentTab == 'hosts'),
                            onTap: () => context.go('/nodes?tab=hosts'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_nodes_routes'),
                            title: 'Rutas & Balanceo LiteLLM',
                            icon: Icons.alt_route_rounded,
                            isSelected: location.startsWith('/nodes') && currentTab == 'routes',
                            onTap: () => context.go('/nodes?tab=routes'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_nodes_access'),
                            title: 'Acceso a Nodos & Modelos',
                            icon: Icons.verified_user_outlined,
                            isSelected: location.startsWith('/nodes') && currentTab == 'access',
                            onTap: () => context.go('/nodes?tab=access'),
                          ),
                        ],
                      ),
                      _NavItem(
                        title: 'Capacity & Queues',
                        icon: Icons.speed_outlined,
                        activeIcon: Icons.speed,
                        isSelected: location.startsWith('/capacity'),
                        onTap: () => context.go('/capacity'),
                      ),
                      _ExpandableNavGroup(
                        key: const ValueKey('nav_group_router'),
                        title: 'Smart Model Router',
                        icon: Icons.auto_awesome_outlined,
                        activeIcon: Icons.auto_awesome,
                        isActiveSection: location.startsWith('/router'),
                        isExpanded: _expandedGroups.contains('/router'),
                        onToggle: () => _toggleGroup('/router'),
                        children: [
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_router_policy'),
                            title: 'Modo & Estrategia',
                            icon: Icons.tune,
                            isSelected: location.startsWith('/router') &&
                                (currentTab == null || currentTab == 'policy'),
                            onTap: () => context.go('/router?tab=policy'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_router_models'),
                            title: 'Modelos & Perfiles',
                            icon: Icons.model_training_outlined,
                            isSelected: location.startsWith('/router') && currentTab == 'models',
                            onTap: () => context.go('/router?tab=models'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_router_playground'),
                            title: 'Simulador en Vivo',
                            icon: Icons.science_outlined,
                            isSelected: location.startsWith('/router') && currentTab == 'playground',
                            onTap: () => context.go('/router?tab=playground'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_router_history'),
                            title: 'Analítica & Historial',
                            icon: Icons.analytics_outlined,
                            isSelected: location.startsWith('/router') && currentTab == 'history',
                            onTap: () => context.go('/router?tab=history'),
                          ),
                        ],
                      ),
                      _ExpandableNavGroup(
                        key: const ValueKey('nav_group_guardrails'),
                        title: 'Guardrails & DLP',
                        icon: Icons.policy_outlined,
                        activeIcon: Icons.policy,
                        isActiveSection: location.startsWith('/guardrails'),
                        isExpanded: _expandedGroups.contains('/guardrails'),
                        onToggle: () => _toggleGroup('/guardrails'),
                        children: [
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_guardrails_global'),
                            title: 'Política Global',
                            icon: Icons.public,
                            isSelected: location.startsWith('/guardrails') &&
                                (currentTab == null || currentTab == 'global'),
                            onTap: () => context.go('/guardrails?tab=global'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_guardrails_scoped'),
                            title: 'Grupos & Usuarios',
                            icon: Icons.groups_outlined,
                            isSelected: location.startsWith('/guardrails') && currentTab == 'scoped',
                            onTap: () => context.go('/guardrails?tab=scoped'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_guardrails_playground'),
                            title: 'Probador en Vivo',
                            icon: Icons.science_outlined,
                            isSelected: location.startsWith('/guardrails') && currentTab == 'playground',
                            onTap: () => context.go('/guardrails?tab=playground'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_guardrails_history'),
                            title: 'Incidentes',
                            icon: Icons.history_outlined,
                            isSelected: location.startsWith('/guardrails') && currentTab == 'history',
                            onTap: () => context.go('/guardrails?tab=history'),
                          ),
                        ],
                      ),
                      _ExpandableNavGroup(
                        key: const ValueKey('nav_group_certificates'),
                        title: 'Security & EU Compliance',
                        icon: Icons.verified_user_outlined,
                        activeIcon: Icons.verified_user,
                        isActiveSection: location.startsWith('/certificates'),
                        isExpanded: _expandedGroups.contains('/certificates'),
                        onToggle: () => _toggleGroup('/certificates'),
                        children: [
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_certificates_frameworks'),
                            title: 'Políticas & Marcos UE',
                            icon: Icons.tune,
                            isSelected: location.startsWith('/certificates') &&
                                (currentTab == null || currentTab == 'frameworks'),
                            onTap: () => context.go('/certificates?tab=frameworks'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_certificates_siem'),
                            title: 'SIEM SHA-256 & NIS2',
                            icon: Icons.fact_check_outlined,
                            isSelected: location.startsWith('/certificates') && currentTab == 'siem',
                            onTap: () => context.go('/certificates?tab=siem'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_certificates_sbom'),
                            title: 'SBOM (CRA) & Backup',
                            icon: Icons.inventory_2_outlined,
                            isSelected: location.startsWith('/certificates') && currentTab == 'sbom',
                            onTap: () => context.go('/certificates?tab=sbom'),
                          ),
                          _SubNavEntry(
                            key: const ValueKey('nav_sub_certificates_tls'),
                            title: 'Certificados TLS & PKI',
                            icon: Icons.lock_outline,
                            isSelected: location.startsWith('/certificates') && currentTab == 'tls',
                            onTap: () => context.go('/certificates?tab=tls'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 24),
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        child: Text(
                          'PLATFORM SERVICES',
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
                  decoration: const BoxDecoration(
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
                              auth.isAuthenticated ? 'Admin (${auth.userId ?? "admin"})' : 'Guest / Read-Only',
                              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                            ),
                            if (auth.isAuthenticated)
                              Text(
                                auth.mfaEnabled ? 'MFA Google Auth: Activo' : 'MFA: No activado',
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
                          tooltip: 'Seguridad y MFA (Google Authenticator)',
                          onPressed: () => AccountSecurityDialog.show(context),
                        ),
                      IconButton(
                        icon: Icon(
                          auth.isAuthenticated ? Icons.logout : Icons.login,
                          size: 18,
                          color: AppTheme.textSecondary,
                        ),
                        tooltip: auth.isAuthenticated ? 'Sign Out' : 'Sign In as Admin',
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
                        children: const [
                          Icon(Icons.lock, size: 12, color: AppTheme.success),
                          SizedBox(width: 6),
                          Text(
                            'HTTPS · Caddy Reverse Proxy Active',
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
                    icon: const Icon(Icons.home_outlined, size: 16, color: AppTheme.textSecondary),
                    label: const Text('Landing Page', style: TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
                  ),
                  const SizedBox(width: 8),
                  if (!auth.isAuthenticated)
                    Padding(
                      padding: const EdgeInsets.only(right: 16),
                      child: ElevatedButton.icon(
                        onPressed: () => context.go('/login'),
                        icon: const Icon(Icons.security, size: 16),
                        label: const Text('Admin Sign In'),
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
                          auth.mfaEnabled ? 'MFA Activo' : 'Activar MFA (2FA)',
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
                        label: const Text('Sign Out'),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        ),
                      ),
                    ),
                  ],
                  IconButton(
                    icon: const Icon(Icons.help_outline, size: 20),
                    tooltip: 'Open GitHub Pages Documentation',
                    onPressed: () => html.window.open(ApiConstants.docsUrl, '_blank'),
                  ),
                  const SizedBox(width: 8),
                ],
              ),
              body: widget.child,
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
                      decoration: const BoxDecoration(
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
                  style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                ),
              ),
              const Icon(Icons.north_east, size: 12, color: AppTheme.textMuted),
            ],
          ),
        ),
      ),
    );
  }
}
