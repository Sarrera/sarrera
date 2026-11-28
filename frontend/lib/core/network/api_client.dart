import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
// ignore: avoid_web_libraries_in_flutter
import 'dart:html' as html;

/// Result of a call to the Sarrera auth service (`/auth/login`).
class AuthLoginResult {
  final bool success;
  final bool mfaRequired;
  final String? error;
  final Map<String, dynamic> identity;

  const AuthLoginResult({
    required this.success,
    this.mfaRequired = false,
    this.error,
    this.identity = const {},
  });
}

class ApiClient {
  static final ApiClient _instance = ApiClient._internal();
  factory ApiClient() => _instance;

  late final Dio dio;
  String? _adminToken;
  String? _role;

  static const String _tokenStorageKey = 'sarrera_admin_token';
  static const String _roleStorageKey = 'sarrera_role';

  ApiClient._internal() {
    dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 15),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
        },
      ),
    );

    if (kIsWeb) {
      try {
        _adminToken = html.window.sessionStorage[_tokenStorageKey];
        _role = html.window.sessionStorage[_roleStorageKey];
        html.window.localStorage.remove(_tokenStorageKey);
      } catch (_) {}
    }

    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          final hasAuth = options.headers.keys.any((k) => k.toLowerCase() == 'authorization');
          final skipAuth = options.extra['skipAuth'] == true;
          if (!hasAuth && !skipAuth && _adminToken != null && _adminToken!.isNotEmpty) {
            options.headers['Authorization'] = 'Bearer $_adminToken';
          }
          return handler.next(options);
        },
        onError: (DioException error, handler) {
          debugPrint('API Error [${error.response?.statusCode}]: ${error.requestOptions.path}');
          return handler.next(error);
        },
      ),
    );
  }

  String? get adminToken => _adminToken;
  String? get storedRole => _role;
  bool get isAuthenticated => _adminToken != null && _adminToken!.isNotEmpty;

  void setToken(String token, {String? role, bool persist = true}) {
    _adminToken = token.trim();
    _role = role ?? _role;
    if (kIsWeb && persist) {
      try {
        html.window.sessionStorage[_tokenStorageKey] = _adminToken!;
        if (_role != null) html.window.sessionStorage[_roleStorageKey] = _role!;
      } catch (_) {}
    }
  }

  void clearToken() {
    _adminToken = null;
    _role = null;
    if (kIsWeb) {
      try {
        html.window.sessionStorage.remove(_tokenStorageKey);
        html.window.sessionStorage.remove(_roleStorageKey);
        html.window.localStorage.remove(_tokenStorageKey);
        _clearLegacySsoCookies();
      } catch (_) {}
    }
  }

  // ---------------------------------------------------------------------------
  // Sarrera Auth, MFA, Langfuse Consumption & Multi-AD/LDAP Service
  // ---------------------------------------------------------------------------

  Future<AuthLoginResult> createSession(
    String key, {
    String? username,
    String? password,
    String? otp,
  }) async {
    try {
      final res = await dio.post(
        '/auth/login',
        data: {
          if (key.isNotEmpty) 'key': key,
          if (username != null && username.isNotEmpty) 'username': username,
          if (password != null && password.isNotEmpty) 'password': password,
          if (otp != null && otp.isNotEmpty) 'otp': otp,
        },
        options: Options(extra: {'skipAuth': true}),
      );
      return AuthLoginResult(
        success: true,
        identity: Map<String, dynamic>.from(res.data as Map? ?? {}),
      );
    } on DioException catch (e) {
      final data = e.response?.data;
      final body = data is Map ? data : const {};
      final status = e.response?.statusCode;
      return AuthLoginResult(
        success: false,
        mfaRequired: body['mfa_required'] == true,
        error: status == 429
            ? 'Demasiados intentos fallidos. Espera unos minutos.'
            : (body['error']?.toString() ?? e.message ?? 'Error de autenticación'),
      );
    }
  }

  Future<Map<String, dynamic>?> fetchSession() async {
    try {
      final res = await dio.get('/auth/me', options: Options(extra: {'skipAuth': true}));
      return Map<String, dynamic>.from(res.data as Map? ?? {});
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) return null;
      rethrow;
    }
  }

  Future<Map<String, dynamic>?> fetchMfaStatus({String? userId}) async {
    try {
      final res = await dio.get(
        '/auth/mfa/status',
        queryParameters: userId != null ? {'user_id': userId} : null,
      );
      return Map<String, dynamic>.from(res.data as Map? ?? {});
    } catch (_) {
      return null;
    }
  }

  Future<bool> enableMfa({
    required String secret,
    required String code,
    String? userId,
    bool adminOverride = false,
  }) async {
    final res = await dio.post(
      '/auth/mfa/enable',
      data: {
        'secret': secret,
        'code': code,
        if (userId != null && userId.isNotEmpty) 'user_id': userId,
        if (adminOverride) 'admin_override': true,
      },
    );
    return res.statusCode == 200;
  }

  Future<bool> disableMfa({String? userId}) async {
    final res = await dio.post(
      '/auth/mfa/disable',
      data: {
        if (userId != null && userId.isNotEmpty) 'user_id': userId,
      },
    );
    return res.statusCode == 200;
  }

  Future<bool> updatePassword({
    String? password,
    bool? allowPasswordLogin,
    String? userId,
  }) async {
    final res = await dio.post(
      '/auth/password',
      data: {
        if (password != null && password.isNotEmpty) 'password': password,
        if (allowPasswordLogin != null) 'allow_password_login': allowPasswordLogin,
        if (userId != null && userId.isNotEmpty) 'user_id': userId,
      },
    );
    return res.statusCode == 200;
  }

  /// Fetches real-time token consumption per user and group from Langfuse + LiteLLM.
  Future<Map<String, dynamic>> fetchTokenConsumption() async {
    try {
      final res = await dio.get('/auth/consumption');
      if (res.statusCode == 200 && res.data is Map) {
        return Map<String, dynamic>.from(res.data as Map);
      }
    } catch (_) {}
    return const {};
  }

  /// Lists all configured Active Directory / OpenLDAP servers.
  Future<List<Map<String, dynamic>>> getLdapProviders() async {
    try {
      final res = await dio.get('/auth/ldap/providers');
      if (res.statusCode == 200 && res.data is Map) {
        final list = (res.data as Map)['providers'] as List? ?? [];
        return list.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      }
    } catch (_) {}
    return const [];
  }

  /// Creates or updates an AD/LDAP directory server and its token quota mappings.
  Future<Map<String, dynamic>?> saveLdapProvider(Map<String, dynamic> provider) async {
    final res = await dio.post('/auth/ldap/providers', data: provider);
    if (res.statusCode == 200 && res.data is Map) {
      return Map<String, dynamic>.from(res.data as Map);
    }
    return null;
  }

  /// Deletes an AD/LDAP directory server by ID.
  Future<bool> deleteLdapProvider(String id) async {
    final res = await dio.post('/auth/ldap/providers/delete', data: {'id': id});
    return res.statusCode == 200;
  }

  /// Tests TCP/TLS + LDAPv3 Simple Bind against an AD/LDAP server.
  Future<Map<String, dynamic>> testLdapConnection(Map<String, dynamic> config) async {
    try {
      final res = await dio.post('/auth/ldap/test', data: config);
      if (res.statusCode == 200 && res.data is Map) {
        return Map<String, dynamic>.from(res.data as Map);
      }
    } on DioException catch (e) {
      return {
        'ok': false,
        'latency_ms': 0,
        'message': e.response?.data?['error']?.toString() ?? e.message ?? 'Error al probar conexión LDAP',
      };
    }
    return {'ok': false, 'latency_ms': 0, 'message': 'Error desconocido'};
  }

  /// Triggers an immediate synchronization of mapped AD/LDAP groups & users into LiteLLM.
  Future<Map<String, dynamic>?> syncLdapProvider(String id) async {
    final res = await dio.post('/auth/ldap/sync', data: {'id': id});
    if (res.statusCode == 200 && res.data is Map) {
      return Map<String, dynamic>.from(res.data as Map);
    }
    return null;
  }

  Future<void> destroySession() async {
    try {
      await dio.post('/auth/logout', data: {}, options: Options(extra: {'skipAuth': true}));
    } catch (_) {}
  }

  void _clearLegacySsoCookies() {
    const names = ['sarrera_user_email', 'sarrera_user_name', 'sarrera_user_role'];
    const expired = 'max-age=0; expires=Thu, 01 Jan 1970 00:00:00 GMT';
    final host = html.window.location.hostname ?? '';
    for (final n in names) {
      html.document.cookie = '$n=; path=/; $expired';
      if (host.isNotEmpty) {
        html.document.cookie = '$n=; path=/; domain=.$host; $expired';
      }
    }
  }
}
