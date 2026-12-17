import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../network/api_client.dart';
import '../../features/tiers/domain/tier_model.dart';
import '../../features/tiers/data/tier_repository.dart';
import '../../features/users/domain/user_model.dart';
import '../../features/users/domain/group_model.dart';
import '../../features/users/data/user_repository.dart';
import '../../features/users/data/group_repository.dart';
import '../../features/nodes/domain/node_model.dart';
import '../../features/nodes/data/node_repository.dart';
import '../../features/guardrails/data/guardrails_repository.dart';
import '../../features/router/data/router_repository.dart';
import '../../features/agents/data/agents_repository.dart';

enum UserRole { guest, developer, admin }

// --- AUTH STATE ---
class AuthState {
  final bool isAuthenticated;
  final UserRole role;
  final String? token;
  final String? userId;
  final String? userAlias;
  final String? userEmail;
  final String? company;
  final String? teamId;
  final double spend;
  final double? maxBudget;
  final int usedTokens;
  final int tokenQuota;
  final List<String> allowedModels;
  final List<String> allowedPortals;
  final int rpmLimit;
  final int tpmLimit;
  final String? keyAlias;
  final String? error;
  final String? groupAlias;
  final double? groupSpend;
  final double? groupMaxBudget;
  final int? groupUsedTokens;
  final int? groupTokenQuota;
  final bool isGroupMember;
  final bool mfaRequired;
  final bool mfaEnabled;

  const AuthState({
    this.isAuthenticated = false,
    this.role = UserRole.guest,
    this.token,
    this.userId,
    this.userAlias,
    this.userEmail,
    this.company,
    this.teamId,
    this.spend = 0.0,
    this.maxBudget,
    this.usedTokens = 0,
    this.tokenQuota = 2000000,
    this.allowedModels = const [],
    this.allowedPortals = const ['chat'],
    this.rpmLimit = 60,
    this.tpmLimit = 30000,
    this.keyAlias,
    this.error,
    this.groupAlias,
    this.groupSpend,
    this.groupMaxBudget,
    this.groupUsedTokens,
    this.groupTokenQuota,
    this.isGroupMember = false,
    this.mfaRequired = false,
    this.mfaEnabled = false,
  });

  bool get isAdmin => role == UserRole.admin;
  bool get isDeveloper => role == UserRole.developer;
  bool get isGuest => role == UserRole.guest;

  String? get username => userId ?? (isAdmin ? 'Administrator' : null);

  double get budgetProgressPercentage {
    if (tokenQuota <= 0) return 0.0;
    return ((usedTokens / tokenQuota) * 100.0).clamp(0.0, 100.0);
  }

  double get groupBudgetProgressPercentage {
    if (groupTokenQuota == null || groupTokenQuota! <= 0) return 0.0;
    return (((groupUsedTokens ?? 0) / groupTokenQuota!) * 100.0).clamp(0.0, 100.0);
  }

  AuthState copyWith({
    bool? isAuthenticated,
    UserRole? role,
    String? token,
    String? userId,
    String? userAlias,
    String? userEmail,
    String? company,
    String? teamId,
    double? spend,
    double? maxBudget,
    int? usedTokens,
    int? tokenQuota,
    List<String>? allowedModels,
    List<String>? allowedPortals,
    int? rpmLimit,
    int? tpmLimit,
    String? keyAlias,
    String? error,
    String? groupAlias,
    double? groupSpend,
    double? groupMaxBudget,
    int? groupUsedTokens,
    int? groupTokenQuota,
    bool? isGroupMember,
    bool? mfaRequired,
    bool? mfaEnabled,
  }) {
    return AuthState(
      isAuthenticated: isAuthenticated ?? this.isAuthenticated,
      role: role ?? this.role,
      token: token ?? this.token,
      userId: userId ?? this.userId,
      userAlias: userAlias ?? this.userAlias,
      userEmail: userEmail ?? this.userEmail,
      company: company ?? this.company,
      teamId: teamId ?? this.teamId,
      spend: spend ?? this.spend,
      maxBudget: maxBudget ?? this.maxBudget,
      usedTokens: usedTokens ?? this.usedTokens,
      tokenQuota: tokenQuota ?? this.tokenQuota,
      allowedModels: allowedModels ?? this.allowedModels,
      allowedPortals: allowedPortals ?? this.allowedPortals,
      rpmLimit: rpmLimit ?? this.rpmLimit,
      tpmLimit: tpmLimit ?? this.tpmLimit,
      keyAlias: keyAlias ?? this.keyAlias,
      error: error,
      groupAlias: groupAlias ?? this.groupAlias,
      groupSpend: groupSpend ?? this.groupSpend,
      groupMaxBudget: groupMaxBudget ?? this.groupMaxBudget,
      groupUsedTokens: groupUsedTokens ?? this.groupUsedTokens,
      groupTokenQuota: groupTokenQuota ?? this.groupTokenQuota,
      isGroupMember: isGroupMember ?? this.isGroupMember,
      mfaRequired: mfaRequired ?? false,
      mfaEnabled: mfaEnabled ?? this.mfaEnabled,
    );
  }
}

class AuthNotifier extends Notifier<AuthState> {
  final ApiClient _client = ApiClient();

  @override
  AuthState build() {
    final token = _client.adminToken;
    final storedRole = _client.storedRole;
    if (token == null || token.isEmpty || (storedRole != 'admin' && storedRole != 'user')) {
      if (token != null) _client.clearToken();
      return const AuthState();
    }

    Future.microtask(_restoreSession);

    if (storedRole == 'admin') {
      return AuthState(
        isAuthenticated: true,
        role: UserRole.admin,
        token: token,
        userId: 'admin',
        userAlias: 'Platform Administrator',
        allowedPortals: const ['chat', 'langfuse', 'litellm', 'ollama', 'minio', 'prometheus', 'discovery'],
      );
    }
    return AuthState(isAuthenticated: true, role: UserRole.developer, token: token);
  }

