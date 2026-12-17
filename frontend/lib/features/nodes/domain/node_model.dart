class NodeHardwareMetrics {
  final double cpuPercent;
  final double memoryPercent;
  final double diskPercent;
  final double? gpuPercent;
  final String gpuLabel;
  final bool isLive;

  const NodeHardwareMetrics({
    this.cpuPercent = 0.0,
    this.memoryPercent = 0.0,
    this.diskPercent = 0.0,
    this.gpuPercent,
    this.gpuLabel = 'CPU Mode',
    this.isLive = false,
  });

  NodeHardwareMetrics copyWith({
    double? cpuPercent,
    double? memoryPercent,
    double? diskPercent,
    double? gpuPercent,
    String? gpuLabel,
    bool? isLive,
  }) {
    return NodeHardwareMetrics(
      cpuPercent: cpuPercent ?? this.cpuPercent,
      memoryPercent: memoryPercent ?? this.memoryPercent,
      diskPercent: diskPercent ?? this.diskPercent,
      gpuPercent: gpuPercent ?? this.gpuPercent,
      gpuLabel: gpuLabel ?? this.gpuLabel,
      isLive: isLive ?? this.isLive,
    );
  }
}

class NodeModel {
  final String id;
  final String modelName;
  final String backendModel;
  final String apiBase;
  final int? rpm;
  final int? weight;
  final bool isDynamic;
  final bool isBlocked;
  final NodeHardwareMetrics? metrics;

  const NodeModel({
    required this.id,
    required this.modelName,
    required this.backendModel,
    required this.apiBase,
    this.rpm,
    this.weight,
    this.isDynamic = true,
    this.isBlocked = false,
    this.metrics,
  });

  String get hostIp {
    try {
      final uri = Uri.tryParse(apiBase);
      if (uri != null && uri.host.isNotEmpty) return uri.host;
    } catch (_) {}
    return apiBase;
  }

  String get vmName {
    final lower = modelName.toLowerCase();
    final ip = hostIp;
    if (lower.contains('node-1') || ip.endsWith('.46')) return 'sarrera-node-1';
    if (lower.contains('node-2') || ip.endsWith('.47')) return 'sarrera-node-2';
    if (lower.contains('node-3') || ip.endsWith('.50')) return 'sarrera-node-3';
    if (lower.startsWith('multipass-')) {
      return 'sarrera-${lower.replaceAll('multipass-', '')}';
    }
    return modelName;
  }

  String? get cadvisorUrl {
    final ip = hostIp;
    if (ip.isNotEmpty && ip.contains('.')) {
      return 'http://$ip:8080/containers/';
    }
    return null;
  }

  NodeModel copyWith({
    String? id,
    String? modelName,
    String? backendModel,
    String? apiBase,
    int? rpm,
    int? weight,
    bool? isDynamic,
    bool? isBlocked,
    NodeHardwareMetrics? metrics,
  }) {
    return NodeModel(
      id: id ?? this.id,
      modelName: modelName ?? this.modelName,
      backendModel: backendModel ?? this.backendModel,
      apiBase: apiBase ?? this.apiBase,
      rpm: rpm ?? this.rpm,
      weight: weight ?? this.weight,
      isDynamic: isDynamic ?? this.isDynamic,
      isBlocked: isBlocked ?? this.isBlocked,
      metrics: metrics ?? this.metrics,
    );
  }

  factory NodeModel.fromJson(Map<String, dynamic> json, [NodeHardwareMetrics? metrics]) {
    final params = json['litellm_params'] as Map<String, dynamic>? ?? {};
    final modelInfo = json['model_info'] as Map<String, dynamic>? ?? {};
    final modelId = modelInfo['id'] ?? json['id'] ?? '';
    final blocked = (modelInfo['blocked'] == true) || (json['blocked'] == true);

    return NodeModel(
      id: modelId.toString(),
      modelName: json['model_name'] ?? 'Unknown',
      backendModel: params['model'] ?? 'default',
      apiBase: params['api_base'] ?? 'Cluster / Local',
      rpm: (params['rpm'] as num?)?.toInt(),
      weight: (params['weight'] as num?)?.toInt(),
      isDynamic: modelId.toString().isNotEmpty,
      isBlocked: blocked,
      metrics: metrics,
    );
  }
}

class OllamaModelDetail {
  final String name;
  final int sizeBytes;
  final String modifiedAt;
  final String family;
  final String parameterSize;
  final String quantizationLevel;

  const OllamaModelDetail({
    required this.name,
    this.sizeBytes = 0,
    this.modifiedAt = '',
    this.family = '',
    this.parameterSize = '',
    this.quantizationLevel = '',
  });

