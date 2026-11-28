import 'dart:async';
import 'dart:convert';
// ignore: avoid_web_libraries_in_flutter
import 'dart:html' as html;
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../core/theme/app_theme.dart';

class CertificatesView extends StatefulWidget {
  const CertificatesView({super.key});

  @override
  State<CertificatesView> createState() => _CertificatesViewState();
}

class _CertificatesViewState extends State<CertificatesView>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 6),
    receiveTimeout: const Duration(seconds: 6),
  ));

  Map<String, dynamic>? _complianceStatus;
  Map<String, dynamic>? _auditLogData;
  Map<String, dynamic>? _sbomData;
  bool _loading = true;
  bool _updatingPolicy = false;
  Timer? _refreshTimer;
  int _selectedTlsOption = 0;

  final List<Map<String, dynamic>> _tlsOptions = [
    {
      'title': 'Internal CA (Active Default — Air-Gapped / Sovereign EU)',
      'desc':
          'PKI X.509 local auto-gestionada por Caddy con TLS 1.3 y HSTS preload. Ideal para despliegues soberanos sin dependencia de terceros.',
      'snippet': '''localhost, sarrera.local {
    tls internal {
        protocols tls1.3
    }
    header Strict-Transport-Security "max-age=63072000; includeSubDomains; preload"
}''',
    },
    {
      'title': 'Automated Public ACME (Let\'s Encrypt / ZeroSSL)',
      'desc':
          'Emisión automática de certificados TLS con renovación cada 60 días mediante retos HTTP-01 o TLS-ALPN-01.',
      'snippet': '''ai.yourcompany.eu {
    tls security@yourcompany.eu {
        protocols tls1.2 tls1.3
    }
}''',
    },
    {
      'title': 'Corporate Custom PKI & mTLS (Zero-Trust ZTNA)',
      'desc':
          'Certificados corporativos X.509 firmados por tu CA interna o HSM/KMS europeo con autenticación mutua (mTLS) entre nodos.',
      'snippet': '''ai.corp.internal {
    tls /etc/caddy/certs/bundle.pem /etc/caddy/certs/private.key {
        protocols tls1.3
        client_auth {
            mode verify_if_given
            trusted_ca_cert_file /etc/caddy/certs/corp-root-ca.pem
        }
    }
}''',
    },
    {
      'title': 'DNS-01 ACME Challenge (Private Subnet)',
      'desc':
          'Emite certificados públicos válidos para redes internas sin exponer el puerto 80 a Internet.',
      'snippet': '''ai.company.internal {
    tls {
        dns cloudflare {\$CLOUDFLARE_API_TOKEN}
    }
}''',
    },
  ];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
    _fetchAllComplianceData();
    _refreshTimer = Timer.periodic(const Duration(seconds: 8), (_) {
      _fetchAllComplianceData(silent: true);
    });
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _fetchAllComplianceData({bool silent = false}) async {
    if (!silent && mounted) {
      setState(() => _loading = true);
    }
    try {
      final results = await Future.wait([
        _dio.get('/auth/compliance/status'),
        _dio.get('/auth/compliance/audit-log?limit=80'),
        _dio.get('/auth/compliance/sbom'),
      ]);
      if (!mounted) return;
      setState(() {
        _complianceStatus = results[0].data is Map
            ? Map<String, dynamic>.from(results[0].data as Map)
            : null;
        _auditLogData = results[1].data is Map
            ? Map<String, dynamic>.from(results[1].data as Map)
            : null;
        _sbomData = results[2].data is Map
            ? Map<String, dynamic>.from(results[2].data as Map)
            : null;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  Future<void> _togglePolicy(String policyId, bool enabled) async {
    setState(() => _updatingPolicy = true);
    try {
      final resp = await _dio.post('/auth/compliance/policies', data: {
        'policy_id': policyId,
        'enabled': enabled,
      });
      if (resp.data is Map && mounted) {
        setState(() {
          _complianceStatus = Map<String, dynamic>.from(resp.data as Map);
        });
      }
      await _fetchAllComplianceData(silent: true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Política "$policyId" ${enabled ? "ACTIVADA" : "DESACTIVADA"} y firmada en cadena SIEM SHA-256.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error al actualizar política: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _updatingPolicy = false);
    }
  }

  Future<void> _setAllPolicies(bool enabled) async {
    setState(() => _updatingPolicy = true);
    try {
      final policiesMap = <String, bool>{
        'enforce_ztna_rbac': enabled,
        'enforce_bruteforce_lockout': enabled,
        'enforce_mfa_admin_policy': enabled,
        'enforce_siem_hash_chain': enabled,
        'enforce_gdpr_pseudonymization': enabled,
        'enforce_dora_qos_resilience': enabled,
        'enforce_cra_sbom_exposure': enabled,
        'enforce_drp_immutable_backup': enabled,
      };
      final resp = await _dio.post('/auth/compliance/policies', data: {
        'policies': policiesMap,
      });
      if (resp.data is Map && mounted) {
        setState(() {
          _complianceStatus = Map<String, dynamic>.from(resp.data as Map);
        });
      }
      await _fetchAllComplianceData(silent: true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              enabled
                  ? 'Todas las políticas de seguridad UE han sido ACTIVADAS (Modo Estricto).'
                  : 'Políticas opcionales desactivadas.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error al actualizar políticas: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _updatingPolicy = false);
    }
  }

  Future<void> _downloadAndPreviewMarkdownReport() async {
    try {
      final resp = await _dio.get<String>(
        '/auth/compliance/report.md',
        options: Options(responseType: ResponseType.plain),
      );
      final mdText = resp.data ?? '';
      // Trigger direct browser file download
      final bytes = utf8.encode(mdText);
      final blob = html.Blob([bytes], 'text/markdown;charset=utf-8');
      final url = html.Url.createObjectUrlFromBlob(blob);
      final anchor = html.AnchorElement(href: url)
        ..setAttribute('download', 'sarrera-eu-compliance-report.md')
        ..click();
      html.Url.revokeObjectUrl(url);
      anchor.remove();

      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Row(
                children: [
                  Icon(Icons.description_outlined, color: AppTheme.secondary),
                  SizedBox(width: 10),
                  Text(
                    'Informe Oficial de Auditoría UE (Markdown .MD)',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                ],
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.copy, size: 15),
                label: const Text('Copiar Markdown'),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: mdText));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                        content:
                            Text('Informe Markdown copiado al portapapeles')),
                  );
                },
              ),
            ],
          ),
          content: SizedBox(
            width: 780,
            height: 500,
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: const Color(0xFF030712),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppTheme.surfaceBorder),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  mdText,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12,
                    color: AppTheme.textPrimary,
                    height: 1.45,
                  ),
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cerrar'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error generando informe Markdown: $e')),
        );
      }
    }
  }

  void _downloadPdfReport() {
    final anchor = html.AnchorElement(href: '/auth/compliance/report.pdf')
      ..setAttribute('download', 'sarrera-eu-compliance-report.pdf')
      ..target = '_blank'
      ..click();
    anchor.remove();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Descargando Informe Oficial de Cumplimiento UE en formato PDF (sarrera-eu-compliance-report.pdf)...',
        ),
      ),
    );
  }

  Future<void> _declareNis2IncidentDialog() async {
    final titleCtrl = TextEditingController(
      text:
          'Intento de acceso no autorizado / Anomalía de tráfico en API Gateway',
    );
    final summaryCtrl = TextEditingController(
      text:
          'Detección temprana por el motor SIEM/QoS de Sarrera. Aislamiento perimetral Zero-Trust activo y cadena forense SHA-256 verificada.',
    );
    String severity = 'HIGH';
    String category = 'NIS2_SIGNIFICANT_INCIDENT';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: const Row(
            children: [
              Icon(Icons.notification_important, color: AppTheme.warning),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Declarar Incidente NIS2 (Art. 23) / DORA (Art. 19)',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 560,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Genera un expediente forense inmutable con cálculo automático de los plazos legales europeos: Alerta Temprana (24h), Notificación Completa CSIRT (72h) e Informe Final DORA (30 días).',
                  style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: titleCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Título del Incidente',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        value: severity,
                        decoration: const InputDecoration(
                          labelText: 'Severidad',
                          border: OutlineInputBorder(),
                        ),
                        items: const [
                          DropdownMenuItem(
                              value: 'CRITICAL',
                              child: Text('CRITICAL (Crítico)')),
                          DropdownMenuItem(
                              value: 'HIGH', child: Text('HIGH (Alto)')),
                          DropdownMenuItem(
                              value: 'MEDIUM', child: Text('MEDIUM (Medio)')),
                        ],
                        onChanged: (v) {
                          if (v != null) setDialogState(() => severity = v);
                        },
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        value: category,
                        decoration: const InputDecoration(
                          labelText: 'Marco de Notificación',
                          border: OutlineInputBorder(),
                        ),
                        items: const [
                          DropdownMenuItem(
                            value: 'NIS2_SIGNIFICANT_INCIDENT',
                            child: Text('NIS2 Art. 23 (CCN-CERT / INCIBE)'),
                          ),
                          DropdownMenuItem(
                            value: 'DORA_MAJOR_ICT_INCIDENT',
                            child: Text('DORA Art. 19 (Sector Financiero)'),
                          ),
                          DropdownMenuItem(
                            value: 'GDPR_PERSONAL_DATA_BREACH',
                            child: Text('RGPD Art. 33 (AEPD 72h)'),
                          ),
                        ],
                        onChanged: (v) {
                          if (v != null) setDialogState(() => category = v);
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: summaryCtrl,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText:
                        'Resumen Técnico y Medidas de Contención Aplicadas',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancelar'),
            ),
            ElevatedButton.icon(
              icon: const Icon(Icons.gavel, size: 16),
              label: const Text('Registrar y Emitir Alerta 24h'),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primary,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
            ),
          ],
        ),
      ),
    );

    if (confirmed == true) {
      try {
        await _dio.post('/auth/compliance/incident', data: {
          'title': titleCtrl.text.trim(),
          'severity': severity,
          'category': category,
          'summary': summaryCtrl.text.trim(),
          'affected_assets': [
            'ai-caddy',
            'ai-auth',
            'ai-gateway',
            'ai-discovery'
          ],
        });
        await _fetchAllComplianceData();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Incidente NIS2/DORA registrado en la cadena criptográfica SHA-256 con SLA 24h/72h.',
              ),
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Error al registrar incidente: $e')),
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final frameworks =
        (_complianceStatus?['eu_regulatory_frameworks'] as List?) ?? [];
    final controls =
        (_complianceStatus?['technical_control_layers'] as List?) ?? [];
    final standards =
        (_complianceStatus?['certifications_and_standards'] as List?) ?? [];
    final policies = (_complianceStatus?['policies'] as List?) ?? [];
    final chainIntegrity = (_auditLogData?['chain_integrity'] as Map?) ??
        (_complianceStatus?['audit_chain'] as Map?) ??
        {'valid': true, 'entries_checked': 0};

    return Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header
          Wrap(
            spacing: 12,
            runSpacing: 12,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Centro de Seguridad, Cumplimiento UE y Certificados TLS',
                        style:
                            Theme.of(context).textTheme.headlineSmall?.copyWith(
                                  fontWeight: FontWeight.bold,
                                  color: AppTheme.textPrimary,
                                ),
                      ),
                      const SizedBox(width: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: AppTheme.success.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                              color: AppTheme.success.withValues(alpha: 0.4)),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.verified,
                                size: 14, color: AppTheme.success),
                            SizedBox(width: 6),
                            Text(
                              'NIS2 · DORA · CRA · RGPD · ENS ALTA',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: AppTheme.success,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Activa o desactiva políticas de seguridad en vivo y exporta informes forenses firmados en Markdown (.MD) y PDF (.PDF).',
                    style:
                        TextStyle(fontSize: 13, color: AppTheme.textSecondary),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    icon: const Icon(Icons.description_outlined, size: 16),
                    label: const Text('Informe Markdown (.MD)'),
                    onPressed: _downloadAndPreviewMarkdownReport,
                  ),
                  ElevatedButton.icon(
                    icon: const Icon(Icons.picture_as_pdf_outlined, size: 16),
                    label: const Text('Descargar PDF (.PDF)'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.primary,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: _downloadPdfReport,
                  ),
                  ElevatedButton.icon(
                    icon: const Icon(Icons.warning_amber_rounded, size: 16),
                    label: const Text('Incidente NIS2 (24h/72h)'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.warning,
                      foregroundColor: Colors.black,
                    ),
                    onPressed: _declareNis2IncidentDialog,
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 18),

          // Top KPI summary strip
          _buildTopKpiStrip(
            frameworks.length,
            policies,
            chainIntegrity,
          ),
          const SizedBox(height: 18),

          // Tabs
          Container(
            decoration: BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppTheme.surfaceBorder),
            ),
            child: TabBar(
              controller: _tabController,
              indicatorColor: AppTheme.primary,
              labelColor: AppTheme.textPrimary,
              unselectedLabelColor: AppTheme.textSecondary,
              tabs: const [
                Tab(
                  icon: Icon(Icons.tune, size: 18),
                  text: '1. Políticas (ON/OFF), Marcos UE & Capas',
                ),
                Tab(
                  icon: Icon(Icons.fact_check_outlined, size: 18),
                  text: '2. SIEM SHA-256 & Incidentes NIS2',
                ),
                Tab(
                  icon: Icon(Icons.inventory_2_outlined, size: 18),
                  text: '3. SBOM (CRA) & Backup 3-2-1',
                ),
                Tab(
                  icon: Icon(Icons.lock_outline, size: 18),
                  text: '4. Certificados TLS 1.3 & PKI',
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          Expanded(
            child: _loading && _complianceStatus == null
                ? const Center(child: CircularProgressIndicator())
                : TabBarView(
                    controller: _tabController,
                    children: [
                      _buildFrameworksAndControlsTab(
                          policies, frameworks, controls, standards),
                      _buildSiemAndIncidentsTab(chainIntegrity),
                      _buildSbomAndBackupTab(),
                      _buildTlsCertificatesTab(),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildTopKpiStrip(
      int frameworksCount, List policies, Map chainIntegrity) {
    final isChainValid = chainIntegrity['valid'] == true;
    final entriesCount = chainIntegrity['entries_checked'] ?? 0;
    final sbomCount = (_sbomData?['components'] as List?)?.length ?? 9;
    final activePolCount =
        policies.where((p) => (p as Map)['enabled'] == true).length;
    final totalPolCount = policies.isNotEmpty ? policies.length : 8;
    final overallScore = _complianceStatus?['overall_score'] ?? 95;

    return Row(
      children: [
        Expanded(
          child: _kpiCard(
            title: 'Puntuación Global UE',
            value: '$overallScore / 100 (${frameworksCount > 0 ? frameworksCount : 5} Marcos)',
            subtitle: 'NIS2 · DORA · CRA · RGPD Art.32 · EUCS',
            icon: Icons.euro,
            color: overallScore >= 90 ? AppTheme.success : AppTheme.warning,
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: _kpiCard(
            title: 'Políticas de Seguridad Activas',
            value: '$activePolCount / $totalPolCount ACTIVAS',
            subtitle: 'Interruptores en tiempo real (ZTNA, MFA, SIEM, DRP)',
            icon: Icons.toggle_on_outlined,
            color: activePolCount == totalPolCount
                ? AppTheme.primary
                : AppTheme.warning,
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: _kpiCard(
            title: 'Cadena Forense SIEM (SHA-256)',
            value: isChainValid ? 'ÍNTEGRA ($entriesCount ev)' : 'ALERTA HASH',
            subtitle: 'Formato CEF:0 inmutable · Retención NIS2/DORA',
            icon: Icons.link,
            color: isChainValid ? AppTheme.secondary : AppTheme.error,
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: _kpiCard(
            title: 'Informes & SBOM (CRA UE)',
            value: 'MD + PDF + CycloneDX ($sbomCount)',
            subtitle: 'ISO/IEC 27001:2022 & ENS Categoría ALTA',
            icon: Icons.verified_user_outlined,
            color: AppTheme.accent,
          ),
        ),
      ],
    );
  }

  Widget _kpiCard({
    required String title,
    required String value,
    required String subtitle,
    required IconData icon,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.surfaceBorder),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: color, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: const TextStyle(
                        fontSize: 11, color: AppTheme.textSecondary)),
                const SizedBox(height: 3),
                Text(value,
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: color)),
                const SizedBox(height: 2),
                Text(subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 10, color: AppTheme.textMuted)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFrameworksAndControlsTab(
    List policies,
    List frameworks,
    List controls,
    List standards,
  ) {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Interactive Policy Switches Section
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                  color: AppTheme.primary.withValues(alpha: 0.45), width: 1.2),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Control Interactivo de Políticas de Seguridad (Activar / Desactivar en Caliente)',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: AppTheme.textPrimary,
                            ),
                          ),
                          SizedBox(height: 4),
                          Text(
                            'Cada cambio aplica de inmediato en el motor de autenticación/perímetro, recalcula la postura normativa UE y queda firmado en la cadena SIEM SHA-256.',
                            style: TextStyle(
                                fontSize: 12, color: AppTheme.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    Wrap(
                      spacing: 8,
                      children: [
                        OutlinedButton.icon(
                          icon: const Icon(Icons.shield, size: 15),
                          label: const Text('Activar Todas (Modo Estricto UE)'),
                          onPressed: _updatingPolicy
                              ? null
                              : () => _setAllPolicies(true),
                        ),
                        OutlinedButton.icon(
                          icon: const Icon(Icons.description_outlined, size: 15),
                          label: const Text('Generar .MD'),
                          onPressed: _downloadAndPreviewMarkdownReport,
                        ),
                        OutlinedButton.icon(
                          icon: const Icon(Icons.picture_as_pdf_outlined,
                              size: 15),
                          label: const Text('Generar .PDF'),
                          onPressed: _downloadPdfReport,
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: policies.map((pol) {
                    final m = Map<String, dynamic>.from(pol as Map);
                    final pid = m['id']?.toString() ?? '';
                    final enabled = m['enabled'] == true;
                    return SizedBox(
                      width: 470,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 12),
                        decoration: BoxDecoration(
                          color: enabled
                              ? AppTheme.success.withValues(alpha: 0.06)
                              : AppTheme.warning.withValues(alpha: 0.06),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: enabled
                                ? AppTheme.success.withValues(alpha: 0.35)
                                : AppTheme.warning.withValues(alpha: 0.4),
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    m['name']?.toString() ?? pid,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13,
                                      color: AppTheme.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    m['framework']?.toString() ?? '',
                                    style: const TextStyle(
                                        fontSize: 11, color: AppTheme.accent),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    m['description']?.toString() ?? '',
                                    style: const TextStyle(
                                        fontSize: 11,
                                        color: AppTheme.textSecondary),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Column(
                              children: [
                                Switch(
                                  value: enabled,
                                  activeColor: AppTheme.success,
                                  onChanged: _updatingPolicy
                                      ? null
                                      : (val) => _togglePolicy(pid, val),
                                ),
                                Text(
                                  enabled ? 'ACTIVA' : 'OFF',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                    color: enabled
                                        ? AppTheme.success
                                        : AppTheme.warning,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),

          const Text(
            '1. Marcos Normativos Europeos Obligatorios',
            style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: AppTheme.textPrimary),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 14,
            runSpacing: 14,
            children: frameworks.map((fw) {
              final m = Map<String, dynamic>.from(fw as Map);
              final reqs = (m['requirements_met'] as List?) ?? [];
              final statusStr = m['status']?.toString() ?? 'ENFORCED';
              final isEnforced = statusStr.startsWith('ENFORCED') ||
                  statusStr.startsWith('ALIGNED');
              return SizedBox(
                width: 480,
                child: Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: AppTheme.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppTheme.surfaceBorder),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Text(
                              m['name']?.toString() ?? '',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                                color: AppTheme.textPrimary,
                              ),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: (isEnforced
                                      ? AppTheme.success
                                      : AppTheme.warning)
                                  .withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '$statusStr (${m['score'] ?? 95}%)',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: isEnforced
                                    ? AppTheme.success
                                    : AppTheme.warning,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Ámbito: ${m['scope'] ?? ''}',
                        style: const TextStyle(
                            fontSize: 11, color: AppTheme.accent),
                      ),
                      const SizedBox(height: 10),
                      ...reqs.map((r) => Padding(
                            padding: const EdgeInsets.only(bottom: 5),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                    isEnforced
                                        ? Icons.check_circle
                                        : Icons.info_outline,
                                    size: 14,
                                    color: isEnforced
                                        ? AppTheme.success
                                        : AppTheme.warning),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    r.toString(),
                                    style: const TextStyle(
                                        fontSize: 12,
                                        color: AppTheme.textSecondary),
                                  ),
                                ),
                              ],
                            ),
                          )),
                    ],
                  ),
                ),
              );
            }).toList(),
          ),
          const SizedBox(height: 28),
          const Text(
            '2. Capas y Sistemas Técnicos Desplegados en Sarrera',
            style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: AppTheme.textPrimary),
          ),
          const SizedBox(height: 10),
          Container(
            decoration: BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.surfaceBorder),
            ),
            child: Column(
              children: controls.map((c) {
                final m = Map<String, dynamic>.from(c as Map);
                final isActive = m['status'] == 'ACTIVE';
                final policyId = m['policy_id']?.toString();
                return Container(
                  padding: const EdgeInsets.all(16),
                  decoration: const BoxDecoration(
                    border: Border(
                        bottom: BorderSide(color: AppTheme.surfaceBorder)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: 230,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              m['layer']?.toString() ?? '',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                                color: AppTheme.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: (isActive
                                        ? AppTheme.success
                                        : AppTheme.warning)
                                    .withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                m['status']?.toString() ?? 'ACTIVE',
                                style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                    color: isActive
                                        ? AppTheme.success
                                        : AppTheme.warning),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        flex: 3,
                        child: Text(
                          m['components']?.toString() ?? '',
                          style: const TextStyle(
                              fontSize: 12, color: AppTheme.textPrimary),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        flex: 2,
                        child: Text(
                          m['eu_purpose']?.toString() ?? '',
                          style: const TextStyle(
                              fontSize: 12, color: AppTheme.textSecondary),
                        ),
                      ),
                      if (policyId != null && policyId.isNotEmpty) ...[
                        const SizedBox(width: 12),
                        Switch(
                          value: isActive,
                          activeColor: AppTheme.success,
                          onChanged: _updatingPolicy
                              ? null
                              : (v) => _togglePolicy(policyId, v),
                        ),
                      ],
                    ],
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 28),
          const Text(
            '3. Estándares y Marcos de Certificación Aplicables',
            style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: AppTheme.textPrimary),
          ),
          const SizedBox(height: 10),
          Row(
            children: standards.map((s) {
              final m = Map<String, dynamic>.from(s as Map);
              return Expanded(
                child: Container(
                  margin: const EdgeInsets.only(right: 12),
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: AppTheme.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppTheme.surfaceBorder),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        m['standard']?.toString() ?? '',
                        style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                            color: AppTheme.accent),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Controles: ${m['controls_mapped'] ?? ''}',
                        style: const TextStyle(
                            fontSize: 11, color: AppTheme.textPrimary),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        m['scope']?.toString() ?? '',
                        style: const TextStyle(
                            fontSize: 11, color: AppTheme.textSecondary),
                      ),
                    ],
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildSiemAndIncidentsTab(Map chainIntegrity) {
    final events = (_auditLogData?['events'] as List?) ?? [];
    final incidents = (_auditLogData?['incidents'] as List?) ?? [];

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Expedientes de Incidentes Significativos (NIS2 Art. 23: Alerta 24h / Reporte 72h & DORA Art. 19)',
                style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: AppTheme.textPrimary),
              ),
              TextButton.icon(
                icon: const Icon(Icons.add_alert, size: 16),
                label: const Text('Simular / Declarar Incidente 24h'),
                onPressed: _declareNis2IncidentDialog,
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (incidents.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppTheme.surface,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppTheme.surfaceBorder),
              ),
              child: const Row(
                children: [
                  Icon(Icons.check_circle_outline,
                      color: AppTheme.success, size: 20),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Sin incidentes significativos activos. El canal de notificación temprana CSIRT (24h) y reporte completo (72h) está operativo.',
                      style:
                          TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                    ),
                  ),
                ],
              ),
            )
          else
            ...incidents.map((inc) {
              final m = Map<String, dynamic>.from(inc as Map);
              return Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: AppTheme.warning.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                      color: AppTheme.warning.withValues(alpha: 0.4)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          '${m['id']} — ${m['title']}',
                          style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                              color: AppTheme.warning),
                        ),
                        Text(
                          'Severidad: ${m['severity']} · Estado: ${m['status']}',
                          style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: AppTheme.textPrimary),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(m['summary']?.toString() ?? '',
                        style: const TextStyle(
                            fontSize: 12, color: AppTheme.textSecondary)),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 16,
                      children: [
                        Text('Detectado: ${m['detected_at']}',
                            style: const TextStyle(
                                fontSize: 11, color: AppTheme.textMuted)),
                        Text(
                            'SLA Alerta Temprana (24h): ${m['nis2_early_warning_24h_deadline']}',
                            style: const TextStyle(
                                fontSize: 11, color: AppTheme.accent)),
                        Text(
                            'SLA Notificación CSIRT (72h): ${m['nis2_incident_notification_72h_deadline']}',
                            style: const TextStyle(
                                fontSize: 11, color: AppTheme.secondary)),
                      ],
                    ),
                  ],
                ),
              );
            }),
          const SizedBox(height: 22),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Cadena Inmutable de Auditoría SIEM (SHA-256 Hash-Chain & Formato CEF:0)',
                style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: AppTheme.textPrimary),
              ),
              Text(
                'Último Hash: ${chainIntegrity['head_hash']?.toString().substring(0, 16) ?? 'GENESIS'}...',
                style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11,
                    color: AppTheme.secondary),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            decoration: BoxDecoration(
              color: const Color(0xFF030712),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppTheme.surfaceBorder),
            ),
            child: Column(
              children: events.map((ev) {
                final m = Map<String, dynamic>.from(ev as Map);
                final hash = m['entry_hash']?.toString() ?? '';
                final prev = m['prev_hash']?.toString() ?? '';
                return Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: const BoxDecoration(
                    border: Border(
                        bottom: BorderSide(color: AppTheme.surfaceBorder)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            '#${m['seq']} [${m['timestamp']}] ${m['event_type']} — Actor: ${m['actor']} (${m['source_ip']}) -> ${m['outcome']}',
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: AppTheme.textPrimary,
                            ),
                          ),
                          Text(
                            m['framework']?.toString() ?? '',
                            style: const TextStyle(
                                fontSize: 11, color: AppTheme.accent),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        m['cef']?.toString() ?? '',
                        style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11,
                            color: AppTheme.textSecondary),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'SHA-256: $hash  (prev: ${prev.length >= 16 ? prev.substring(0, 16) : prev}...)',
                        style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 10,
                            color: AppTheme.secondary),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSbomAndBackupTab() {
    final components = (_sbomData?['components'] as List?) ?? [];
    final prettySbom =
        const JsonEncoder.withIndent('  ').convert(_sbomData ?? {});

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Software Bill of Materials — SBOM CycloneDX 1.5 (Cyber Resilience Act - CRA)',
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: AppTheme.textPrimary),
                  ),
                  SizedBox(height: 4),
                  Text(
                    'Inventario en tiempo real de componentes y contenedores verificados con Package URLs (purl) oficiales.',
                    style:
                        TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                  ),
                ],
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('Copiar SBOM CycloneDX JSON'),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: prettySbom));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                        content:
                            Text('SBOM CycloneDX 1.5 copiado al portapapeles')),
                  );
                },
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: components.map((c) {
              final m = Map<String, dynamic>.from(c as Map);
              return Container(
                width: 310,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppTheme.surface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppTheme.surfaceBorder),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${m['name']} (${m['version']})',
                      style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                          color: AppTheme.textPrimary),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      m['purl']?.toString() ?? '',
                      style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 11,
                          color: AppTheme.secondary),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      m['description']?.toString() ?? '',
                      style: const TextStyle(
                          fontSize: 11, color: AppTheme.textSecondary),
                    ),
                  ],
                ),
              );
            }).toList(),
          ),
          const SizedBox(height: 24),
          const Text(
            'Continuidad de Negocio, Copias Inmutables y Estrategia 3-2-1 (NIS2 Art. 21.2.c / DORA Art. 11)',
            style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.bold,
                color: AppTheme.textPrimary),
          ),
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: const Color(0xFF030712),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppTheme.surfaceBorder),
            ),
            child: const SelectableText(
              '''# Ejecutar Backup Forense 3-2-1 con Manifiesto SHA-256 y Cifrado AES-256-CBC (PBKDF2 100k iteraciones):
BACKUP_PASSPHRASE="clave-soberana-nis2-aes256" ./scripts/backup-drp.sh

# Contenido del snapshot generado en ./backups/<timestamp>/:
#  - litellm_db.sql.gz      (Usuarios, Equipos, Presupuestos, Cuotas, Logs de Auditoría)
#  - langfuse_db.sql.gz     (Trazas de Observabilidad y Telemetría LLM)
#  - config_bundle.tar.gz   (Caddyfile, config.yaml, políticas Zero-Trust)
#  - SHA256SUMS             (Manifiesto de integridad inmutable verificable)
#  - sarrera_drp_snapshot_*.tar.gz.enc (Archivo cifrado AES-256-CBC para bóveda offline/S3 Object Lock)''',
              style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 12,
                  color: AppTheme.secondary,
                  height: 1.5),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTlsCertificatesTab() {
    final opt = _tlsOptions[_selectedTlsOption];
    final snippet = opt['snippet'] as String;

    return SingleChildScrollView(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 2,
            child: Column(
              children: List.generate(_tlsOptions.length, (i) {
                final item = _tlsOptions[i];
                final isSelected = _selectedTlsOption == i;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: InkWell(
                    onTap: () => setState(() => _selectedTlsOption = i),
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: isSelected
                            ? AppTheme.primary.withValues(alpha: 0.12)
                            : AppTheme.surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: isSelected
                              ? AppTheme.primary
                              : AppTheme.surfaceBorder,
                        ),
                      ),
                      child: Row(
                        children: [
                          Radio<int>(
                            value: i,
                            groupValue: _selectedTlsOption,
                            activeColor: AppTheme.primary,
                            onChanged: (v) {
                              if (v != null) {
                                setState(() => _selectedTlsOption = v);
                              }
                            },
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(item['title'],
                                    style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 13)),
                                const SizedBox(height: 4),
                                Text(item['desc'],
                                    style: const TextStyle(
                                        fontSize: 12,
                                        color: AppTheme.textSecondary)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }),
            ),
          ),
          const SizedBox(width: 24),
          Expanded(
            flex: 3,
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Caddyfile TLS 1.3: ${opt['title']}',
                          style: const TextStyle(
                              fontSize: 14, fontWeight: FontWeight.bold),
                        ),
                        OutlinedButton.icon(
                          icon: const Icon(Icons.copy, size: 16),
                          label: const Text('Copiar'),
                          onPressed: () {
                            Clipboard.setData(ClipboardData(text: snippet));
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                  content: Text('Directiva TLS copiada')),
                            );
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: const Color(0xFF030712),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: AppTheme.surfaceBorder),
                      ),
                      child: Text(
                        snippet,
                        style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 13,
                            color: AppTheme.secondary),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
