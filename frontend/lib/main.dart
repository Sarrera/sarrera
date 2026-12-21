import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'core/providers/app_providers.dart';
import 'core/providers/preferences_provider.dart';
import 'core/theme/app_theme.dart';
import 'features/landing/presentation/landing_view.dart';
import 'features/auth/presentation/login_screen.dart';
import 'features/developer/presentation/developer_portal_view.dart';
import 'features/shell/app_shell.dart';
import 'features/dashboard/presentation/dashboard_view.dart';
import 'features/tiers/presentation/tiers_view.dart';
import 'features/users/presentation/users_view.dart';
import 'features/telemetry/presentation/telemetry_view.dart';
import 'features/nodes/presentation/nodes_view.dart';
import 'features/certificates/presentation/certificates_view.dart';
import 'features/capacity/presentation/capacity_view.dart';
import 'features/router/presentation/smart_router_view.dart';
import 'features/guardrails/presentation/guardrails_view.dart';
import 'features/agents/presentation/agents_view.dart';
import 'features/workloads/presentation/workloads_view.dart';
import 'features/settings/presentation/settings_view.dart';

/// Routes that require an administrator session.
const _adminRoutes = {
  '/admin',
  '/tiers',
  '/users',
  '/telemetry',
  '/nodes',
  '/capacity',
  '/router',
  '/agents',
  '/workloads',
  '/guardrails',
  '/certificates',
  '/settings',
};

/// Maps `?tab=` query parameter to tab index for each multi-section dashboard.
int usersTabIndex(String? tab) {
  switch (tab) {
    case 'groups':
      return 1;
    case 'billing':
      return 2;
    case 'ldap':
      return 3;
    case 'service_accounts':
      return 4;
    case 'reports':
      return 5;
    case 'users':
    default:
      return 0;
  }
}

int nodesTabIndex(String? tab) {
  switch (tab) {
    case 'routes':
      return 1;
    case 'access':
      return 2;
    case 'pools':
      return 3;
    case 'sizing':
      return 4;
    case 'hosts':
    default:
      return 0;
  }
}

int guardrailsTabIndex(String? tab) {
  switch (tab) {
    case 'scoped':
      return 1;
    case 'playground':
      return 2;
    case 'history':
      return 3;
    case 'policies':
      return 4;
    case 'global':
    default:
      return 0;
  }
}

int settingsTabIndex(String? tab) {
  switch (tab) {
    case 'notifications':
      return 1;
    case 'mcp':
      return 2;
    case 'appearance':
    default:
      return 0;
  }
}

int routerTabIndex(String? tab) {
  switch (tab) {
    case 'models':
      return 1;
    case 'playground':
      return 2;
    case 'history':
      return 3;
    case 'policy':
    default:
      return 0;
  }
}

int agentsTabIndex(String? tab) {
  switch (tab) {
    case 'approvals':
      return 1;
    case 'runs':
      return 2;
    case 'schedules':
      return 3;
    case 'agents':
    default:
      return 0;
  }
}

int workloadsTabIndex(String? tab) {
  switch (tab) {
    case 'projects':
      return 1;
    case 'assets':
      return 2;
    case 'gpus':
      return 3;
    case 'workloads':
    default:
      return 0;
  }
}

int certificatesTabIndex(String? tab) {
  switch (tab) {
    case 'siem':
      return 1;
    case 'sbom':
      return 2;
    case 'tls':
      return 3;
    case 'frameworks':
    default:
      return 0;
  }
}

/// Pure redirect policy (unit-testable): returns the target path or null to stay.
String? authRedirect(AuthState auth, String location) {
  if (_adminRoutes.contains(location) && !auth.isAdmin) {
    return auth.isDeveloper ? '/my-portal' : '/login';
  }
  if (location == '/my-portal' && !auth.isDeveloper) {
    return auth.isAdmin ? '/admin' : '/login';
  }
  return null;
}