  factory OllamaModelDetail.fromJson(Map<String, dynamic> json) {
    return OllamaModelDetail(
      name: json['name']?.toString() ?? '',
      sizeBytes: (json['size_bytes'] as num?)?.toInt() ?? 0,
      modifiedAt: json['modified_at']?.toString() ?? '',
      family: json['family']?.toString() ?? '',
      parameterSize: json['parameter_size']?.toString() ?? '',
      quantizationLevel: json['quantization_level']?.toString() ?? '',
    );
  }

  String get formattedSize {
    if (sizeBytes <= 0) return '';
    final gb = sizeBytes / (1024 * 1024 * 1024);
    if (gb >= 1.0) return '${gb.toStringAsFixed(1)} GB';
    final mb = sizeBytes / (1024 * 1024);
    return '${mb.toStringAsFixed(0)} MB';
  }
}

class HostLiteLLMRoute {
  final String id;
  final String modelName;
  final String backendModel;
  final String rawModel;
  final String apiBase;
  final int? rpm;
  final int? tpm;
  final int weight;

  const HostLiteLLMRoute({
    required this.id,
    required this.modelName,
    required this.backendModel,
    required this.rawModel,
    required this.apiBase,
    this.rpm,
    this.tpm,
    this.weight = 1,
  });

  factory HostLiteLLMRoute.fromJson(Map<String, dynamic> json) {
    return HostLiteLLMRoute(
      id: json['id']?.toString() ?? '',
      modelName: json['model_name']?.toString() ?? '',
      backendModel: json['backend_model']?.toString() ?? '',
      rawModel: json['raw_model']?.toString() ?? '',
      apiBase: json['api_base']?.toString() ?? '',
      rpm: (json['rpm'] as num?)?.toInt(),
      tpm: (json['tpm'] as num?)?.toInt(),
      weight: (json['weight'] as num?)?.toInt() ?? 1,
    );
  }
}

class HostModel {
  final String host;
  final String nodeName;
  final String apiBase;
  final String role;
  final String source;
  final String engine;
  final Map<String, dynamic> capabilities;
  final bool reachable;
  final int? latencyMs;
  final String version;
  final String? error;
  final List<String> models;
  final List<OllamaModelDetail> modelsDetail;
  final List<String> runningModels;
  final List<HostLiteLLMRoute> litellmRoutes;
  final List<Map<String, dynamic>> activePulls;
  final NodeHardwareMetrics? metrics;

  const HostModel({
    required this.host,
    required this.nodeName,
    required this.apiBase,
    this.role = 'worker-node',
    this.source = 'cluster',
    this.engine = 'ollama',
    this.capabilities = const {},
    this.reachable = false,
    this.latencyMs,
    this.version = 'unknown',
    this.error,
    this.models = const [],
    this.modelsDetail = const [],
    this.runningModels = const [],
    this.litellmRoutes = const [],
    this.activePulls = const [],
    this.metrics,
  });

  bool get isMagnitude => engine.toLowerCase() == 'magnitude';
  String get engineLabel => isMagnitude ? 'Magnitude' : 'Ollama';

  factory HostModel.fromJson(Map<String, dynamic> json, [NodeHardwareMetrics? metrics]) {
    final rawModels = json['models'] as List<dynamic>? ?? [];
    final rawDetail = json['models_detail'] as List<dynamic>? ?? [];
    final rawRunning = json['running_models'] as List<dynamic>? ?? [];
    final rawRoutes = json['litellm_routes'] as List<dynamic>? ?? [];
    final rawPulls = json['active_pulls'] as List<dynamic>? ?? [];
    final rawCaps = json['capabilities'];

    return HostModel(
      host: json['host']?.toString() ?? '',
      nodeName: json['node_name']?.toString() ?? json['host']?.toString() ?? 'node',
      apiBase: json['api_base']?.toString() ?? '',
      role: json['role']?.toString() ?? 'worker-node',
      source: json['source']?.toString() ?? 'cluster',
      engine: json['engine']?.toString() ?? 'ollama',
      capabilities: rawCaps is Map ? rawCaps.cast<String, dynamic>() : const {},
      reachable: json['reachable'] == true,
      latencyMs: (json['latency_ms'] as num?)?.toInt(),
      version: json['version']?.toString() ?? 'unknown',
      error: json['error']?.toString(),
      models: rawModels.map((e) => e.toString()).toList(),
      modelsDetail: rawDetail
          .whereType<Map>()
          .map((e) => OllamaModelDetail.fromJson(e.cast<String, dynamic>()))
          .toList(),
      runningModels: rawRunning
          .map((e) => e is Map ? (e['name']?.toString() ?? '') : e.toString())
          .where((s) => s.isNotEmpty)
          .toList(),
      litellmRoutes: rawRoutes
          .whereType<Map>()
          .map((e) => HostLiteLLMRoute.fromJson(e.cast<String, dynamic>()))
          .toList(),
      activePulls: rawPulls
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList(),
      metrics: metrics,
    );
  }
}

