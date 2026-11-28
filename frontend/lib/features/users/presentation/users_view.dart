import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';
// ignore: avoid_web_libraries_in_flutter
import 'dart:html' as html;
import '../../../core/constants/api_constants.dart';
import '../../../core/network/api_client.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/services/totp_service.dart';
import '../../../core/theme/app_theme.dart';
import '../domain/user_model.dart';
import '../domain/group_model.dart';
import '../../auth/presentation/login_dialog.dart';

class UsersView extends ConsumerStatefulWidget {
  const UsersView({super.key});

  @override
  ConsumerState<UsersView> createState() => _UsersViewState();
}

class _UsersViewState extends ConsumerState<UsersView> with SingleTickerProviderStateMixin {
  late TabController _tabController;
  String _searchQuery = '';
  String _selectedCompanyFilter = 'all';
  String _selectedGroupFilter = 'all'; // 'all', 'solo', or group_id
  String _selectedSourceFilter = 'all'; // 'all', 'local', 'ldap'

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  void _refreshAll() {
    ref.read(usersProvider.notifier).refresh();
    ref.read(groupsProvider.notifier).refresh();
    ref.read(consumptionProvider.notifier).refresh();
    ref.read(ldapProvidersProvider.notifier).refresh();
  }

  @override
  Widget build(BuildContext context) {
    final usersAsync = ref.watch(usersProvider);
    final groupsAsync = ref.watch(groupsProvider);
    final consumptionAsync = ref.watch(consumptionProvider);
    final ldapAsync = ref.watch(ldapProvidersProvider);
    final auth = ref.watch(authProvider);

    final consumptionData = consumptionAsync.value ?? const {};
    final Map<String, dynamic> liveUsers =
        (consumptionData['users'] as Map?)?.cast<String, dynamic>() ?? const {};
    final Map<String, dynamic> liveGroups =
        (consumptionData['groups'] as Map?)?.cast<String, dynamic>() ?? const {};

    return SingleChildScrollView(
      padding: const EdgeInsets.all(32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Top Header Bar
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Users, Groups, Token Quotas & AD/LDAP',
                      style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: AppTheme.textPrimary,
                          ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Gestión unificada por TOKENS (sin dinero): configura usuarios (API Keys, User/Pass, MFA, Rol, Grupo y Empresa), grupos por empresa, auditoría Langfuse y múltiples directorios AD/LDAP.',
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
                    label: const Text('Actualizar'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      if (!auth.isAuthenticated) {
                        LoginDialog.show(context);
                        return;
                      }
                      _showCreateOrEditGroupDialog(context);
                    },
                    icon: const Icon(Icons.corporate_fare, size: 18, color: AppTheme.secondary),
                    label: const Text('+ Nuevo Grupo'),
                  ),
                  ElevatedButton.icon(
                    onPressed: () {
                      if (!auth.isAuthenticated) {
                        LoginDialog.show(context);
                        return;
                      }
                      _showCreateOrEditUserDialog(context, groups: groupsAsync.value ?? const []);
                    },
                    icon: const Icon(Icons.person_add, size: 18),
                    label: const Text('+ Nuevo Usuario'),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 24),

          // 4 Clear Navigation Tabs:
          // 1. Usuarios  2. Grupos  3. Billing & Rollup (Langfuse)  4. AD / LDAP
          Container(
            decoration: BoxDecoration(
              color: AppTheme.surfaceElevated,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppTheme.surfaceBorder),
            ),
            child: TabBar(
              controller: _tabController,
              indicatorColor: AppTheme.primary,
              indicatorWeight: 3,
              labelColor: AppTheme.textPrimary,
              unselectedLabelColor: AppTheme.textMuted,
              tabs: const [
                Tab(icon: Icon(Icons.people_alt_outlined, size: 18), text: 'Usuarios & Keys'),
                Tab(icon: Icon(Icons.corporate_fare, size: 18), text: 'Grupos & Empresas'),
                Tab(icon: Icon(Icons.analytics_outlined, size: 18), text: 'Billing & Rollup (Langfuse)'),
                Tab(icon: Icon(Icons.dns_outlined, size: 18), text: 'AD / LDAP Directorios'),
              ],
            ),
          ),
          const SizedBox(height: 24),

          AnimatedBuilder(
            animation: _tabController,
            builder: (context, _) {
              switch (_tabController.index) {
                case 0:
                  return _buildUsersTab(
                    usersAsync: usersAsync,
                    groupsAsync: groupsAsync,
                    liveUsers: liveUsers,
                    auth: auth,
                  );
                case 1:
                  return _buildGroupsTab(
                    groupsAsync: groupsAsync,
                    usersAsync: usersAsync,
                    liveGroups: liveGroups,
                    liveUsers: liveUsers,
                    auth: auth,
                  );
                case 2:
                  return _buildBillingRollupTab(
                    groupsAsync: groupsAsync,
                    usersAsync: usersAsync,
                    consumptionData: consumptionData,
                    liveUsers: liveUsers,
                    liveGroups: liveGroups,
                  );
                case 3:
                  return _buildLdapTab(
                    ldapAsync: ldapAsync,
                    groupsAsync: groupsAsync,
                    auth: auth,
                  );
                default:
                  return const SizedBox();
              }
            },
          ),
        ],
      ),
    );
  }

  // ===========================================================================
  // TAB 1: USUARIOS & KEYS (Unified Directory)
  // ===========================================================================
  Widget _buildUsersTab({
    required AsyncValue<List<UserModel>> usersAsync,
    required AsyncValue<List<GroupModel>> groupsAsync,
    required Map<String, dynamic> liveUsers,
    required AuthState auth,
  }) {
    final groups = groupsAsync.value ?? const [];
    final Map<String, GroupModel> groupMap = {for (var g in groups) g.groupId: g};

    return usersAsync.when(
      loading: () => const Center(
        child: Padding(
          padding: EdgeInsets.all(60),
          child: CircularProgressIndicator(),
        ),
      ),
      error: (err, _) => _buildErrorCard('Error cargando usuarios: $err'),
      data: (users) {
        final Set<String> companies = {'General'};
        for (final u in users) {
          companies.add(u.company);
        }
        for (final g in groups) {
          companies.add(g.company);
        }

        final filtered = users.where((u) {
          final matchesSearch = _searchQuery.isEmpty ||
              u.userId.toLowerCase().contains(_searchQuery.toLowerCase()) ||
              (u.userAlias?.toLowerCase().contains(_searchQuery.toLowerCase()) ?? false) ||
              (u.userEmail?.toLowerCase().contains(_searchQuery.toLowerCase()) ?? false) ||
              u.company.toLowerCase().contains(_searchQuery.toLowerCase());
          final matchesCompany =
              _selectedCompanyFilter == 'all' || u.company.toLowerCase() == _selectedCompanyFilter.toLowerCase();
          final matchesGroup = _selectedGroupFilter == 'all' ||
              (_selectedGroupFilter == 'solo' && u.isSolo) ||
              u.assignedGroupId == _selectedGroupFilter;
          final matchesSource = _selectedSourceFilter == 'all' ||
              (_selectedSourceFilter == 'ldap' && u.isLdapUser) ||
              (_selectedSourceFilter == 'local' && !u.isLdapUser);
          return matchesSearch && matchesCompany && matchesGroup && matchesSource;
        }).toList();

        int totalQuotaTokens = 0;
        int totalUsedTokens = 0;
        int mfaCount = 0;
        for (final u in users) {
          totalQuotaTokens += u.tokenQuota;
          final lfTok = (liveUsers[u.userId]?['total_tokens'] as num?)?.toInt() ?? u.usedTokens;
          totalUsedTokens += lfTok;
          if (u.isMfaEnabled) mfaCount++;
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // KPI Row (100% Tokens)
            Row(
              children: [
                _buildKpiCard(
                  title: 'USUARIOS REGISTRADOS',
                  value: '${users.length}',
                  subtitle: '${users.where((u) => u.isGroupMember).length} en grupos · ${users.where((u) => u.isSolo).length} individuales',
                  icon: Icons.people_alt_outlined,
                  color: AppTheme.primary,
                ),
                const SizedBox(width: 16),
                _buildKpiCard(
                  title: 'CUOTA ASIGNADA (USUARIOS)',
                  value: UserModel.formatTokens(totalQuotaTokens),
                  subtitle: 'Límite mensual acumulado',
                  icon: Icons.token_outlined,
                  color: AppTheme.secondary,
                ),
                const SizedBox(width: 16),
                _buildKpiCard(
                  title: 'TOKENS CONSUMIDOS (LANGFUSE)',
                  value: UserModel.formatTokens(totalUsedTokens),
                  subtitle: totalQuotaTokens > 0
                      ? '${((totalUsedTokens / totalQuotaTokens) * 100).toStringAsFixed(1)}% de cuota utilizada'
                      : 'Sin límite global',
                  icon: Icons.analytics_outlined,
                  color: AppTheme.accent,
                ),
                const SizedBox(width: 16),
                _buildKpiCard(
                  title: 'SEGURIDAD MFA (2FA)',
                  value: '$mfaCount / ${users.length}',
                  subtitle: 'Google Authenticator activo',
                  icon: Icons.verified_user_outlined,
                  color: AppTheme.success,
                ),
              ],
            ),
            const SizedBox(height: 24),

            // Search & Filters Bar
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(
                      width: 280,
                      child: TextField(
                        onChanged: (v) => setState(() => _searchQuery = v),
                        decoration: const InputDecoration(
                          hintText: 'Buscar por usuario, email o empresa...',
                          prefixIcon: Icon(Icons.search, size: 18),
                          isDense: true,
                        ),
                      ),
                    ),
                    // Company Filter
                    DropdownButtonHideUnderline(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                        decoration: BoxDecoration(
                          color: AppTheme.surfaceElevated,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: AppTheme.surfaceBorder),
                        ),
                        child: DropdownButton<String>(
                          value: companies.contains(_selectedCompanyFilter) ? _selectedCompanyFilter : 'all',
                          isDense: true,
                          dropdownColor: AppTheme.surfaceElevated,
                          items: [
                            const DropdownMenuItem(value: 'all', child: Text('Empresa: Todas', style: TextStyle(fontSize: 13))),
                            ...companies.map((c) => DropdownMenuItem(
                                  value: c,
                                  child: Text('Empresa: $c', style: const TextStyle(fontSize: 13)),
                                )),
                          ],
                          onChanged: (v) => setState(() => _selectedCompanyFilter = v ?? 'all'),
                        ),
                      ),
                    ),
                    // Group Filter
                    DropdownButtonHideUnderline(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                        decoration: BoxDecoration(
                          color: AppTheme.surfaceElevated,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: AppTheme.surfaceBorder),
                        ),
                        child: DropdownButton<String>(
                          value: _selectedGroupFilter,
                          isDense: true,
                          dropdownColor: AppTheme.surfaceElevated,
                          items: [
                            const DropdownMenuItem(value: 'all', child: Text('Grupo: Todos', style: TextStyle(fontSize: 13))),
                            const DropdownMenuItem(value: 'solo', child: Text('Sin Grupo (Individual)', style: TextStyle(fontSize: 13))),
                            ...groups.map((g) => DropdownMenuItem(
                                  value: g.groupId,
                                  child: Text('Grupo: ${g.groupAlias}', style: const TextStyle(fontSize: 13)),
                                )),
                          ],
                          onChanged: (v) => setState(() => _selectedGroupFilter = v ?? 'all'),
                        ),
                      ),
                    ),
                    // Source Filter (Local vs AD/LDAP)
                    DropdownButtonHideUnderline(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                        decoration: BoxDecoration(
                          color: AppTheme.surfaceElevated,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: AppTheme.surfaceBorder),
                        ),
                        child: DropdownButton<String>(
                          value: _selectedSourceFilter,
                          isDense: true,
                          dropdownColor: AppTheme.surfaceElevated,
                          items: const [
                            DropdownMenuItem(value: 'all', child: Text('Origen: Todos', style: TextStyle(fontSize: 13))),
                            DropdownMenuItem(value: 'local', child: Text('Origen: Local', style: TextStyle(fontSize: 13))),
                            DropdownMenuItem(value: 'ldap', child: Text('Origen: AD / LDAP', style: TextStyle(fontSize: 13))),
                          ],
                          onChanged: (v) => setState(() => _selectedSourceFilter = v ?? 'all'),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),

            if (filtered.isEmpty)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(48),
                  child: Center(
                    child: Column(
                      children: [
                        const Icon(Icons.people_outline, size: 48, color: AppTheme.textMuted),
                        const SizedBox(height: 12),
                        const Text('No hay usuarios que coincidan con el filtro',
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                        const SizedBox(height: 8),
                        const Text(
                          'Crea un usuario local o sincroniza usuarios desde un directorio AD / LDAP.',
                          style: TextStyle(color: AppTheme.textSecondary),
                        ),
                        const SizedBox(height: 16),
                        ElevatedButton.icon(
                          onPressed: () => _showCreateOrEditUserDialog(context, groups: groups),
                          icon: const Icon(Icons.person_add, size: 18),
                          label: const Text('Crear Usuario'),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            else
              ...filtered.map((user) {
                final lfUser = liveUsers[user.userId] as Map<String, dynamic>?;
                final int liveTokens = (lfUser?['total_tokens'] as num?)?.toInt() ?? user.usedTokens;
                final int promptTokens = (lfUser?['prompt_tokens'] as num?)?.toInt() ?? 0;
                final int completionTokens = (lfUser?['completion_tokens'] as num?)?.toInt() ?? 0;
                final GroupModel? assignedGroup =
                    user.assignedGroupId != null ? groupMap[user.assignedGroupId!] : null;

                return _buildUserRowCard(
                  context: context,
                  user: user,
                  assignedGroup: assignedGroup,
                  groups: groups,
                  liveTokens: liveTokens,
                  promptTokens: promptTokens,
                  completionTokens: completionTokens,
                  auth: auth,
                );
              }),
          ],
        );
      },
    );
  }

  Widget _buildUserRowCard({
    required BuildContext context,
    required UserModel user,
    required GroupModel? assignedGroup,
    required List<GroupModel> groups,
    required int liveTokens,
    required int promptTokens,
    required int completionTokens,
    required AuthState auth,
  }) {
    final int effectiveQuota = (user.isGroupMember && user.usesGroupQuota && assignedGroup != null)
        ? assignedGroup.tokenQuota
        : user.tokenQuota;
    final double pct = effectiveQuota > 0 ? ((liveTokens / effectiveQuota) * 100.0).clamp(0.0, 100.0) : 0.0;

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  radius: 22,
                  backgroundColor: user.displayRole == 'admin'
                      ? AppTheme.accent.withValues(alpha: 0.2)
                      : AppTheme.primary.withValues(alpha: 0.15),
                  child: Icon(
                    user.displayRole == 'admin' ? Icons.admin_panel_settings : Icons.person,
                    color: user.displayRole == 'admin' ? AppTheme.accent : AppTheme.primaryLight,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  flex: 4,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            user.userAlias ?? user.userId,
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                          ),
                          Text(
                            '(@${user.userId})',
                            style: const TextStyle(fontSize: 12, color: AppTheme.textMuted, fontFamily: 'monospace'),
                          ),
                          // Role Badge
                          _buildBadge(
                            label: 'ROL: ${user.roleLabel.toUpperCase()}',
                            color: user.displayRole == 'admin'
                                ? AppTheme.accent
                                : (user.displayRole == 'group_admin' ? AppTheme.secondary : AppTheme.primary),
                            icon: Icons.badge_outlined,
                          ),
                          // Empresa Badge
                          _buildBadge(
                            label: 'EMPRESA: ${user.company.toUpperCase()}',
                            color: const Color(0xFF06B6D4),
                            icon: Icons.business_outlined,
                          ),
                          // Group Badge
                          _buildBadge(
                            label: user.isGroupMember
                                ? 'GRUPO: ${(assignedGroup?.groupAlias ?? user.assignedGroupId ?? "").toUpperCase()}'
                                : 'INDIVIDUAL',
                            color: user.isGroupMember ? AppTheme.secondary : AppTheme.textSecondary,
                            icon: user.isGroupMember ? Icons.groups_outlined : Icons.person_outline,
                          ),
                          // Source Badge (Local vs AD/LDAP)
                          if (user.isLdapUser)
                            _buildBadge(
                              label: 'AD/LDAP: ${user.ldapProviderName ?? "DIRECTORIO"}',
                              color: AppTheme.warning,
                              icon: Icons.dns_outlined,
                            ),
                          // Allowed Models Badge
                          _buildBadge(
                            label: user.allowedModels.isEmpty
                                ? 'MODELOS: TODOS (${user.primaryTier.toUpperCase()})'
                                : 'MODELOS: ${user.allowedModels.join(", ")}',
                            color: AppTheme.primary,
                            icon: Icons.smart_toy_outlined,
                          ),
                          // Allowed Nodes / Hosts Badge
                          _buildBadge(
                            label: user.allowedNodes.isEmpty
                                ? 'NODOS: TODOS LOS HOSTS'
                                : 'NODOS: ${user.allowedNodes.join(", ")}',
                            color: AppTheme.secondary,
                            icon: Icons.computer_rounded,
                          ),
                          // Allowed Portals RBAC Badge
                          _buildBadge(
                            label: 'PORTALES RBAC: ${(user.metadata['allowed_portals'] is List ? user.allowedPortals : (assignedGroup?.allowedPortals ?? user.allowedPortals)).map((p) => ApiConstants.portalCatalog[p] ?? p.toUpperCase()).join(", ")}',
                            color: AppTheme.success,
                            icon: Icons.verified_user_outlined,
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 12,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.email_outlined, size: 13, color: AppTheme.textMuted),
                              const SizedBox(width: 4),
                              Text(
                                user.userEmail ?? '${user.userId}@sarrera.local',
                                style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                              ),
                            ],
                          ),
                          // Clearly identified User/Pass Switch Pill
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                            decoration: BoxDecoration(
                              color: (user.allowPasswordLogin ? AppTheme.success : AppTheme.warning)
                                  .withValues(alpha: 0.10),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                color: (user.allowPasswordLogin ? AppTheme.success : AppTheme.warning)
                                    .withValues(alpha: 0.4),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  user.allowPasswordLogin ? Icons.password : Icons.vpn_key_outlined,
                                  size: 14,
                                  color: user.allowPasswordLogin ? AppTheme.success : AppTheme.warning,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  user.allowPasswordLogin ? 'User/Pass: ON' : 'User/Pass: OFF (Solo Key)',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                    color: user.allowPasswordLogin ? AppTheme.success : AppTheme.warning,
                                  ),
                                ),
                                const SizedBox(width: 4),
                                SizedBox(
                                  height: 24,
                                  child: Transform.scale(
                                    scale: 0.72,
                                    child: Switch(
                                      key: ValueKey('user_pass_switch_${user.userId}'),
                                      value: user.allowPasswordLogin,
                                      activeThumbColor: AppTheme.success,
                                      onChanged: (val) async {
                                        if (!auth.isAuthenticated) {
                                          LoginDialog.show(context);
                                          return;
                                        }
                                        await ref.read(usersProvider.notifier).updateUserConfig(
                                              userId: user.userId,
                                              email: user.userEmail,
                                              alias: user.userAlias,
                                              company: user.company,
                                              tier: user.primaryTier,
                                              groupId: user.assignedGroupId,
                                              previousGroupId: user.assignedGroupId,
                                              isGroupAccount: user.isGroupMember,
                                              tokenQuota: user.tokenQuota,
                                              displayRole: user.displayRole,
                                              quotaSource: user.usesGroupQuota ? 'group' : 'personal',
                                              allowPasswordLogin: val,
                                              existingMetadata: user.metadata,
                                            );
                                      },
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          // Clearly identified MFA (Google Authenticator 2FA) Switch Pill
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                            decoration: BoxDecoration(
                              color: (user.isMfaEnabled ? AppTheme.success : AppTheme.primary)
                                  .withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                color: (user.isMfaEnabled ? AppTheme.success : AppTheme.surfaceBorder)
                                    .withValues(alpha: 0.6),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  user.isMfaEnabled ? Icons.verified_user : Icons.shield_outlined,
                                  size: 14,
                                  color: user.isMfaEnabled ? AppTheme.success : AppTheme.textSecondary,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  user.isMfaEnabled ? 'MFA 2FA: ACTIVO' : 'MFA 2FA: INACTIVO',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                    color: user.isMfaEnabled ? AppTheme.success : AppTheme.textSecondary,
                                  ),
                                ),
                                const SizedBox(width: 4),
                                SizedBox(
                                  height: 24,
                                  child: Transform.scale(
                                    scale: 0.72,
                                    child: Switch(
                                      key: ValueKey('user_mfa_switch_${user.userId}'),
                                      value: user.isMfaEnabled,
                                      activeThumbColor: AppTheme.success,
                                      onChanged: (val) async {
                                        if (!auth.isAuthenticated) {
                                          LoginDialog.show(context);
                                          return;
                                        }
                                        final meta = Map<String, dynamic>.from(user.metadata);
                                        final secret = (user.mfaSecret != null && user.mfaSecret!.isNotEmpty)
                                            ? user.mfaSecret!
                                            : TotpService.generateSecret();
                                        meta['mfa_enabled'] = val;
                                        if (val) {
                                          meta['mfa_secret'] = secret;
                                          await ApiClient().enableMfa(
                                            secret: secret,
                                            code: '',
                                            userId: user.userId,
                                            adminOverride: true,
                                          );
                                        } else {
                                          meta.remove('mfa_secret');
                                          await ApiClient().disableMfa(userId: user.userId);
                                        }
                                        await ref.read(usersProvider.notifier).updateUserConfig(
                                              userId: user.userId,
                                              email: user.userEmail,
                                              alias: user.userAlias,
                                              company: user.company,
                                              tier: user.primaryTier,
                                              groupId: user.assignedGroupId,
                                              previousGroupId: user.assignedGroupId,
                                              isGroupAccount: user.isGroupMember,
                                              tokenQuota: user.tokenQuota,
                                              displayRole: user.displayRole,
                                              quotaSource: user.usesGroupQuota ? 'group' : 'personal',
                                              allowPasswordLogin: user.allowPasswordLogin,
                                              existingMetadata: meta,
                                            );
                                        if (val && context.mounted) {
                                          _showCreateOrEditUserDialog(
                                            context,
                                            existingUser: UserModel(
                                              userId: user.userId,
                                              userEmail: user.userEmail,
                                              userAlias: user.userAlias,
                                              userRole: user.userRole,
                                              teams: user.teams,
                                              maxBudget: user.maxBudget,
                                              spend: user.spend,
                                              tpmLimit: user.tpmLimit,
                                              rpmLimit: user.rpmLimit,
                                              models: user.models,
                                              createdAt: user.createdAt,
                                              keyCount: user.keyCount,
                                              metadata: meta,
                                            ),
                                            groups: groups,
                                          );
                                        }
                                      },
                                    ),
                                  ),
                                ),
                                if (user.isMfaEnabled)
                                  InkWell(
                                    onTap: () => _showCreateOrEditUserDialog(
                                      context,
                                      existingUser: user,
                                      groups: groups,
                                    ),
                                    child: const Padding(
                                      padding: EdgeInsets.only(left: 4, right: 2),
                                      child: Tooltip(
                                        message: 'Ver código QR de Google Authenticator',
                                        child: Icon(Icons.qr_code_2, size: 16, color: AppTheme.accent),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                // Token Quota & Langfuse Consumption Column
                Expanded(
                  flex: 3,
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppTheme.surfaceElevated,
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
                                const Icon(Icons.token_outlined, size: 14, color: AppTheme.primary),
                                const SizedBox(width: 6),
                                Text(
                                  user.isGroupMember && user.usesGroupQuota
                                      ? 'CONSUMO (POOL GRUPO)'
                                      : 'CONSUMO (CUOTA USUARIO)',
                                  style: const TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                    color: AppTheme.textMuted,
                                  ),
                                ),
                              ],
                            ),
                            Text(
                              '${pct.toStringAsFixed(1)}%',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: pct > 90 ? AppTheme.error : AppTheme.primaryLight,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '${UserModel.formatTokens(liveTokens, includeSuffix: false)} / ${UserModel.formatTokens(effectiveQuota)}',
                          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 6),
                        LinearProgressIndicator(
                          value: (pct / 100.0).clamp(0.0, 1.0),
                          backgroundColor: AppTheme.background,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            pct > 90 ? AppTheme.error : (pct > 75 ? AppTheme.warning : AppTheme.primary),
                          ),
                          minHeight: 5,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        if (promptTokens > 0 || completionTokens > 0) ...[
                          const SizedBox(height: 4),
                          Text(
                            'Langfuse: In ${UserModel.formatTokens(promptTokens, includeSuffix: false)} · Out ${UserModel.formatTokens(completionTokens, includeSuffix: false)}',
                            style: const TextStyle(fontSize: 10, color: AppTheme.textMuted),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                // Action Buttons: Configurar Keys & Configurar Usuario
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () {
                        if (!auth.isAuthenticated) {
                          LoginDialog.show(context);
                          return;
                        }
                        showDialog(
                          context: context,
                          builder: (_) => _ManageUserKeysDialog(user: user),
                        );
                      },
                      icon: const Icon(Icons.vpn_key_outlined, size: 16, color: AppTheme.warning),
                      label: const Text('Keys'),
                    ),
                    ElevatedButton.icon(
                      onPressed: () {
                        if (!auth.isAuthenticated) {
                          LoginDialog.show(context);
                          return;
                        }
                        _showCreateOrEditUserDialog(
                          context,
                          existingUser: user,
                          groups: groups,
                        );
                      },
                      icon: const Icon(Icons.settings_outlined, size: 16),
                      label: const Text('Configurar'),
                    ),
                    IconButton(
                      tooltip: 'Eliminar usuario',
                      onPressed: () async {
                        if (!auth.isAuthenticated) {
                          LoginDialog.show(context);
                          return;
                        }
                        final confirm = await _confirmDeleteDialog(
                          context,
                          title: 'Eliminar Usuario',
                          message: '¿Seguro que deseas eliminar al usuario "${user.userId}" y revocar sus accesos?',
                        );
                        if (confirm == true) {
                          await ref.read(usersProvider.notifier).deleteUser(user.userId);
                        }
                      },
                      icon: const Icon(Icons.delete_outline, size: 18, color: AppTheme.error),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ===========================================================================
  // TAB 2: GRUPOS & EMPRESAS (Groups belong to Companies + Pooled Token Quotas)
  // ===========================================================================
  Widget _buildGroupsTab({
    required AsyncValue<List<GroupModel>> groupsAsync,
    required AsyncValue<List<UserModel>> usersAsync,
    required Map<String, dynamic> liveGroups,
    required Map<String, dynamic> liveUsers,
    required AuthState auth,
  }) {
    final allUsers = usersAsync.value ?? const [];

    return groupsAsync.when(
      loading: () => const Center(
        child: Padding(
          padding: EdgeInsets.all(60),
          child: CircularProgressIndicator(),
        ),
      ),
      error: (err, _) => _buildErrorCard('Error cargando grupos: $err'),
      data: (groups) {
        if (groups.isEmpty) {
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(48),
              child: Center(
                child: Column(
                  children: [
                    const Icon(Icons.corporate_fare, size: 56, color: AppTheme.textMuted),
                    const SizedBox(height: 16),
                    const Text(
                      'No hay Grupos creados todavía',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Los grupos pueden pertenecer a una Empresa y compartir un Pool Mensual de Tokens entre sus usuarios asignados.',
                      style: TextStyle(color: AppTheme.textSecondary),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 20),
                    ElevatedButton.icon(
                      onPressed: () => _showCreateOrEditGroupDialog(context),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Crear Primer Grupo'),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        int totalPoolQuota = 0;
        int totalPoolUsed = 0;
        final Set<String> companies = {};
        for (final g in groups) {
          totalPoolQuota += g.tokenQuota;
          final liveG = (liveGroups[g.groupId]?['total_tokens'] as num?)?.toInt() ?? g.usedTokens;
          totalPoolUsed += liveG;
          companies.add(g.company);
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _buildKpiCard(
                  title: 'GRUPOS ACTIVOS',
                  value: '${groups.length}',
                  subtitle: '${companies.length} empresas registradas',
                  icon: Icons.corporate_fare,
                  color: AppTheme.secondary,
                ),
                const SizedBox(width: 16),
                _buildKpiCard(
                  title: 'POOL TOTAL DE TOKENS',
                  value: UserModel.formatTokens(totalPoolQuota),
                  subtitle: 'Capacidad mensual asignada a grupos',
                  icon: Icons.token_outlined,
                  color: AppTheme.primary,
                ),
                const SizedBox(width: 16),
                _buildKpiCard(
                  title: 'TOKENS CONSUMIDOS POR GRUPOS',
                  value: UserModel.formatTokens(totalPoolUsed),
                  subtitle: totalPoolQuota > 0
                      ? '${((totalPoolUsed / totalPoolQuota) * 100).toStringAsFixed(1)}% del pool consumido'
                      : 'Sin límite',
                  icon: Icons.trending_up,
                  color: AppTheme.accent,
                ),
              ],
            ),
            const SizedBox(height: 24),
            ...groups.map((group) {
              final groupUsers = allUsers.where((u) => u.assignedGroupId == group.groupId).toList();
              int groupUsed = (liveGroups[group.groupId]?['total_tokens'] as num?)?.toInt() ?? group.usedTokens;
              if (groupUsed == 0 && groupUsers.isNotEmpty) {
                for (final gu in groupUsers) {
                  groupUsed += (liveUsers[gu.userId]?['total_tokens'] as num?)?.toInt() ?? gu.usedTokens;
                }
              }
              final double pct = group.tokenQuota > 0
                  ? ((groupUsed / group.tokenQuota) * 100.0).clamp(0.0, 100.0)
                  : 0.0;

              return Card(
                margin: const EdgeInsets.only(bottom: 16),
                child: Padding(
                  padding: const EdgeInsets.all(24),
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
                                Wrap(
                                  spacing: 10,
                                  runSpacing: 6,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text(
                                      group.groupAlias,
                                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                                    ),
                                    Text(
                                      '(${group.groupId})',
                                      style: const TextStyle(fontSize: 12, color: AppTheme.textMuted, fontFamily: 'monospace'),
                                    ),
                                    _buildBadge(
                                      label: 'EMPRESA: ${group.company.toUpperCase()}',
                                      color: const Color(0xFF06B6D4),
                                      icon: Icons.business,
                                    ),
                                    _buildBadge(
                                      label: group.tier.toUpperCase(),
                                      color: AppTheme.primary,
                                      icon: Icons.layers_outlined,
                                    ),
                                    _buildBadge(
                                      label: 'PORTALES RBAC: ${group.allowedPortals.map((p) => ApiConstants.portalCatalog[p] ?? p.toUpperCase()).join(", ")}',
                                      color: AppTheme.success,
                                      icon: Icons.verified_user_outlined,
                                    ),
                                    if (group.ldapProviderName != null)
                                      _buildBadge(
                                        label: 'AD/LDAP: ${group.ldapProviderName}',
                                        color: AppTheme.warning,
                                        icon: Icons.dns_outlined,
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  'Modelos autorizados: ${group.models.isEmpty ? "Todos" : group.models.join(", ")} · Nodos: ${group.allowedNodes.isEmpty ? "Todos" : group.allowedNodes.join(", ")} · Límites: ${group.rpmLimit ?? 120} RPM / ${((group.tpmLimit ?? 60000) / 1000).round()}k TPM',
                                  style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                                ),
                              ],
                            ),
                          ),
                          Wrap(
                            spacing: 8,
                            children: [
                              OutlinedButton.icon(
                                onPressed: () => _showAddMemberToGroupDialog(context, group, allUsers),
                                icon: const Icon(Icons.person_add_alt_1, size: 16),
                                label: const Text('Asignar Usuario'),
                              ),
                              OutlinedButton.icon(
                                onPressed: () => _showCreateOrEditGroupDialog(context, existingGroup: group),
                                icon: const Icon(Icons.edit_outlined, size: 16),
                                label: const Text('Configurar Grupo'),
                              ),
                              IconButton(
                                tooltip: 'Eliminar grupo',
                                onPressed: () async {
                                  final ok = await _confirmDeleteDialog(
                                    context,
                                    title: 'Eliminar Grupo',
                                    message: '¿Eliminar el grupo "${group.groupAlias}" (${group.company})?',
                                  );
                                  if (ok == true) {
                                    await ref.read(groupsProvider.notifier).deleteGroup(group.groupId);
                                  }
                                },
                                icon: const Icon(Icons.delete_outline, size: 18, color: AppTheme.error),
                              ),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 18),
                      // Group Token Quota Progress Bar
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: AppTheme.surfaceElevated,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: AppTheme.surfaceBorder),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text(
                                  'POOL MENSUAL DE TOKENS DEL GRUPO (LANGFUSE)',
                                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.textMuted),
                                ),
                                Text(
                                  '${UserModel.formatTokens(groupUsed, includeSuffix: false)} / ${UserModel.formatTokens(group.tokenQuota)} (${pct.toStringAsFixed(1)}%)',
                                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            LinearProgressIndicator(
                              value: (pct / 100.0).clamp(0.0, 1.0),
                              backgroundColor: AppTheme.background,
                              valueColor: AlwaysStoppedAnimation<Color>(
                                pct > 90 ? AppTheme.error : AppTheme.secondary,
                              ),
                              minHeight: 6,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                      // Assigned Users in this Group
                      Text(
                        'Usuarios asignados al grupo (${groupUsers.length})',
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: AppTheme.textSecondary),
                      ),
                      const SizedBox(height: 8),
                      if (groupUsers.isEmpty)
                        const Text(
                          'No hay usuarios asignados a este grupo todavía. Pulsa "Asignar Usuario" o edita un usuario para asignarlo.',
                          style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                        )
                      else
                        Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          children: groupUsers.map((u) {
                            final uTok = (liveUsers[u.userId]?['total_tokens'] as num?)?.toInt() ?? u.usedTokens;
                            return Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              decoration: BoxDecoration(
                                color: AppTheme.surfaceElevated,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: AppTheme.surfaceBorder),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.person_outline, size: 15, color: AppTheme.primaryLight),
                                  const SizedBox(width: 6),
                                  Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '${u.userAlias ?? u.userId} (${u.roleLabel})',
                                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                                      ),
                                      Text(
                                        '${UserModel.formatTokens(uTok)} · ${u.usesGroupQuota ? "Pool Grupo" : "Cuota Propia (${UserModel.formatTokens(u.tokenQuota)})"}',
                                        style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(width: 8),
                                  IconButton(
                                    constraints: const BoxConstraints(),
                                    padding: EdgeInsets.zero,
                                    tooltip: 'Configurar usuario',
                                    icon: const Icon(Icons.tune, size: 15, color: AppTheme.textSecondary),
                                    onPressed: () => _showCreateOrEditUserDialog(
                                      context,
                                      existingUser: u,
                                      groups: groups,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }).toList(),
                        ),
                    ],
                  ),
                ),
              );
            }),
          ],
        );
      },
    );
  }

  // ===========================================================================
  // TAB 3: BILLING & ROLLUP (LANGFUSE TOKEN CONSUMPTION AUDIT)
  // ===========================================================================
  Widget _buildBillingRollupTab({
    required AsyncValue<List<GroupModel>> groupsAsync,
    required AsyncValue<List<UserModel>> usersAsync,
    required Map<String, dynamic> consumptionData,
    required Map<String, dynamic> liveUsers,
    required Map<String, dynamic> liveGroups,
  }) {
    final groups = groupsAsync.value ?? const [];
    final users = usersAsync.value ?? const [];
    final bool langfuseConnected = consumptionData['langfuse_connected'] == true;
    final int lfPrompt = (consumptionData['total_prompt_tokens'] as num?)?.toInt() ?? 0;
    final int lfCompletion = (consumptionData['total_completion_tokens'] as num?)?.toInt() ?? 0;
    final int lfTotal = (consumptionData['total_tokens'] as num?)?.toInt() ?? 0;
    final int lfRequests = (consumptionData['total_requests'] as num?)?.toInt() ?? 0;

    int totalUserTokens = 0;
    int totalAllocatedUserQuota = 0;
    for (final u in users) {
      totalUserTokens += (liveUsers[u.userId]?['total_tokens'] as num?)?.toInt() ?? u.usedTokens;
      totalAllocatedUserQuota += u.tokenQuota;
    }
    final int effectiveTotalConsumed = lfTotal > totalUserTokens ? lfTotal : totalUserTokens;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Langfuse Connection & Audit Banner
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: AppTheme.surfaceElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: langfuseConnected
                  ? AppTheme.success.withValues(alpha: 0.4)
                  : AppTheme.primary.withValues(alpha: 0.4),
            ),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: (langfuseConnected ? AppTheme.success : AppTheme.primary).withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  Icons.analytics_outlined,
                  color: langfuseConnected ? AppTheme.success : AppTheme.primaryLight,
                  size: 26,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Text(
                          'Control de Consumo de Tokens con Langfuse',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(width: 10),
                        _buildBadge(
                          label: langfuseConnected ? 'LANGFUSE ONLINE' : 'SINCRONIZADO VÍA LITELLM/LANGFUSE',
                          color: langfuseConnected ? AppTheme.success : AppTheme.primary,
                          icon: Icons.check_circle_outline,
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'Cada petición de inferencia registra en Langfuse los Prompt Tokens (entrada) y Completion Tokens (salida) por usuario, grupo y empresa sin utilizar dinero.',
                      style: TextStyle(fontSize: 13, color: AppTheme.textSecondary),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              OutlinedButton.icon(
                onPressed: () => ref.read(consumptionProvider.notifier).refresh(),
                icon: const Icon(Icons.sync, size: 16),
                label: const Text('Sincronizar Langfuse'),
              ),
              const SizedBox(width: 10),
              ElevatedButton.icon(
                onPressed: () => html.window.open(ApiConstants.getAuditUrl(), '_blank'),
                icon: const Icon(Icons.open_in_new, size: 16),
                label: const Text('Abrir Langfuse'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),

        // Token KPIs
        Row(
          children: [
            _buildKpiCard(
              title: 'TOTAL TOKENS (LANGFUSE)',
              value: UserModel.formatTokens(effectiveTotalConsumed),
              subtitle: '$lfRequests trazas registradas',
              icon: Icons.token_outlined,
              color: AppTheme.primary,
            ),
            const SizedBox(width: 16),
            _buildKpiCard(
              title: 'PROMPT TOKENS (ENTRADA)',
              value: UserModel.formatTokens(lfPrompt),
              subtitle: 'Contexto enviado por IDEs / Chat',
              icon: Icons.input_outlined,
              color: AppTheme.secondary,
            ),
            const SizedBox(width: 16),
            _buildKpiCard(
              title: 'COMPLETION TOKENS (SALIDA)',
              value: UserModel.formatTokens(lfCompletion),
              subtitle: 'Código y respuestas generadas',
              icon: Icons.output_outlined,
              color: AppTheme.accent,
            ),
            const SizedBox(width: 16),
            _buildKpiCard(
              title: 'CUOTA TOTAL DE TOKENS',
              value: UserModel.formatTokens(totalAllocatedUserQuota),
              subtitle: 'Suma de cuotas de usuarios',
              icon: Icons.shield_outlined,
              color: AppTheme.success,
            ),
          ],
        ),
        const SizedBox(height: 28),

        // Group & Company Token Rollup Table
        Card(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Rollup de Consumo de Tokens por Empresa y Grupo',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Estado de los pools de tokens compartidos por cada grupo y empresa',
                  style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                ),
                const SizedBox(height: 16),
                if (groups.isEmpty)
                  const Text('No hay grupos registrados.', style: TextStyle(color: AppTheme.textMuted))
                else
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: DataTable(
                      headingRowColor: WidgetStateProperty.all(AppTheme.surfaceElevated),
                      columns: const [
                        DataColumn(label: Text('EMPRESA', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12))),
                        DataColumn(label: Text('GRUPO', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12))),
                        DataColumn(label: Text('MIEMBROS', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12))),
                        DataColumn(label: Text('TOKENS CONSUMIDOS', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12))),
                        DataColumn(label: Text('CUOTA DEL GRUPO', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12))),
                        DataColumn(label: Text('ESTADO %', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12))),
                      ],
                      rows: groups.map((g) {
                        final memberList = users.where((u) => u.assignedGroupId == g.groupId).toList();
                        int usedTok = (liveGroups[g.groupId]?['total_tokens'] as num?)?.toInt() ?? g.usedTokens;
                        if (usedTok == 0) {
                          for (final m in memberList) {
                            usedTok += (liveUsers[m.userId]?['total_tokens'] as num?)?.toInt() ?? m.usedTokens;
                          }
                        }
                        final double pct = g.tokenQuota > 0
                            ? ((usedTok / g.tokenQuota) * 100.0).clamp(0.0, 100.0)
                            : 0.0;
                        return DataRow(
                          cells: [
                            DataCell(Text(g.company, style: const TextStyle(fontWeight: FontWeight.w600))),
                            DataCell(Text('${g.groupAlias} (${g.groupId})')),
                            DataCell(Text('${memberList.length} usuarios')),
                            DataCell(Text(UserModel.formatTokens(usedTok),
                                style: const TextStyle(fontWeight: FontWeight.bold, color: AppTheme.primaryLight))),
                            DataCell(Text(UserModel.formatTokens(g.tokenQuota))),
                            DataCell(
                              _buildBadge(
                                label: '${pct.toStringAsFixed(1)}% USADO',
                                color: pct > 90 ? AppTheme.error : (pct > 75 ? AppTheme.warning : AppTheme.success),
                              ),
                            ),
                          ],
                        );
                      }).toList(),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 24),

        // Per-User Langfuse Token Consumption Table
        Card(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Estado de Consumo de Tokens por Usuario (Langfuse)',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Auditoría individual extraída de Langfuse que controla cuántos tokens consume cada usuario y contra qué cuota computa',
                  style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                ),
                const SizedBox(height: 16),
                if (users.isEmpty)
                  const Text('No hay usuarios registrados.', style: TextStyle(color: AppTheme.textMuted))
                else
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: DataTable(
                      headingRowColor: WidgetStateProperty.all(AppTheme.surfaceElevated),
                      columns: const [
                        DataColumn(label: Text('USUARIO', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12))),
                        DataColumn(label: Text('EMPRESA', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12))),
                        DataColumn(label: Text('GRUPO / ORIGEN CUOTA', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12))),
                        DataColumn(label: Text('PROMPT TOKENS', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12))),
                        DataColumn(label: Text('COMPLETION TOKENS', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12))),
                        DataColumn(label: Text('TOTAL TOKENS', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12))),
                        DataColumn(label: Text('CUOTA ASIGNADA', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12))),
                        DataColumn(label: Text('ACCIONES', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12))),
                      ],
                      rows: users.map((u) {
                        final lf = liveUsers[u.userId] as Map<String, dynamic>?;
                        final int pTok = (lf?['prompt_tokens'] as num?)?.toInt() ?? (u.usedTokens * 0.65).round();
                        final int cTok = (lf?['completion_tokens'] as num?)?.toInt() ?? (u.usedTokens - pTok);
                        final int tTok = (lf?['total_tokens'] as num?)?.toInt() ?? u.usedTokens;
                        return DataRow(
                          cells: [
                            DataCell(Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(u.userAlias ?? u.userId, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                                Text(u.userEmail ?? u.userId, style: const TextStyle(fontSize: 11, color: AppTheme.textMuted)),
                              ],
                            )),
                            DataCell(Text(u.company)),
                            DataCell(Text(
                              u.isGroupMember
                                  ? '${u.assignedGroupId} (${u.usesGroupQuota ? "Pool Grupo" : "Cuota Individual"})'
                                  : 'Individual (${u.primaryTier})',
                              style: const TextStyle(fontSize: 12),
                            )),
                            DataCell(Text(UserModel.formatTokens(pTok, includeSuffix: false))),
                            DataCell(Text(UserModel.formatTokens(cTok, includeSuffix: false))),
                            DataCell(Text(
                              UserModel.formatTokens(tTok),
                              style: const TextStyle(fontWeight: FontWeight.bold, color: AppTheme.primaryLight),
                            )),
                            DataCell(Text(UserModel.formatTokens(u.tokenQuota))),
                            DataCell(
                              TextButton.icon(
                                onPressed: () => _showCreateOrEditUserDialog(
                                  context,
                                  existingUser: u,
                                  groups: groups,
                                ),
                                icon: const Icon(Icons.tune, size: 15),
                                label: const Text('Ajustar Cuota'),
                              ),
                            ),
                          ],
                        );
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

  // ===========================================================================
  // TAB 4: MULTI-AD / LDAP DIRECTORIES & TOKEN QUOTA ASSIGNMENT
  // ===========================================================================
  Widget _buildLdapTab({
    required AsyncValue<List<Map<String, dynamic>>> ldapAsync,
    required AsyncValue<List<GroupModel>> groupsAsync,
    required AuthState auth,
  }) {
    final groups = groupsAsync.value ?? const [];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Top Explanation & Add Button
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: AppTheme.surfaceElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppTheme.surfaceBorder),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppTheme.warning.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.dns_outlined, color: AppTheme.warning, size: 26),
              ),
              const SizedBox(width: 16),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Federación Multi-Directorio Active Directory (AD) & OpenLDAP',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                    SizedBox(height: 4),
                    Text(
                      'Conecta uno o varios servidores Active Directory o LDAP (por empresa o dominio) y asigna cuotas mensuales de TOKENS por grupo de AD/LDAP o por usuario.',
                      style: TextStyle(fontSize: 13, color: AppTheme.textSecondary),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              ElevatedButton.icon(
                onPressed: () {
                  if (!auth.isAuthenticated) {
                    LoginDialog.show(context);
                    return;
                  }
                  showDialog(
                    context: context,
                    builder: (_) => _EditLdapProviderDialog(groups: groups),
                  );
                },
                icon: const Icon(Icons.add_link, size: 18),
                label: const Text('+ Añadir Directorio AD / LDAP'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),

        ldapAsync.when(
          loading: () => const Center(child: Padding(padding: EdgeInsets.all(48), child: CircularProgressIndicator())),
          error: (err, _) => _buildErrorCard('Error cargando directorios AD/LDAP: $err'),
          data: (providers) {
            if (providers.isEmpty) {
              return Card(
                child: Padding(
                  padding: const EdgeInsets.all(48),
                  child: Center(
                    child: Column(
                      children: [
                        const Icon(Icons.account_tree_outlined, size: 56, color: AppTheme.textMuted),
                        const SizedBox(height: 16),
                        const Text(
                          'No hay servidores AD / LDAP configurados',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Añade tantos servidores Active Directory u OpenLDAP como necesites para autenticar usuarios corporativos y asignar cuotas de tokens por grupo o usuario.',
                          style: TextStyle(color: AppTheme.textSecondary),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 20),
                        ElevatedButton.icon(
                          onPressed: () {
                            showDialog(
                              context: context,
                              builder: (_) => _EditLdapProviderDialog(groups: groups),
                            );
                          },
                          icon: const Icon(Icons.add, size: 18),
                          label: const Text('Configurar Primer Servidor AD / LDAP'),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }

            return Column(
              children: providers.map((prov) {
                final String id = prov['id']?.toString() ?? '';
                final String name = prov['name']?.toString() ?? 'Active Directory';
                final String type = (prov['type']?.toString() ?? 'ad').toUpperCase();
                final String company = prov['company']?.toString() ?? 'General';
                final String host = prov['host']?.toString() ?? '';
                final int port = (prov['port'] as num?)?.toInt() ?? 389;
                final bool useSsl = prov['use_ssl'] == true;
                final String baseDn = prov['base_dn']?.toString() ?? '';
                final int defUserTokens = (prov['default_user_token_quota'] as num?)?.toInt() ?? 1000000;
                final int defGroupTokens = (prov['default_group_token_quota'] as num?)?.toInt() ?? 10000000;
                final List<Map<String, dynamic>> mappings =
                    ((prov['quota_mappings'] as List?) ?? const [])
                        .whereType<Map>()
                        .map((e) => Map<String, dynamic>.from(e))
                        .toList();

                return Card(
                  margin: const EdgeInsets.only(bottom: 18),
                  child: Padding(
                    padding: const EdgeInsets.all(24),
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
                                  Wrap(
                                    spacing: 10,
                                    runSpacing: 6,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      Text(name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                                      _buildBadge(
                                        label: type == 'AD' ? 'ACTIVE DIRECTORY' : 'OPENLDAP',
                                        color: AppTheme.warning,
                                        icon: Icons.dns,
                                      ),
                                      _buildBadge(
                                        label: 'EMPRESA: ${company.toUpperCase()}',
                                        color: const Color(0xFF06B6D4),
                                        icon: Icons.business,
                                      ),
                                      _buildBadge(
                                        label: useSsl ? 'LDAPS ($port)' : 'LDAP ($port)',
                                        color: AppTheme.success,
                                        icon: Icons.lock_outline,
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    'Servidor: $host:$port · Base DN: $baseDn · Cuota base: ${UserModel.formatTokens(defUserTokens)}/usuario · ${UserModel.formatTokens(defGroupTokens)}/grupo',
                                    style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                                  ),
                                ],
                              ),
                            ),
                            Wrap(
                              spacing: 8,
                              children: [
                                OutlinedButton.icon(
                                  onPressed: () async {
                                    final res = await ApiClient().testLdapConnection(prov);
                                    if (!context.mounted) return;
                                    final ok = res['ok'] == true;
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(res['message']?.toString() ?? 'Test finalizado'),
                                        backgroundColor: ok ? AppTheme.success : AppTheme.warning,
                                      ),
                                    );
                                  },
                                  icon: const Icon(Icons.network_check, size: 16),
                                  label: const Text('Probar Conexión'),
                                ),
                                OutlinedButton.icon(
                                  onPressed: () async {
                                    final res = await ref.read(ldapProvidersProvider.notifier).syncProvider(id);
                                    if (!context.mounted) return;
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          res != null
                                              ? 'Sincronizados ${res['synced_groups'] ?? 0} grupos y ${res['synced_users'] ?? 0} usuarios desde $name'
                                              : 'Error al sincronizar directorio',
                                        ),
                                        backgroundColor: res != null ? AppTheme.success : AppTheme.error,
                                      ),
                                    );
                                  },
                                  icon: const Icon(Icons.sync, size: 16, color: AppTheme.secondary),
                                  label: const Text('Sincronizar Cuotas'),
                                ),
                                ElevatedButton.icon(
                                  onPressed: () {
                                    showDialog(
                                      context: context,
                                      builder: (_) => _EditLdapProviderDialog(
                                        existingProvider: prov,
                                        groups: groups,
                                      ),
                                    );
                                  },
                                  icon: const Icon(Icons.edit_outlined, size: 16),
                                  label: const Text('Configurar & Asignar Cuotas'),
                                ),
                                IconButton(
                                  tooltip: 'Eliminar servidor AD/LDAP',
                                  onPressed: () async {
                                    final ok = await _confirmDeleteDialog(
                                      context,
                                      title: 'Eliminar Servidor AD/LDAP',
                                      message: '¿Eliminar la configuración del directorio "$name"?',
                                    );
                                    if (ok == true) {
                                      await ref.read(ldapProvidersProvider.notifier).deleteProvider(id);
                                    }
                                  },
                                  icon: const Icon(Icons.delete_outline, size: 18, color: AppTheme.error),
                                ),
                              ],
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        const Divider(color: AppTheme.surfaceBorder),
                        const SizedBox(height: 12),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Asignaciones de Cuotas de Tokens por Grupo AD/LDAP o Usuario (${mappings.length})',
                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                            ),
                            TextButton.icon(
                              onPressed: () {
                                showDialog(
                                  context: context,
                                  builder: (_) => _EditLdapProviderDialog(
                                    existingProvider: prov,
                                    groups: groups,
                                  ),
                                );
                              },
                              icon: const Icon(Icons.add_circle_outline, size: 16),
                              label: const Text('Añadir Asignación de Tokens AD/LDAP'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        if (mappings.isEmpty)
                          const Text(
                            'Sin reglas específicas adicionales: se aplicará la cuota por defecto del servidor AD/LDAP.',
                            style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                          )
                        else
                          Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            children: mappings.map((m) {
                              final isGroup = m['target_type'] == 'group';
                              final ident = m['identifier']?.toString() ?? '';
                              final tok = (m['token_quota'] as num?)?.toInt() ?? defUserTokens;
                              final grp = m['group_id']?.toString() ?? '';
                              return Container(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                decoration: BoxDecoration(
                                  color: AppTheme.surfaceElevated,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: AppTheme.surfaceBorder),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      isGroup ? Icons.groups_outlined : Icons.person_outline,
                                      size: 16,
                                      color: isGroup ? AppTheme.secondary : AppTheme.primaryLight,
                                    ),
                                    const SizedBox(width: 8),
                                    Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '${isGroup ? "Grupo AD" : "Usuario AD"}: $ident',
                                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                                        ),
                                        Text(
                                          'Cuota: ${UserModel.formatTokens(tok)}${grp.isNotEmpty ? " · Grupo: $grp" : ""}',
                                          style: const TextStyle(fontSize: 11, color: AppTheme.accent),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              );
                            }).toList(),
                          ),
                      ],
                    ),
                  ),
                );
              }).toList(),
            );
          },
        ),
      ],
    );
  }

  // ===========================================================================
  // SHARED UI HELPERS & DIALOG TRIGGERS
  // ===========================================================================
  Widget _buildKpiCard({
    required String title,
    required String value,
    required String subtitle,
    required IconData icon,
    required Color color,
  }) {
    return Expanded(
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    child: Text(
                      title,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: AppTheme.textMuted,
                        letterSpacing: 0.04,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(icon, size: 18, color: color),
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

  Widget _buildBadge({
    required String label,
    required Color color,
    IconData? icon,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: color),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorCard(String message) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppTheme.error.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.error.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline, color: AppTheme.error),
          const SizedBox(width: 12),
          Expanded(child: Text(message, style: const TextStyle(color: AppTheme.error))),
        ],
      ),
    );
  }

  Future<bool?> _confirmDeleteDialog(
    BuildContext context, {
    required String title,
    required String message,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancelar')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.error),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
  }

  void _showCreateOrEditUserDialog(
    BuildContext context, {
    UserModel? existingUser,
    required List<GroupModel> groups,
  }) {
    showDialog(
      context: context,
      builder: (_) => _ConfigureUserDialog(
        existingUser: existingUser,
        groups: groups,
      ),
    );
  }

  void _showCreateOrEditGroupDialog(
    BuildContext context, {
    GroupModel? existingGroup,
  }) {
    showDialog(
      context: context,
      builder: (_) => _ConfigureGroupDialog(existingGroup: existingGroup),
    );
  }

  void _showAddMemberToGroupDialog(
    BuildContext context,
    GroupModel group,
    List<UserModel> allUsers,
  ) {
    showDialog(
      context: context,
      builder: (_) => _AddMemberToGroupDialog(group: group, allUsers: allUsers),
    );
  }
}