final routerProvider = Provider<GoRouter>((ref) {
  // Re-evaluate redirects only when authentication status or role actually changes
  // so login error updates do not rebuild routes or steal focus from TextFields.
  final authListenable = ValueNotifier<AuthState>(ref.read(authProvider));
  ref.listen<AuthState>(authProvider, (prev, next) {
    if (prev?.isAuthenticated != next.isAuthenticated || prev?.role != next.role) {
      authListenable.value = next;
    }
  });
  ref.onDispose(authListenable.dispose);

  return GoRouter(
    initialLocation: '/',
    refreshListenable: authListenable,
    redirect: (context, state) => authRedirect(authListenable.value, state.matchedLocation),
    routes: [
      // 1. Public Landing Page & Quickstart Guide
      GoRoute(
        path: '/',
        builder: (context, state) => const SelectionArea(child: LandingView()),
      ),
      // 2. Clear Dedicated Authentication Screen (Developer & Admin)
      GoRoute(
        path: '/login',
        builder: (context, state) => const LoginScreen(),
      ),
      // 3. Developer Personal Workspace (Personal Quotas & VS Code Continue config)
      GoRoute(
        path: '/my-portal',
        builder: (context, state) => const SelectionArea(child: DeveloperPortalView()),
      ),
      // 4. Cluster Administration Shell (Admin Master Control) — admin session only
      ShellRoute(
        builder: (context, state, child) => AppShell(child: child),
        routes: [
          GoRoute(
            path: '/admin',
            builder: (context, state) => const DashboardView(),
          ),
          GoRoute(
            path: '/tiers',
            builder: (context, state) => const TiersView(),
          ),
          GoRoute(
            path: '/users',
            builder: (context, state) => UsersView(
              selectedTab: usersTabIndex(state.uri.queryParameters['tab']),
            ),
          ),
          GoRoute(
            path: '/telemetry',
            builder: (context, state) => const TelemetryView(),
          ),
          GoRoute(
            path: '/nodes',
            builder: (context, state) => NodesView(
              selectedTab: nodesTabIndex(state.uri.queryParameters['tab']),
            ),
          ),
          GoRoute(
            path: '/capacity',
            builder: (context, state) => const CapacityView(),
          ),
          GoRoute(
            path: '/router',
            builder: (context, state) => SmartRouterView(
              selectedTab: routerTabIndex(state.uri.queryParameters['tab']),
            ),
          ),
          GoRoute(
            path: '/agents',
            builder: (context, state) => AgentsView(
              selectedTab: agentsTabIndex(state.uri.queryParameters['tab']),
            ),
          ),
          GoRoute(
            path: '/workloads',
            builder: (context, state) => WorkloadsView(
              selectedTab: workloadsTabIndex(state.uri.queryParameters['tab']),
            ),
          ),
          GoRoute(
            path: '/guardrails',
            builder: (context, state) => GuardrailsView(
              selectedTab: guardrailsTabIndex(state.uri.queryParameters['tab']),
            ),
          ),
          GoRoute(
            path: '/certificates',
            builder: (context, state) => CertificatesView(
              selectedTab: certificatesTabIndex(state.uri.queryParameters['tab']),
            ),
          ),
          GoRoute(
            path: '/settings',
            builder: (context, state) => SettingsView(
              selectedTab: settingsTabIndex(state.uri.queryParameters['tab']),
            ),
          ),
        ],
      ),
    ],
  );
});

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    const ProviderScope(
      child: SarreraPortalApp(),
    ),
  );
}

class SarreraPortalApp extends ConsumerWidget {
  const SarreraPortalApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    final prefs = ref.watch(preferencesProvider);
    final platformBrightness = WidgetsBinding.instance.platformDispatcher.platformBrightness;
    final palette = AppTheme.resolvePalette(prefs.themeMode, platformBrightness);
    AppTheme.applyPalette(palette);

    return MaterialApp.router(
      title: 'Sarrera - Edge Gateway & Governance Portal',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.buildThemeData(palette),
      routerConfig: router,
      builder: (context, child) => KeyedSubtree(
        key: ValueKey('sarrera_ui_${palette.id}_${prefs.language.code}'),
        child: child ?? const SizedBox.shrink(),
      ),
    );
  }
}