  List<String> _extractPortals(Map<String, dynamic>? identity, {bool isAdmin = false}) {
    final raw = identity?['allowed_portals'];
    if (raw is List) {
      final list = raw.map((e) => e.toString().trim().toLowerCase()).where((s) => s.isNotEmpty).toList();
      if (list.isNotEmpty) return list;
    }
    if (isAdmin) {
      return const ['chat', 'langfuse', 'litellm', 'ollama', 'minio', 'prometheus', 'discovery'];
    }
    return const ['chat'];
  }

  Future<void> _restoreSession() async {
    final token = _client.adminToken;
    if (token == null) return;
    Map<String, dynamic>? session;
    try {
      session = await _client.fetchSession();
    } catch (_) {
      return;
    }
    final expectedRole = _client.storedRole;
    if (session == null || session['role'] != expectedRole) {
      _client.clearToken();
      state = const AuthState();
      return;
    }
    final mfaActive = session['mfa'] == true;
    if (expectedRole == 'admin') {
      state = state.copyWith(
        userId: session['sub']?.toString() ?? 'admin',
        userAlias: session['name']?.toString() ?? 'Platform Administrator',
        userEmail: session['email']?.toString() ?? 'admin@sarrera.local',
        mfaEnabled: mfaActive,
        allowedPortals: _extractPortals(session, isAdmin: true),
      );
    } else if (expectedRole == 'user') {
      await _loadDeveloperProfile(token, fallbackIdentity: session, mfaEnabled: mfaActive);
    }
  }

  void setMfaEnabled(bool enabled) {
    state = state.copyWith(mfaEnabled: enabled);
  }

  Future<bool> login(String username, String password, {String? otp}) async {
    return loginAdmin(password.trim(), username: username.trim(), otp: otp);
  }

  Future<bool> loginAdmin(String passwordOrKey, {String? username, String? otp}) async {
    final cred = passwordOrKey.trim();
    final user = (username ?? 'admin').trim();
    if (cred.isEmpty) {
      state = const AuthState(error: 'Introduce tu contraseña de administrador');
      return false;
    }

    final result = await _client.createSession(
      '',
      username: user.isEmpty ? 'admin' : user,
      password: cred,
      otp: otp,
    );
    if (!result.success || result.identity['role'] != 'admin') {
      _client.clearToken();
      state = AuthState(
        mfaRequired: result.mfaRequired,
        error: result.mfaRequired
            ? (otp == null || otp.isEmpty
                ? 'Introduce el código de 6 dígitos de Google Authenticator'
                : 'Código MFA de Google Authenticator inválido')
            : (result.success
                ? 'Esta cuenta no tiene permisos de administrador'
                : (result.error ?? 'Usuario o contraseña incorrectos')),
      );
      return false;
    }

    final gatewayToken = result.identity['token']?.toString() ?? cred;
    _client.setToken(gatewayToken, role: 'admin');
    state = AuthState(
      isAuthenticated: true,
      role: UserRole.admin,
      token: gatewayToken,
      userId: result.identity['sub']?.toString() ?? 'admin',
      userAlias: result.identity['name']?.toString() ?? 'Platform Administrator',
      userEmail: result.identity['email']?.toString() ?? 'admin@sarrera.local',
      mfaEnabled: result.identity['mfa'] == true,
      allowedPortals: _extractPortals(result.identity, isAdmin: true),
    );
    ref.invalidate(nodesProvider);
    return true;
  }

  Future<bool> loginDeveloper(String apiKeyOrPassword, {String? username, String? otp}) async {
    final cred = apiKeyOrPassword.trim();
    final user = (username ?? '').trim();
    if (cred.isEmpty) {
      state = AuthState(
        error: user.isNotEmpty
            ? 'Introduce tu contraseña o Virtual API Key'
            : 'Introduce tu Virtual API Key (sk-...) o tu usuario y contraseña',
      );
      return false;
    }

    final result = user.isNotEmpty
        ? await _client.createSession('', username: user, password: cred, otp: otp)
        : await _client.createSession(cred, otp: otp);
    if (!result.success) {
      _client.clearToken();
      state = AuthState(
        mfaRequired: result.mfaRequired,
        error: result.mfaRequired
            ? (otp == null || otp.isEmpty
                ? 'Introduce el código de 6 dígitos de Google Authenticator'
                : 'Código MFA de Google Authenticator inválido')
            : (result.error ?? 'Credenciales no válidas o caducadas.'),
      );
      return false;
    }
    if (result.identity['role'] == 'admin') {
      final gatewayToken = result.identity['token']?.toString() ?? cred;
      _client.setToken(gatewayToken, role: 'admin');
      state = AuthState(
        isAuthenticated: true,
        role: UserRole.admin,
        token: gatewayToken,
        userId: result.identity['sub']?.toString() ?? 'admin',
        userAlias: result.identity['name']?.toString() ?? 'Platform Administrator',
        userEmail: result.identity['email']?.toString() ?? 'admin@sarrera.local',
        mfaEnabled: result.identity['mfa'] == true,
        allowedPortals: _extractPortals(result.identity, isAdmin: true),
      );
      ref.invalidate(nodesProvider);
      return true;
    }

    final effectiveKey = result.identity['token']?.toString() ?? cred;
    final mfaActive = result.identity['mfa'] == true;
    _client.setToken(effectiveKey, role: 'user');
    final ok = await _loadDeveloperProfile(
      effectiveKey,
      fallbackIdentity: result.identity,
      mfaEnabled: mfaActive,
    );
    if (!ok) {
      await _client.destroySession();
      _client.clearToken();
      state = const AuthState(
        error: 'No se pudo cargar el perfil del desarrollador. Consulta con el administrador.',
      );
    }
    return ok;
  }

