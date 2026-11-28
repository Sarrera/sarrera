import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import '../../../core/network/api_client.dart';

class GuardrailsRepository {
  final ApiClient _client = ApiClient();

  Future<Map<String, dynamic>> getStatus() async {
    try {
      final res = await _client.dio.get('/admin/discovery/guardrails/status');
      if (res.statusCode == 200 && res.data is Map) {
        return (res.data as Map).cast<String, dynamic>();
      }
      return {};
    } catch (e) {
      debugPrint('Error fetching Guardrails status: $e');
      return {};
    }
  }

  Future<Map<String, dynamic>> updateConfig(Map<String, dynamic> patch) async {
    try {
      final res = await _client.dio.post(
        '/admin/discovery/guardrails/config',
        data: patch,
      );
      if (res.data is Map) {
        return (res.data as Map).cast<String, dynamic>();
      }
      return {'status': 'updated'};
    } on DioException catch (e) {
      final detail = e.response?.data?['error'] ?? e.message;
      throw Exception('Error guardando configuración Guardrails: $detail');
    }
  }

  Future<Map<String, dynamic>> upsertGroupPolicy(
    String groupId,
    Map<String, dynamic> policy,
  ) async {
    try {
      final res = await _client.dio.post(
        '/admin/discovery/guardrails/policy/group',
        data: {'group_id': groupId, 'policy': policy},
      );
      if (res.data is Map) {
        return (res.data as Map).cast<String, dynamic>();
      }
      return {'status': 'updated'};
    } on DioException catch (e) {
      final detail = e.response?.data?['error'] ?? e.message;
      throw Exception('Error guardando política de grupo: $detail');
    }
  }

  Future<Map<String, dynamic>> deleteGroupPolicy(String groupId) async {
    try {
      final res = await _client.dio.post(
        '/admin/discovery/guardrails/policy/group/delete',
        data: {'group_id': groupId},
      );
      if (res.data is Map) {
        return (res.data as Map).cast<String, dynamic>();
      }
      return {'status': 'deleted'};
    } on DioException catch (e) {
      final detail = e.response?.data?['error'] ?? e.message;
      throw Exception('Error eliminando política de grupo: $detail');
    }
  }

  Future<Map<String, dynamic>> upsertUserPolicy(
    String userId,
    Map<String, dynamic> policy,
  ) async {
    try {
      final res = await _client.dio.post(
        '/admin/discovery/guardrails/policy/user',
        data: {'user_id': userId, 'policy': policy},
      );
      if (res.data is Map) {
        return (res.data as Map).cast<String, dynamic>();
      }
      return {'status': 'updated'};
    } on DioException catch (e) {
      final detail = e.response?.data?['error'] ?? e.message;
      throw Exception('Error guardando política de usuario: $detail');
    }
  }

  Future<Map<String, dynamic>> deleteUserPolicy(String userId) async {
    try {
      final res = await _client.dio.post(
        '/admin/discovery/guardrails/policy/user/delete',
        data: {'user_id': userId},
      );
      if (res.data is Map) {
        return (res.data as Map).cast<String, dynamic>();
      }
      return {'status': 'deleted'};
    } on DioException catch (e) {
      final detail = e.response?.data?['error'] ?? e.message;
      throw Exception('Error eliminando política de usuario: $detail');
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
    try {
      final res = await _client.dio.post(
        '/admin/discovery/guardrails/test',
        data: {
          'prompt': prompt,
          'user_id': userId,
          'user_email': userEmail,
          'groups': groups,
          'model': model,
          'record_stats': recordStats,
        },
      );
      if (res.data is Map) {
        return (res.data as Map).cast<String, dynamic>();
      }
      return {};
    } on DioException catch (e) {
      final detail = e.response?.data?['error'] ?? e.message;
      throw Exception('Error evaluando prompt: $detail');
    }
  }

  Future<Map<String, dynamic>> clearHistory({bool resetCounters = false}) async {
    try {
      final res = await _client.dio.post(
        '/admin/discovery/guardrails/clear',
        data: {'reset_counters': resetCounters},
      );
      if (res.data is Map) {
        return (res.data as Map).cast<String, dynamic>();
      }
      return {};
    } on DioException catch (e) {
      final detail = e.response?.data?['error'] ?? e.message;
      throw Exception('Error limpiando historial DLP: $detail');
    }
  }

  Future<Map<String, dynamic>> applyPreset({
    required String presetId,
    String scopeType = 'global',
    String targetId = '',
  }) async {
    try {
      final res = await _client.dio.post(
        '/admin/discovery/guardrails/preset',
        data: {
          'preset_id': presetId,
          'scope_type': scopeType,
          'target_id': targetId,
        },
      );
      if (res.data is Map) {
        return (res.data as Map).cast<String, dynamic>();
      }
      return {};
    } on DioException catch (e) {
      final detail = e.response?.data?['error'] ?? e.message;
      throw Exception('Error aplicando perfil predefinido: $detail');
    }
  }
}
