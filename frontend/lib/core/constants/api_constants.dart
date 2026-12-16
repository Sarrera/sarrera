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
  static const String appVersion = 'v1.12.0';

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