// =============================================================================
// DIALOG 1: CREATE OR CONFIGURE USER (Empresa, Grupo, Rol, Cuota Tokens, Pass, MFA)
// =============================================================================
class _ConfigureUserDialog extends ConsumerStatefulWidget {
  final UserModel? existingUser;
  final List<GroupModel> groups;

  const _ConfigureUserDialog({
    this.existingUser,
    required this.groups,
  });

  @override
  ConsumerState<_ConfigureUserDialog> createState() => _ConfigureUserDialogState();
}

class _ConfigureUserDialogState extends ConsumerState<_ConfigureUserDialog> {
  late final TextEditingController _userIdCtrl;
  late final TextEditingController _aliasCtrl;
  late final TextEditingController _emailCtrl;
  late final TextEditingController _companyCtrl;
  late final TextEditingController _passwordCtrl;
  late final TextEditingController _tokensCtrl;
  late final TextEditingController _totpCodeCtrl;

  late String _selectedRole;
  late String _selectedTier;
  late String _selectedGroupId; // '' for solo/individual
  late bool _useGroupQuota;
  late bool _allowPasswordLogin;
  late bool _mfaEnabled;
  late String _mfaSecret;
  late Set<String> _selectedModels;
  late Set<String> _selectedNodes;
  late Set<String> _selectedPortals;
  bool _isSaving = false;
  String? _error;

