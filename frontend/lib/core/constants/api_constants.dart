import 'package:flutter/foundation.dart';
// ignore: avoid_web_libraries_in_flutter
import 'dart:html' as html;

class ApiConstants {
  // Base URLs (relative to Caddy reverse proxy on same host)
  static const String litellmBase = '/admin/litellm';
  static const String langfuseBase = '/admin/audit';
  static const String v1Base = '/v1';

  // LiteLLM Team / Tier Endpoints
  static const String teamList = '$litellmBase/team/list';
  static const String teamNew = '$litellmBase/team/new';
  static const String teamUpdate = '$litellmBase/team/update';
  static const String teamInfo = '$litellmBase/team/info';
  static const String teamDelete = '$litellmBase/team/delete';
  static const String teamMemberAdd = '$litellmBase/team/member_add';
  static const String teamMemberDelete = '$litellmBase/team/member_delete';

  // LiteLLM User Endpoints
  static const String userList = '$litellmBase/user/list';
  static const String userNew = '$litellmBase/user/new';
  static const String userInfo = '$litellmBase/user/info';
  static const String userUpdate = '$litellmBase/user/update';
  static const String userDelete = '$litellmBase/user/delete';

  // LiteLLM Key Endpoints
  static const String keyGenerate = '$litellmBase/key/generate';
  static const String keyDelete = '$litellmBase/key/delete';
  static const String keyInfo = '$litellmBase/key/info';

  // LiteLLM Node / Model Endpoints
  static const String modelInfo = '$litellmBase/model/info';
  static const String modelNew = '$litellmBase/model/new';
  static const String modelDelete = '$litellmBase/model/delete';
  static String modelUpdate(String modelId) => '$litellmBase/model/$modelId/update';

  // Telemetry & Spend Endpoints
  static const String spendReport = '$litellmBase/global/spend/report';

  // Langfuse Telemetry
  static const String langfuseHealth = '$langfuseBase/api/public/health';
  static const String langfuseTraces = '$langfuseBase/api/public/traces';

  // Prometheus Hardware & Telemetry
  static const String prometheusBase = '/admin/prometheus';
  static const String prometheusQuery = '$prometheusBase/api/v1/query';

  // Platform Versioning (SemVer: MAJOR.MINOR.PATCH)
  static const String appVersion = 'v1.17.0';

  // Control Plane Ops, Analytics, Pools, Policies, Reports & MCP (v1.16.0+)
  static const String discoveryBase = '/admin/discovery';
  static const String authBase = '/auth';
  static const String mcpEndpoint = '/admin/mcp';

  static const String serviceAccounts = '$authBase/service-accounts';
  static const String serviceAccountsUpdate = '$authBase/service-accounts/update';
  static const String serviceAccountsRotate = '$authBase/service-accounts/rotate';
  static const String serviceAccountsDelete = '$authBase/service-accounts/delete';

  static const String notificationsConfig = '$authBase/notifications/config';
  static const String notificationsSmtp = '$authBase/notifications/smtp';
  static const String notificationsSmtpVerify = '$authBase/notifications/smtp/verify';
  static const String notificationsWebhooks = '$authBase/notifications/webhooks';
  static const String notificationsWebhooksDelete = '$authBase/notifications/webhooks/delete';
  static const String notificationsWebhooksTest = '$authBase/notifications/webhooks/test';
  static const String notificationsBanners = '$authBase/notifications/banners';
  static const String notificationsBannersDelete = '$authBase/notifications/banners/delete';
  static const String bannersActive = '$authBase/banners/active';

  static const String reports = '$authBase/reports';
  static const String reportsDelete = '$authBase/reports/delete';
  static String reportDownloadUrl(String id) => '$authBase/reports/$id/download';

  static const String pools = '$discoveryBase/pools';
  static const String poolsDelete = '$discoveryBase/pools/delete';
  static const String analyticsEfficiency = '$discoveryBase/analytics/efficiency';
  static const String analyticsQuotaFairness = '$discoveryBase/analytics/quota-fairness';
  static const String analyticsClusterHealth = '$discoveryBase/analytics/cluster-health';
  static const String modelSizeEstimate = '$discoveryBase/models/size-estimate';
  static const String governancePolicies = '$discoveryBase/policies';
  static const String governancePoliciesDelete = '$discoveryBase/policies/delete';
  static const String governancePoliciesEvaluate = '$discoveryBase/policies/evaluate';

