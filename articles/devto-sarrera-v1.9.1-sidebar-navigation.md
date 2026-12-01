---
title: "Refactoring Nested Dashboard Tabs into Collapsible Sidebar Submenus in Flutter Web (Sarrera v1.9.1)"
published: false
description: "How we migrated 15 nested TabBar sub-views across 4 admin dashboards into URL-driven collapsible sidebar groups with disclosure triangles in Flutter Web and GoRouter."
tags: flutter, gorouter, uiux, opensource
canonical_url: https://github.com/Sarrera/sarrera
cover_image: https://raw.githubusercontent.com/Sarrera/sarrera/main/assets/cover-devto-sidebar-navigation-v1.9.1.jpg
---

As enterprise admin portals grow, navigation entropy creeps in fast.

In **[Sarrera](https://github.com/Sarrera/sarrera)** — our self-hosted AI Inference Gateway, RBAC, Guardrails/DLP, and EU Compliance platform — four of our core administration dashboards had evolved their own internal `TabBar` submenus:

- **Users & Keys** (4 tabs: Users & Keys, Groups & Companies, Billing & Rollup, AD/LDAP Directories)
- **Compute Nodes** (3 tabs: Hosts & Models, LiteLLM Routing & Load Balancing, Node/Model Access Control)
- **Guardrails & DLP** (4 tabs: Global Policy, Group & User Policies, Live Playground, Incident History)
- **Security & EU Compliance** (4 tabs: Policies & EU Frameworks, SIEM SHA-256 & NIS2, SBOM & 3-2-1 Backup, TLS & PKI Certificates)

That meant **15 distinct sub-dashboards** were hidden behind in-page tab bars. While `TabBar` works well early on, it created three real UX and engineering headaches:

1. **Wasted vertical real estate**: Every multi-section view lost ~80px of vertical space to an internal tab bar sitting under the top app bar and KPI header.
2. **Poor discoverability**: Operators had to click into a section first just to remember where *AD/LDAP Directories*, *Live DLP Playground*, or *SIEM SHA-256* lived.
3. **No deep-linking or browser history**: Because tab selection lived inside ephemeral `TabController` state, you couldn't bookmark `/certificates?tab=siem`, use browser Back/Forward between sub-views, or deep-link directly from another dashboard.

In **Sarrera v1.9.1**, we migrated all of those nested submenus into **collapsible secondary options in the left sidebar** with animated disclosure triangles (`▶` / `▼`), backed by URL query-driven `GoRouter` navigation.

Here is how we designed, implemented, tested, and shipped it.

---

## 🧭 Before vs. After Navigation Architecture

```text
BEFORE (v1.9.0)                          AFTER (v1.9.1)
────────────────────────────────────     ────────────────────────────────────────
Sidebar (Flat)   In-Page TabBar          Sidebar (Collapsible Tree + URL Query)
──────────────   ───────────────────     ────────────────────────────────────────
Users & Keys  ──▶ [Users][Groups]...     ▼ Users & Keys
                                           ├─ Usuarios & Keys         (/users?tab=users)
                                           ├─ Grupos & Empresas       (/users?tab=groups)
                                           ├─ Billing & Rollup        (/users?tab=billing)
                                           └─ AD / LDAP Directorios   (/users?tab=ldap)

Compute Nodes ──▶ [Hosts][Routes]...     ▼ Compute Nodes
                                           ├─ Hosts & Modelos         (/nodes?tab=hosts)
                                           ├─ Rutas & Balanceo        (/nodes?tab=routes)
                                           └─ Acceso a Nodos          (/nodes?tab=access)

Guardrails    ──▶ [Global][Scoped]..     ▶ Guardrails & DLP           (collapsed)
Compliance    ──▶ [EU][SIEM][SBOM]..     ▶ Security & EU Compliance   (collapsed)
```

---

## 1. URL-Driven Sub-Views with `GoRouter` Query Parameters

A key architectural decision was **query parameters (`/users?tab=groups`)** vs. **nested sub-paths (`/users/groups`)**.

Using query parameters gave us three immediate wins:

1. **Zero breaking changes to RBAC route guards**: `GoRouterState.matchedLocation` remains `/users`, `/nodes`, `/guardrails`, and `/certificates`, so existing admin session redirect policies continue to protect every sub-view automatically.
2. **Backward-compatible links**: Any existing `context.go('/users')` call cleanly defaults to tab index `0`.
3. **Preserved widget state across sub-views**: Navigating from `/users?tab=users` to `/users?tab=groups` keeps the same `GoRoute` widget mounted and simply passes the new `selectedTab` index—avoiding redundant API reloads while still supporting browser Back/Forward and direct URL sharing.

In `frontend/lib/main.dart`, we map each `?tab=` value with small, unit-testable pure functions:

```dart
int usersTabIndex(String? tab) {
  switch (tab) {
    case 'groups':
      return 1;
    case 'billing':
      return 2;
    case 'ldap':
      return 3;
    case 'users':
    default:
      return 0;
  }
}

// Inside ShellRoute:
GoRoute(
  path: '/users',
  builder: (context, state) => UsersView(
    selectedTab: usersTabIndex(state.uri.queryParameters['tab']),
  ),
),
```

This also let us upgrade cross-dashboard links—for example, the **"Ver Cadena SIEM SHA-256"** button inside Guardrails Incident History now navigates directly to `/certificates?tab=siem` instead of landing on the generic compliance overview.

---

## 2. Collapsible Sidebar Groups with Animated Disclosure Triangles

In `AppShell` (`frontend/lib/features/shell/app_shell.dart`), we converted the shell into a `ConsumerStatefulWidget` managing a `Set<String> _expandedGroups`.

### Smart Auto-Expand Without Fighting the User

When a user arrives at `/certificates?tab=siem` via a deep link or an in-app button, the **Security & EU Compliance** group should expand automatically so the active sub-item is visible. However, if the user manually clicks the triangle to collapse that group while still on `/certificates`, it shouldn't snap back open on rebuild.

Tracking `_lastLocation` solves this cleanly:

```dart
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
```

### Smooth Triangle Rotation & Indented Tree Connector

Each expandable group renders a crisp disclosure triangle (`Icons.arrow_right`) wrapped in `AnimatedRotation` (`turns: isExpanded ? 0.25 : 0.0`), rotating smoothly between `▶` (collapsed) and `▼` (expanded), with a subtle left border line connecting its secondary options:

```dart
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
```

---

## 3. A Practical Flutter Gotcha: `AnimatedCrossFade` vs. `ClipRect` + `AnimatedSize`

During our automated Chrome widget test run, we caught a subtle layout bug worth sharing:

Initially, we used `AnimatedCrossFade` with `firstChild: const SizedBox.shrink()`. Because `SizedBox.shrink()` collapses to **width 0**, `AnimatedCrossFade` constrained the hidden `secondChild` inside its internal `Stack`, triggering a `RenderFlex overflowed on the right` exception in headless Chrome tests!

Replacing `AnimatedCrossFade` with `ClipRect` + `AnimatedSize` (with `const SizedBox(width: double.infinity, height: 0)` when collapsed) fixed it completely:

```dart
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
```

Bonus: when collapsed, the sub-items are removed from the widget tree rather than sitting offstage, which also keeps keyboard Tab focus and screen-reader traversal clean.

---

## 4. Cleaner Dashboard Views (No More `TabController` Boilerplate)

Removing internal `TabBar`s simplified all four views (`UsersView`, `NodesView`, `GuardrailsView`, and `CertificatesView`):

- Dropped `SingleTickerProviderStateMixin`, `late TabController _tabController`, `initState()`, and `dispose()` boilerplate.
- Replaced `TabBarView` with `IndexedStack(index: widget.selectedTab.clamp(0, 3), children: [...])` in `GuardrailsView` and `CertificatesView` (preserving interactive state like the Live DLP Playground text inputs when switching sections).
- Reclaimed ~80px of vertical workspace on every single screen.

---

## 5. Automated Verification on Chrome & Multi-Arch Release

We added unit tests for all query-parameter mappers and a full `AppShell` widget test in `frontend/test/widget_test.dart` that runs in headless Chrome (`flutter test --platform chrome`) to verify:

- All 4 disclosure triangles render in the sidebar.
- Clicking each group expands its secondary options and clicking a sub-option routes to the exact dashboard index (`/users?tab=groups` → `1`, `/nodes?tab=routes` → `1`, `/guardrails?tab=playground` → `2`, `/certificates?tab=siem` → `1`).
- Clicking the group again collapses it cleanly without layout overflows.

Finally, we synced the SemVer release to **`v1.9.1`**, pushed multi-arch (`linux/amd64`, `linux/arm64`) images (`cloudresources/sarrera-portal:1.9.1`, `sarrera-auth:1.9.1`, `sarrera-discovery:1.9.1`) to Docker Hub, and rolled them out to the cluster.

---

## Try Sarrera Yourself

Sarrera is 100% open source and runs on Docker Compose with a single command:

- **GitHub Repository**: [https://github.com/Sarrera/sarrera](https://github.com/Sarrera/sarrera)
- **Docker Hub**: [`cloudresources/sarrera-portal:1.9.1`](https://hub.docker.com/r/cloudresources/sarrera-portal)
- **Full Changelog**: [`v1.9.1`](https://github.com/Sarrera/sarrera/blob/main/CHANGELOG.md)

How do you handle multi-section navigation in your Flutter Web or enterprise admin dashboards—nested `TabBar`s, collapsible sidebars, or command palettes? Let's discuss in the comments!
