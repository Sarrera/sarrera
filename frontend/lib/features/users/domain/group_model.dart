import 'user_model.dart';

class GroupMember {
  final String userId;
  final String? userEmail;
  final String? userAlias;
  final String role;
  final double spend;
  final double? maxBudget;
  final int? memberTokenQuota;

  const GroupMember({
    required this.userId,
    this.userEmail,
    this.userAlias,
    this.role = 'user',
    this.spend = 0.0,
    this.maxBudget,
    this.memberTokenQuota,
  });

  int get usedTokens => (spend * UserModel.tokensPerBudgetUnit).round();

  int? get tokenQuota {
    if (memberTokenQuota != null && memberTokenQuota! > 0) return memberTokenQuota;
    if (maxBudget != null && maxBudget! > 0) {
      return (maxBudget! * UserModel.tokensPerBudgetUnit).round();
    }
    return null;
  }

  factory GroupMember.fromJson(Map<String, dynamic> json) {
    return GroupMember(
      userId: json['user_id']?.toString() ?? '',
      userEmail: json['user_email'] as String?,
      userAlias: json['user_alias'] as String?,
      role: json['role']?.toString() ?? 'user',
      spend: json['spend'] != null ? (json['spend'] as num).toDouble() : 0.0,
      maxBudget: json['max_budget'] != null ? (json['max_budget'] as num).toDouble() : null,
      memberTokenQuota: (json['token_quota'] as num?)?.toInt(),
    );
  }
}

class GroupModel {
  final String groupId;
  final String groupAlias;
  final String company;
  final String tier;
  final double? maxBudget;
  final String budgetDuration;
  final int? rpmLimit;
  final int? tpmLimit;
  final List<String> models;
  final double spend;
  final DateTime? budgetResetAt;
  final List<GroupMember> members;
  final int activeKeysCount;
  final String? clientEmail;
  final DateTime? createdAt;
  final Map<String, dynamic> metadata;

  const GroupModel({
    required this.groupId,
    required this.groupAlias,
    this.company = 'General',
    this.tier = 'tier-standard',
    this.maxBudget,
    this.budgetDuration = '30d',
    this.rpmLimit,
    this.tpmLimit,
    this.models = const [],
    this.spend = 0.0,
    this.budgetResetAt,
    this.members = const [],
    this.activeKeysCount = 0,
    this.clientEmail,
    this.createdAt,
    this.metadata = const {},
  });

