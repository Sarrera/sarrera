import 'package:dio/dio.dart';
import '../../../core/constants/api_constants.dart';
import '../../../core/network/api_client.dart';
import '../domain/group_model.dart';
import '../domain/user_model.dart';

class GroupRepository {
  final ApiClient _client = ApiClient();

  /// Retrieve all groups with consolidated token telemetry and company affiliation
  Future<List<GroupModel>> getGroups() async {
    try {
      final response = await _client.dio.get(ApiConstants.teamList);
      if (response.statusCode == 200 && response.data != null) {
        final List<dynamic> list = response.data is List
            ? response.data
            : (response.data['data'] as List<dynamic>? ?? []);

        final groupTeams = list.where((item) {
          if (item is! Map<String, dynamic>) return false;
          final tid = item['team_id']?.toString() ?? '';
          final meta = item['metadata'] as Map<String, dynamic>? ?? {};
          return tid.startsWith('group-') || meta['account_type'] == 'group';
        }).toList();

        final List<GroupModel> groups = [];
        for (var item in groupTeams) {
          final tid = item['team_id']?.toString() ?? '';
          try {
            final infoRes = await _client.dio.get(
              ApiConstants.teamInfo,
              queryParameters: {'team_id': tid},
            );
            if (infoRes.statusCode == 200 && infoRes.data != null) {
              final teamInfo = infoRes.data['team_info'] as Map<String, dynamic>? ?? {};
              if (infoRes.data['team_memberships'] != null) {
                teamInfo['team_memberships'] = infoRes.data['team_memberships'];
              }
              if (infoRes.data['keys'] != null) {
                teamInfo['keys'] = infoRes.data['keys'];
              }
              groups.add(GroupModel.fromJson(teamInfo));
              continue;
            }
          } catch (_) {}
          groups.add(GroupModel.fromJson(item as Map<String, dynamic>));
        }

        return groups;
      }
      return [];
    } on DioException catch (e) {
      throw Exception('Failed to load groups: ${e.response?.data ?? e.message}');
    }
  }

