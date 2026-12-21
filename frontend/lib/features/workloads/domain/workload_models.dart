class WorkloadProject {
  final String id;
  final String name;
  final String department;
  final String description;
  final String groupId;
  final String poolId;
  final double deservedGpus;
  final double limitGpus;
  final double deservedVramGb;
  final double limitVramGb;
  final double overQuotaWeight;
  final double allocatedGpus;
  final double allocatedVramGb;
  final int runningWorkloads;
  final int queuedWorkloads;
  final String status;

  const WorkloadProject({
    required this.id,
    required this.name,
    required this.department,
    required this.description,
    required this.groupId,
    required this.poolId,
    required this.deservedGpus,
    required this.limitGpus,
    required this.deservedVramGb,
    required this.limitVramGb,
    required this.overQuotaWeight,
    required this.allocatedGpus,
    required this.allocatedVramGb,
    required this.runningWorkloads,
    required this.queuedWorkloads,
    required this.status,
  });

  factory WorkloadProject.fromJson(Map<String, dynamic> j) => WorkloadProject(
        id: j['id']?.toString() ?? '',
        name: j['name']?.toString() ?? '',
        department: j['department']?.toString() ?? 'General',
        description: j['description']?.toString() ?? '',
        groupId: j['group_id']?.toString() ?? 'default',
        poolId: j['pool_id']?.toString() ?? 'pool-gpu-premium',
        deservedGpus: (j['deserved_gpus'] as num?)?.toDouble() ?? 0.0,
        limitGpus: (j['limit_gpus'] as num?)?.toDouble() ?? 1.0,
        deservedVramGb: (j['deserved_vram_gb'] as num?)?.toDouble() ?? 0.0,
        limitVramGb: (j['limit_vram_gb'] as num?)?.toDouble() ?? 24.0,
        overQuotaWeight: (j['over_quota_weight'] as num?)?.toDouble() ?? 1.0,
        allocatedGpus: (j['allocated_gpus'] as num?)?.toDouble() ?? 0.0,
        allocatedVramGb: (j['allocated_vram_gb'] as num?)?.toDouble() ?? 0.0,
        runningWorkloads: (j['running_workloads'] as num?)?.toInt() ?? 0,
        queuedWorkloads: (j['queued_workloads'] as num?)?.toInt() ?? 0,
        status: j['status']?.toString() ?? 'IDLE',
      );
}

class WorkloadEnvironment {
  final String id;
  final String name;
  final String description;
  final String kind;
  final String image;
  final int port;
  final bool preserveBasePath;
  final bool isBuiltin;

  const WorkloadEnvironment({
    required this.id,
    required this.name,
    required this.description,
    required this.kind,
    required this.image,
    required this.port,
    required this.preserveBasePath,
    required this.isBuiltin,
  });

  factory WorkloadEnvironment.fromJson(Map<String, dynamic> j) => WorkloadEnvironment(
        id: j['id']?.toString() ?? '',
        name: j['name']?.toString() ?? '',
        description: j['description']?.toString() ?? '',
        kind: j['kind']?.toString() ?? 'workspace',
        image: j['image']?.toString() ?? '',
        port: (j['port'] as num?)?.toInt() ?? 0,
        preserveBasePath: j['preserve_base_path'] == true,
        isBuiltin: j['is_builtin'] == true,
      );
}

class ComputeProfile {
  final String id;
  final String name;
  final String description;
  final String poolId;
  final double gpuFraction;
  final double vramGb;
  final double cpuCores;
  final double ramGb;
  final String sharingMode;

  const ComputeProfile({
    required this.id,
    required this.name,
    required this.description,
    required this.poolId,
    required this.gpuFraction,
    required this.vramGb,
    required this.cpuCores,
    required this.ramGb,
    required this.sharingMode,
  });

  factory ComputeProfile.fromJson(Map<String, dynamic> j) => ComputeProfile(
        id: j['id']?.toString() ?? '',
        name: j['name']?.toString() ?? '',
        description: j['description']?.toString() ?? '',
        poolId: j['pool_id']?.toString() ?? 'pool-gpu-premium',
        gpuFraction: (j['gpu_fraction'] as num?)?.toDouble() ?? 0.0,
        vramGb: (j['vram_gb'] as num?)?.toDouble() ?? 0.0,
        cpuCores: (j['cpu_cores'] as num?)?.toDouble() ?? 2.0,
        ramGb: (j['ram_gb'] as num?)?.toDouble() ?? 4.0,
        sharingMode: j['sharing_mode']?.toString() ?? 'cpu_only',
      );
}