  factory GroupModel.fromJson(Map<String, dynamic> json) {
    DateTime? parseDate(dynamic date) {
      if (date == null) return null;
      try {
        return DateTime.parse(date.toString());
      } catch (_) {
        return null;
      }
    }

    final metadata = json['metadata'] as Map<String, dynamic>? ?? {};
    final tier = metadata['tier']?.toString() ?? 'tier-standard';
    final company = metadata['company']?.toString() ??
        metadata['client_name']?.toString() ??
        'General';
    final clientEmail = metadata['contact_email']?.toString() ?? metadata['client_email']?.toString();

    final rawRoles = json['members_with_roles'] as List<dynamic>? ?? [];
    final rawMemberships = json['team_memberships'] as List<dynamic>? ?? [];

    final Map<String, double> memberSpends = {};
    for (var m in rawMemberships) {
      if (m is Map<String, dynamic> && m['user_id'] != null) {
        memberSpends[m['user_id'].toString()] =
            m['spend'] != null ? (m['spend'] as num).toDouble() : 0.0;
      }
    }

    final List<GroupMember> parsedMembers = [];
    for (var r in rawRoles) {
      if (r is Map<String, dynamic>) {
        final uid = r['user_id']?.toString() ?? '';
        if (uid.isEmpty || uid == 'default_user_id') continue;
        parsedMembers.add(GroupMember(
          userId: uid,
          userEmail: r['user_email'] as String?,
          userAlias: r['user_alias'] as String?,
          role: r['role']?.toString() ?? 'user',
          spend: memberSpends[uid] ?? 0.0,
          maxBudget: r['max_budget'] != null ? (r['max_budget'] as num).toDouble() : null,
        ));
      }
    }

    final rawKeys = json['keys'] as List<dynamic>? ?? [];

    return GroupModel(
      groupId: json['team_id'] ?? '',
      groupAlias: json['team_alias'] ?? json['team_id'] ?? 'Group',
      company: company,
      tier: tier,
      maxBudget: json['max_budget'] != null ? (json['max_budget'] as num).toDouble() : null,
      budgetDuration: json['budget_duration'] ?? '30d',
      rpmLimit: (json['rpm_limit'] as num?)?.toInt(),
      tpmLimit: (json['tpm_limit'] as num?)?.toInt(),
      models: (json['models'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? [],
      spend: json['spend'] != null ? (json['spend'] as num).toDouble() : 0.0,
      budgetResetAt: parseDate(json['budget_reset_at']),
      members: parsedMembers,
      activeKeysCount: rawKeys.length,
      clientEmail: clientEmail,
      createdAt: parseDate(json['created_at']),
      metadata: metadata,
    );
  }

  /// Allocated Monthly Token Pool for this Group (100% token-based)
  int get tokenQuota {
    final metaTokens = metadata['token_quota'];
    if (metaTokens is num && metaTokens > 0) return metaTokens.toInt();
    if (metaTokens != null) {
      final parsed = int.tryParse(metaTokens.toString());
      if (parsed != null && parsed > 0) return parsed;
    }
    if (maxBudget != null && maxBudget! > 0) {
      return (maxBudget! * UserModel.tokensPerBudgetUnit).round();
    }
    switch (tier) {
      case 'tier-premium':
        return 25000000;
      case 'tier-basic':
        return 5000000;
      case 'tier-standard':
      default:
        return 10000000;
    }
  }

  /// Consumed tokens in this Group pool
  int get usedTokens {
    final metaUsed = metadata['used_tokens'];
    final int fromMeta = metaUsed is num
        ? metaUsed.toInt()
        : (int.tryParse(metaUsed?.toString() ?? '') ?? 0);
    final int fromSpend = (spend * UserModel.tokensPerBudgetUnit).round();
    return fromMeta > fromSpend ? fromMeta : fromSpend;
  }

  String? get ldapProviderName => metadata['ldap_provider_name']?.toString();
  String? get ldapDn => metadata['ldap_dn']?.toString();

  /// Models explicitly allowed for this group (empty = all models)
  List<String> get allowedModels {
    final metaModels = metadata['allowed_models'];
    if (metaModels is List) {
      return metaModels.map((e) => e.toString().trim()).where((s) => s.isNotEmpty).toList();
    }
    return models.where((s) => s.isNotEmpty).toList();
  }

  /// Compute Nodes / Hosts explicitly allowed for this group (empty = all cluster hosts)
  List<String> get allowedNodes {
    final metaNodes = metadata['allowed_nodes'];
    if (metaNodes is List) {
      return metaNodes.map((e) => e.toString().trim()).where((s) => s.isNotEmpty).toList();
    }
    return const [];
  }

  /// Portals explicitly allowed for this group via RBAC (checked one by one)
  List<String> get allowedPortals {
    final metaPortals = metadata['allowed_portals'];
    if (metaPortals is List) {
      return metaPortals.map((e) => e.toString().trim().toLowerCase()).where((s) => s.isNotEmpty).toList();
    }
    return const ['chat'];
  }

  double tokenProgressPercentage([int? liveUsedTokens]) {
    final q = tokenQuota;
    if (q <= 0) return 0.0;
    final used = liveUsedTokens ?? usedTokens;
    final pct = (used / q) * 100.0;
    return pct.clamp(0.0, 100.0);
  }

  double get budgetProgressPercentage => tokenProgressPercentage();

  int get memberCount => members.length;
}