  // Zero-K8s AI Workloads & GPU Emulation (v1.17.0+)
  static const String workloadsBase = '/admin/workloads';
  static const String workloadsOverview = '$workloadsBase/overview';
  static const String workloadsList = '$workloadsBase/workloads';
  static const String workloadsProjects = '$workloadsBase/projects';
  static const String workloadsEnvironments = '$workloadsBase/environments';
  static const String workloadsComputeProfiles = '$workloadsBase/compute-profiles';
  static const String workloadsDataSources = '$workloadsBase/data-sources';
  static const String workloadsTemplates = '$workloadsBase/templates';
  static const String workloadsWorkers = '$workloadsBase/workers';
  static const String workloadsSchedulerTick = '$workloadsBase/scheduler/tick';
  static String workspaceOpenUrl(String id) => '/ws/$id/';

  // Navigation Links & URLs
  static const String docsUrl = 'https://sarrera.github.io/sarrera/';
  static const String changelogUrl = 'https://sarrera.github.io/sarrera/#/operations/changelog';
  static const String chatUrl = '/auth/sso?portal=chat';
  static const String auditUrl = '/auth/sso?portal=langfuse';
  static const String storageUrl = '/auth/sso?portal=minio';

  /// Official catalog of Sarrera Portals managed by RBAC & Single Sign-On
  static const Map<String, String> portalCatalog = {
    'chat': 'Open WebUI Chat',
    'langfuse': 'Langfuse Audit',
    'litellm': 'LiteLLM Console',
    'ollama': 'Ollama Inspector',
    'minio': 'MinIO Storage',
    'prometheus': 'Prometheus Metrics',
    'discovery': 'Node Discovery',
    'agents': 'Agent Substrate',
    'workloads': 'AI Workbench',
  };

  static const Map<String, String> portalDescriptions = {
    'chat': 'Chat conversacional corporativo conectado a tus modelos autorizados',
    'langfuse': 'Auditoría de trazas, prompts y consumo detallado de tokens',
    'litellm': 'Consola de rutas, llaves virtuales y políticas del Gateway',
    'ollama': 'Inspector de motores locales de inferencia y modelos cargados',
    'minio': 'Consola S3 de objetos, artefactos y almacenamiento persistente',
    'prometheus': 'Telemetría hardware en tiempo real (CPU, RAM, VRAM y nodos)',
    'discovery': 'Servicio de autodescubrimiento e inventario de hosts del clúster',
    'agents': 'Sustrato soberano de agentes duraderos, aprobaciones HITL y artefactos',
    'workloads': 'Workspaces interactivos, Training batch e Inference self-service sin Kubernetes',
  };

  static const List<String> allPortalIds = [
    'chat',
    'langfuse',
    'litellm',
    'ollama',
    'minio',
    'prometheus',
    'discovery',
    'agents',
    'workloads',
  ];

  /// Returns the Sarrera SSO + RBAC launch URL for any portal ID
  static String getPortalSsoUrl(String portalId) => '/auth/sso?portal=$portalId';

  /// Launches Open WebUI Chat via Sarrera Single Sign-On & RBAC
  static String getChatUrl() => '/auth/sso?portal=chat';

  /// Launches Langfuse Audit Suite via Sarrera Single Sign-On & RBAC
  static String getAuditUrl() => '/auth/sso?portal=langfuse';

  /// Launches Prometheus Telemetry Suite via Sarrera Single Sign-On & RBAC
  static String getPrometheusUrl() => '/auth/sso?portal=prometheus';

  /// Launches Dynamic Compute Node Discovery Service via Sarrera Single Sign-On & RBAC
  static String getDiscoveryUrl() => '/auth/sso?portal=discovery';

  /// Prometheus scrape targets health view
  static String getPrometheusTargetsUrl() => '/auth/sso?portal=prometheus';

  /// Launches Ollama Inference Engine & Model Inspector via Sarrera Single Sign-On & RBAC
  static String getOllamaUrl() => '/auth/sso?portal=ollama';

  /// Launches LiteLLM Gateway & Proxy UI via Sarrera Single Sign-On & RBAC
  static String getGatewayUrl() => '/auth/sso?portal=litellm';

  /// Launches MinIO Object Storage Console via Sarrera Single Sign-On & RBAC
  static String getStorageUrl() => '/auth/sso?portal=minio';

  /// Launches Sarrera Sovereign Agent Substrate via Sarrera Single Sign-On & RBAC
  static String getAgentsUrl() => '/auth/sso?portal=agents';
}