class DataSourceItem {
  final String id;
  final String name;
  final String kind;
  final String uri;
  final String mountPath;
  final bool readOnly;

  const DataSourceItem({
    required this.id,
    required this.name,
    required this.kind,
    required this.uri,
    required this.mountPath,
    required this.readOnly,
  });

  factory DataSourceItem.fromJson(Map<String, dynamic> j) => DataSourceItem(
        id: j['id']?.toString() ?? '',
        name: j['name']?.toString() ?? '',
        kind: j['kind']?.toString() ?? 'volume',
        uri: j['uri']?.toString() ?? '',
        mountPath: j['mount_path']?.toString() ?? '/data',
        readOnly: j['read_only'] == true,
      );
}

class WorkloadTemplate {
  final String id;
  final String name;
  final String description;
  final String kind;
  final String environmentId;
  final String computeProfileId;
  final List<String> dataSourceIds;
  final int defaultIdleTimeoutMin;

  const WorkloadTemplate({
    required this.id,
    required this.name,
    required this.description,
    required this.kind,
    required this.environmentId,
    required this.computeProfileId,
    required this.dataSourceIds,
    required this.defaultIdleTimeoutMin,
  });

  factory WorkloadTemplate.fromJson(Map<String, dynamic> j) => WorkloadTemplate(
        id: j['id']?.toString() ?? '',
        name: j['name']?.toString() ?? '',
        description: j['description']?.toString() ?? '',
        kind: j['kind']?.toString() ?? 'workspace',
        environmentId: j['environment_id']?.toString() ?? '',
        computeProfileId: j['compute_profile_id']?.toString() ?? '',
        dataSourceIds: (j['data_source_ids'] as List?)?.map((e) => e.toString()).toList() ?? const [],
        defaultIdleTimeoutMin: (j['default_idle_timeout_min'] as num?)?.toInt() ?? 30,
      );
}

class WorkloadItem {
  final String id;
  final String name;
  final String kind;
  final String projectId;
  final String owner;
  final String status;
  final String statusReason;
  final String nodeName;
  final int hostPort;
  final List<String> assignedGpus;
  final double gpuFraction;
  final double vramGb;
  final double cpuCores;
  final double ramGb;
  final bool emulatedGpu;
  final bool preemptible;
  final int preemptionCount;
  final int idleTimeoutMin;
  final String modelAlias;
  final String litellmModelId;
  final String accessUrl;
  final String image;
  final int createdAt;

  const WorkloadItem({
    required this.id,
    required this.name,
    required this.kind,
    required this.projectId,
    required this.owner,
    required this.status,
    required this.statusReason,
    required this.nodeName,
    required this.hostPort,
    required this.assignedGpus,
    required this.gpuFraction,
    required this.vramGb,
    required this.cpuCores,
    required this.ramGb,
    required this.emulatedGpu,
    required this.preemptible,
    required this.preemptionCount,
    required this.idleTimeoutMin,
    required this.modelAlias,
    required this.litellmModelId,
    required this.accessUrl,
    required this.image,
    required this.createdAt,
  });

  factory WorkloadItem.fromJson(Map<String, dynamic> j) => WorkloadItem(
        id: j['id']?.toString() ?? '',
        name: j['name']?.toString() ?? '',
        kind: j['kind']?.toString() ?? 'workspace',
        projectId: j['project_id']?.toString() ?? '',
        owner: j['owner']?.toString() ?? '',
        status: j['status']?.toString() ?? 'QUEUED',
        statusReason: j['status_reason']?.toString() ?? '',
        nodeName: j['node_name']?.toString() ?? '',
        hostPort: (j['host_port'] as num?)?.toInt() ?? 0,
        assignedGpus: (j['assigned_gpus'] as List?)?.map((e) => e.toString()).toList() ?? const [],
        gpuFraction: (j['gpu_fraction'] as num?)?.toDouble() ?? 0.0,
        vramGb: (j['vram_gb'] as num?)?.toDouble() ?? 0.0,
        cpuCores: (j['cpu_cores'] as num?)?.toDouble() ?? 0.0,
        ramGb: (j['ram_gb'] as num?)?.toDouble() ?? 0.0,
        emulatedGpu: j['emulated_gpu'] == true,
        preemptible: j['preemptible'] == true,
        preemptionCount: (j['preemption_count'] as num?)?.toInt() ?? 0,
        idleTimeoutMin: (j['idle_timeout_min'] as num?)?.toInt() ?? 0,
        modelAlias: j['model_alias']?.toString() ?? '',
        litellmModelId: j['litellm_model_id']?.toString() ?? '',
        accessUrl: j['access_url']?.toString() ?? '',
        image: j['image']?.toString() ?? '',
        createdAt: (j['created_at'] as num?)?.toInt() ?? 0,
      );
}

