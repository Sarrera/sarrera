import 'package:dio/dio.dart';
import '../../../core/constants/api_constants.dart';
import '../../../core/network/api_client.dart';
import '../domain/workload_models.dart';

class WorkloadsRepository {
  final ApiClient _client = ApiClient();

  Future<Map<String, dynamic>> getOverview({bool refresh = false}) async {
    final res = await _client.dio.get(
      ApiConstants.workloadsOverview,
      queryParameters: refresh ? {'refresh': '1'} : null,
    );
    if (res.data is Map) return (res.data as Map).cast<String, dynamic>();
    return {};
  }

  Future<List<WorkloadItem>> listWorkloads({String? kind, bool mine = false}) async {
    final q = <String, dynamic>{};
    if (kind != null && kind.isNotEmpty) q['type'] = kind;
    if (mine) q['mine'] = '1';
    final res = await _client.dio.get(ApiConstants.workloadsList, queryParameters: q.isEmpty ? null : q);
    final list = (res.data is Map ? (res.data['workloads'] as List?) : null) ?? const [];
    return list.whereType<Map>().map((m) => WorkloadItem.fromJson(m.cast<String, dynamic>())).toList();
  }

  Future<List<WorkloadProject>> listProjects() async {
    final res = await _client.dio.get(ApiConstants.workloadsProjects);
    final list = (res.data is Map ? (res.data['projects'] as List?) : null) ?? const [];
    return list.whereType<Map>().map((m) => WorkloadProject.fromJson(m.cast<String, dynamic>())).toList();
  }

  Future<List<WorkloadEnvironment>> listEnvironments() async {
    final res = await _client.dio.get(ApiConstants.workloadsEnvironments);
    final list = (res.data is Map ? (res.data['environments'] as List?) : null) ?? const [];
    return list.whereType<Map>().map((m) => WorkloadEnvironment.fromJson(m.cast<String, dynamic>())).toList();
  }

  Future<List<ComputeProfile>> listComputeProfiles() async {
    final res = await _client.dio.get(ApiConstants.workloadsComputeProfiles);
    final list = (res.data is Map ? (res.data['compute_profiles'] as List?) : null) ?? const [];
    return list.whereType<Map>().map((m) => ComputeProfile.fromJson(m.cast<String, dynamic>())).toList();
  }

  Future<List<DataSourceItem>> listDataSources() async {
    final res = await _client.dio.get(ApiConstants.workloadsDataSources);
    final list = (res.data is Map ? (res.data['data_sources'] as List?) : null) ?? const [];
    return list.whereType<Map>().map((m) => DataSourceItem.fromJson(m.cast<String, dynamic>())).toList();
  }

  Future<List<WorkloadTemplate>> listTemplates() async {
    final res = await _client.dio.get(ApiConstants.workloadsTemplates);
    final list = (res.data is Map ? (res.data['templates'] as List?) : null) ?? const [];
    return list.whereType<Map>().map((m) => WorkloadTemplate.fromJson(m.cast<String, dynamic>())).toList();
  }

  Future<List<WorkerNodeTelemetry>> getWorkerTelemetry({bool refresh = true}) async {
    final res = await _client.dio.get(
      '${ApiConstants.workloadsWorkers}/telemetry',
      queryParameters: refresh ? {'refresh': '1'} : null,
    );
    final list = (res.data is Map ? (res.data['workers'] as List?) : null) ?? const [];
    return list.whereType<Map>().map((m) => WorkerNodeTelemetry.fromJson(m.cast<String, dynamic>())).toList();
  }

  Future<WorkloadItem> submitWorkload(Map<String, dynamic> payload) async {
    final data = await _post(ApiConstants.workloadsList, payload, 'Error launching workload');
    return WorkloadItem.fromJson((data['workload'] as Map).cast<String, dynamic>());
  }

  Future<void> workloadAction(String id, String action, {Map<String, dynamic>? body}) async {
    await _post('${ApiConstants.workloadsList}/$id/$action', body ?? const {}, 'Error on $action');
  }

  Future<Map<String, dynamic>> getLogs(String id, {int tail = 200}) async {
    final res = await _client.dio.get('${ApiConstants.workloadsList}/$id/logs', queryParameters: {'tail': tail});
    if (res.data is Map) return (res.data as Map).cast<String, dynamic>();
    return {'logs': ''};
  }

  Future<List<Map<String, dynamic>>> getEvents(String id) async {
    final res = await _client.dio.get('${ApiConstants.workloadsList}/$id/events');
    final list = (res.data is Map ? (res.data['events'] as List?) : null) ?? const [];
    return list.whereType<Map>().map((m) => m.cast<String, dynamic>()).toList();
  }

  Future<Map<String, dynamic>> triggerSchedulerTick() async {
    return _post(ApiConstants.workloadsSchedulerTick, const {}, 'Error running scheduler');
  }

  Future<void> saveProject(Map<String, dynamic> payload) async {
    await _post(ApiConstants.workloadsProjects, payload, 'Error saving project');
  }

  Future<void> deleteProject(String id) async {
    await _post('${ApiConstants.workloadsProjects}/delete', {'id': id}, 'Error deleting project');
  }

  Future<void> saveEnvironment(Map<String, dynamic> payload) async {
    await _post(ApiConstants.workloadsEnvironments, payload, 'Error saving environment');
  }

  Future<void> saveDataSource(Map<String, dynamic> payload) async {
    await _post(ApiConstants.workloadsDataSources, payload, 'Error saving data source');
  }

  Future<void> saveWorker(Map<String, dynamic> payload) async {
    await _post(ApiConstants.workloadsWorkers, payload, 'Error saving worker');
  }

  Future<void> deleteWorker(String nodeName) async {
    await _post('${ApiConstants.workloadsWorkers}/delete', {'node_name': nodeName}, 'Error deleting worker');
  }

  Future<Map<String, dynamic>> _post(String path, Map<String, dynamic> body, String fallbackErr) async {
    try {
      final res = await _client.dio.post(path, data: body);
      if (res.data is Map) return (res.data as Map).cast<String, dynamic>();
      return {};
    } on DioException catch (e) {
      final msg = e.response?.data is Map ? (e.response!.data['error']?.toString() ?? e.message) : e.message;
      throw Exception('$fallbackErr: $msg');
    }
  }
}
