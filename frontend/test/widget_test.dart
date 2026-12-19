// This is a basic Flutter widget test.
//
// To perform an interaction with a widget in your test, use the WidgetTester
// utility in the flutter_test package. For example, you can send tap and scroll
// gestures. You can also use WidgetTester to find child widgets in the widget
// tree, read text, and verify that the values of widget properties are correct.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:frontend/core/i18n/app_localizations.dart';
import 'package:frontend/core/providers/app_providers.dart';
import 'package:frontend/core/providers/preferences_provider.dart';
import 'package:frontend/core/theme/app_theme.dart';
import 'package:frontend/features/auth/presentation/login_screen.dart';
import 'package:frontend/features/settings/presentation/settings_view.dart';
import 'package:frontend/features/shell/app_shell.dart';
import 'package:frontend/main.dart';

void main() {
  testWidgets('LoginScreen allows typing admin password and shows User, Password, and API Key together in User tab',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: LoginScreen(),
        ),
      ),
    );
    await tester.pump();

    // 1. Admin tab is active by default and password field accepts text input
    final adminPassField = find.byKey(const ValueKey('admin_password_field'));
    expect(adminPassField, findsOneWidget);
    await tester.enterText(adminPassField, 'SuperSecretAdmin123');
    await tester.pump();
    expect(
      tester.widget<TextField>(adminPassField).controller?.text,
      equals('SuperSecretAdmin123'),
    );

    // 2. Switch to Usuario / Dev tab
    await tester.tap(find.text('Usuario / Dev'));
    await tester.pump();

    // All three fields (Username, Password, Virtual API Key) are visible simultaneously without toggling
    final devUserField = find.byKey(const ValueKey('dev_username_field'));
    final devPassField = find.byKey(const ValueKey('dev_password_field'));
    final devKeyField = find.byKey(const ValueKey('dev_apikey_field'));

    expect(devUserField, findsOneWidget);
    expect(devPassField, findsOneWidget);
    expect(devKeyField, findsOneWidget);

    await tester.enterText(devKeyField, 'sk-test-key-12345');
    await tester.pump();
    expect(
      tester.widget<TextField>(devKeyField).controller?.text,
      equals('sk-test-key-12345'),
    );

    // 3. Switch back to Administrador tab and verify password field still works
    await tester.tap(find.text('Administrador'));
    await tester.pump();
    final adminPassFieldAfter = find.byKey(const ValueKey('admin_password_field'));
    await tester.enterText(adminPassFieldAfter, 'NewAdminPass456');
    await tester.pump();
    expect(
      tester.widget<TextField>(adminPassFieldAfter).controller?.text,
      equals('NewAdminPass456'),
    );
  });

  test('Tab query parameter mappers resolve to expected dashboard indices', () {
    expect(usersTabIndex(null), 0);
    expect(usersTabIndex('users'), 0);
    expect(usersTabIndex('groups'), 1);
    expect(usersTabIndex('billing'), 2);
    expect(usersTabIndex('ldap'), 3);
    expect(usersTabIndex('service_accounts'), 4);
    expect(usersTabIndex('reports'), 5);

    expect(nodesTabIndex(null), 0);
    expect(nodesTabIndex('hosts'), 0);
    expect(nodesTabIndex('routes'), 1);
    expect(nodesTabIndex('access'), 2);
    expect(nodesTabIndex('pools'), 3);
    expect(nodesTabIndex('sizing'), 4);

    expect(guardrailsTabIndex(null), 0);
    expect(guardrailsTabIndex('global'), 0);
    expect(guardrailsTabIndex('scoped'), 1);
    expect(guardrailsTabIndex('playground'), 2);
    expect(guardrailsTabIndex('history'), 3);
    expect(guardrailsTabIndex('policies'), 4);

    expect(settingsTabIndex(null), 0);
    expect(settingsTabIndex('appearance'), 0);
    expect(settingsTabIndex('notifications'), 1);
    expect(settingsTabIndex('mcp'), 2);

    expect(routerTabIndex(null), 0);
    expect(routerTabIndex('policy'), 0);
    expect(routerTabIndex('models'), 1);
    expect(routerTabIndex('playground'), 2);
    expect(routerTabIndex('history'), 3);

    expect(agentsTabIndex(null), 0);
    expect(agentsTabIndex('agents'), 0);
    expect(agentsTabIndex('approvals'), 1);
    expect(agentsTabIndex('runs'), 2);
    expect(agentsTabIndex('schedules'), 3);

    expect(authRedirect(const AuthState(role: UserRole.guest), '/agents'), '/login');
    expect(authRedirect(const AuthState(isAuthenticated: true, role: UserRole.developer, token: 'sk-1'), '/agents'), '/my-portal');
    expect(authRedirect(const AuthState(isAuthenticated: true, role: UserRole.admin, token: 'sk-master'), '/agents'), isNull);

    expect(certificatesTabIndex(null), 0);
    expect(certificatesTabIndex('frameworks'), 0);
    expect(certificatesTabIndex('siem'), 1);
    expect(certificatesTabIndex('sbom'), 2);
    expect(certificatesTabIndex('tls'), 3);
  });

  testWidgets('AppShell sidebar expands/collapses submenus with triangles and routes to the right dashboard',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final router = GoRouter(
      initialLocation: '/admin',
      routes: [
        ShellRoute(
          builder: (context, state, child) => AppShell(child: child),
          routes: [
            GoRoute(
              path: '/admin',
              builder: (context, state) => const Text('DASHBOARD:admin'),
            ),
            GoRoute(
              path: '/users',
              builder: (context, state) =>
                  Text('DASHBOARD:users:${usersTabIndex(state.uri.queryParameters['tab'])}'),
            ),
            GoRoute(
              path: '/nodes',
              builder: (context, state) =>
                  Text('DASHBOARD:nodes:${nodesTabIndex(state.uri.queryParameters['tab'])}'),
            ),
            GoRoute(
              path: '/router',
              builder: (context, state) =>
                  Text('DASHBOARD:router:${routerTabIndex(state.uri.queryParameters['tab'])}'),
            ),
            GoRoute(
              path: '/agents',
              builder: (context, state) =>
                  Text('DASHBOARD:agents:${agentsTabIndex(state.uri.queryParameters['tab'])}'),
            ),
            GoRoute(
              path: '/guardrails',
              builder: (context, state) =>
                  Text('DASHBOARD:guardrails:${guardrailsTabIndex(state.uri.queryParameters['tab'])}'),
            ),
            GoRoute(
              path: '/certificates',
              builder: (context, state) =>
                  Text('DASHBOARD:certificates:${certificatesTabIndex(state.uri.queryParameters['tab'])}'),
            ),
          ],
        ),
      ],
    );

    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(
          theme: AppTheme.darkTheme,
          routerConfig: router,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('DASHBOARD:admin'), findsOneWidget);
    // Disclosure triangles are rendered for the 6 expandable groups
    expect(find.byIcon(Icons.arrow_right), findsNWidgets(6));

    // Expand Users & Keys and navigate to Grupos & Empresas (tab 1)
    await tester.tap(find.text('Users & Keys'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.byKey(const ValueKey('nav_sub_users_groups')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('DASHBOARD:users:1'), findsOneWidget);
    // Collapse Users & Keys again
    await tester.tap(find.text('Users & Keys'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    // Expand Compute Nodes and navigate to Rutas & Balanceo LiteLLM (tab 1)
    await tester.tap(find.text('Compute Nodes'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.byKey(const ValueKey('nav_sub_nodes_routes')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('DASHBOARD:nodes:1'), findsOneWidget);
    // Collapse Compute Nodes
    await tester.tap(find.text('Compute Nodes'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    // Expand Smart Model Router and navigate to Simulador en Vivo (tab 2)
    await tester.tap(find.text('Smart Model Router'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.byKey(const ValueKey('nav_sub_router_playground')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('DASHBOARD:router:2'), findsOneWidget);
    // Collapse Smart Model Router
    await tester.tap(find.text('Smart Model Router'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    // Expand Agent Substrate and navigate to Aprobaciones (tab 1)
    await tester.tap(find.text('Agent Substrate'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.byKey(const ValueKey('nav_sub_agents_approvals')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('DASHBOARD:agents:1'), findsOneWidget);
    // Collapse Agent Substrate
    await tester.tap(find.text('Agent Substrate'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    // Expand Guardrails & DLP and navigate to Probador en Vivo (tab 2)
    await tester.tap(find.text('Guardrails & DLP'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.byKey(const ValueKey('nav_sub_guardrails_playground')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('DASHBOARD:guardrails:2'), findsOneWidget);
    // Collapse Guardrails & DLP
    await tester.tap(find.text('Guardrails & DLP'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    // Expand Security & EU Compliance and navigate to SIEM SHA-256 & NIS2 (tab 1)
    await tester.tap(find.text('Security & EU Compliance'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.byKey(const ValueKey('nav_sub_certificates_siem')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('DASHBOARD:certificates:1'), findsOneWidget);
  });

  test('AppTheme resolves all 5 theme modes and SarreraI18n supports es, en, eu, ca', () {
    expect(AppTheme.resolvePalette(AppThemeMode.dark, Brightness.light).id, 'dark');
    expect(AppTheme.resolvePalette(AppThemeMode.light, Brightness.dark).id, 'light');
    expect(AppTheme.resolvePalette(AppThemeMode.system, Brightness.light).id, 'light');
    expect(AppTheme.resolvePalette(AppThemeMode.system, Brightness.dark).id, 'dark');
    expect(AppTheme.resolvePalette(AppThemeMode.midnight, Brightness.dark).id, 'midnight');
    expect(AppTheme.resolvePalette(AppThemeMode.highContrast, Brightness.dark).id, 'high_contrast');

    expect(const SarreraI18n(AppLanguage.es).t('nav.settings'), 'Configuración');
    expect(const SarreraI18n(AppLanguage.en).t('nav.settings'), 'Settings');
    expect(const SarreraI18n(AppLanguage.eu).t('nav.settings'), 'Ezarpenak');
    expect(const SarreraI18n(AppLanguage.ca).t('nav.settings'), 'Configuració');
  });

  testWidgets('Settings gear opens SettingsView and switches theme modes & 4 languages live',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final container = ProviderContainer();
    addTearDown(() {
      container.read(preferencesProvider.notifier).resetDefaults();
      AppTheme.applyPalette(AppTheme.darkPalette);
      container.dispose();
    });

    final router = GoRouter(
      initialLocation: '/admin',
      routes: [
        ShellRoute(
          builder: (context, state, child) => AppShell(child: child),
          routes: [
            GoRoute(
              path: '/admin',
              builder: (context, state) => const Text('DASHBOARD:admin'),
            ),
            GoRoute(
              path: '/settings',
              builder: (context, state) => const SettingsView(),
            ),
          ],
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: Consumer(
          builder: (context, ref, _) {
            final prefs = ref.watch(preferencesProvider);
            final palette = AppTheme.resolvePalette(prefs.themeMode, Brightness.dark);
            AppTheme.applyPalette(palette);
            return MaterialApp.router(
              theme: AppTheme.buildThemeData(palette),
              routerConfig: router,
            );
          },
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // Open Settings via top-bar gear icon
    final gearBtn = find.byKey(const ValueKey('topbar_settings_gear'));
    expect(gearBtn, findsOneWidget);
    await tester.tap(gearBtn);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('Configuración del Portal'), findsOneWidget);

    // Switch to Light theme
    await tester.tap(find.byKey(const ValueKey('theme_card_light')));
    await tester.pump();
    expect(AppTheme.background, AppTheme.lightPalette.background);

    // Switch to Midnight Ocean and High Contrast
    await tester.tap(find.byKey(const ValueKey('theme_card_midnight')));
    await tester.pump();
    expect(AppTheme.background, AppTheme.midnightPalette.background);

    await tester.tap(find.byKey(const ValueKey('theme_card_high_contrast')));
    await tester.pump();
    expect(AppTheme.background, AppTheme.highContrastPalette.background);

    // Switch languages: English -> Euskara -> Català
    await tester.ensureVisible(find.byKey(const ValueKey('lang_card_en')));
    await tester.tap(find.byKey(const ValueKey('lang_card_en')));
    await tester.pump();
    expect(find.text('Portal Settings'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('lang_card_eu')));
    await tester.pump();
    expect(find.text('Atariaren Ezarpenak'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('lang_card_ca')));
    await tester.pump();
    expect(find.text('Configuració del Portal'), findsOneWidget);
  });
}