  Future<bool> _loadDeveloperProfile(
    String key, {
    Map<String, dynamic>? fallbackIdentity,
    bool mfaEnabled = false,
  }) async {
    try {
      Map<String, dynamic> info = {};
      if (key.startsWith('sk-')) {
        final response = await _client.dio.get(
          '/admin/litellm/key/info',
          options: Options(
            headers: {'Authorization': 'Bearer $key'},
          ),
        );
        if (response.statusCode == 200 && response.data != null) {
          info = response.data['info'] as Map<String, dynamic>? ?? {};
        }
      }

      if (info.isEmpty && fallbackIdentity == null) return false;

      final userId = info['user_id']?.toString() ?? fallbackIdentity?['sub']?.toString() ?? 'developer';
      final teamId = info['team_id']?.toString() ?? fallbackIdentity?['team_id']?.toString() ?? 'tier-standard';
      final spend = (info['spend'] as num?)?.toDouble() ?? 0.0;
      final keyAlias = info['key_alias']?.toString() ?? fallbackIdentity?['name']?.toString() ?? 'Developer Key';
      final userEmail = fallbackIdentity?['email']?.toString() ?? '$userId@sarrera.local';
      final meta = info['metadata'] as Map<String, dynamic>? ?? {};
      final company = meta['company']?.toString() ?? 'General';

      List<String> models = ['basic-coder'];
      List<String> portals = _extractPortals(fallbackIdentity, isAdmin: false);
      if (meta['allowed_portals'] is List) {
        portals = (meta['allowed_portals'] as List).map((e) => e.toString().trim().toLowerCase()).toList();
      }
      double maxBudget = 20.0;
      int tokenQuota = (meta['token_quota'] as num?)?.toInt() ?? 2000000;
      int usedTokens = (spend * UserModel.tokensPerBudgetUnit).round();
      int rpm = 60;
      int tpm = 30000;

      final bool isGroup = teamId.startsWith('group-');
      String? groupAlias;
      double? groupSpend;
      double? groupMaxBudget;
      int? groupUsedTokens;
      int? groupTokenQuota;

      if (isGroup) {
        try {
          final groupRes = await _client.dio.get(
            '/admin/litellm/team/info',
            queryParameters: {'team_id': teamId},
          );
          if (groupRes.statusCode == 200 && groupRes.data != null) {
            final tInfo = groupRes.data['team_info'] as Map<String, dynamic>? ?? {};
            final tMeta = tInfo['metadata'] as Map<String, dynamic>? ?? {};
            groupAlias = tInfo['team_alias']?.toString() ?? teamId;
            groupSpend = (tInfo['spend'] as num?)?.toDouble() ?? 0.0;
            groupMaxBudget = (tInfo['max_budget'] as num?)?.toDouble();
            groupUsedTokens = ((groupSpend ?? 0.0) * UserModel.tokensPerBudgetUnit).round();
            groupTokenQuota = (tMeta['token_quota'] as num?)?.toInt() ??
                (groupMaxBudget != null ? (groupMaxBudget * UserModel.tokensPerBudgetUnit).round() : 10000000);
            if (tInfo['models'] is List) {
              models = (tInfo['models'] as List).map((e) => e.toString()).toList();
            }
            if (meta['allowed_portals'] == null && tMeta['allowed_portals'] is List) {
              portals = (tMeta['allowed_portals'] as List).map((e) => e.toString().trim().toLowerCase()).toList();
            }
            rpm = (tInfo['rpm_limit'] as num?)?.toInt() ?? rpm;
            tpm = (tInfo['tpm_limit'] as num?)?.toInt() ?? tpm;
          }
        } catch (_) {
          groupAlias = teamId;
        }
      } else if (teamId == 'tier-premium') {
        models = ['basic-coder', 'premium-coder', 'premium-reasoning'];
        maxBudget = 100.0;
        tokenQuota = 10000000;
        rpm = 180;
        tpm = 120000;
      } else if (teamId == 'tier-standard') {
        models = ['basic-coder', 'premium-coder'];
        maxBudget = 50.0;
        tokenQuota = 5000000;
        rpm = 120;
        tpm = 60000;
      } else if (teamId == 'tier-basic') {
        models = ['basic-coder'];
        maxBudget = 15.0;
        tokenQuota = 1500000;
        rpm = 60;
        tpm = 30000;
      }

      state = AuthState(
        isAuthenticated: true,
        role: UserRole.developer,
        token: key,
        userId: userId,
        userAlias: keyAlias,
        userEmail: userEmail,
        company: company,
        teamId: teamId,
        spend: spend,
        maxBudget: maxBudget,
        usedTokens: usedTokens,
        tokenQuota: tokenQuota,
        allowedModels: models,
        allowedPortals: portals,
        rpmLimit: rpm,
        tpmLimit: tpm,
        keyAlias: keyAlias,
        groupAlias: groupAlias,
        groupSpend: groupSpend,
        groupMaxBudget: groupMaxBudget,
        groupUsedTokens: groupUsedTokens,
        groupTokenQuota: groupTokenQuota,
        isGroupMember: isGroup,
        mfaEnabled: mfaEnabled,
      );
      return true;
    } catch (e) {
      debugPrint('Failed to load developer profile: $e');
      return false;
    }
  }