  /// Create a new Group belonging to a Company (Empresa) with a pooled Token Quota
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
    try {
      final slugId = groupId.trim().startsWith('group-')
          ? groupId.trim()
          : 'group-${groupId.trim().replaceAll(' ', '-').toLowerCase()}';

      List<String> models = customModels ?? [];
      if (models.isEmpty) {
        switch (tier) {
          case 'tier-premium':
            models = ['basic-coder', 'premium-coder', 'reasoning-pro'];
            break;
          case 'tier-basic':
            models = ['basic-coder'];
            break;
          case 'tier-standard':
          default:
            models = ['basic-coder', 'premium-coder'];
            break;
        }
      }

      final double maxBudgetUnits = tokenQuota / UserModel.tokensPerBudgetUnit;

      final payload = {
        'team_id': slugId,
        'team_alias': groupAlias.trim(),
        'models': models,
        'max_budget': maxBudgetUnits,
        'budget_duration': '30d',
        'rpm_limit': rpmLimit ?? (tier == 'tier-premium' ? 240 : 120),
        'tpm_limit': tpmLimit ?? (tier == 'tier-premium' ? 180000 : 60000),
        'metadata': {
          'account_type': 'group',
          'company': company.trim().isNotEmpty ? company.trim() : 'General',
          'tier': tier,
          'token_quota': tokenQuota,
          'client_name': company.trim().isNotEmpty ? company.trim() : groupAlias.trim(),
          'allowed_models': customModels ?? const <String>[],
          'allowed_nodes': allowedNodes,
          'allowed_portals': allowedPortals,
          if (contactEmail != null && contactEmail.isNotEmpty)
            'contact_email': contactEmail.trim(),
        },
      };

      final response = await _client.dio.post(
        ApiConstants.teamNew,
        data: payload,
      );
      return response.statusCode == 200;
    } on DioException catch (e) {
      final detail = e.response?.data?['detail'] ?? e.message;
      throw Exception('Failed to create group: $detail');
    }
  }

  /// Update an existing Group's Company, Token Quota, Models, Portals, and Limits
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
    try {
      final double maxBudgetUnits = tokenQuota / UserModel.tokensPerBudgetUnit;
      final meta = Map<String, dynamic>.from(existingMetadata ?? {});
      meta['account_type'] = 'group';
      meta['company'] = company.trim().isNotEmpty ? company.trim() : 'General';
      meta['tier'] = tier;
      meta['token_quota'] = tokenQuota;
      if (models != null) {
        meta['allowed_models'] = models;
      }
      if (allowedNodes != null) {
        meta['allowed_nodes'] = allowedNodes;
      }
      if (allowedPortals != null) {
        meta['allowed_portals'] = allowedPortals;
      }
      if (contactEmail != null && contactEmail.trim().isNotEmpty) {
        meta['contact_email'] = contactEmail.trim();
      }

      final payload = {
        'team_id': groupId,
        'team_alias': groupAlias.trim(),
        'max_budget': maxBudgetUnits,
        if (rpmLimit != null) 'rpm_limit': rpmLimit,
        if (tpmLimit != null) 'tpm_limit': tpmLimit,
        if (models != null) 'models': models,
        'metadata': meta,
      };

      final response = await _client.dio.post(
        ApiConstants.teamUpdate,
        data: payload,
      );
      return response.statusCode == 200;
    } on DioException catch (e) {
      final detail = e.response?.data?['detail'] ?? e.message;
      throw Exception('Failed to update group: $detail');
    }
  }

  Future<bool> updateGroupModelAndNodeAccess({
    required String groupId,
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
        ApiConstants.teamUpdate,
        data: {
          'team_id': groupId,
          'models': allowedModels,
          'metadata': meta,
        },
      );
      return response.statusCode == 200;
    } on DioException catch (e) {
      final detail = e.response?.data?['detail'] ?? e.message;
      throw Exception('Failed to update group model/node access: $detail');
    }
  }

  /// Delete a group by ID
  Future<bool> deleteGroup(String groupId) async {
    try {
      final response = await _client.dio.post(
        ApiConstants.teamDelete,
        data: {
          'team_ids': [groupId]
        },
      );
      return response.statusCode == 200;
    } on DioException catch (e) {
      final detail = e.response?.data?['detail'] ?? e.message;
      throw Exception('Failed to delete group: $detail');
    }
  }

  /// Enroll an existing user into a Group with optional personal token sub-quota
  Future<bool> addMemberToGroup({
    required String groupId,
    required String userId,
    String role = 'user',
    int? tokenQuota,
  }) async {
    try {
      final double? maxBudgetUnits = tokenQuota != null && tokenQuota > 0
          ? tokenQuota / UserModel.tokensPerBudgetUnit
          : null;
      final payload = {
        'team_id': groupId,
        'member': {
          'user_id': userId.trim(),
          'role': role,
          if (maxBudgetUnits != null) 'max_budget': maxBudgetUnits,
        },
      };

      final response = await _client.dio.post(
        ApiConstants.teamMemberAdd,
        data: payload,
      );
      return response.statusCode == 200;
    } on DioException catch (e) {
      final detail = e.response?.data?['detail'] ?? e.message;
      throw Exception('Failed to add member to group: $detail');
    }
  }

  /// Remove a user membership from a Group
  Future<bool> removeMemberFromGroup({
    required String groupId,
    required String userId,
  }) async {
    try {
      final payload = {
        'team_id': groupId,
        'user_id': userId.trim(),
      };

      final response = await _client.dio.post(
        ApiConstants.teamMemberDelete,
        data: payload,
      );
      return response.statusCode == 200;
    } on DioException catch (e) {
      final detail = e.response?.data?['detail'] ?? e.message;
      throw Exception('Failed to remove member from group: $detail');
    }
  }
}