class GpuDeviceTelemetry {
  final String id;
  final String uuid;
  final String name;
  final int vramTotalMb;
  final int vramUsedMb;
  final int vramFreeMb;
  final double allocatedFraction;
  final double utilizationPct;
  final bool emulated;
  final String sharingMode;
  final List<Map<String, dynamic>> workloads;

  const GpuDeviceTelemetry({
    required this.id,
    required this.uuid,
    required this.name,
    required this.vramTotalMb,
    required this.vramUsedMb,
    required this.vramFreeMb,
    required this.allocatedFraction,
    required this.utilizationPct,
    required this.emulated,
    required this.sharingMode,
    required this.workloads,
  });

  factory GpuDeviceTelemetry.fromJson(Map<String, dynamic> j) => GpuDeviceTelemetry(
        id: j['id']?.toString() ?? '',
        uuid: j['uuid']?.toString() ?? '',
        name: j['name']?.toString() ?? 'GPU',
        vramTotalMb: (j['vram_total_mb'] as num?)?.toInt() ?? 0,
        vramUsedMb: (j['vram_used_mb'] as num?)?.toInt() ?? 0,
        vramFreeMb: (j['vram_free_mb'] as num?)?.toInt() ?? 0,
        allocatedFraction: (j['allocated_fraction'] as num?)?.toDouble() ?? 0.0,
        utilizationPct: (j['utilization_pct'] as num?)?.toDouble() ?? 0.0,
        emulated: j['emulated'] == true,
        sharingMode: j['sharing_mode']?.toString() ?? 'mps_soft_fraction',
        workloads: (j['workloads'] as List?)
                ?.whereType<Map>()
                .map((m) => m.cast<String, dynamic>())
                .toList() ??
            const [],
      );
}

class WorkerNodeTelemetry {
  final String nodeName;
  final String workerUrl;
  final String poolId;
  final bool reachable;
  final bool emulatedGpuMode;
  final int cpuCores;
  final int ramTotalMb;
  final double ollamaLoadedVramGb;
  final String error;
  final List<GpuDeviceTelemetry> gpus;

  const WorkerNodeTelemetry({
    required this.nodeName,
    required this.workerUrl,
    required this.poolId,
    required this.reachable,
    required this.emulatedGpuMode,
    required this.cpuCores,
    required this.ramTotalMb,
    required this.ollamaLoadedVramGb,
    required this.error,
    required this.gpus,
  });

  factory WorkerNodeTelemetry.fromJson(Map<String, dynamic> j) => WorkerNodeTelemetry(
        nodeName: j['node_name']?.toString() ?? '',
        workerUrl: j['worker_url']?.toString() ?? '',
        poolId: j['pool_id']?.toString() ?? '',
        reachable: j['reachable'] == true,
        emulatedGpuMode: j['emulated_gpu_mode'] == true,
        cpuCores: (j['cpu_cores'] as num?)?.toInt() ?? 0,
        ramTotalMb: (j['ram_total_mb'] as num?)?.toInt() ?? 0,
        ollamaLoadedVramGb: (j['ollama_loaded_vram_gb'] as num?)?.toDouble() ?? 0.0,
        error: j['error']?.toString() ?? '',
        gpus: (j['gpus'] as List?)
                ?.whereType<Map>()
                .map((m) => GpuDeviceTelemetry.fromJson(m.cast<String, dynamic>()))
                .toList() ??
            const [],
      );
}