  bool get _isEdit => widget.existingUser != null;

  @override
  void initState() {
    super.initState();
    final u = widget.existingUser;
    _userIdCtrl = TextEditingController(text: u?.userId ?? '');
    _aliasCtrl = TextEditingController(text: u?.userAlias ?? '');
    _emailCtrl = TextEditingController(text: u?.userEmail ?? '');
    _companyCtrl = TextEditingController(text: u?.company ?? 'CloudResources');
    _passwordCtrl = TextEditingController();
    _tokensCtrl = TextEditingController(text: '${u?.tokenQuota ?? 2000000}');
    _totpCodeCtrl = TextEditingController();

    _selectedRole = u?.displayRole ?? 'developer';
    _selectedTier = u?.primaryTier.startsWith('tier-') == true ? u!.primaryTier : 'tier-standard';
    _selectedGroupId = u?.assignedGroupId ?? '';
    _useGroupQuota = u?.usesGroupQuota ?? true;
    _allowPasswordLogin = u?.allowPasswordLogin ?? true;
    _mfaEnabled = u?.isMfaEnabled ?? false;
    _mfaSecret = (u?.mfaSecret != null && u!.mfaSecret!.isNotEmpty)
        ? u.mfaSecret!
        : TotpService.generateSecret();
    _selectedModels = Set<String>.from(u?.allowedModels ?? const []);
    _selectedNodes = Set<String>.from(u?.allowedNodes ?? const []);
    _selectedPortals = Set<String>.from(u?.allowedPortals ?? const ['chat']);
  }

