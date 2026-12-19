import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import '../../../core/constants/api_constants.dart';
import '../../../core/network/api_client.dart';
import '../domain/node_model.dart';

class NodeRepository {
  final ApiClient _client = ApiClient();
  final Dio _pingDio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 4),
    receiveTimeout: const Duration(seconds: 4),
  ));

  Map<String, double> _parsePrometheusVector(dynamic rawData) {
    final Map<String, double> results = {};
    try {
      dynamic data = rawData;
      if (data is String) {
        try {
          data = jsonDecode(data);
        } catch (_) {}
      }

      if (data is Map && data['status'] == 'success') {
        final dataObj = data['data'];
        final List<dynamic> list = (dataObj is Map ? dataObj['result'] : null) as List<dynamic>? ?? [];
        for (final item in list) {
          if (item is! Map) continue;
          final metric = item['metric'];
          String instance = '';
          String nodeName = '';
          if (metric is Map) {
            instance = metric['instance']?.toString() ?? '';
            nodeName = metric['node_name']?.toString() ?? '';
          }
          final valueList = item['value'];
          if (valueList is List && valueList.length >= 2) {
            final valStr = valueList[1]?.toString() ?? '';
            final val = double.tryParse(valStr);
            if (val != null) {
              if (instance.isNotEmpty) {
                results[instance] = val;
                if (instance.contains(':')) {
                  results[instance.split(':').first] = val;
                }
              }
              if (nodeName.isNotEmpty) {
                results[nodeName] = val;
              }
            }
          }
        }
      }
    } catch (e) {
      debugPrint('Error parsing Prometheus vector: $e');
    }
    return results;
  }

  String _extractHost(String apiBase) {
    try {
      final uri = Uri.tryParse(apiBase);
      if (uri != null && uri.host.isNotEmpty) {
        return uri.host;
      }
    } catch (_) {}
    return apiBase;
  }

  Future<dynamic> _safePromQuery(String query) async {
    try {
      final res = await _client.dio.get(
        ApiConstants.prometheusQuery,
        queryParameters: {'query': query},
      );
      return res.data;
    } catch (e) {
      debugPrint('Prometheus query error for [$query]: $e');
      return null;
    }
  }

  Future<Map<String, NodeHardwareMetrics>> fetchPrometheusMetrics() async {
    final Map<String, NodeHardwareMetrics> metricsMap = {};
    try {
      final futures = await Future.wait([
        _safePromQuery('100-(avg by (instance) (rate(node_cpu_seconds_total{mode="idle"}[1m]))*100)'),
        _safePromQuery('((node_memory_MemTotal_bytes-node_memory_MemAvailable_bytes)/node_memory_MemTotal_bytes)*100'),
        _safePromQuery('((node_filesystem_size_bytes{mountpoint="/"}-node_filesystem_avail_bytes{mountpoint="/"})/node_filesystem_size_bytes{mountpoint="/"})*100'),
        _safePromQuery('DCGM_FI_DEV_GPU_UTIL or (container_gpu_utilization * 100) or (nvidia_smi_utilization_gpu_ratio * 100)'),
      ]);

      final cpuMap = _parsePrometheusVector(futures[0]);
      final memMap = _parsePrometheusVector(futures[1]);
      final diskMap = _parsePrometheusVector(futures[2]);
      final gpuMap = _parsePrometheusVector(futures[3]);

      final allKeys = {...cpuMap.keys, ...memMap.keys, ...diskMap.keys, ...gpuMap.keys};
      for (final key in allKeys) {
        final gpuVal = gpuMap[key];
        metricsMap[key] = NodeHardwareMetrics(
          cpuPercent: (cpuMap[key] ?? 0.0).clamp(0.0, 100.0),
          memoryPercent: (memMap[key] ?? 0.0).clamp(0.0, 100.0),
          diskPercent: (diskMap[key] ?? 0.0).clamp(0.0, 100.0),
          gpuPercent: gpuVal,
          gpuLabel: gpuVal != null ? 'NVIDIA GPU (${gpuVal.toStringAsFixed(0)}%)' : 'CPU Mode',
          isLive: true,
        );
      }
    } catch (e) {
      debugPrint('Error in fetchPrometheusMetrics: $e');
    }
    return metricsMap;
  }

  NodeHardwareMetrics? _findMetricsForNode(NodeModel model, Map<String, NodeHardwareMetrics> metricsMap) {
    if (metricsMap.isEmpty) return null;

    // The discovery service labels every target with instance=<host> (and the
    // parser also indexes host:port), so exact matches are sufficient. Fuzzy
    // substring matching caused false positives (e.g. 10.0.0.1 vs 10.0.0.10).
    final host = _extractHost(model.apiBase);
    if (host.isNotEmpty) {
      return metricsMap[host] ?? metricsMap['$host:9100'] ?? metricsMap[model.modelName];
    }
    return metricsMap[model.modelName];
  }

  Future<Map<String, String>> _fetchDiscoveryEnvMap() async {
    try {
      final res = await _client.dio.get(ApiConstants.getDiscoveryUrl());
      if (res.statusCode == 200 && res.data is Map) {
        final rawMap = res.data['env_map'];
        if (rawMap is Map) {
          return rawMap.map((k, v) => MapEntry(k.toString(), v.toString()));
        }
      }
    } catch (e) {
      debugPrint('Discovery env_map fetch warning: $e');
    }
    return {};
  }

  Future<List<NodeModel>> getNodes() async {
    try {
      final responseFuture = _client.dio.get(ApiConstants.modelInfo);
      final metricsFuture = fetchPrometheusMetrics();
      final envMapFuture = _fetchDiscoveryEnvMap();

      final results = await Future.wait([responseFuture, metricsFuture, envMapFuture]);
      final response = results[0] as Response;
      final metricsMap = results[1] as Map<String, NodeHardwareMetrics>;
      final envMap = results[2] as Map<String, String>;

      if (response.statusCode == 200 && response.data != null) {
        final List<dynamic> data = response.data['data'] as List<dynamic>? ?? [];
        return data.map((item) {
          var model = NodeModel.fromJson(item as Map<String, dynamic>);
          final resolvedBase = envMap[model.apiBase];
          if (resolvedBase != null && resolvedBase.isNotEmpty) {
            model = model.copyWith(apiBase: resolvedBase);
          }
          final metrics = _findMetricsForNode(model, metricsMap);
          return model.copyWith(metrics: metrics);
        }).toList();
      }
      return [];
    } on DioException catch (e) {
      throw Exception('Failed to load compute nodes: ${e.response?.data ?? e.message}');
    }
  }

  Future<bool> registerNode({
    required String modelAlias,
    required String backendModel,
    required String apiBase,
    int rpm = 60,
    int? weight,
    String? apiKey,
  }) async {
    try {
      final cleanBackend = backendModel.trim();
      final effectiveKey = (apiKey != null && apiKey.trim().isNotEmpty)
          ? apiKey.trim()
          : (cleanBackend.startsWith('openai/') ? 'magnitude-local' : null);
      final payload = {
        'model_name': modelAlias.trim(),
        'litellm_params': {
          'model': cleanBackend,
          'api_base': apiBase.trim(),
          'rpm': rpm,
          if (weight != null) 'weight': weight,
          if (effectiveKey != null) 'api_key': effectiveKey,
        }
      };

      final response = await _client.dio.post(
        ApiConstants.modelNew,
        data: payload,
      );
      return response.statusCode == 200;
    } on DioException catch (e) {
      final detail = e.response?.data?['detail'] ?? e.message;
      throw Exception('Failed to register node: $detail');
    }
  }

  Future<bool> deleteNode(String nodeId) async {
    try {
      final response = await _client.dio.post(
        ApiConstants.modelDelete,
        data: {'id': nodeId},
      );
      return response.statusCode == 200;
    } on DioException catch (e) {
      throw Exception('Failed to delete node: ${e.response?.data ?? e.message}');
    }
  }

  Future<bool> toggleBlockNode(String nodeId, bool blocked) async {
    try {
      final response = await _client.dio.patch(
        ApiConstants.modelUpdate(nodeId),
        data: {'blocked': blocked},
      );
      return response.statusCode == 200;
    } on DioException catch (e) {
      throw Exception('Failed to update node maintenance state: ${e.response?.data ?? e.message}');
    }
  }

  Future<int?> pingNode(String apiBase) async {
    // 1. Prefer server-side discovery probe so HTTPS browsers aren't blocked by Mixed Content
    try {
      final res = await _client.dio.get(
        '/admin/discovery/ping',
        queryParameters: {'url': apiBase},
      );
      if (res.statusCode == 200 && res.data is Map && res.data['reachable'] == true) {
        final ms = res.data['latency_ms'];
        if (ms is num) return ms.toInt();
      }
    } catch (_) {}

    // 2. Fallback to direct browser ping
    try {
      final stopwatch = Stopwatch()..start();
      await _pingDio.get('$apiBase/api/version');
      stopwatch.stop();
      return stopwatch.elapsedMilliseconds;
    } catch (_) {
      return null;
    }
  }

  Future<List<HostModel>> getHostsInventory({bool forceRefresh = false}) async {
    final hostsUrl = forceRefresh ? '/admin/discovery/hosts?refresh=1' : '/admin/discovery/hosts';
    Response? res;
    Object? lastErr;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final results = await Future.wait([
          _client.dio.get(hostsUrl),
          fetchPrometheusMetrics(),
        ]);
        res = results[0] as Response;
        final metricsMap = results[1] as Map<String, NodeHardwareMetrics>;
        if (res.statusCode == 200 && res.data is Map) {
          final List<dynamic> rawHosts = res.data['hosts'] as List<dynamic>? ?? [];
          return rawHosts.whereType<Map>().map((item) {
            final map = item.cast<String, dynamic>();
            final host = map['host']?.toString() ?? '';
            final nodeName = map['node_name']?.toString() ?? '';
            final metrics = metricsMap[host] ??
                metricsMap['$host:9100'] ??
                (nodeName.isNotEmpty ? metricsMap[nodeName] : null);
            return HostModel.fromJson(map, metrics);
          }).toList();
        }
        lastErr = 'HTTP ${res.statusCode}: respuesta inesperada de /admin/discovery/hosts';
      } catch (e) {
        lastErr = e;
        debugPrint('Attempt ${attempt + 1} fetching hosts inventory failed: $e');
      }
      if (attempt == 0) {
        await Future.delayed(const Duration(milliseconds: 350));
      }
    }
    throw Exception('No se pudo cargar el inventario de hosts: $lastErr');
  }

  Future<Map<String, dynamic>> registerHost({
    required String nodeName,
    required String apiBase,
    String role = 'worker-node',
    String engine = 'ollama',
  }) async {
    try {
      final res = await _client.dio.post(
        '/admin/discovery/hosts',
        data: {
          'node_name': nodeName.trim(),
          'api_base': apiBase.trim(),
          'role': role.trim(),
          'engine': engine.trim(),
        },
      );
      if (res.data is Map) {
        return (res.data as Map).cast<String, dynamic>();
      }
      return {'status': 'ok'};
    } on DioException catch (e) {
      final detail = e.response?.data?['error'] ?? e.message;
      throw Exception('Failed to register host: $detail');
    }
  }

  Future<bool> deleteHost(String host) async {
    try {
      final res = await _client.dio.post(
        '/admin/discovery/hosts/delete',
        data: {'host': host.trim()},
      );
      return res.statusCode == 200;
    } catch (e) {
      throw Exception('Failed to remove host: $e');
    }
  }

  Future<Map<String, dynamic>> pullModelOnHost({
    required String apiBase,
    required String modelName,
  }) async {
    try {
      final res = await _client.dio.post(
        '/admin/discovery/hosts/pull',
        data: {
          'api_base': apiBase.trim(),
          'model': modelName.trim(),
        },
      );
      if (res.data is Map) {
        return (res.data as Map).cast<String, dynamic>();
      }
      return {'status': 'pull_initiated'};
    } on DioException catch (e) {
      final detail = e.response?.data?['error'] ?? e.message;
      throw Exception('Failed to pull model on host: $detail');
    }
  }

  Future<bool> deleteModelOnHost({
    required String apiBase,
    required String modelName,
  }) async {
    try {
      final res = await _client.dio.post(
        '/admin/discovery/hosts/delete-model',
        data: {
          'api_base': apiBase.trim(),
          'model': modelName.trim(),
        },
      );
      return res.statusCode == 200;
    } on DioException catch (e) {
      final detail = e.response?.data?['error'] ?? e.message;
      throw Exception('Failed to delete model on host: $detail');
    }
  }

  Future<Map<String, dynamic>> getQosStatus() async {
    try {
      final res = await _client.dio.get('/admin/discovery/qos/status');
      if (res.statusCode == 200 && res.data is Map) {
        return (res.data as Map).cast<String, dynamic>();
      }
      return {};
    } catch (e) {
      debugPrint('Error fetching QoS status: $e');
      return {};
    }
  }

  Future<Map<String, dynamic>> updateQosConfig(Map<String, dynamic> config) async {
    try {
      final res = await _client.dio.post(
        '/admin/discovery/qos/config',
        data: config,
      );
      if (res.data is Map) {
        return (res.data as Map).cast<String, dynamic>();
      }
      return {'status': 'updated'};
    } on DioException catch (e) {
      final detail = e.response?.data?['error'] ?? e.message;
      throw Exception('Failed to update QoS config: $detail');
    }
  }

  Future<Map<String, dynamic>> simulateQosBurst({int durationSec = 12}) async {
    try {
      final res = await _client.dio.post(
        '/admin/discovery/qos/simulate',
        data: {'duration_sec': durationSec},
      );
      if (res.data is Map) {
        return (res.data as Map).cast<String, dynamic>();
      }
      return {'status': 'simulation_started'};
    } on DioException catch (e) {
      final detail = e.response?.data?['error'] ?? e.message;
      throw Exception('Failed to start QoS simulation: $detail');
    }
  }

  Future<Map<String, dynamic>> clearQosQueue({bool resetHistory = false}) async {
    try {
      final res = await _client.dio.post(
        '/admin/discovery/qos/clear',
        data: {'reset_history': resetHistory},
      );
      if (res.data is Map) {
        return (res.data as Map).cast<String, dynamic>();
      }
      return {'status': 'cleared'};
    } on DioException catch (e) {
      final detail = e.response?.data?['error'] ?? e.message;
      throw Exception('Failed to clear QoS queue: $detail');
    }
  }
}