  Future<void> logout() async {
    await _client.destroySession();
    _client.clearToken();
    state = const AuthState(isAuthenticated: false, role: UserRole.guest);
  }
}

final authProvider = NotifierProvider<AuthNotifier, AuthState>(AuthNotifier.new);

// --- REPOSITORIES ---
final tierRepositoryProvider = Provider((ref) => TierRepository());
final userRepositoryProvider = Provider((ref) => UserRepository());
final groupRepositoryProvider = Provider((ref) => GroupRepository());
final nodeRepositoryProvider = Provider((ref) => NodeRepository());

// --- TIERS STATE ---
final tiersProvider = AsyncNotifierProvider<TiersNotifier, List<TierModel>>(() {
  return TiersNotifier();
});

class TiersNotifier extends AsyncNotifier<List<TierModel>> {
  @override
  Future<List<TierModel>> build() async {
    final repo = ref.watch(tierRepositoryProvider);
    return repo.getTiers();
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() => ref.read(tierRepositoryProvider).getTiers());
  }

  Future<bool> updateTier({
    required String teamId,
    required int tokenQuota,
    required int rpmLimit,
    required int tpmLimit,
    required List<String> models,
    Map<String, dynamic>? existingMetadata,
  }) async {
    final success = await ref.read(tierRepositoryProvider).updateTierQuota(
          teamId: teamId,
          tokenQuota: tokenQuota,
          rpmLimit: rpmLimit,
          tpmLimit: tpmLimit,
          models: models,
          existingMetadata: existingMetadata,
        );
    if (success) {
      await refresh();
    }
    return success;
  }
}

// --- GROUPS STATE ---
final groupsProvider = AsyncNotifierProvider<GroupsNotifier, List<GroupModel>>(() {
  return GroupsNotifier();
});

class GroupsNotifier extends AsyncNotifier<List<GroupModel>> {
  @override
  Future<List<GroupModel>> build() async {
    final repo = ref.watch(groupRepositoryProvider);
    return repo.getGroups();
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() => ref.read(groupRepositoryProvider).getGroups());
  }

  Future<bool> createGroup({
    required String groupId,
    required String groupAlias,
    String company = 'General',
    required String tier,
    required int tokenQuota,
    int? rpmLimit,
    int? tpmLimit,
    String? contactEmail,
    List<String>? customModels,
    List<String> allowedNodes = const [],
    List<String> allowedPortals = const ['chat'],
  }) async {
    final success = await ref.read(groupRepositoryProvider).createGroup(
          groupId: groupId,
          groupAlias: groupAlias,
          company: company,
          tier: tier,
          tokenQuota: tokenQuota,
          rpmLimit: rpmLimit,
          tpmLimit: tpmLimit,
          contactEmail: contactEmail,
          customModels: customModels,
          allowedNodes: allowedNodes,
          allowedPortals: allowedPortals,
        );
    if (success) {
      await refresh();
    }
    return success;
  }

  Future<bool> updateGroup({
    required String groupId,
    required String groupAlias,
    required String company,
    required String tier,
    required int tokenQuota,
    int? rpmLimit,
    int? tpmLimit,
    String? contactEmail,
    List<String>? models,
    List<String>? allowedNodes,
    List<String>? allowedPortals,
    Map<String, dynamic>? existingMetadata,
  }) async {
    final success = await ref.read(groupRepositoryProvider).updateGroup(
          groupId: groupId,
          groupAlias: groupAlias,
          company: company,
          tier: tier,
          tokenQuota: tokenQuota,
          rpmLimit: rpmLimit,
          tpmLimit: tpmLimit,
          contactEmail: contactEmail,
          models: models,
          allowedNodes: allowedNodes,
          allowedPortals: allowedPortals,
          existingMetadata: existingMetadata,
        );
    if (success) {
      await refresh();
    }
    return success;
  }

  Future<bool> updateGroupModelAndNodeAccess({
    required String groupId,
    required List<String> allowedModels,
    required List<String> allowedNodes,
    List<String>? allowedPortals,
    Map<String, dynamic>? existingMetadata,
  }) async {
    final success = await ref.read(groupRepositoryProvider).updateGroupModelAndNodeAccess(
          groupId: groupId,
          allowedModels: allowedModels,
          allowedNodes: allowedNodes,
          allowedPortals: allowedPortals,
          existingMetadata: existingMetadata,
        );
    if (success) {
      await refresh();
    }
    return success;
  }

  Future<bool> deleteGroup(String groupId) async {
    final success = await ref.read(groupRepositoryProvider).deleteGroup(groupId);
    if (success) {
      await refresh();
      ref.read(usersProvider.notifier).refresh();
    }
    return success;
  }

  Future<bool> addMember({
    required String groupId,
    required String userId,
    String role = 'user',
    int? tokenQuota,
  }) async {
    final success = await ref.read(groupRepositoryProvider).addMemberToGroup(
          groupId: groupId,
          userId: userId,
          role: role,
          tokenQuota: tokenQuota,
        );
    if (success) {
      await refresh();
      ref.read(usersProvider.notifier).refresh();
    }
    return success;
  }

  Future<bool> removeMember({
    required String groupId,
    required String userId,
  }) async {
    final success = await ref.read(groupRepositoryProvider).removeMemberFromGroup(
          groupId: groupId,
          userId: userId,
        );
    if (success) {
      await refresh();
      ref.read(usersProvider.notifier).refresh();
    }
    return success;
  }
}

// --- USERS STATE ---
final usersProvider = AsyncNotifierProvider<UsersNotifier, List<UserModel>>(() {
  return UsersNotifier();
});

