import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import '../../../core/network/api_client.dart';

class AgentsRepository {
  final ApiClient _client = ApiClient();

  Future<Map<String, dynamic>> getStatus() async {
    try {
      final res = await _client.dio.get('/admin/agents/status');
      if (res.statusCode == 200 && res.data is Map) {
        return (res.data as Map).cast<String, dynamic>();
      }
      return {};
    } catch (e) {
      debugPrint('Error fetching Agent Substrate status: $e');
      return {};
    }
  }

  Future<Map<String, dynamic>> updatePolicy(Map<String, dynamic> patch) async {
    return _post('/admin/agents/policy', patch, 'Error actualizando política de agentes');
  }

  Future<Map<String, dynamic>> saveAgent(Map<String, dynamic> agent) async {
    return _post('/admin/agents/agents', agent, 'Error guardando agente');
  }

  Future<Map<String, dynamic>> deleteAgent(String idOrSlug) async {
    return _post('/admin/agents/agents/delete', {'id': idOrSlug}, 'Error eliminando agente');
  }

  Future<Map<String, dynamic>> saveConnector(Map<String, dynamic> connector) async {
    return _post('/admin/agents/connectors', connector, 'Error guardando conector MCP');
  }

  Future<Map<String, dynamic>> deleteConnector(String id) async {
    return _post('/admin/agents/connectors/delete', {'id': id}, 'Error eliminando conector');
  }

  Future<Map<String, dynamic>> startRun({
    required String agentSlug,
    required String prompt,
    bool dryRun = true,
  }) async {
    return _post(
      '/admin/agents/runs',
      {
        'agent_slug': agentSlug,
        'prompt': prompt,
        'dry_run': dryRun,
      },
      'Error ejecutando agente',
    );
  }

  Future<Map<String, dynamic>> getRun(String runId) async {
    try {
      final res = await _client.dio.get('/admin/agents/runs/$runId');
      if (res.data is Map && res.data['run'] is Map) {
        return (res.data['run'] as Map).cast<String, dynamic>();
      }
      return {};
    } on DioException catch (e) {
      final detail = e.response?.data?['error'] ?? e.message;
      throw Exception('Error cargando ejecución $runId: $detail');
    }
  }

  Future<Map<String, dynamic>> decideApproval(
    String approvalId, {
    required String decision,
    String note = '',
  }) async {
    return _post(
      '/admin/agents/approvals/$approvalId/decide',
      {'decision': decision, 'note': note},
      'Error decidiendo aprobación',
    );
  }

  Future<Map<String, dynamic>> getArtifact(String artifactId) async {
    try {
      final res = await _client.dio.get('/admin/agents/artifacts/$artifactId');
      if (res.data is Map && res.data['artifact'] is Map) {
        return (res.data['artifact'] as Map).cast<String, dynamic>();
      }
      return {};
    } on DioException catch (e) {
      final detail = e.response?.data?['error'] ?? e.message;
      throw Exception('Error cargando artefacto: $detail');
    }
  }

  Future<Map<String, dynamic>> saveArtifact({
    String? id,
    String? title,
    required String content,
    int? expectedVersion,
    String summary = '',
  }) async {
    return _post(
      '/admin/agents/artifacts',
      {
        if (id != null && id.isNotEmpty) 'id': id,
        if (title != null && title.isNotEmpty) 'title': title,
        'content': content,
        'author_type': 'human',
        if (expectedVersion != null) 'expected_version': expectedVersion,
        if (summary.isNotEmpty) 'summary': summary,
      },
      'Error guardando artefacto',
    );
  }

  Future<Map<String, dynamic>> addDocument({
    required String title,
    required String content,
    String filename = '',
  }) async {
    return _post(
      '/admin/agents/documents',
      {
        'title': title,
        'content': content,
        if (filename.isNotEmpty) 'filename': filename,
      },
      'Error añadiendo documento',
    );
  }

  Future<Map<String, dynamic>> deleteDocument(String id) async {
    return _post('/admin/agents/documents/delete', {'id': id}, 'Error eliminando documento');
  }

  Future<Map<String, dynamic>> saveMemory({
    required String subject,
    required String fact,
    String category = 'fact',
  }) async {
    return _post(
      '/admin/agents/memories',
      {'subject': subject, 'fact': fact, 'category': category},
      'Error guardando memoria',
    );
  }

  Future<Map<String, dynamic>> eraseSubjectMemories(String subject) async {
    return _post(
      '/admin/agents/memories/erase',
      {'subject': subject},
      'Error ejecutando borrado RGPD Art. 17',
    );
  }

  Future<Map<String, dynamic>> saveSchedule(Map<String, dynamic> schedule) async {
    return _post('/admin/agents/schedules', schedule, 'Error guardando tarea programada');
  }

  Future<Map<String, dynamic>> deleteSchedule(String id) async {
    return _post('/admin/agents/schedules/delete', {'id': id}, 'Error eliminando tarea programada');
  }

  Future<Map<String, dynamic>> triggerSchedule(String id, {bool dryRun = true}) async {
    return _post(
      '/admin/agents/schedules/$id/trigger',
      {'dry_run': dryRun},
      'Error disparando tarea programada',
    );
  }

  Future<Map<String, dynamic>> forkRun(
    String runId,
    String prompt, {
    bool dryRun = true,
  }) async {
    return _post(
      '/admin/agents/runs/$runId/fork',
      {'prompt': prompt, 'dry_run': dryRun},
      'Error ramificando ejecución $runId',
    );
  }

  Future<Map<String, dynamic>> uploadBinaryDocument({
    required String filename,
    required String contentB64,
    String title = '',
  }) async {
    return _post(
      '/admin/agents/documents/upload',
      {
        'filename': filename,
        'content_b64': contentB64,
        if (title.isNotEmpty) 'title': title,
      },
      'Error subiendo documento binario',
    );
  }

  Future<List<dynamic>> hybridSearchDocuments(String query, {int topK = 6}) async {
    final res = await _post(
      '/admin/agents/documents/search',
      {'query': query, 'top_k': topK},
      'Error en búsqueda híbrida',
    );
    return (res['results'] as List?) ?? const [];
  }

  Future<Map<String, dynamic>> importDataset({
    required String name,
    required String content,
    String format = 'csv',
    String description = '',
  }) async {
    return _post(
      '/admin/agents/datasets',
      {
        'name': name,
        'content': content,
        'format': format,
        if (description.isNotEmpty) 'description': description,
      },
      'Error importando dataset SQL',
    );
  }

  Future<Map<String, dynamic>> deleteDataset(String id) async {
    return _post('/admin/agents/datasets/delete', {'id': id}, 'Error eliminando dataset');
  }

  Future<Map<String, dynamic>> queryDatasetSql(String sql) async {
    return _post(
      '/admin/agents/datasets/query',
      {'sql': sql},
      'Error ejecutando consulta SQL',
    );
  }

  Future<Map<String, dynamic>> _post(String path, Map<String, dynamic> data, String errPrefix) async {
    try {
      final res = await _client.dio.post(path, data: data);
      if (res.data is Map) {
        return (res.data as Map).cast<String, dynamic>();
      }
      return {'status': 'ok'};
    } on DioException catch (e) {
      final detail = e.response?.data?['error'] ?? e.message;
      throw Exception('$errPrefix: $detail');
    }
  }
}