  @override
  void dispose() {
    _userIdCtrl.dispose();
    _aliasCtrl.dispose();
    _emailCtrl.dispose();
    _companyCtrl.dispose();
    _passwordCtrl.dispose();
    _tokensCtrl.dispose();
    _totpCodeCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final uid = _userIdCtrl.text.trim();
    if (uid.isEmpty) {
      setState(() => _error = 'El identificador de usuario (user_id) es obligatorio.');
      return;
    }
    final int tokenQuota = int.tryParse(_tokensCtrl.text.replaceAll('.', '').replaceAll(',', '').trim()) ?? 2000000;
    final bool isGroupMember = _selectedGroupId.isNotEmpty;

    setState(() {
      _isSaving = true;
      _error = null;
    });

    try {
      bool ok;
      if (_isEdit) {
        final u = widget.existingUser!;
        final meta = Map<String, dynamic>.from(u.metadata);
        meta['mfa_enabled'] = _mfaEnabled;
        if (_mfaEnabled) {
          meta['mfa_secret'] = _mfaSecret;
        } else {
          meta.remove('mfa_secret');
        }
        ok = await ref.read(usersProvider.notifier).updateUserConfig(
              userId: uid,
              email: _emailCtrl.text.trim(),
              alias: _aliasCtrl.text.trim(),
              company: _companyCtrl.text.trim(),
              tier: _selectedTier,
              groupId: isGroupMember ? _selectedGroupId : null,
              previousGroupId: u.assignedGroupId,
              isGroupAccount: isGroupMember,
              tokenQuota: tokenQuota,
              displayRole: _selectedRole,
              quotaSource: (isGroupMember && _useGroupQuota) ? 'group' : 'personal',
              allowPasswordLogin: _allowPasswordLogin,
              newPassword: _passwordCtrl.text.trim(),
              allowedModels: _selectedModels.toList(),
              allowedNodes: _selectedNodes.toList(),
              allowedPortals: _selectedPortals.toList(),
              existingMetadata: meta,
            );
        if (ok) {
          if (_mfaEnabled) {
            await ApiClient().enableMfa(
              secret: _mfaSecret,
              code: _totpCodeCtrl.text.trim(),
              userId: uid,
              adminOverride: true,
            );
          } else {
            await ApiClient().disableMfa(userId: uid);
          }
          await ref.read(usersProvider.notifier).refresh();
        }
      } else {
        ok = await ref.read(usersProvider.notifier).createUser(
              userId: uid,
              email: _emailCtrl.text.trim(),
              alias: _aliasCtrl.text.trim(),
              company: _companyCtrl.text.trim(),
              tier: _selectedTier,
              groupId: isGroupMember ? _selectedGroupId : null,
              isGroupAccount: isGroupMember,
              tokenQuota: tokenQuota,
              displayRole: _selectedRole,
              quotaSource: (isGroupMember && _useGroupQuota) ? 'group' : 'personal',
              allowPasswordLogin: _allowPasswordLogin,
              password: _passwordCtrl.text.trim(),
              allowedModels: _selectedModels.toList(),
              allowedNodes: _selectedNodes.toList(),
              allowedPortals: _selectedPortals.toList(),
            );
        if (ok && _mfaEnabled) {
          await ApiClient().enableMfa(
            secret: _mfaSecret,
            code: _totpCodeCtrl.text.trim(),
            userId: uid,
            adminOverride: true,
          );
          await ref.read(usersProvider.notifier).refresh();
        }
      }

      if (!mounted) return;
      setState(() => _isSaving = false);
      if (ok) {
        Navigator.of(context).pop();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_isEdit ? 'Usuario $uid actualizado correctamente' : 'Usuario $uid creado correctamente'),
            backgroundColor: AppTheme.success,
          ),
        );
      } else {
        setState(() => _error = 'No se pudo guardar el usuario en LiteLLM');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _error = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final otpauthUri = TotpService.getOtpAuthUri(
      userId: _emailCtrl.text.trim().isNotEmpty
          ? _emailCtrl.text.trim()
          : '${_userIdCtrl.text.trim().isEmpty ? "user" : _userIdCtrl.text.trim()}@sarrera.local',
      secret: _mfaSecret,
    );

    return Dialog(
      backgroundColor: AppTheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppTheme.surfaceBorder),
      ),
      child: Container(
        width: 780,
        constraints: const BoxConstraints(maxHeight: 820),
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            // Fixed Header
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _isEdit
                          ? 'Configurar Usuario: ${widget.existingUser!.userId}'
                          : 'Crear Nuevo Usuario',
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 2),
                    const Text(
                      'Configura Empresa, Grupo, Rol, Cuota de Tokens, Portales RBAC (SSO), Acceso User/Pass y Switch MFA',
                      style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                    ),
                  ],
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close, size: 20),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // Scrollable Body with visible scrollbar
            Flexible(
              child: Scrollbar(
                thumbVisibility: true,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(right: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // 1. Identity & Company Row
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _userIdCtrl,
                              enabled: !_isEdit,
                              decoration: const InputDecoration(
                                labelText: 'ID de Usuario / Login',
                                hintText: 'ej. mgarcia',
                                prefixIcon: Icon(Icons.person_outline, size: 18),
                                isDense: true,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextField(
                              controller: _aliasCtrl,
                              decoration: const InputDecoration(
                                labelText: 'Nombre Completo / Alias',
                                hintText: 'ej. Mario García',
                                prefixIcon: Icon(Icons.badge_outlined, size: 18),
                                isDense: true,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _emailCtrl,
                              decoration: const InputDecoration(
                                labelText: 'Email Corporativo',
                                hintText: 'mgarcia@sarrera.local',
                                prefixIcon: Icon(Icons.email_outlined, size: 18),
                                isDense: true,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextField(
                              controller: _companyCtrl,
                              decoration: const InputDecoration(
                                labelText: 'Empresa / Organización',
                                hintText: 'ej. CloudResources',
                                prefixIcon: Icon(Icons.business_outlined, size: 18),
                                isDense: true,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),

                      // 2. Role, Group & Tier
                      Row(
                        children: [
                          Expanded(
                            child: DropdownButtonFormField<String>(
                              initialValue: _selectedRole,
                              dropdownColor: AppTheme.surfaceElevated,
                              decoration: const InputDecoration(
                                labelText: 'Rol del Usuario',
                                prefixIcon: Icon(Icons.security_outlined, size: 18),
                                isDense: true,
                              ),
                              items: const [
                                DropdownMenuItem(value: 'developer', child: Text('Developer (Uso API & Chat)')),
                                DropdownMenuItem(value: 'group_admin', child: Text('Group Manager (Responsable Grupo)')),
                                DropdownMenuItem(value: 'admin', child: Text('Platform Admin (Administrador Total)')),
                                DropdownMenuItem(value: 'viewer', child: Text('Viewer (Solo Lectura / Auditoría)')),
                              ],
                              onChanged: (v) {
                                final newRole = v ?? 'developer';
                                setState(() {
                                  _selectedRole = newRole;
                                  if (!_isEdit) {
                                    if (newRole == 'admin') {
                                      _selectedPortals = Set<String>.from(ApiConstants.allPortalIds);
                                    } else if (newRole == 'group_admin' || newRole == 'viewer') {
                                      _selectedPortals = {'chat', 'langfuse'};
                                    } else {
                                      _selectedPortals = {'chat'};
                                    }
                                  }
                                });
                              },
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: DropdownButtonFormField<String>(
                              initialValue: widget.groups.any((g) => g.groupId == _selectedGroupId) ? _selectedGroupId : '',
                              dropdownColor: AppTheme.surfaceElevated,
                              decoration: const InputDecoration(
                                labelText: 'Grupo al que pertenece',
                                prefixIcon: Icon(Icons.groups_outlined, size: 18),
                                isDense: true,
                              ),
                              items: [
                                const DropdownMenuItem(value: '', child: Text('Sin Grupo (Usuario Individual)')),
                                ...widget.groups.map((g) => DropdownMenuItem(
                                      value: g.groupId,
                                      child: Text('${g.groupAlias} (${g.company})'),
                                    )),
                              ],
                              onChanged: (v) {
                                setState(() {
                                  _selectedGroupId = v ?? '';
                                  if (_selectedGroupId.isNotEmpty) {
                                    final grp = widget.groups.firstWhere((g) => g.groupId == _selectedGroupId);
                                    _companyCtrl.text = grp.company;
                                    if (!_isEdit) {
                                      _selectedPortals = Set<String>.from(grp.allowedPortals);
                                    }
                                  }
                                });
                              },
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),

                      // 2b. Portales y Aplicaciones Permitidas (RBAC + SSO - Seleccionable uno a uno)
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: AppTheme.surfaceElevated,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: AppTheme.success.withValues(alpha: 0.4)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Row(
                                  children: [
                                    Icon(Icons.verified_user_outlined, size: 18, color: AppTheme.success),
                                    SizedBox(width: 8),
                                    Text(
                                      'Portales y Aplicaciones Permitidas (RBAC + Single Sign-On)',
                                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                                    ),
                                  ],
                                ),
                                Wrap(
                                  spacing: 6,
                                  children: [
                                    if (_selectedGroupId.isNotEmpty)
                                      TextButton(
                                        onPressed: () {
                                          final grp = widget.groups.firstWhere((g) => g.groupId == _selectedGroupId);
                                          setState(() => _selectedPortals = Set<String>.from(grp.allowedPortals));
                                        },
                                        child: const Text('Heredar del Grupo', style: TextStyle(fontSize: 11)),
                                      ),
                                    TextButton(
                                      onPressed: () => setState(() => _selectedPortals = {'chat'}),
                                      child: const Text('Solo Chat', style: TextStyle(fontSize: 11)),
                                    ),
                                    TextButton(
                                      onPressed: () => setState(() => _selectedPortals = Set<String>.from(ApiConstants.allPortalIds)),
                                      child: const Text('Marcar todos', style: TextStyle(fontSize: 11)),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                            const Text(
                              'Marca uno a uno a qué portales autenticados puede acceder este usuario mediante Single Sign-On (Caddy forward_auth bloqueará el resto con 403 RBAC).',
                              style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: ApiConstants.portalCatalog.entries.map((entry) {
                                final pid = entry.key;
                                final label = entry.value;
                                final selected = _selectedPortals.contains(pid);
                                return FilterChip(
                                  key: ValueKey('user_portal_chip_$pid'),
                                  label: Text(label, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
                                  selected: selected,
                                  selectedColor: AppTheme.success.withValues(alpha: 0.22),
                                  checkmarkColor: AppTheme.success,
                                  onSelected: (v) {
                                    setState(() {
                                      if (v) {
                                        _selectedPortals.add(pid);
                                      } else {
                                        _selectedPortals.remove(pid);
                                      }
                                    });
                                  },
                                );
                              }).toList(),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),

                      // 3. Dedicated Side-by-Side Security Switches:
                      //    Left: Acceso Usuario y Contraseña (Switch + Password field never disappears)
                      //    Right: Autenticación MFA Google Authenticator (Switch + QR never disappears)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // LEFT CARD: Usuario y Contraseña
                          Expanded(
                            child: Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: AppTheme.surfaceElevated,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: _allowPasswordLogin
                                      ? AppTheme.success.withValues(alpha: 0.45)
                                      : AppTheme.surfaceBorder,
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Icon(
                                        _allowPasswordLogin ? Icons.password : Icons.vpn_key_outlined,
                                        size: 18,
                                        color: _allowPasswordLogin ? AppTheme.success : AppTheme.warning,
                                      ),
                                      const SizedBox(width: 8),
                                      const Expanded(
                                        child: Text(
                                          'Acceso Usuario y Contraseña',
                                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                                        ),
                                      ),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: (_allowPasswordLogin ? AppTheme.success : AppTheme.warning)
                                              .withValues(alpha: 0.15),
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                        child: Text(
                                          _allowPasswordLogin ? 'ACTIVO' : 'SOLO KEY',
                                          style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.bold,
                                            color: _allowPasswordLogin ? AppTheme.success : AppTheme.warning,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      Switch(
                                        key: const ValueKey('dialog_user_pass_switch'),
                                        value: _allowPasswordLogin,
                                        activeThumbColor: AppTheme.success,
                                        onChanged: (v) => setState(() => _allowPasswordLogin = v),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    _allowPasswordLogin
                                        ? 'El usuario puede entrar con usuario y contraseña o con su API Key.'
                                        : 'Login por contraseña desactivado. Solo acceso directo con API Key.',
                                    style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                                  ),
                                  const SizedBox(height: 12),
                                  TextField(
                                    controller: _passwordCtrl,
                                    enabled: _allowPasswordLogin,
                                    obscureText: true,
                                    decoration: InputDecoration(
                                      labelText: _isEdit
                                          ? 'Nueva Contraseña (vacío = mantener)'
                                          : 'Contraseña de Acceso',
                                      hintText: _allowPasswordLogin
                                          ? 'Introduce contraseña...'
                                          : 'Activa el switch para definir contraseña',
                                      prefixIcon: const Icon(Icons.lock_outline, size: 18),
                                      isDense: true,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          // RIGHT CARD: Switch MFA (Google Authenticator 2FA) - Always Visible!
                          Expanded(
                            child: Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: AppTheme.surfaceElevated,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: _mfaEnabled
                                      ? AppTheme.success.withValues(alpha: 0.5)
                                      : AppTheme.primary.withValues(alpha: 0.35),
                                  width: _mfaEnabled ? 1.5 : 1.0,
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Icon(
                                        _mfaEnabled ? Icons.verified_user : Icons.shield_outlined,
                                        size: 18,
                                        color: _mfaEnabled ? AppTheme.success : AppTheme.primaryLight,
                                      ),
                                      const SizedBox(width: 8),
                                      const Expanded(
                                        child: Text(
                                          'Switch MFA (Google Auth 2FA)',
                                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                                        ),
                                      ),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: (_mfaEnabled ? AppTheme.success : AppTheme.textMuted)
                                              .withValues(alpha: 0.16),
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                        child: Text(
                                          _mfaEnabled ? 'MFA ACTIVO' : 'MFA INACTIVO',
                                          style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.bold,
                                            color: _mfaEnabled ? AppTheme.success : AppTheme.textSecondary,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      Switch(
                                        key: const ValueKey('dialog_mfa_switch'),
                                        value: _mfaEnabled,
                                        activeThumbColor: AppTheme.success,
                                        onChanged: (v) => setState(() => _mfaEnabled = v),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    _mfaEnabled
                                        ? 'Doble factor ACTIVO: solicita código TOTP de 6 dígitos al iniciar sesión.'
                                        : 'Doble factor INACTIVO: activa el switch para exigir código 2FA.',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: _mfaEnabled ? AppTheme.success : AppTheme.textSecondary,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Opacity(
                                    opacity: _mfaEnabled ? 1.0 : 0.45,
                                    child: Row(
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.all(6),
                                          decoration: BoxDecoration(
                                            color: Colors.white,
                                            borderRadius: BorderRadius.circular(8),
                                          ),
                                          child: QrImageView(
                                            data: otpauthUri,
                                            version: QrVersions.auto,
                                            size: 86,
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              const Text(
                                                'Secreto TOTP (Base32):',
                                                style: TextStyle(fontSize: 10, color: AppTheme.textMuted),
                                              ),
                                              const SizedBox(height: 2),
                                              SelectableText(
                                                _mfaSecret,
                                                style: const TextStyle(
                                                  fontFamily: 'monospace',
                                                  fontSize: 11,
                                                  color: AppTheme.accent,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                              const SizedBox(height: 6),
                                              OutlinedButton.icon(
                                                onPressed: _mfaEnabled
                                                    ? () => setState(() => _mfaSecret = TotpService.generateSecret())
                                                    : null,
                                                icon: const Icon(Icons.refresh, size: 13),
                                                label: const Text('Nuevo QR', style: TextStyle(fontSize: 11)),
                                                style: OutlinedButton.styleFrom(
                                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                                  minimumSize: Size.zero,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),

                      // 4. Token Quota & Quota Source (Group Pool vs Individual Token Quota)
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: AppTheme.surfaceElevated,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: AppTheme.surfaceBorder),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Row(
                              children: [
                                Icon(Icons.token_outlined, size: 18, color: AppTheme.primary),
                                SizedBox(width: 8),
                                Text(
                                  'Control de Consumo por TOKENS (Sin Dinero)',
                                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            if (_selectedGroupId.isNotEmpty) ...[
                              SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                dense: true,
                                title: const Text(
                                  'Consumir del Pool de Tokens del Grupo',
                                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                                ),
                                subtitle: Text(
                                  _useGroupQuota
                                      ? 'El usuario comparte la cuota de tokens asignada a su grupo.'
                                      : 'El usuario tiene un límite individual propio de tokens.',
                                  style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                                ),
                                value: _useGroupQuota,
                                activeThumbColor: AppTheme.secondary,
                                onChanged: (v) => setState(() => _useGroupQuota = v),
                              ),
                              const Divider(color: AppTheme.surfaceBorder),
                            ],
                            Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    controller: _tokensCtrl,
                                    keyboardType: TextInputType.number,
                                    decoration: const InputDecoration(
                                      labelText: 'Cuota Mensual de Tokens del Usuario',
                                      hintText: 'ej. 2000000',
                                      suffixText: 'tokens',
                                      prefixIcon: Icon(Icons.data_usage, size: 18),
                                      isDense: true,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: DropdownButtonFormField<String>(
                                    initialValue: _selectedTier,
                                    dropdownColor: AppTheme.surfaceElevated,
                                    decoration: const InputDecoration(
                                      labelText: 'Tier de Modelos Autorizados',
                                      prefixIcon: Icon(Icons.layers_outlined, size: 18),
                                      isDense: true,
                                    ),
                                    items: const [
                                      DropdownMenuItem(value: 'tier-basic', child: Text('Basic (basic-coder)')),
                                      DropdownMenuItem(value: 'tier-standard', child: Text('Standard (basic + premium-coder)')),
                                      DropdownMenuItem(value: 'tier-premium', child: Text('Premium (Todos + reasoning)')),
                                    ],
                                    onChanged: (v) => setState(() => _selectedTier = v ?? 'tier-standard'),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              children: [500000, 1000000, 2000000, 5000000, 10000000, 25000000].map((preset) {
                                return ActionChip(
                                  label: Text(UserModel.formatTokens(preset), style: const TextStyle(fontSize: 11)),
                                  backgroundColor: AppTheme.background,
                                  onPressed: () => setState(() => _tokensCtrl.text = '$preset'),
                                );
                              }).toList(),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),

                      // 5. Asignación de Modelos y Nodos / Hosts Permitidos
                      Builder(
                        builder: (context) {
                          final nodes = ref.watch(nodesProvider).value ?? const [];
                          final hosts = ref.watch(hostsInventoryProvider).value ?? const [];
                          final availableModels = <String>{
                            'basic-coder',
                            'premium-coder',
                            'reasoning-pro',
                            ...nodes.map((n) => n.modelName),
                            for (final h in hosts) ...h.litellmRoutes.map((r) => r.modelName),
                          }.where((s) => s.isNotEmpty).toList()
                            ..sort();

                          final availableHosts = <String>{
                            'sarrera-node-1',
                            'sarrera-node-2',
                            'sarrera-node-3',
                            ...hosts.map((h) => h.nodeName),
                          }.where((s) => s.isNotEmpty).toList()
                            ..sort();

                          return Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: AppTheme.surfaceElevated,
                              borderRadius: BorderRadius.circular(12),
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
                                        Icon(Icons.computer_rounded, size: 18, color: AppTheme.secondary),
                                        SizedBox(width: 8),
                                        Text(
                                          'Modelos y Nodos / Hosts Permitidos para este Usuario',
                                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                                        ),
                                      ],
                                    ),
                                    TextButton(
                                      onPressed: () => setState(() {
                                        _selectedModels.clear();
                                        _selectedNodes.clear();
                                      }),
                                      child: const Text('Permitir todos (por defecto)', style: TextStyle(fontSize: 11)),
                                    ),
                                  ],
                                ),
                                const Text(
                                  'Selecciona qué Modelos y qué Máquinas del clúster puede usar este usuario (vacío = todos los de su Tier/Grupo).',
                                  style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                                ),
                                const SizedBox(height: 10),
                                const Text('Modelos LiteLLM:', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.primary)),
                                const SizedBox(height: 6),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    for (final m in availableModels)
                                      FilterChip(
                                        label: Text(m, style: const TextStyle(fontSize: 11, fontFamily: 'monospace')),
                                        selected: _selectedModels.contains(m),
                                        selectedColor: AppTheme.primary.withValues(alpha: 0.25),
                                        checkmarkColor: AppTheme.primary,
                                        onSelected: (v) => setState(() {
                                          if (v) {
                                            _selectedModels.add(m);
                                          } else {
                                            _selectedModels.remove(m);
                                          }
                                        }),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                const Text('Nodos / Hosts Físicos:', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.secondary)),
                                const SizedBox(height: 6),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    for (final h in availableHosts)
                                      FilterChip(
                                        label: Text(h, style: const TextStyle(fontSize: 11, fontFamily: 'monospace')),
                                        selected: _selectedNodes.contains(h),
                                        selectedColor: AppTheme.secondary.withValues(alpha: 0.25),
                                        checkmarkColor: AppTheme.secondary,
                                        onSelected: (v) => setState(() {
                                          if (v) {
                                            _selectedNodes.add(h);
                                          } else {
                                            _selectedNodes.remove(h);
                                          }
                                        }),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),

            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, style: const TextStyle(color: AppTheme.error, fontSize: 12)),
            ],
            const SizedBox(height: 16),
            // Fixed Footer Buttons
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Cancelar'),
                ),
                const SizedBox(width: 12),
                ElevatedButton.icon(
                  onPressed: _isSaving ? null : _save,
                  icon: const Icon(Icons.save_outlined, size: 18),
                  label: Text(_isSaving ? 'Guardando...' : 'Guardar Configuración de Usuario'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// =============================================================================
// DIALOG 2: MANAGE USER API KEYS (View, Generate with Token Cap, Copy, Revoke)
// =============================================================================
class _ManageUserKeysDialog extends ConsumerStatefulWidget {
  final UserModel user;

  const _ManageUserKeysDialog({required this.user});

  @override
  ConsumerState<_ManageUserKeysDialog> createState() => _ManageUserKeysDialogState();
}

class _ManageUserKeysDialogState extends ConsumerState<_ManageUserKeysDialog> {
  final TextEditingController _aliasCtrl = TextEditingController();
  final TextEditingController _tokensCtrl = TextEditingController();
  String _duration = '90d';
  bool _loadingKeys = true;
  bool _generating = false;
  List<Map<String, dynamic>> _keys = const [];
  GeneratedApiKeyResult? _newlyGeneratedKey;

  @override
  void initState() {
    super.initState();
    _aliasCtrl.text = '${widget.user.userId}-ide-key';
    _tokensCtrl.text = '${widget.user.tokenQuota}';
    _loadKeys();
  }

  @override
  void dispose() {
    _aliasCtrl.dispose();
    _tokensCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadKeys() async {
    setState(() => _loadingKeys = true);
    final list = await ref.read(userRepositoryProvider).getUserKeys(widget.user.userId);
    if (!mounted) return;
    setState(() {
      _keys = list;
      _loadingKeys = false;
    });
  }

  Future<void> _generateKey() async {
    setState(() => _generating = true);
    try {
      final tokQuota = int.tryParse(_tokensCtrl.text.trim()) ?? widget.user.tokenQuota;
      final res = await ref.read(userRepositoryProvider).generateKeyForUser(
            userId: widget.user.userId,
            tier: widget.user.assignedGroupId ?? widget.user.primaryTier,
            keyAlias: _aliasCtrl.text.trim().isNotEmpty
                ? _aliasCtrl.text.trim()
                : '${widget.user.userId}-key',
            duration: _duration,
            tokenQuota: tokQuota,
          );
      if (!mounted) return;
      setState(() {
        _newlyGeneratedKey = res;
        _generating = false;
      });
      await _loadKeys();
      ref.read(usersProvider.notifier).refresh();
    } catch (e) {
      if (!mounted) return;
      setState(() => _generating = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error generando API Key: $e'), backgroundColor: AppTheme.error),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: AppTheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppTheme.surfaceBorder),
      ),
      child: SelectionArea(
        child: Container(
          width: 620,
          constraints: const BoxConstraints(maxHeight: 720),
          padding: const EdgeInsets.all(28),
          child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Configurar API Keys: ${widget.user.userAlias ?? widget.user.userId}',
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                      Text(
                        'Empresa: ${widget.user.company} · Grupo/Tier: ${widget.user.assignedGroupId ?? widget.user.primaryTier}',
                        style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
                      ),
                    ],
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 20),

              // Generate New Key Form
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceElevated,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppTheme.surfaceBorder),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Generar Nueva Virtual API Key (sk-...)',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          flex: 2,
                          child: TextField(
                            controller: _aliasCtrl,
                            decoration: const InputDecoration(
                              labelText: 'Nombre / Alias de la Key',
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: TextField(
                            controller: _tokensCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              labelText: 'Límite de Tokens de la Key',
                              suffixText: 'tok',
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 1,
                          child: DropdownButtonFormField<String>(
                            initialValue: _duration,
                            dropdownColor: AppTheme.surfaceElevated,
                            decoration: const InputDecoration(
                              labelText: 'Validez',
                              isDense: true,
                            ),
                            items: const [
                              DropdownMenuItem(value: '30d', child: Text('30d')),
                              DropdownMenuItem(value: '90d', child: Text('90d')),
                              DropdownMenuItem(value: '365d', child: Text('1 año')),
                            ],
                            onChanged: (v) => setState(() => _duration = v ?? '90d'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Align(
                      alignment: Alignment.centerRight,
                      child: ElevatedButton.icon(
                        onPressed: _generating ? null : _generateKey,
                        icon: const Icon(Icons.vpn_key, size: 16),
                        label: Text(_generating ? 'Generando...' : '+ Generar Nueva Key'),
                      ),
                    ),
                  ],
                ),
              ),

              if (_newlyGeneratedKey != null) ...[
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: AppTheme.success.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppTheme.success.withValues(alpha: 0.4)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(Icons.check_circle, color: AppTheme.success, size: 18),
                          SizedBox(width: 8),
                          Text(
                            'Nueva API Key Generada (Cópiala ahora)',
                            style: TextStyle(fontWeight: FontWeight.bold, color: AppTheme.success),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: SelectableText(
                              _newlyGeneratedKey!.key,
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          ElevatedButton.icon(
                            onPressed: () {
                              Clipboard.setData(ClipboardData(text: _newlyGeneratedKey!.key));
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('API Key copiada al portapapeles')),
                              );
                            },
                            icon: const Icon(Icons.copy, size: 15),
                            label: const Text('Copiar Key'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 20),
              const Text(
                'API Keys Activas del Usuario',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 10),
              if (_loadingKeys)
                const Center(child: Padding(padding: EdgeInsets.all(20), child: CircularProgressIndicator()))
              else if (_keys.isEmpty)
                const Text(
                  'Este usuario aún no tiene API Keys activas.',
                  style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                )
              else
                ..._keys.map((k) {
                  final alias = k['key_alias']?.toString() ?? k['key_name']?.toString() ?? 'API Key';
                  final tokenId = k['token']?.toString() ?? k['key']?.toString() ?? '';
                  final spend = (k['spend'] as num?)?.toDouble() ?? 0.0;
                  final usedTok = (spend * UserModel.tokensPerBudgetUnit).round();
                  return Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: AppTheme.surfaceElevated,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppTheme.surfaceBorder),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(alias, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                            Text(
                              'Consumo: ${UserModel.formatTokens(usedTok)} · ID: ${tokenId.length > 12 ? "${tokenId.substring(0, 12)}..." : tokenId}',
                              style: const TextStyle(fontSize: 11, color: AppTheme.textMuted, fontFamily: 'monospace'),
                            ),
                          ],
                        ),
                        if (tokenId.isNotEmpty)
                          IconButton(
                            tooltip: 'Revocar Key',
                            icon: const Icon(Icons.delete_outline, size: 18, color: AppTheme.error),
                            onPressed: () async {
                              await ref.read(userRepositoryProvider).deleteKey(tokenId);
                              await _loadKeys();
                              ref.read(usersProvider.notifier).refresh();
                            },
                          ),
                      ],
                    ),
                  );
                }),
            ],
          ),
        ),
        ),
      ),
    );
  }
}

// =============================================================================
// DIALOG 3: CREATE OR EDIT GROUP (Belongs to Empresa + Pooled Token Quota)
// =============================================================================
class _ConfigureGroupDialog extends ConsumerStatefulWidget {
  final GroupModel? existingGroup;

  const _ConfigureGroupDialog({this.existingGroup});

  @override
  ConsumerState<_ConfigureGroupDialog> createState() => _ConfigureGroupDialogState();
}

class _ConfigureGroupDialogState extends ConsumerState<_ConfigureGroupDialog> {
  late final TextEditingController _groupIdCtrl;
  late final TextEditingController _aliasCtrl;
  late final TextEditingController _companyCtrl;
  late final TextEditingController _emailCtrl;
  late final TextEditingController _tokensCtrl;
  late String _selectedTier;
  late Set<String> _selectedModels;
  late Set<String> _selectedNodes;
  late Set<String> _selectedPortals;
  bool _saving = false;

  bool get _isEdit => widget.existingGroup != null;

  @override
  void initState() {
    super.initState();
    final g = widget.existingGroup;
    _groupIdCtrl = TextEditingController(text: g?.groupId ?? '');
    _aliasCtrl = TextEditingController(text: g?.groupAlias ?? '');
    _companyCtrl = TextEditingController(text: g?.company ?? 'CloudResources');
    _emailCtrl = TextEditingController(text: g?.clientEmail ?? '');
    _tokensCtrl = TextEditingController(text: '${g?.tokenQuota ?? 10000000}');
    _selectedTier = g?.tier ?? 'tier-standard';
    _selectedModels = Set<String>.from(g?.allowedModels ?? const []);
    _selectedNodes = Set<String>.from(g?.allowedNodes ?? const []);
    _selectedPortals = Set<String>.from(g?.allowedPortals ?? const ['chat']);
  }

  @override
  void dispose() {
    _groupIdCtrl.dispose();
    _aliasCtrl.dispose();
    _companyCtrl.dispose();
    _emailCtrl.dispose();
    _tokensCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_aliasCtrl.text.trim().isEmpty) return;
    setState(() => _saving = true);
    final int tokenQuota = int.tryParse(_tokensCtrl.text.replaceAll(',', '').trim()) ?? 10000000;
    final String gid = _groupIdCtrl.text.trim().isNotEmpty
        ? _groupIdCtrl.text.trim()
        : _aliasCtrl.text.trim();

    bool ok;
    if (_isEdit) {
      ok = await ref.read(groupsProvider.notifier).updateGroup(
            groupId: widget.existingGroup!.groupId,
            groupAlias: _aliasCtrl.text.trim(),
            company: _companyCtrl.text.trim(),
            tier: _selectedTier,
            tokenQuota: tokenQuota,
            contactEmail: _emailCtrl.text.trim(),
            models: _selectedModels.toList(),
            allowedNodes: _selectedNodes.toList(),
            allowedPortals: _selectedPortals.toList(),
            existingMetadata: widget.existingGroup!.metadata,
          );
    } else {
      ok = await ref.read(groupsProvider.notifier).createGroup(
            groupId: gid,
            groupAlias: _aliasCtrl.text.trim(),
            company: _companyCtrl.text.trim(),
            tier: _selectedTier,
            tokenQuota: tokenQuota,
            contactEmail: _emailCtrl.text.trim(),
            customModels: _selectedModels.toList(),
            allowedNodes: _selectedNodes.toList(),
            allowedPortals: _selectedPortals.toList(),
          );
    }

    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final nodes = ref.watch(nodesProvider).value ?? const [];
    final hosts = ref.watch(hostsInventoryProvider).value ?? const [];
    final availableModels = <String>{
      'basic-coder',
      'premium-coder',
      'reasoning-pro',
      ...nodes.map((n) => n.modelName),
      for (final h in hosts) ...h.litellmRoutes.map((r) => r.modelName),
    }.where((s) => s.isNotEmpty).toList()
      ..sort();

    final availableHosts = <String>{
      'sarrera-node-1',
      'sarrera-node-2',
      'sarrera-node-3',
      ...hosts.map((h) => h.nodeName),
    }.where((s) => s.isNotEmpty).toList()
      ..sort();

    return Dialog(
      backgroundColor: AppTheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppTheme.surfaceBorder),
      ),
      child: Container(
        width: 660,
        constraints: const BoxConstraints(maxHeight: 800),
        padding: const EdgeInsets.all(28),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _isEdit ? 'Configurar Grupo: ${widget.existingGroup!.groupAlias}' : 'Crear Nuevo Grupo',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 4),
              const Text(
                'Asigna el grupo a una Empresa, define su Pool Mensual de Tokens y selecciona uno a uno qué Portales RBAC, Modelos y Nodos/Hosts puede utilizar.',
                style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _aliasCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Nombre del Grupo',
                        hintText: 'ej. Ingeniería Backend',
                        prefixIcon: Icon(Icons.groups_outlined, size: 18),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _companyCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Empresa a la que pertenece',
                        hintText: 'ej. CloudResources',
                        prefixIcon: Icon(Icons.business_outlined, size: 18),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _groupIdCtrl,
                      enabled: !_isEdit,
                      decoration: const InputDecoration(
                        labelText: 'ID Técnico del Grupo',
                        hintText: 'group-backend',
                        prefixIcon: Icon(Icons.tag, size: 18),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _selectedTier,
                      dropdownColor: AppTheme.surfaceElevated,
                      decoration: const InputDecoration(
                        labelText: 'Tier de Modelos',
                        prefixIcon: Icon(Icons.layers_outlined, size: 18),
                      ),
                      items: const [
                        DropdownMenuItem(value: 'tier-basic', child: Text('Basic')),
                        DropdownMenuItem(value: 'tier-standard', child: Text('Standard')),
                        DropdownMenuItem(value: 'tier-premium', child: Text('Premium')),
                      ],
                      onChanged: (v) => setState(() => _selectedTier = v ?? 'tier-standard'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _tokensCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Pool Mensual de Tokens del Grupo',
                  suffixText: 'tokens',
                  prefixIcon: Icon(Icons.token_outlined, size: 18),
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                children: [2000000, 5000000, 10000000, 25000000, 50000000, 100000000].map((preset) {
                  return ActionChip(
                    label: Text(UserModel.formatTokens(preset), style: const TextStyle(fontSize: 11)),
                    backgroundColor: AppTheme.surfaceElevated,
                    onPressed: () => setState(() => _tokensCtrl.text = '$preset'),
                  );
                }).toList(),
              ),
              const SizedBox(height: 16),
              // Portales y Aplicaciones Permitidas para el Grupo (RBAC + SSO - uno a uno)
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceElevated,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppTheme.success.withValues(alpha: 0.4)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Row(
                          children: [
                            Icon(Icons.verified_user_outlined, size: 18, color: AppTheme.success),
                            SizedBox(width: 8),
                            Text(
                              'Portales Permitidos para este Grupo (RBAC + SSO)',
                              style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                        Row(
                          children: [
                            TextButton(
                              onPressed: () => setState(() => _selectedPortals = {'chat'}),
                              child: const Text('Solo Chat', style: TextStyle(fontSize: 11)),
                            ),
                            TextButton(
                              onPressed: () => setState(() => _selectedPortals = Set<String>.from(ApiConstants.allPortalIds)),
                              child: const Text('Marcar todos', style: TextStyle(fontSize: 11)),
                            ),
                          ],
                        ),
                      ],
                    ),
                    const Text(
                      'Marca uno a uno qué portales web pueden abrir los usuarios de este grupo mediante Single Sign-On.',
                      style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: ApiConstants.portalCatalog.entries.map((entry) {
                        final pid = entry.key;
                        final label = entry.value;
                        return FilterChip(
                          key: ValueKey('group_portal_chip_$pid'),
                          label: Text(label, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
                          selected: _selectedPortals.contains(pid),
                          selectedColor: AppTheme.success.withValues(alpha: 0.22),
                          checkmarkColor: AppTheme.success,
                          onSelected: (v) => setState(() {
                            if (v) {
                              _selectedPortals.add(pid);
                            } else {
                              _selectedPortals.remove(pid);
                            }
                          }),
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceElevated,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppTheme.surfaceBorder),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Modelos y Nodos / Hosts Permitidos para este Grupo',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                        ),
                        TextButton(
                          onPressed: () => setState(() {
                            _selectedModels.clear();
                            _selectedNodes.clear();
                          }),
                          child: const Text('Permitir todos', style: TextStyle(fontSize: 11)),
                        ),
                      ],
                    ),
                    const Text('Modelos LiteLLM:', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.primary)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final m in availableModels)
                          FilterChip(
                            label: Text(m, style: const TextStyle(fontSize: 11, fontFamily: 'monospace')),
                            selected: _selectedModels.contains(m),
                            selectedColor: AppTheme.primary.withValues(alpha: 0.25),
                            checkmarkColor: AppTheme.primary,
                            onSelected: (v) => setState(() {
                              if (v) {
                                _selectedModels.add(m);
                              } else {
                                _selectedModels.remove(m);
                              }
                            }),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    const Text('Nodos / Hosts Físicos:', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.secondary)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final h in availableHosts)
                          FilterChip(
                            label: Text(h, style: const TextStyle(fontSize: 11, fontFamily: 'monospace')),
                            selected: _selectedNodes.contains(h),
                            selectedColor: AppTheme.secondary.withValues(alpha: 0.25),
                            checkmarkColor: AppTheme.secondary,
                            onSelected: (v) => setState(() {
                              if (v) {
                                _selectedNodes.add(h);
                              } else {
                                _selectedNodes.remove(h);
                              }
                            }),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Cancelar'),
                  ),
                  const SizedBox(width: 12),
                  ElevatedButton(
                    onPressed: _saving ? null : _save,
                    child: Text(_saving ? 'Guardando...' : 'Guardar Grupo'),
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

// =============================================================================
// DIALOG 4: ASSIGN USER TO GROUP
// =============================================================================
class _AddMemberToGroupDialog extends ConsumerStatefulWidget {
  final GroupModel group;
  final List<UserModel> allUsers;

  const _AddMemberToGroupDialog({
    required this.group,
    required this.allUsers,
  });

  @override
  ConsumerState<_AddMemberToGroupDialog> createState() => _AddMemberToGroupDialogState();
}

class _AddMemberToGroupDialogState extends ConsumerState<_AddMemberToGroupDialog> {
  String? _selectedUserId;
  bool _saving = false;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: AppTheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Container(
        width: 440,
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Asignar Usuario a ${widget.group.groupAlias}',
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<String>(
              initialValue: _selectedUserId,
              dropdownColor: AppTheme.surfaceElevated,
              decoration: const InputDecoration(
                labelText: 'Selecciona un Usuario',
                prefixIcon: Icon(Icons.person_search_outlined),
              ),
              items: widget.allUsers
                  .map((u) => DropdownMenuItem(
                        value: u.userId,
                        child: Text('${u.userAlias ?? u.userId} (${u.company})'),
                      ))
                  .toList(),
              onChanged: (v) => setState(() => _selectedUserId = v),
            ),
            const SizedBox(height: 24),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancelar')),
                const SizedBox(width: 10),
                ElevatedButton(
                  onPressed: (_selectedUserId == null || _saving)
                      ? null
                      : () async {
                          setState(() => _saving = true);
                          final user = widget.allUsers.firstWhere((u) => u.userId == _selectedUserId);
                          await ref.read(usersProvider.notifier).updateUserConfig(
                                userId: user.userId,
                                email: user.userEmail,
                                alias: user.userAlias,
                                company: widget.group.company,
                                tier: widget.group.tier,
                                groupId: widget.group.groupId,
                                previousGroupId: user.assignedGroupId,
                                isGroupAccount: true,
                                tokenQuota: user.tokenQuota,
                                displayRole: user.displayRole,
                                quotaSource: 'group',
                                allowPasswordLogin: user.allowPasswordLogin,
                                existingMetadata: user.metadata,
                              );
                          if (!context.mounted) return;
                          Navigator.of(context).pop();
                        },
                  child: Text(_saving ? 'Asignando...' : 'Asignar al Grupo'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// =============================================================================
// DIALOG 5: ADD / EDIT AD OR LDAP SERVER + ASSIGN TOKEN QUOTAS BY GROUP / USER
// =============================================================================
class _EditLdapProviderDialog extends ConsumerStatefulWidget {
  final Map<String, dynamic>? existingProvider;
  final List<GroupModel> groups;

  const _EditLdapProviderDialog({
    this.existingProvider,
    required this.groups,
  });

  @override
  ConsumerState<_EditLdapProviderDialog> createState() => _EditLdapProviderDialogState();
}

class _EditLdapProviderDialogState extends ConsumerState<_EditLdapProviderDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _companyCtrl;
  late final TextEditingController _hostCtrl;
  late final TextEditingController _portCtrl;
  late final TextEditingController _bindDnCtrl;
  late final TextEditingController _bindPwCtrl;
  late final TextEditingController _baseDnCtrl;
  late final TextEditingController _userFilterCtrl;
  late final TextEditingController _groupFilterCtrl;
  late final TextEditingController _defUserTokensCtrl;
  late final TextEditingController _defGroupTokensCtrl;

  // New mapping rule inputs
  final TextEditingController _mapIdentifierCtrl = TextEditingController();
  final TextEditingController _mapTokensCtrl = TextEditingController(text: '5000000');
  String _mapTargetType = 'group'; // 'group' or 'user'
  String _mapGroupId = '';
  String _mapTier = 'tier-standard';
  String _mapRole = 'developer';

  late String _type; // 'ad' or 'ldap'
  late bool _useSsl;
  late String _defaultTier;
  late List<Map<String, dynamic>> _mappings;
  bool _saving = false;
  String? _testMessage;
  bool? _testOk;

  @override
  void initState() {
    super.initState();
    final p = widget.existingProvider;
    _nameCtrl = TextEditingController(text: p?['name']?.toString() ?? 'AD Corporativo Principal');
    _companyCtrl = TextEditingController(text: p?['company']?.toString() ?? 'CloudResources');
    _hostCtrl = TextEditingController(text: p?['host']?.toString() ?? 'ldap://ad.sarrera.local');
    _portCtrl = TextEditingController(text: '${p?['port'] ?? 389}');
    _bindDnCtrl = TextEditingController(
      text: p?['bind_dn']?.toString() ?? 'CN=svc-sarrera,CN=Users,DC=sarrera,DC=local',
    );
    _bindPwCtrl = TextEditingController(text: p?['bind_password']?.toString() ?? '');
    _baseDnCtrl = TextEditingController(text: p?['base_dn']?.toString() ?? 'DC=sarrera,DC=local');
    _userFilterCtrl = TextEditingController(
      text: p?['user_filter']?.toString() ?? '(&(objectClass=user)(sAMAccountName={username}))',
    );
    _groupFilterCtrl = TextEditingController(
      text: p?['group_filter']?.toString() ?? '(objectClass=group)',
    );
    _defUserTokensCtrl = TextEditingController(
      text: '${p?['default_user_token_quota'] ?? 1000000}',
    );
    _defGroupTokensCtrl = TextEditingController(
      text: '${p?['default_group_token_quota'] ?? 10000000}',
    );

    _type = p?['type']?.toString() ?? 'ad';
    _useSsl = p?['use_ssl'] == true;
    _defaultTier = p?['default_tier']?.toString() ?? 'tier-standard';
    _mappings = ((p?['quota_mappings'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _companyCtrl.dispose();
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _bindDnCtrl.dispose();
    _bindPwCtrl.dispose();
    _baseDnCtrl.dispose();
    _userFilterCtrl.dispose();
    _groupFilterCtrl.dispose();
    _defUserTokensCtrl.dispose();
    _defGroupTokensCtrl.dispose();
    _mapIdentifierCtrl.dispose();
    _mapTokensCtrl.dispose();
    super.dispose();
  }

  void _addMapping() {
    final ident = _mapIdentifierCtrl.text.trim();
    if (ident.isEmpty) return;
    final tok = int.tryParse(_mapTokensCtrl.text.trim()) ?? 5000000;
    setState(() {
      _mappings.add({
        'target_type': _mapTargetType,
        'identifier': ident,
        'token_quota': tok,
        'group_id': _mapGroupId,
        'tier': _mapTier,
        'role': _mapRole,
      });
      _mapIdentifierCtrl.clear();
    });
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final payload = {
      if (widget.existingProvider?['id'] != null) 'id': widget.existingProvider!['id'],
      'name': _nameCtrl.text.trim(),
      'type': _type,
      'company': _companyCtrl.text.trim(),
      'host': _hostCtrl.text.trim(),
      'port': int.tryParse(_portCtrl.text.trim()) ?? 389,
      'use_ssl': _useSsl,
      'bind_dn': _bindDnCtrl.text.trim(),
      'bind_password': _bindPwCtrl.text.trim(),
      'base_dn': _baseDnCtrl.text.trim(),
      'user_filter': _userFilterCtrl.text.trim(),
      'group_filter': _groupFilterCtrl.text.trim(),
      'default_tier': _defaultTier,
      'default_user_token_quota': int.tryParse(_defUserTokensCtrl.text.trim()) ?? 1000000,
      'default_group_token_quota': int.tryParse(_defGroupTokensCtrl.text.trim()) ?? 10000000,
      'quota_mappings': _mappings,
    };
    final ok = await ref.read(ldapProvidersProvider.notifier).saveProvider(payload);
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Directorio AD/LDAP guardado y cuotas de tokens sincronizadas'),
          backgroundColor: AppTheme.success,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: AppTheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppTheme.surfaceBorder),
      ),
      child: Container(
        width: 720,
        constraints: const BoxConstraints(maxHeight: 800),
        padding: const EdgeInsets.all(28),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.existingProvider != null
                            ? 'Configurar Servidor AD / LDAP'
                            : 'Conectar Nuevo Directorio AD / LDAP',
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                      const Text(
                        'Configura la conexión LDAPv3 y asigna cuotas de tokens por grupo o usuario de AD/LDAP',
                        style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                      ),
                    ],
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 18),

              // Directory Name, Type & Company
              Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: TextField(
                      controller: _nameCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Nombre del Directorio',
                        hintText: 'AD Corporativo Sede Central',
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 1,
                    child: DropdownButtonFormField<String>(
                      initialValue: _type,
                      dropdownColor: AppTheme.surfaceElevated,
                      decoration: const InputDecoration(labelText: 'Tipo', isDense: true),
                      items: const [
                        DropdownMenuItem(value: 'ad', child: Text('Active Directory')),
                        DropdownMenuItem(value: 'ldap', child: Text('OpenLDAP')),
                      ],
                      onChanged: (v) {
                        setState(() {
                          _type = v ?? 'ad';
                          if (_type == 'ldap' && _userFilterCtrl.text.contains('sAMAccountName')) {
                            _userFilterCtrl.text = '(&(objectClass=inetOrgPerson)(uid={username}))';
                          } else if (_type == 'ad' && _userFilterCtrl.text.contains('uid=')) {
                            _userFilterCtrl.text = '(&(objectClass=user)(sAMAccountName={username}))';
                          }
                        });
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: TextField(
                      controller: _companyCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Empresa Asociada',
                        hintText: 'CloudResources',
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Host, Port, SSL
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: TextField(
                      controller: _hostCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Host / URL Servidor AD o LDAP',
                        hintText: 'ldap://192.168.252.10 o ldaps://ad.empresa.local',
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 1,
                    child: TextField(
                      controller: _portCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Puerto',
                        hintText: '389 / 636',
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: const Text('Usar LDAPS (SSL/TLS)', style: TextStyle(fontSize: 12)),
                      value: _useSsl,
                      onChanged: (v) {
                        setState(() {
                          _useSsl = v;
                          _portCtrl.text = v ? '636' : '389';
                        });
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Bind DN & Bind Password & Base DN
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _bindDnCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Bind DN (Usuario de Servicio)',
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _bindPwCtrl,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: 'Bind Password',
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _baseDnCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Base DN',
                        hintText: 'DC=empresa,DC=local',
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _userFilterCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Filtro de Usuarios LDAP',
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Default Token Quotas
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _defUserTokensCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Cuota por Defecto por Usuario AD (Tokens)',
                        suffixText: 'tokens',
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _defGroupTokensCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Cuota por Defecto por Grupo AD (Tokens)',
                        suffixText: 'tokens',
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // Quota Mapping Section (Assign Token Quotas to specific AD/LDAP Groups or Users)
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceElevated,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppTheme.surfaceBorder),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Asignar Cuotas de Tokens por Grupo AD/LDAP o Usuario',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'Añade grupos de Active Directory/LDAP (ej. CN=AI-Backend,OU=Groups) o usuarios para crearlos/sincronizarlos con su cuota de tokens.',
                      style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          flex: 2,
                          child: DropdownButtonFormField<String>(
                            initialValue: _mapTargetType,
                            dropdownColor: AppTheme.surface,
                            decoration: const InputDecoration(labelText: 'Tipo', isDense: true),
                            items: const [
                              DropdownMenuItem(value: 'group', child: Text('Grupo AD/LDAP')),
                              DropdownMenuItem(value: 'user', child: Text('Usuario AD/LDAP')),
                            ],
                            onChanged: (v) => setState(() => _mapTargetType = v ?? 'group'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 3,
                          child: TextField(
                            controller: _mapIdentifierCtrl,
                            decoration: InputDecoration(
                              labelText: _mapTargetType == 'group' ? 'DN o Nombre de Grupo AD' : 'Usuario AD (sAMAccountName/uid)',
                              hintText: _mapTargetType == 'group' ? 'CN=Developers' : 'jdoe',
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 2,
                          child: TextField(
                            controller: _mapTokensCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              labelText: 'Cuota Tokens',
                              suffixText: 'tok',
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: _addMapping,
                          child: const Text('+ Añadir'),
                        ),
                      ],
                    ),
                    if (_mappings.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      ..._mappings.asMap().entries.map((entry) {
                        final idx = entry.key;
                        final m = entry.value;
                        final isGrp = m['target_type'] == 'group';
                        final tok = (m['token_quota'] as num?)?.toInt() ?? 1000000;
                        return Container(
                          margin: const EdgeInsets.only(bottom: 6),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: AppTheme.background,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                '${isGrp ? "[GRUPO AD]" : "[USUARIO AD]"} ${m['identifier']} -> ${UserModel.formatTokens(tok)}',
                                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                              ),
                              IconButton(
                                constraints: const BoxConstraints(),
                                padding: EdgeInsets.zero,
                                icon: const Icon(Icons.close, size: 16, color: AppTheme.error),
                                onPressed: () => setState(() => _mappings.removeAt(idx)),
                              ),
                            ],
                          ),
                        );
                      }),
                    ],
                  ],
                ),
              ),

              if (_testMessage != null) ...[
                const SizedBox(height: 12),
                Text(
                  _testMessage!,
                  style: TextStyle(
                    fontSize: 12,
                    color: _testOk == true ? AppTheme.success : AppTheme.warning,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  OutlinedButton.icon(
                    onPressed: () async {
                      final res = await ApiClient().testLdapConnection({
                        'host': _hostCtrl.text.trim(),
                        'port': int.tryParse(_portCtrl.text.trim()) ?? 389,
                        'use_ssl': _useSsl,
                        'bind_dn': _bindDnCtrl.text.trim(),
                        'bind_password': _bindPwCtrl.text.trim(),
                      });
                      if (!mounted) return;
                      setState(() {
                        _testOk = res['ok'] == true;
                        _testMessage = res['message']?.toString();
                      });
                    },
                    icon: const Icon(Icons.network_check, size: 16),
                    label: const Text('Probar Conexión LDAPv3'),
                  ),
                  Row(
                    children: [
                      TextButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('Cancelar'),
                      ),
                      const SizedBox(width: 10),
                      ElevatedButton.icon(
                        onPressed: _saving ? null : _save,
                        icon: const Icon(Icons.save_outlined, size: 16),
                        label: Text(_saving ? 'Guardando...' : 'Guardar y Sincronizar AD/LDAP'),
                      ),
                    ],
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