class UsersNotifier extends AsyncNotifier<List<UserModel>> {
  @override
  Future<List<UserModel>> build() async {
    final repo = ref.watch(userRepositoryProvider);
    return repo.getUsers();
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() => ref.read(userRepositoryProvider).getUsers());
  }

  Future<bool> createUser({
    required String userId,
    String? email,
    String? alias,
    String company = 'General',
    required String tier,
    String? groupId,
    bool isGroupAccount = false,
    int? tokenQuota,
    int? rpmLimit,
    int? tpmLimit,
    String displayRole = 'developer',
    String? quotaSource,
    bool allowPasswordLogin = true,
    String? password,
    List<String> allowedModels = const [],
    List<String> allowedNodes = const [],
    List<String> allowedPortals = const ['chat'],
  }) async {
    final success = await ref.read(userRepositoryProvider).createUser(
          userId: userId,
          email: email,
          alias: alias,
          company: company,
          tier: tier,
          groupId: groupId,
          isGroupAccount: isGroupAccount,
          tokenQuota: tokenQuota,
          rpmLimit: rpmLimit,
          tpmLimit: tpmLimit,
          displayRole: displayRole,
          quotaSource: quotaSource,
          allowPasswordLogin: allowPasswordLogin,
          password: password,
          allowedModels: allowedModels,
          allowedNodes: allowedNodes,
          allowedPortals: allowedPortals,
        );
    if (success) {
      await refresh();
      if (isGroupAccount) {
        ref.read(groupsProvider.notifier).refresh();
      }
    }
    return success;
  }

  Future<bool> updateUserConfig({
    required String userId,
    String? email,
    String? alias,
    required String company,
    required String tier,
    String? groupId,
    String? previousGroupId,
    required bool isGroupAccount,
    required int tokenQuota,
    int? rpmLimit,
    int? tpmLimit,
    required String displayRole,
    required String quotaSource,
    required bool allowPasswordLogin,
    String? newPassword,
    List<String>? allowedModels,
    List<String>? allowedNodes,
    List<String>? allowedPortals,
    required Map<String, dynamic> existingMetadata,
  }) async {
    final success = await ref.read(userRepositoryProvider).updateUserConfig(
          userId: userId,
          email: email,
          alias: alias,
          company: company,
          tier: tier,
          groupId: groupId,
          previousGroupId: previousGroupId,
          isGroupAccount: isGroupAccount,
          tokenQuota: tokenQuota,
          rpmLimit: rpmLimit,
          tpmLimit: tpmLimit,
          displayRole: displayRole,
          quotaSource: quotaSource,
          allowPasswordLogin: allowPasswordLogin,
          newPassword: newPassword,
          allowedModels: allowedModels,
          allowedNodes: allowedNodes,
          allowedPortals: allowedPortals,
          existingMetadata: existingMetadata,
        );
    if (success) {
      await refresh();
      ref.read(groupsProvider.notifier).refresh();
    }
    return success;
  }

  Future<bool> updateUserModelAndNodeAccess({
    required String userId,
    required List<String> allowedModels,
    required List<String> allowedNodes,
    List<String>? allowedPortals,
    Map<String, dynamic>? existingMetadata,
  }) async {
    final success = await ref.read(userRepositoryProvider).updateUserModelAndNodeAccess(
          userId: userId,
          allowedModels: allowedModels,
          allowedNodes: allowedNodes,
          allowedPortals: allowedPortals,
          existingMetadata: existingMetadata,
        );
    if (success) {
      await refresh();
    }
    return success;
  }

  Future<bool> updateUserMfa({
    required String userId,
    required bool enabled,
    String? secret,
    Map<String, dynamic>? existingMetadata,
  }) async {
    final success = await ref.read(userRepositoryProvider).updateUserMfa(
          userId: userId,
          enabled: enabled,
          secret: secret,
          existingMetadata: existingMetadata,
        );
    if (success) {
      await refresh();
    }
    return success;
  }

  Future<bool> toggleUserQuotaSource({
    required String userId,
    required bool useGroupQuota,
    Map<String, dynamic>? existingMetadata,
  }) async {
    final success = await ref.read(userRepositoryProvider).toggleUserQuotaSource(
          userId: userId,
          useGroupQuota: useGroupQuota,
          existingMetadata: existingMetadata,
        );
    if (success) {
      await refresh();
      ref.read(groupsProvider.notifier).refresh();
    }
    return success;
  }

  Future<bool> deleteUser(String userId) async {
    final success = await ref.read(userRepositoryProvider).deleteUser(userId);
    if (success) {
      await refresh();
      ref.read(groupsProvider.notifier).refresh();
    }
    return success;
  }
}

// --- LANGFUSE + LITELLM TOKEN CONSUMPTION STATE ---
final consumptionProvider =
    AsyncNotifierProvider<ConsumptionNotifier, Map<String, dynamic>>(() {
  return ConsumptionNotifier();
});

class ConsumptionNotifier extends AsyncNotifier<Map<String, dynamic>> {
  @override
  Future<Map<String, dynamic>> build() async {
    final auth = ref.watch(authProvider);
    if (!auth.isAuthenticated) return const {};
    return ApiClient().fetchTokenConsumption();
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() => ApiClient().fetchTokenConsumption());
  }
}

// --- MULTI-AD / LDAP DIRECTORIES STATE ---
final ldapProvidersProvider =
    AsyncNotifierProvider<LdapProvidersNotifier, List<Map<String, dynamic>>>(() {
  return LdapProvidersNotifier();
});

