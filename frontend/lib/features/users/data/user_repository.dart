import 'package:dio/dio.dart';
import '../../../core/constants/api_constants.dart';
import '../../../core/network/api_client.dart';
import '../domain/user_model.dart';

class UserRepository {
  final ApiClient _client = ApiClient();

  Future<List<UserModel>> getUsers() async {
    try {
      final response = await _client.dio.get(ApiConstants.userList);
      if (response.statusCode == 200 && response.data != null) {
        final List<dynamic> users = response.data['users'] as List<dynamic>? ?? [];
        return users.map((item) => UserModel.fromJson(item as Map<String, dynamic>)).toList();
      }
      return [];
    } on DioException catch (e) {
      throw Exception('Failed to load users: ${e.response?.data ?? e.message}');
    }
  }

  Future<List<Map<String, dynamic>>> getUserKeys(String userId) async {
    try {
      final response = await _client.dio.get(
        ApiConstants.userInfo,
        queryParameters: {'user_id': userId},
      );
      if (response.statusCode == 200 && response.data is Map) {
        final keys = (response.data as Map)['keys'] as List? ?? [];
        return keys.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      }
      return [];
    } catch (_) {
      return [];
    }
  }

  Future<bool> deleteKey(String keyOrToken) async {
    try {
      final response = await _client.dio.post(
        ApiConstants.keyDelete,
        data: {
          'keys': [keyOrToken],
        },
      );
      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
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
    try {
      final List<String> userTeams = [];
      if (isGroupAccount && groupId != null && groupId.isNotEmpty) {
        userTeams.add(groupId);
      } else {
        userTeams.add(tier);
      }

      String litellmRole = 'internal_user';
      if (displayRole == 'admin' || displayRole == 'proxy_admin') {
        litellmRole = 'proxy_admin';
      } else if (displayRole == 'viewer' || displayRole == 'internal_user_viewer') {
        litellmRole = 'internal_user_viewer';
      }

      final int effectiveTokens = tokenQuota ?? 1000000;
      final double maxBudgetUnits = effectiveTokens / UserModel.tokensPerBudgetUnit;

      final payload = {
        'user_id': userId.trim(),
        'user_role': litellmRole,
        'teams': userTeams,
        if (email != null && email.isNotEmpty) 'user_email': email.trim(),
        if (alias != null && alias.isNotEmpty) 'user_alias': alias.trim(),
        'max_budget': maxBudgetUnits,
        if (rpmLimit != null) 'rpm_limit': rpmLimit,
        if (tpmLimit != null) 'tpm_limit': tpmLimit,
        if (allowedModels.isNotEmpty) 'models': allowedModels,
        'budget_duration': '30d',
        'metadata': {
          'account_type': isGroupAccount ? 'group_member' : 'solo',
          'company': company.trim().isNotEmpty ? company.trim() : 'General',
          'tier': tier,
          'display_role': displayRole,
          'token_quota': effectiveTokens,
          'allow_password_login': allowPasswordLogin,
          if (isGroupAccount && groupId != null && groupId.isNotEmpty) 'group_id': groupId,
          'quota_source': quotaSource ?? (isGroupAccount ? 'group' : 'personal'),
          'allowed_models': allowedModels,
          'allowed_nodes': allowedNodes,
          'allowed_portals': allowedPortals,
        },
      };

      final response = await _client.dio.post(
        ApiConstants.userNew,
        data: payload,
      );

      if (response.statusCode == 200 && isGroupAccount && groupId != null && groupId.isNotEmpty) {
        try {
          await _client.dio.post(
            ApiConstants.teamMemberAdd,
            data: {
              'team_id': groupId,
              'member': {
                'user_id': userId.trim(),
                'role': displayRole == 'group_admin' ? 'admin' : 'user',
                'max_budget': maxBudgetUnits,
              }
            },
          );
        } catch (_) {}
      }

      if (response.statusCode == 200 && ((password != null && password.trim().isNotEmpty) || !allowPasswordLogin)) {
        try {
          await _client.updatePassword(
            password: password?.trim(),
            allowPasswordLogin: allowPasswordLogin,
            userId: userId.trim(),
          );
        } catch (_) {}
      }

      try {
        await _client.dio.post(
          '/auth/portals',
          data: {
            'user_id': userId.trim(),
            'allowed_portals': allowedPortals,
          },
        );
      } catch (_) {}

      return response.statusCode == 200;
    } on DioException catch (e) {
      final detail = e.response?.data?['detail'] ?? e.message;
      throw Exception('Failed to create user: $detail');
    }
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
    try {
      final List<String> userTeams = [];
      if (isGroupAccount && groupId != null && groupId.isNotEmpty) {
        userTeams.add(groupId);
      } else {
        userTeams.add(tier);
      }

      String litellmRole = 'internal_user';
      if (displayRole == 'admin' || displayRole == 'proxy_admin') {
        litellmRole = 'proxy_admin';
      } else if (displayRole == 'viewer' || displayRole == 'internal_user_viewer') {
        litellmRole = 'internal_user_viewer';
      }

      final double maxBudgetUnits = tokenQuota / UserModel.tokensPerBudgetUnit;
      final meta = Map<String, dynamic>.from(existingMetadata);
      meta['account_type'] = isGroupAccount ? 'group_member' : 'solo';
      meta['company'] = company.trim().isNotEmpty ? company.trim() : 'General';
      meta['tier'] = tier;
      meta['display_role'] = displayRole;
      meta['token_quota'] = tokenQuota;
      meta['allow_password_login'] = allowPasswordLogin;
      meta['quota_source'] = isGroupAccount ? quotaSource : 'personal';
      if (allowedModels != null) {
        meta['allowed_models'] = allowedModels;
      }
      if (allowedNodes != null) {
        meta['allowed_nodes'] = allowedNodes;
      }
      if (allowedPortals != null) {
        meta['allowed_portals'] = allowedPortals;
      }
      if (isGroupAccount && groupId != null && groupId.isNotEmpty) {
        meta['group_id'] = groupId;
      } else {
        meta.remove('group_id');
      }

      final payload = {
        'user_id': userId.trim(),
        'user_role': litellmRole,
        'teams': userTeams,
        if (email != null && email.trim().isNotEmpty) 'user_email': email.trim(),
        if (alias != null && alias.trim().isNotEmpty) 'user_alias': alias.trim(),
        'max_budget': maxBudgetUnits,
        if (rpmLimit != null) 'rpm_limit': rpmLimit,
        if (tpmLimit != null) 'tpm_limit': tpmLimit,
        if (allowedModels != null) 'models': allowedModels,
        'metadata': meta,
      };

      final response = await _client.dio.post(
        ApiConstants.userUpdate,
        data: payload,
      );

      if (previousGroupId != null &&
          previousGroupId.isNotEmpty &&
          previousGroupId != groupId) {
        try {
          await _client.dio.post(
            ApiConstants.teamMemberDelete,
            data: {'team_id': previousGroupId, 'user_id': userId.trim()},
          );
        } catch (_) {}
      }

      if (isGroupAccount && groupId != null && groupId.isNotEmpty) {
        try {
          await _client.dio.post(
            ApiConstants.teamMemberAdd,
            data: {
              'team_id': groupId,
              'member': {
                'user_id': userId.trim(),
                'role': displayRole == 'group_admin' ? 'admin' : 'user',
                'max_budget': maxBudgetUnits,
              }
            },
          );
        } catch (_) {}
      }

      await _client.updatePassword(
        password: (newPassword != null && newPassword.trim().isNotEmpty) ? newPassword.trim() : null,
        allowPasswordLogin: allowPasswordLogin,
        userId: userId.trim(),
      );

      if (allowedPortals != null) {
        try {
          await _client.dio.post(
            '/auth/portals',
            data: {
              'user_id': userId.trim(),
              'allowed_portals': allowedPortals,
            },
          );
        } catch (_) {}
      }

      return response.statusCode == 200;
    } on DioException catch (e) {
      final detail = e.response?.data?['detail'] ?? e.message;
      throw Exception('Failed to update user: $detail');
    }
  }

  Future<GeneratedApiKeyResult> generateKeyForUser({
    required String userId,
    required String tier,
    String? keyAlias,
    String duration = '90d',
    int? tokenQuota,
    Map<String, dynamic>? metadata,
  }) async {
    try {
      final double? maxBudgetUnits = tokenQuota != null && tokenQuota > 0
          ? tokenQuota / UserModel.tokensPerBudgetUnit
          : null;
      final meta = Map<String, dynamic>.from(metadata ?? {});
      if (tokenQuota != null && tokenQuota > 0) {
        meta['token_quota'] = tokenQuota;
      }

      final payload = {
        'user_id': userId.trim(),
        'team_id': tier,
        'key_alias': keyAlias ?? '$userId-$tier-key',
        'duration': duration,
        if (maxBudgetUnits != null) 'max_budget': maxBudgetUnits,
        if (meta.isNotEmpty) 'metadata': meta,
      };

      final response = await _client.dio.post(
        ApiConstants.keyGenerate,
        data: payload,
      );

      if (response.statusCode == 200 && response.data != null) {
        return GeneratedApiKeyResult.fromJson(response.data as Map<String, dynamic>);
      }
      throw Exception('Failed to parse generated key');
    } on DioException catch (e) {
      final detail = e.response?.data?['detail'] ?? e.message;
      throw Exception('Failed to generate key: $detail');
    }
  }

  Future<bool> toggleUserQuotaSource({
    required String userId,
    required bool useGroupQuota,
    Map<String, dynamic>? existingMetadata,
  }) async {
    final meta = Map<String, dynamic>.from(existingMetadata ?? {});
    meta['quota_source'] = useGroupQuota ? 'group' : 'personal';
    return updateUserMetadata(userId: userId, metadata: meta);
  }

  Future<bool> updateUserMetadata({
    required String userId,
    required Map<String, dynamic> metadata,
  }) async {
    try {
      final response = await _client.dio.post(
        ApiConstants.userUpdate,
        data: {
          'user_id': userId.trim(),
          'metadata': metadata,
        },
      );
      return response.statusCode == 200;
    } on DioException catch (e) {
      final detail = e.response?.data?['detail'] ?? e.message;
      throw Exception('Failed to update user: $detail');
    }
  }

  Future<bool> updateUserMfa({
    required String userId,
    required bool enabled,
    String? secret,
    Map<String, dynamic>? existingMetadata,
  }) async {
    final meta = Map<String, dynamic>.from(existingMetadata ?? {});
    meta['mfa_enabled'] = enabled;
    if (enabled && secret != null) {
      meta['mfa_secret'] = secret;
    } else if (!enabled) {
      meta.remove('mfa_secret');
    }
    return updateUserMetadata(userId: userId, metadata: meta);
  }

  Future<bool> updateUserModelAndNodeAccess({
    required String userId,
    required List<String> allowedModels,
    required List<String> allowedNodes,
    List<String>? allowedPortals,
    Map<String, dynamic>? existingMetadata,
  }) async {
    try {
      final meta = Map<String, dynamic>.from(existingMetadata ?? {});
      meta['allowed_models'] = allowedModels;
      meta['allowed_nodes'] = allowedNodes;
      if (allowedPortals != null) {
        meta['allowed_portals'] = allowedPortals;
      }
      final response = await _client.dio.post(
        ApiConstants.userUpdate,
        data: {
          'user_id': userId.trim(),
          'models': allowedModels,
          'metadata': meta,
        },
      );
      if (allowedPortals != null) {
        try {
          await _client.dio.post(
            '/auth/portals',
            data: {
              'user_id': userId.trim(),
              'allowed_portals': allowedPortals,
            },
          );
        } catch (_) {}
      }
      return response.statusCode == 200;
    } on DioException catch (e) {
      final detail = e.response?.data?['detail'] ?? e.message;
      throw Exception('Failed to update user model/node access: $detail');
    }
  }

  Future<bool> deleteUser(String userId) async {
    try {
      final response = await _client.dio.post(
        ApiConstants.userDelete,
        data: {'user_ids': [userId]},
      );
      return response.statusCode == 200;
    } on DioException catch (e) {
      throw Exception('Failed to delete user: ${e.response?.data ?? e.message}');
    }
  }
}
