import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/providers/preferences_provider.dart';
import '../../../core/theme/app_theme.dart';
import '../../settings/presentation/settings_dialog.dart';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  int _selectedTab = 1; // Default to 1: Administrator, 0: Developer/User
  bool _obscureAdminPassword = true;
  bool _obscureDevPassword = true;
  bool _obscureDevApiKey = false;

  final _devUserController = TextEditingController();
  final _devPasswordController = TextEditingController();
  final _devKeyController = TextEditingController();

  final _adminUserController = TextEditingController(text: 'admin');
  final _adminPasswordController = TextEditingController();

  final _otpController = TextEditingController();

  final _adminUserFocus = FocusNode();
  final _adminPasswordFocus = FocusNode();
  final _devUserFocus = FocusNode();
  final _devPasswordFocus = FocusNode();
  final _devKeyFocus = FocusNode();
  final _otpFocus = FocusNode();

  bool _isLoading = false;
  bool _mfaRequired = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _selectedTab == 1) {
        _adminPasswordFocus.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _devUserController.dispose();
    _devPasswordController.dispose();
    _devKeyController.dispose();
    _adminUserController.dispose();
    _adminPasswordController.dispose();
    _otpController.dispose();
    _adminUserFocus.dispose();
    _adminPasswordFocus.dispose();
    _devUserFocus.dispose();
    _devPasswordFocus.dispose();
    _devKeyFocus.dispose();
    _otpFocus.dispose();
    super.dispose();
  }

  void _selectTab(int tab) {
    setState(() {
      _selectedTab = tab;
      _errorMessage = null;
      _mfaRequired = false;
      _otpController.clear();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (tab == 1) {
        _adminPasswordFocus.requestFocus();
      } else {
        _devUserFocus.requestFocus();
      }
    });
  }

  String? get _otp => _mfaRequired ? _otpController.text.trim() : null;

  Future<void> _submitDeveloper() async {
    final apiKey = _devKeyController.text.trim();
    final username = _devUserController.text.trim();
    final password = _devPasswordController.text.trim();

    final String cred;
    final String? effectiveUsername;

    // If API Key is provided, no username/password is needed
    if (apiKey.isNotEmpty) {
      cred = apiKey;
      effectiveUsername = null;
    } else if (username.isNotEmpty && password.isNotEmpty) {
      cred = password;
      effectiveUsername = username;
    } else if (username.isEmpty && password.startsWith('sk-')) {
      cred = password;
      effectiveUsername = null;
    } else {
      setState(() {
        _errorMessage = 'Introduce tu Usuario y Contraseña, o directamente tu Virtual API Key (sk-...)';
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    final success = await ref.read(authProvider.notifier).loginDeveloper(
          cred,
          username: effectiveUsername,
          otp: _otp,
        );

    if (mounted) {
      final auth = ref.read(authProvider);
      setState(() => _isLoading = false);
      if (success) {
        if (auth.isAdmin) {
          context.go('/admin');
        } else {
          context.go('/my-portal');
        }
      } else {
        setState(() {
          _mfaRequired = auth.mfaRequired;
          _errorMessage = auth.error ?? 'Credenciales incorrectas';
        });
        if (_mfaRequired) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _otpFocus.requestFocus();
          });
        }
      }
    }
  }

  Future<void> _submitAdmin() async {
    final username = _adminUserController.text.trim();
    final password = _adminPasswordController.text.trim();
    if (username.isEmpty || password.isEmpty) {
      setState(() => _errorMessage = 'Introduce tu usuario y contraseña de administrador');
      if (password.isEmpty) {
        _adminPasswordFocus.requestFocus();
      }
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    final success = await ref.read(authProvider.notifier).loginAdmin(
          password,
          username: username,
          otp: _otp,
        );

    if (mounted) {
      final auth = ref.read(authProvider);
      setState(() => _isLoading = false);
      if (success) {
        context.go('/admin');
      } else {
        setState(() {
          _mfaRequired = auth.mfaRequired;
          _errorMessage = auth.error ?? 'Usuario o contraseña incorrectos';
        });
        if (_mfaRequired) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _otpFocus.requestFocus();
          });
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(i18nProvider);
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          tooltip: i18n.t('login.back'),
          onPressed: () => context.go('/'),
        ),
        title: Row(
          children: [
            Image.asset(
              'assets/sarrera-icon.png',
              width: 24,
              height: 24,
              errorBuilder: (_, __, ___) => const Icon(Icons.hub, size: 20),
            ),
            const SizedBox(width: 8),
            const Text('Sarrera AI Platform', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
          ],
        ),
        actions: [
          IconButton(
            key: const ValueKey('login_settings_gear'),
            icon: Icon(Icons.settings_outlined, size: 20, color: AppTheme.textSecondary),
            tooltip: i18n.t('topbar.settings_tooltip'),
            onPressed: () => SettingsDialog.show(context),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Container(
            width: 480,
            padding: const EdgeInsets.all(32),
            decoration: BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppTheme.surfaceBorder),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.5),
                  blurRadius: 30,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Header with Logo
                Center(
                  child: Column(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: AppTheme.surfaceElevated,
                          shape: BoxShape.circle,
                          border: Border.all(color: AppTheme.primary.withValues(alpha: 0.3)),
                        ),
                        child: Image.asset(
                          'assets/sarrera-icon.png',
                          width: 52,
                          height: 52,
                          errorBuilder: (_, __, ___) => Icon(Icons.lock_open, size: 36, color: AppTheme.primary),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        i18n.t('login.title'),
                        style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold, letterSpacing: -0.5),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        i18n.t('login.subtitle'),
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                // Role Toggle
                Container(
                  decoration: BoxDecoration(
                    color: AppTheme.surfaceElevated,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppTheme.surfaceBorder),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => _selectTab(1),
                          child: MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                              decoration: BoxDecoration(
                                color: _selectedTab == 1 ? AppTheme.primary : Colors.transparent,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              alignment: Alignment.center,
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    Icons.admin_panel_settings_outlined,
                                    size: 16,
                                    color: _selectedTab == 1 ? Colors.white : AppTheme.textSecondary,
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    i18n.t('login.tab_admin'),
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.bold,
                                      color: _selectedTab == 1 ? Colors.white : AppTheme.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      Expanded(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => _selectTab(0),
                          child: MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                              decoration: BoxDecoration(
                                color: _selectedTab == 0 ? AppTheme.primary : Colors.transparent,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              alignment: Alignment.center,
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    Icons.person_outline,
                                    size: 16,
                                    color: _selectedTab == 0 ? Colors.white : AppTheme.textSecondary,
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    i18n.t('login.tab_user'),
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.bold,
                                      color: _selectedTab == 0 ? Colors.white : AppTheme.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                if (_errorMessage != null)
                  Padding(
                    key: const ValueKey('login_error_box'),
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppTheme.error.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: AppTheme.error.withValues(alpha: 0.4)),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.error_outline, color: AppTheme.error, size: 18),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              _errorMessage!,
                              style: TextStyle(color: AppTheme.error, fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                // Tab Content wrapped in keyed container so TextField states never collide
                if (_selectedTab == 1)
                  Column(
                    key: const ValueKey('login_tab_admin'),
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Usuario / Email', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 6),
                      TextField(
                        key: const ValueKey('admin_username_field'),
                        controller: _adminUserController,
                        focusNode: _adminUserFocus,
                        enabled: !_isLoading,
                        enableSuggestions: false,
                        autocorrect: false,
                        textInputAction: TextInputAction.next,
                        onSubmitted: (_) => _adminPasswordFocus.requestFocus(),
                        decoration: const InputDecoration(
                          hintText: 'admin o admin@sarrera.local',
                          prefixIcon: Icon(Icons.person_outline, size: 20),
                        ),
                      ),
                      const SizedBox(height: 16),
                      const Text('Contraseña', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 6),
                      TextField(
                        key: const ValueKey('admin_password_field'),
                        controller: _adminPasswordController,
                        focusNode: _adminPasswordFocus,
                        autofocus: true,
                        enabled: !_isLoading,
                        obscureText: _obscureAdminPassword,
                        enableSuggestions: false,
                        autocorrect: false,
                        textInputAction: TextInputAction.done,
                        onTap: () => _adminPasswordFocus.requestFocus(),
                        decoration: InputDecoration(
                          hintText: 'Introduce tu contraseña de administrador',
                          prefixIcon: const Icon(Icons.lock_outline, size: 20),
                          suffixIcon: IconButton(
                            tooltip: _obscureAdminPassword ? 'Mostrar contraseña' : 'Ocultar contraseña',
                            icon: Icon(
                              _obscureAdminPassword ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                              size: 18,
                            ),
                            onPressed: () {
                              setState(() => _obscureAdminPassword = !_obscureAdminPassword);
                              _adminPasswordFocus.requestFocus();
                            },
                          ),
                        ),
                        onSubmitted: (_) => _submitAdmin(),
                      ),
                      if (_mfaRequired) ...[
                        const SizedBox(height: 16),
                        const Text(
                          'Código Google Authenticator (MFA 6 dígitos)',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 6),
                        TextField(
                          key: const ValueKey('admin_otp_field'),
                          controller: _otpController,
                          focusNode: _otpFocus,
                          keyboardType: TextInputType.number,
                          maxLength: 6,
                          decoration: const InputDecoration(
                            hintText: '123456',
                            counterText: '',
                            prefixIcon: Icon(Icons.verified_user_outlined, size: 20),
                          ),
                          onSubmitted: (_) => _submitAdmin(),
                        ),
                      ],
                      const SizedBox(height: 12),
                      Text(
                        'Una vez dentro del panel de administración podrás activar el doble factor (MFA) con Google Authenticator y cambiar tu contraseña.',
                        style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                      ),
                      const SizedBox(height: 24),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton(
                          onPressed: _isLoading ? null : _submitAdmin,
                          child: _isLoading
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                )
                              : const Text('Acceder como Administrador'),
                        ),
                      ),
                    ],
                  )
                else
                  Column(
                    key: const ValueKey('login_tab_developer'),
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Usuario / Email', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 6),
                      TextField(
                        key: const ValueKey('dev_username_field'),
                        controller: _devUserController,
                        focusNode: _devUserFocus,
                        enabled: !_isLoading,
                        enableSuggestions: false,
                        autocorrect: false,
                        textInputAction: TextInputAction.next,
                        onSubmitted: (_) => _devPasswordFocus.requestFocus(),
                        decoration: const InputDecoration(
                          hintText: 'usuario o email@sarrera.local',
                          prefixIcon: Icon(Icons.person_outline, size: 20),
                        ),
                      ),
                      const SizedBox(height: 16),
                      const Text('Contraseña', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 6),
                      TextField(
                        key: const ValueKey('dev_password_field'),
                        controller: _devPasswordController,
                        focusNode: _devPasswordFocus,
                        enabled: !_isLoading,
                        obscureText: _obscureDevPassword,
                        enableSuggestions: false,
                        autocorrect: false,
                        textInputAction: TextInputAction.done,
                        onTap: () => _devPasswordFocus.requestFocus(),
                        decoration: InputDecoration(
                          hintText: 'Introduce tu contraseña',
                          prefixIcon: const Icon(Icons.lock_outline, size: 20),
                          suffixIcon: IconButton(
                            tooltip: _obscureDevPassword ? 'Mostrar contraseña' : 'Ocultar contraseña',
                            icon: Icon(
                              _obscureDevPassword ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                              size: 18,
                            ),
                            onPressed: () {
                              setState(() => _obscureDevPassword = !_obscureDevPassword);
                              _devPasswordFocus.requestFocus();
                            },
                          ),
                        ),
                        onSubmitted: (_) => _submitDeveloper(),
                      ),
                      const SizedBox(height: 18),
                      Row(
                        children: [
                          Expanded(child: Divider(color: AppTheme.surfaceBorder)),
                          Flexible(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                              child: Text(
                                'O USA TU VIRTUAL API KEY',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                  color: AppTheme.secondary.withValues(alpha: 0.9),
                                  letterSpacing: 0.5,
                                ),
                              ),
                            ),
                          ),
                          Expanded(child: Divider(color: AppTheme.surfaceBorder)),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('Virtual API Key', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                          SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              'Si introduces API Key no hace falta usuario/contraseña',
                              textAlign: TextAlign.end,
                              style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        key: const ValueKey('dev_apikey_field'),
                        controller: _devKeyController,
                        focusNode: _devKeyFocus,
                        enabled: !_isLoading,
                        obscureText: _obscureDevApiKey,
                        enableSuggestions: false,
                        autocorrect: false,
                        textInputAction: TextInputAction.done,
                        onTap: () => _devKeyFocus.requestFocus(),
                        decoration: InputDecoration(
                          hintText: 'sk-...',
                          prefixIcon: Icon(Icons.key_outlined, size: 20, color: AppTheme.secondary),
                          suffixIcon: IconButton(
                            tooltip: _obscureDevApiKey ? 'Mostrar API Key' : 'Ocultar API Key',
                            icon: Icon(
                              _obscureDevApiKey ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                              size: 18,
                            ),
                            onPressed: () {
                              setState(() => _obscureDevApiKey = !_obscureDevApiKey);
                              _devKeyFocus.requestFocus();
                            },
                          ),
                        ),
                        onSubmitted: (_) => _submitDeveloper(),
                      ),
                      if (_mfaRequired) ...[
                        const SizedBox(height: 16),
                        const Text(
                          'Código Google Authenticator (MFA 6 dígitos)',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 6),
                        TextField(
                          key: const ValueKey('dev_otp_field'),
                          controller: _otpController,
                          focusNode: _otpFocus,
                          keyboardType: TextInputType.number,
                          maxLength: 6,
                          decoration: const InputDecoration(
                            hintText: '123456',
                            counterText: '',
                            prefixIcon: Icon(Icons.verified_user_outlined, size: 20),
                          ),
                          onSubmitted: (_) => _submitDeveloper(),
                        ),
                      ],
                      const SizedBox(height: 12),
                      Text(
                        'Desde tu espacio de usuario podrás consultar tu configuración YAML para VS Code, tu clave API y activar MFA con Google Authenticator.',
                        style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                      ),
                      const SizedBox(height: 24),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton(
                          onPressed: _isLoading ? null : _submitDeveloper,
                          child: _isLoading
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                )
                              : const Text('Acceder al Portal de Usuario'),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