class LdapProvidersNotifier extends AsyncNotifier<List<Map<String, dynamic>>> {
  @override
  Future<List<Map<String, dynamic>>> build() async {
    final auth = ref.watch(authProvider);
    if (!auth.isAuthenticated || !auth.isAdmin) return const [];
    return ApiClient().getLdapProviders();
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() => ApiClient().getLdapProviders());
  }

  Future<bool> saveProvider(Map<String, dynamic> provider) async {
    final res = await ApiClient().saveLdapProvider(provider);
    if (res != null) {
      await refresh();
      ref.read(usersProvider.notifier).refresh();
      ref.read(groupsProvider.notifier).refresh();
      return true;
    }
    return false;
  }

  Future<bool> deleteProvider(String id) async {
    final ok = await ApiClient().deleteLdapProvider(id);
    if (ok) {
      await refresh();
    }
    return ok;
  }

  Future<Map<String, dynamic>?> syncProvider(String id) async {
    final res = await ApiClient().syncLdapProvider(id);
    if (res != null) {
      await refresh();
      ref.read(usersProvider.notifier).refresh();
      ref.read(groupsProvider.notifier).refresh();
    }
    return res;
  }
}

// --- NODES STATE ---
final nodesProvider = AsyncNotifierProvider<NodesNotifier, List<NodeModel>>(() {
  return NodesNotifier();
});

class NodesNotifier extends AsyncNotifier<List<NodeModel>> {
  @override
  Future<List<NodeModel>> build() async {
    final auth = ref.watch(authProvider);
    if (!auth.isAuthenticated) {
      return [];
    }
    final repo = ref.watch(nodeRepositoryProvider);
    return repo.getNodes();
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() => ref.read(nodeRepositoryProvider).getNodes());
  }

  Future<bool> registerNode({
    required String modelAlias,
    required String backendModel,
    required String apiBase,
    int rpm = 60,
    int? weight,
  }) async {
    final success = await ref.read(nodeRepositoryProvider).registerNode(
          modelAlias: modelAlias,
          backendModel: backendModel,
          apiBase: apiBase,
          rpm: rpm,
          weight: weight,
        );
    if (success) {
      await refresh();
      ref.read(hostsInventoryProvider.notifier).refresh();
    }
    return success;
  }

  Future<bool> deleteNode(String nodeId) async {
    final success = await ref.read(nodeRepositoryProvider).deleteNode(nodeId);
    if (success) {
      await refresh();
      ref.read(hostsInventoryProvider.notifier).refresh();
    }
    return success;
  }

  Future<bool> toggleBlockNode(String nodeId, bool blocked) async {
    final success = await ref.read(nodeRepositoryProvider).toggleBlockNode(nodeId, blocked);
    if (success) {
      await refresh();
    }
    return success;
  }
}

// --- HOSTS & OLLAMA INVENTORY STATE ---
final hostsInventoryProvider =
    AsyncNotifierProvider<HostsInventoryNotifier, List<HostModel>>(() {
  return HostsInventoryNotifier();
});

class HostsInventoryNotifier extends AsyncNotifier<List<HostModel>> {
  @override
  Future<List<HostModel>> build() async {
    final auth = ref.watch(authProvider);
    if (!auth.isAuthenticated) {
      return [];
    }
    final repo = ref.watch(nodeRepositoryProvider);
    return repo.getHostsInventory();
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() => ref.read(nodeRepositoryProvider).getHostsInventory());
  }

  Future<Map<String, dynamic>> registerHost({
    required String nodeName,
    required String apiBase,
    String role = 'worker-node',
    String engine = 'ollama',
  }) async {
    final res = await ref.read(nodeRepositoryProvider).registerHost(
          nodeName: nodeName,
          apiBase: apiBase,
          role: role,
          engine: engine,
        );
    await refresh();
    return res;
  }

  Future<bool> deleteHost(String host) async {
    final ok = await ref.read(nodeRepositoryProvider).deleteHost(host);
    if (ok) {
      await refresh();
    }
    return ok;
  }

  Future<Map<String, dynamic>> pullModelOnHost({
    required String apiBase,
    required String modelName,
  }) async {
    final res = await ref.read(nodeRepositoryProvider).pullModelOnHost(
          apiBase: apiBase,
          modelName: modelName,
        );
    await refresh();
    return res;
  }

  Future<bool> deleteModelOnHost({
    required String apiBase,
    required String modelName,
  }) async {
    final ok = await ref.read(nodeRepositoryProvider).deleteModelOnHost(
          apiBase: apiBase,
          modelName: modelName,
        );
    if (ok) {
      await refresh();
    }
    return ok;
  }
}

// --- TELEMETRY SUMMARY PROVIDER (100% TOKEN BASED) ---
class TelemetrySummary {
  final int totalUsedTokens;
  final int totalAllocatedTokens;
  final int totalUsers;
  final int totalKeys;
  final int activeNodes;
  final int totalGroups;
  final int totalGroupTokens;
  final int totalSoloTokens;

  const TelemetrySummary({
    this.totalUsedTokens = 0,
    this.totalAllocatedTokens = 0,
    this.totalUsers = 0,
    this.totalKeys = 0,
    this.activeNodes = 0,
    this.totalGroups = 0,
    this.totalGroupTokens = 0,
    this.totalSoloTokens = 0,
  });

  double get quotaUtilizationPercentage {
    if (totalAllocatedTokens <= 0) return 0.0;
    return ((totalUsedTokens / totalAllocatedTokens) * 100).clamp(0.0, 100.0);
  }
}

