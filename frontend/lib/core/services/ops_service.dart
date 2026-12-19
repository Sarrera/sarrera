import '../constants/api_constants.dart';
import '../network/api_client.dart';

/// Unified client for Sarrera v1.16.0 Control Plane Operations:
/// Service Accounts, Multi-Channel Notifications, System Banners,
/// Async CSV Reports, Node Pools, Efficiency/Fairness Analytics,
/// VRAM Sizing Calculator, and 3-Layer Governance Policies.
class OpsService {
  final ApiClient _client = ApiClient();

  Future<Map<String, dynamic>> _getMap(String url) async {
    final res = await _client.dio.get(url);
    if (res.data is Map) return Map<String, dynamic>.from(res.data as Map);
    return {};
  }

  Future<Map<String, dynamic>> _postMap(String url, Map<String, dynamic> body) async {
    final res = await _client.dio.post(url, data: body);
    if (res.data is Map) return Map<String, dynamic>.from(res.data as Map);
    return {};
  }

  // --- Service Accounts ---
  Future<Map<String, dynamic>> listServiceAccounts() => _getMap(ApiConstants.serviceAccounts);
  Future<Map<String, dynamic>> createServiceAccount(Map<String, dynamic> payload) =>
      _postMap(ApiConstants.serviceAccounts, payload);
  Future<Map<String, dynamic>> updateServiceAccount(Map<String, dynamic> payload) =>
      _postMap(ApiConstants.serviceAccountsUpdate, payload);
  Future<Map<String, dynamic>> rotateServiceAccount(String id) =>
      _postMap(ApiConstants.serviceAccountsRotate, {'id': id});
  Future<Map<String, dynamic>> deleteServiceAccount(String id) =>
      _postMap(ApiConstants.serviceAccountsDelete, {'id': id});

  // --- Notifications & System Banners ---
  Future<Map<String, dynamic>> getNotificationsConfig() => _getMap(ApiConstants.notificationsConfig);
  Future<Map<String, dynamic>> saveSmtp(Map<String, dynamic> payload) =>
      _postMap(ApiConstants.notificationsSmtp, payload);
  Future<Map<String, dynamic>> verifySmtp(Map<String, dynamic> payload) =>
      _postMap(ApiConstants.notificationsSmtpVerify, payload);
  Future<Map<String, dynamic>> saveWebhook(Map<String, dynamic> payload) =>
      _postMap(ApiConstants.notificationsWebhooks, payload);
  Future<Map<String, dynamic>> deleteWebhook(String id) =>
      _postMap(ApiConstants.notificationsWebhooksDelete, {'id': id});
  Future<Map<String, dynamic>> testWebhook(Map<String, dynamic> payload) =>
      _postMap(ApiConstants.notificationsWebhooksTest, payload);

  Future<List<Map<String, dynamic>>> listBanners({bool activeOnly = false}) async {
    final data = await _getMap(activeOnly ? ApiConstants.bannersActive : ApiConstants.notificationsBanners);
    final raw = data['banners'];
    if (raw is List) {
      return raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    }
    return [];
  }

  Future<Map<String, dynamic>> saveBanner(Map<String, dynamic> payload) =>
      _postMap(ApiConstants.notificationsBanners, payload);
  Future<Map<String, dynamic>> deleteBanner(String id) =>
      _postMap(ApiConstants.notificationsBannersDelete, {'id': id});

  // --- Async CSV Reports ---
  Future<Map<String, dynamic>> listReports() => _getMap(ApiConstants.reports);
  Future<Map<String, dynamic>> createReport(Map<String, dynamic> payload) =>
      _postMap(ApiConstants.reports, payload);
  Future<Map<String, dynamic>> deleteReports(List<String> ids) =>
      _postMap(ApiConstants.reportsDelete, {'ids': ids});

  // --- Node Pools & Analytics ---
  Future<Map<String, dynamic>> listPools() => _getMap(ApiConstants.pools);
  Future<Map<String, dynamic>> savePool(Map<String, dynamic> payload) =>
      _postMap(ApiConstants.pools, payload);
  Future<Map<String, dynamic>> deletePool(String poolId) =>
      _postMap(ApiConstants.poolsDelete, {'pool_id': poolId});

  Future<Map<String, dynamic>> getEfficiency({int idleThresholdSec = 600}) =>
      _getMap('${ApiConstants.analyticsEfficiency}?idle_threshold_sec=$idleThresholdSec');
  Future<Map<String, dynamic>> getQuotaFairness() => _getMap(ApiConstants.analyticsQuotaFairness);
  Future<Map<String, dynamic>> getClusterHealth() => _getMap(ApiConstants.analyticsClusterHealth);

  Future<Map<String, dynamic>> estimateModelVram(Map<String, dynamic> payload) =>
      _postMap(ApiConstants.modelSizeEstimate, payload);

  // --- 3-Layer Governance Policies ---
  Future<Map<String, dynamic>> listPolicies() => _getMap(ApiConstants.governancePolicies);
  Future<Map<String, dynamic>> savePolicy(Map<String, dynamic> payload) =>
      _postMap(ApiConstants.governancePolicies, payload);
  Future<Map<String, dynamic>> deletePolicy(String id) =>
      _postMap(ApiConstants.governancePoliciesDelete, {'id': id});
  Future<Map<String, dynamic>> evaluatePolicy(Map<String, dynamic> payload) =>
      _postMap(ApiConstants.governancePoliciesEvaluate, payload);
}
