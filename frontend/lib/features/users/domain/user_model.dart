class UserModel {
  static const int tokensPerBudgetUnit = 100000;

  final String userId;
  final String? userEmail;
  final String? userAlias;
  final String userRole;
  final List<String> teams;
  final double? maxBudget;
  final double spend;
  final int? tpmLimit;
  final int? rpmLimit;
  final List<String> models;
  final DateTime? createdAt;
  final int keyCount;
  final Map<String, dynamic> metadata;

  const UserModel({
    required this.userId,
    this.userEmail,
    this.userAlias,
    this.userRole = 'internal_user',
    this.teams = const [],
    this.maxBudget,
    this.spend = 0.0,
    this.tpmLimit,
    this.rpmLimit,
    this.models = const [],
    this.createdAt,
    this.keyCount = 0,
    this.metadata = const {},
  });

  static String formatTokens(int tokens, {bool includeSuffix = true}) {
    final suffix = includeSuffix ? ' tokens' : '';
    if (tokens >= 1000000) {
      final m = tokens / 1000000.0;
      final formatted = m == m.roundToDouble() ? m.toStringAsFixed(0) : m.toStringAsFixed(1);
      return '${formatted}M$suffix';
    }
    if (tokens >= 1000) {
      final k = tokens / 1000.0;
      final formatted = k == k.roundToDouble() ? k.toStringAsFixed(0) : k.toStringAsFixed(1);
      return '${formatted}k$suffix';
    }
    return '$tokens$suffix';
  }

  factory UserModel.fromJson(Map<String, dynamic> json) {
    DateTime? parseDate(dynamic date) {
      if (date == null) return null;
      try {
        return DateTime.parse(date.toString());
      } catch (_) {
        return null;
      }
    }

    final rawTeams = json['teams'] as List<dynamic>? ?? [];
    final meta = json['metadata'] as Map<String, dynamic>? ?? {};

    return UserModel(
      userId: json['user_id'] ?? '',
      userEmail: json['user_email'] as String?,
      userAlias: json['user_alias'] as String?,
      userRole: json['user_role'] ?? 'internal_user',
      teams: rawTeams.map((e) => e.toString()).toList(),
      maxBudget: json['max_budget'] != null ? (json['max_budget'] as num).toDouble() : null,
      spend: json['spend'] != null ? (json['spend'] as num).toDouble() : 0.0,
      tpmLimit: (json['tpm_limit'] as num?)?.toInt(),
      rpmLimit: (json['rpm_limit'] as num?)?.toInt(),
      models: (json['models'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? [],
      createdAt: parseDate(json['created_at']),
      keyCount: (json['key_count'] as num?)?.toInt() ?? 0,
      metadata: meta,
    );
  }

  /// Company / Enterprise this user belongs to
  String get company {
    final c = metadata['company']?.toString().trim() ?? '';
    return c.isNotEmpty ? c : 'General';
  }

  /// Effective application role ('admin', 'group_admin', 'developer', 'viewer')
  String get displayRole {
    final r = metadata['display_role']?.toString().trim() ?? '';
    if (r.isNotEmpty) return r;
    if (userRole == 'proxy_admin' || userRole == 'admin') return 'admin';
    if (userRole == 'internal_user_viewer') return 'viewer';
    return 'developer';
  }

  String get roleLabel {
    switch (displayRole) {
      case 'admin':
      case 'proxy_admin':
        return 'Admin';
      case 'group_admin':
        return 'Group Admin';
      case 'viewer':
      case 'internal_user_viewer':
        return 'Viewer';
      case 'developer':
      case 'internal_user':
      default:
        return 'Developer';
    }
  }

  /// Whether username + password login is enabled for this user
  bool get allowPasswordLogin => metadata['allow_password_login'] != false;

  /// Whether a password hash or AD/LDAP bind is configured
  bool get hasPasswordConfigured =>
      (metadata['password_hash']?.toString().isNotEmpty ?? false) || isLdapUser;

  /// Whether this user was provisioned or linked via AD / LDAP
  bool get isLdapUser =>
      metadata['auth_source'] == 'ldap' ||
      (metadata['ldap_provider_id']?.toString().isNotEmpty ?? false);

  String? get ldapProviderId => metadata['ldap_provider_id']?.toString();
  String? get ldapProviderName => metadata['ldap_provider_name']?.toString();
  String? get ldapDn => metadata['ldap_dn']?.toString();

  /// Whether this user is enrolled under a group
  bool get isGroupMember {
    if (metadata['account_type'] == 'group_member') return true;
    if ((metadata['group_id']?.toString() ?? '').isNotEmpty) return true;
    return teams.any((t) => t.startsWith('group-'));
  }

  bool get isSolo => !isGroupMember;

  /// Whether MFA (TOTP Google Authenticator) is active for this user
  bool get isMfaEnabled => metadata['mfa_enabled'] == true;

  /// The active TOTP Base32 secret for this user, if configured
  String? get mfaSecret => metadata['mfa_secret'] as String?;

  /// Whether this user consumes from the shared Group Token Pool or an individual personal token quota
  bool get usesGroupQuota {
    if (!isGroupMember) return false;
    return metadata['quota_source'] != 'personal';
  }

  String get quotaSource => isGroupMember ? (metadata['quota_source'] ?? 'group') : 'personal';

  /// The group ID if assigned, or null
  String? get assignedGroupId {
    final metaGroup = metadata['group_id']?.toString() ?? '';
    if (metaGroup.isNotEmpty) return metaGroup;
    final groupTeam = teams.firstWhere(
      (t) => t.startsWith('group-'),
      orElse: () => '',
    );
    if (groupTeam.isNotEmpty) return groupTeam;
    return null;
  }

  String get primaryTier {
    final metaTier = metadata['tier']?.toString() ?? '';
    if (metaTier.isNotEmpty) return metaTier;
    final systemTier = teams.firstWhere(
      (t) => t.startsWith('tier-'),
      orElse: () => '',
    );
    if (systemTier.isNotEmpty) return systemTier;
    if (teams.isNotEmpty) return teams.first;
    return 'tier-standard';
  }

  /// Models explicitly allowed for this user (empty = all models in tier/group)
  List<String> get allowedModels {
    final metaModels = metadata['allowed_models'];
    if (metaModels is List) {
      return metaModels.map((e) => e.toString().trim()).where((s) => s.isNotEmpty).toList();
    }
    return models.where((s) => s.isNotEmpty).toList();
  }

  /// Compute Nodes / Hosts explicitly allowed for this user (empty = all cluster hosts)
  List<String> get allowedNodes {
    final metaNodes = metadata['allowed_nodes'];
    if (metaNodes is List) {
      return metaNodes.map((e) => e.toString().trim()).where((s) => s.isNotEmpty).toList();
    }
    return const [];
  }

  /// Portals explicitly allowed for this user via RBAC (checked one by one)
  List<String> get allowedPortals {
    final metaPortals = metadata['allowed_portals'];
    if (metaPortals is List) {
      return metaPortals.map((e) => e.toString().trim().toLowerCase()).where((s) => s.isNotEmpty).toList();
    }
    if (displayRole == 'admin' || displayRole == 'proxy_admin') {
      return const ['chat', 'langfuse', 'litellm', 'ollama', 'minio', 'prometheus', 'discovery'];
    }
    if (displayRole == 'group_admin') {
      return const ['chat', 'langfuse'];
    }
    return const ['chat'];
  }

  /// Allocated Monthly Token Quota for this user (100% token-based, zero currency)
  int get tokenQuota {
    final metaTokens = metadata['token_quota'];
    if (metaTokens is num && metaTokens > 0) {
      return metaTokens.toInt();
    }
    if (metaTokens != null) {
      final parsed = int.tryParse(metaTokens.toString());
      if (parsed != null && parsed > 0) return parsed;
    }
    if (maxBudget != null && maxBudget! > 0) {
      return (maxBudget! * tokensPerBudgetUnit).round();
    }
    switch (primaryTier) {
      case 'tier-premium':
        return 5000000;
      case 'tier-basic':
        return 500000;
      case 'tier-standard':
      default:
        return 2000000;
    }
  }

  /// Consumed Tokens for this user (overridden by live Langfuse consumption when available)
  int get usedTokens {
    final metaUsed = metadata['used_tokens'];
    final int fromMeta = metaUsed is num
        ? metaUsed.toInt()
        : (int.tryParse(metaUsed?.toString() ?? '') ?? 0);
    final int fromSpend = (spend * tokensPerBudgetUnit).round();
    return fromMeta > fromSpend ? fromMeta : fromSpend;
  }

  double tokenProgressPercentage([int? liveUsedTokens]) {
    final q = tokenQuota;
    if (q <= 0) return 0.0;
    final used = liveUsedTokens ?? usedTokens;
    final pct = (used / q) * 100.0;
    return pct.clamp(0.0, 100.0);
  }

  double get budgetProgressPercentage => tokenProgressPercentage();
}

class GeneratedApiKeyResult {
  final String key;
  final String keyName;
  final String? expires;
  final String userId;
  final String teamId;

  const GeneratedApiKeyResult({
    required this.key,
    required this.keyName,
    this.expires,
    required this.userId,
    required this.teamId,
  });

  factory GeneratedApiKeyResult.fromJson(Map<String, dynamic> json) {
    return GeneratedApiKeyResult(
      key: json['key'] ?? '',
      keyName: json['key_name'] ?? '',
      expires: json['expires']?.toString(),
      userId: json['user_id'] ?? '',
      teamId: json['team_id'] ?? '',
    );
  }
}