final telemetrySummaryProvider = Provider<TelemetrySummary>((ref) {
  final tiersAsync = ref.watch(tiersProvider);
  final usersAsync = ref.watch(usersProvider);
  final groupsAsync = ref.watch(groupsProvider);
  final nodesAsync = ref.watch(nodesProvider);
  final consumptionAsync = ref.watch(consumptionProvider);

  int usedTokens = 0;
  int allocatedTokens = 0;
  int keys = 0;

  tiersAsync.whenData((tiers) {
    for (var t in tiers) {
      if (t.teamId.startsWith('tier-')) {
        usedTokens += t.usedTokens;
        allocatedTokens += t.tokenQuota;
        keys += t.activeKeysCount;
      }
    }
  });

  int groupTokens = 0;
  int groupCount = 0;
  groupsAsync.whenData((groups) {
    groupCount = groups.length;
    for (var g in groups) {
      groupTokens += g.usedTokens;
      usedTokens += g.usedTokens;
      allocatedTokens += g.tokenQuota;
      keys += g.activeKeysCount;
    }
  });

  int soloTokens = 0;
  int userCount = 0;
  usersAsync.whenData((users) {
    userCount = users.length;
    for (var u in users) {
      if (u.isSolo) {
        soloTokens += u.usedTokens;
      }
    }
  });

  consumptionAsync.whenData((c) {
    final int lfTotal = (c['total_tokens'] as num?)?.toInt() ?? 0;
    if (lfTotal > usedTokens) {
      usedTokens = lfTotal;
    }
  });

  int nodeCount = 0;
  nodesAsync.whenData((nodes) {
    nodeCount = nodes.length;
  });

  return TelemetrySummary(
    totalUsedTokens: usedTokens,
    totalAllocatedTokens: allocatedTokens,
    totalUsers: userCount,
    totalKeys: keys,
    activeNodes: nodeCount,
    totalGroups: groupCount,
    totalGroupTokens: groupTokens,
    totalSoloTokens: soloTokens,
  );
});

// --- QoS CAPACITY, QUEUES & SATURATION POLICY STATE ---
final qosStatusProvider =
    AsyncNotifierProvider<QosStatusNotifier, Map<String, dynamic>>(() {
  return QosStatusNotifier();
});

class QosStatusNotifier extends AsyncNotifier<Map<String, dynamic>> {
  @override
  Future<Map<String, dynamic>> build() async {
    final auth = ref.watch(authProvider);
    if (!auth.isAuthenticated) {
      return const {};
    }
    final repo = ref.watch(nodeRepositoryProvider);
    return repo.getQosStatus();
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() => ref.read(nodeRepositoryProvider).getQosStatus());
  }

  Future<void> silentRefresh() async {
    try {
      final data = await ref.read(nodeRepositoryProvider).getQosStatus();
      if (data.isNotEmpty) {
        state = AsyncValue.data(data);
      }
    } catch (_) {}
  }

  Future<bool> updateConfig(Map<String, dynamic> patch) async {
    await ref.read(nodeRepositoryProvider).updateQosConfig(patch);
    await silentRefresh();
    return true;
  }

  Future<void> simulateBurst({int durationSec = 12}) async {
    final res = await ref.read(nodeRepositoryProvider).simulateQosBurst(durationSec: durationSec);
    if (res['snapshot'] is Map) {
      state = AsyncValue.data((res['snapshot'] as Map).cast<String, dynamic>());
    } else {
      await silentRefresh();
    }
  }

  Future<void> clearQueue({bool resetHistory = false}) async {
    final res = await ref.read(nodeRepositoryProvider).clearQosQueue(resetHistory: resetHistory);
    if (res['snapshot'] is Map) {
      state = AsyncValue.data((res['snapshot'] as Map).cast<String, dynamic>());
    } else {
      await silentRefresh();
    }
  }
}

// --- GUARDRAILS & DLP ENGINE STATE ---
final guardrailsRepositoryProvider = Provider<GuardrailsRepository>((ref) {
  return GuardrailsRepository();
});

final guardrailsStatusProvider =
    AsyncNotifierProvider<GuardrailsStatusNotifier, Map<String, dynamic>>(() {
  return GuardrailsStatusNotifier();
});

