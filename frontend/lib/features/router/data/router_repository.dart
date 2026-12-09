import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import '../../../core/network/api_client.dart';

class RouterRepository {
  final ApiClient _client = ApiClient();

  Future<Map<String, dynamic>> getStatus() async {
    try {
      final res = await _client.dio.get('/admin/discovery/router/status');
      if (res.statusCode == 200 && res.data is Map) {
        return (res.data as Map).cast<String, dynamic>();
      }
      return {};
    } catch (e) {
      debugPrint('Error fetching Smart Router status: $e');
      return {};
    }
  }

  Future<Map<String, dynamic>> updateConfig(Map<String, dynamic> patch) async {
    try {
      final res = await _client.dio.post(
        '/admin/discovery/router/config',
        data: patch,
      );
      if (res.data is Map) {
        return (res.data as Map).cast<String, dynamic>();
      }
      return {'status': 'updated'};
    } on DioException catch (e) {
      final detail = e.response?.data?['error'] ?? e.message;
      throw Exception('Error guardando configuración Smart Router: $detail');
    }
  }

  Future<Map<String, dynamic>> applyPreset(String presetId) async {
    try {
      final res = await _client.dio.post(
        '/admin/discovery/router/preset',
        data: {'preset_id': presetId},
      );
      if (res.data is Map) {
        return (res.data as Map).cast<String, dynamic>();
      }
      return {};
    } on DioException catch (e) {
      final detail = e.response?.data?['error'] ?? e.message;
      throw Exception('Error aplicando preset de Smart Router: $detail');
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
    try {
      final res = await _client.dio.post(
        '/admin/discovery/router/test',
        data: {
          'prompt': prompt,
          'model': model,
          'tier_id': tierId,
          'allowed_models': allowedModels,
          'has_image': hasImage,
          'has_tools': hasTools,
          'override_mode': ?(overrideMode != null && overrideMode.isNotEmpty ? overrideMode : null),
          'override_strategy': ?(overrideStrategy != null && overrideStrategy.isNotEmpty ? overrideStrategy : null),
          'use_llm_classifier': ?useLlmClassifier,
          'record_stats': recordStats,
        },
      );
      if (res.data is Map) {
        return (res.data as Map).cast<String, dynamic>();
      }
      return {};
    } on DioException catch (e) {
      final detail = e.response?.data?['error'] ?? e.message;
      throw Exception('Error simulando enrutamiento: $detail');
    }
  }

  Future<Map<String, dynamic>> clearHistory({bool resetCounters = false}) async {
    try {
      final res = await _client.dio.post(
        '/admin/discovery/router/clear',
        data: {'reset_counters': resetCounters},
      );
      if (res.data is Map) {
        return (res.data as Map).cast<String, dynamic>();
      }
      return {};
    } on DioException catch (e) {
      final detail = e.response?.data?['error'] ?? e.message;
      throw Exception('Error limpiando historial de enrutamiento: $detail');
    }
  }
}