class GuardrailsStatusNotifier extends AsyncNotifier<Map<String, dynamic>> {
  @override
  Future<Map<String, dynamic>> build() async {
    final auth = ref.watch(authProvider);
    if (!auth.isAuthenticated) {
      return const {};
    }
    return ref.watch(guardrailsRepositoryProvider).getStatus();
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() => ref.read(guardrailsRepositoryProvider).getStatus());
  }

  Future<void> silentRefresh() async {
    try {
      final data = await ref.read(guardrailsRepositoryProvider).getStatus();
      if (data.isNotEmpty) {
        state = AsyncValue.data(data);
      }
    } catch (_) {}
  }

  Future<void> updateConfig(Map<String, dynamic> patch) async {
    final res = await ref.read(guardrailsRepositoryProvider).updateConfig(patch);
    if (res['snapshot'] is Map) {
      state = AsyncValue.data((res['snapshot'] as Map).cast<String, dynamic>());
    } else {
      await silentRefresh();
    }
  }

  Future<void> upsertGroupPolicy(String groupId, Map<String, dynamic> policy) async {
    final res = await ref.read(guardrailsRepositoryProvider).upsertGroupPolicy(groupId, policy);
    if (res['snapshot'] is Map) {
      state = AsyncValue.data((res['snapshot'] as Map).cast<String, dynamic>());
    } else {
      await silentRefresh();
    }
  }

  Future<void> deleteGroupPolicy(String groupId) async {
    final res = await ref.read(guardrailsRepositoryProvider).deleteGroupPolicy(groupId);
    if (res['snapshot'] is Map) {
      state = AsyncValue.data((res['snapshot'] as Map).cast<String, dynamic>());
    } else {
      await silentRefresh();
    }
  }

  Future<void> upsertUserPolicy(String userId, Map<String, dynamic> policy) async {
    final res = await ref.read(guardrailsRepositoryProvider).upsertUserPolicy(userId, policy);
    if (res['snapshot'] is Map) {
      state = AsyncValue.data((res['snapshot'] as Map).cast<String, dynamic>());
    } else {
      await silentRefresh();
    }
  }

  Future<void> deleteUserPolicy(String userId) async {
    final res = await ref.read(guardrailsRepositoryProvider).deleteUserPolicy(userId);
    if (res['snapshot'] is Map) {
      state = AsyncValue.data((res['snapshot'] as Map).cast<String, dynamic>());
    } else {
      await silentRefresh();
    }
  }

  Future<Map<String, dynamic>> testPrompt({
    required String prompt,
    String userId = '',
    String userEmail = '',
    List<String> groups = const [],
    String model = 'basic-coder',
    bool recordStats = false,
  }) async {
    final res = await ref.read(guardrailsRepositoryProvider).testPrompt(
          prompt: prompt,
          userId: userId,
          userEmail: userEmail,
          groups: groups,
          model: model,
          recordStats: recordStats,
        );
    if (recordStats) {
      await silentRefresh();
    }
    return res;
  }

  Future<void> clearHistory({bool resetCounters = false}) async {
    final res = await ref.read(guardrailsRepositoryProvider).clearHistory(resetCounters: resetCounters);
    if (res['snapshot'] is Map) {
      state = AsyncValue.data((res['snapshot'] as Map).cast<String, dynamic>());
    } else {
      await silentRefresh();
    }
  }

  Future<void> applyPreset({
    required String presetId,
    String scopeType = 'global',
    String targetId = '',
  }) async {
    final res = await ref.read(guardrailsRepositoryProvider).applyPreset(
          presetId: presetId,
          scopeType: scopeType,
          targetId: targetId,
        );
    if (res['snapshot'] is Map) {
      state = AsyncValue.data((res['snapshot'] as Map).cast<String, dynamic>());
    } else {
      await silentRefresh();
    }
  }
}

// --- SMART MODEL ROUTER STATE ---
final routerRepositoryProvider = Provider<RouterRepository>((ref) {
  return RouterRepository();
});

final routerStatusProvider =
    AsyncNotifierProvider<RouterStatusNotifier, Map<String, dynamic>>(() {
  return RouterStatusNotifier();
});

class RouterStatusNotifier extends AsyncNotifier<Map<String, dynamic>> {
  @override
  Future<Map<String, dynamic>> build() async {
    final auth = ref.watch(authProvider);
    if (!auth.isAuthenticated) {
      return const {};
    }
    return ref.watch(routerRepositoryProvider).getStatus();
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() => ref.read(routerRepositoryProvider).getStatus());
  }

  Future<void> silentRefresh() async {
    try {
      final data = await ref.read(routerRepositoryProvider).getStatus();
      if (data.isNotEmpty) {
        state = AsyncValue.data(data);
      }
    } catch (_) {}
  }

  Future<void> updateConfig(Map<String, dynamic> patch) async {
    final res = await ref.read(routerRepositoryProvider).updateConfig(patch);
    if (res['snapshot'] is Map) {
      state = AsyncValue.data((res['snapshot'] as Map).cast<String, dynamic>());
    } else {
      await silentRefresh();
    }
  }

  Future<void> applyPreset(String presetId) async {
    final res = await ref.read(routerRepositoryProvider).applyPreset(presetId);
    if (res['snapshot'] is Map) {
      state = AsyncValue.data((res['snapshot'] as Map).cast<String, dynamic>());
    } else {
      await silentRefresh();
    }
  }

  Future<Map<String, dynamic>> testRouting({
    required String prompt,
    String model = 'sarrera-auto',
    String tierId = 'tier-premium',
    List<String> allowedModels = const [],
    bool hasImage = false,
    bool hasTools = false,
    String? overrideMode,
    String? overrideStrategy,
    bool? useLlmClassifier,
    bool recordStats = false,
  }) async {
    final res = await ref.read(routerRepositoryProvider).testRouting(
          prompt: prompt,
          model: model,
          tierId: tierId,
          allowedModels: allowedModels,
          hasImage: hasImage,
          hasTools: hasTools,
          overrideMode: overrideMode,
          overrideStrategy: overrideStrategy,
          useLlmClassifier: useLlmClassifier,
          recordStats: recordStats,
        );
    if (recordStats) {
      await silentRefresh();
    }
    return res;
  }

  Future<void> clearHistory({bool resetCounters = false}) async {
    final res = await ref.read(routerRepositoryProvider).clearHistory(resetCounters: resetCounters);
    if (res['snapshot'] is Map) {
      state = AsyncValue.data((res['snapshot'] as Map).cast<String, dynamic>());
    } else {
      await silentRefresh();
    }
  }
}

// --- AGENT SUBSTRATE STATE ---
final agentsRepositoryProvider = Provider<AgentsRepository>((ref) {
  return AgentsRepository();
});

final agentsStatusProvider =
    AsyncNotifierProvider<AgentsStatusNotifier, Map<String, dynamic>>(() {
  return AgentsStatusNotifier();
});

class AgentsStatusNotifier extends AsyncNotifier<Map<String, dynamic>> {
  @override
  Future<Map<String, dynamic>> build() async {
    final auth = ref.watch(authProvider);
    if (!auth.isAuthenticated) {
      return const {};
    }
    return ref.watch(agentsRepositoryProvider).getStatus();
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() => ref.read(agentsRepositoryProvider).getStatus());
  }

  Future<void> silentRefresh() async {
    try {
      final data = await ref.read(agentsRepositoryProvider).getStatus();
      if (data.isNotEmpty) {
        state = AsyncValue.data(data);
      }
    } catch (_) {}
  }
}

