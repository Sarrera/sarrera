import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../../../core/network/api_client.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/services/totp_service.dart';
import '../../../core/theme/app_theme.dart';

class AccountSecurityDialog extends ConsumerStatefulWidget {
  const AccountSecurityDialog({super.key});

  static Future<void> show(BuildContext context) {
    return showDialog(
      context: context,
      barrierDismissible: true,
      builder: (_) => const AccountSecurityDialog(),
    );
  }

  @override
  ConsumerState<AccountSecurityDialog> createState() => _AccountSecurityDialogState();
}

class _AccountSecurityDialogState extends ConsumerState<AccountSecurityDialog> {
  final ApiClient _client = ApiClient();
  final TextEditingController _otpController = TextEditingController();
  final TextEditingController _newPasswordController = TextEditingController();
  final TextEditingController _confirmPasswordController = TextEditingController();

  late String _secret;
  late String _uri;
  bool _mfaEnabled = false;
  bool _isRegenerating = false;
  bool _isLoading = false;
  String? _errorMessage;
  String? _successMessage;

  @override
  void initState() {
    super.initState();
    final auth = ref.read(authProvider);
    _mfaEnabled = auth.mfaEnabled;
    _secret = TotpService.generateSecret(byteLength: 20);
    _uri = TotpService.getOtpAuthUri(
      userId: auth.userEmail ?? auth.userId ?? 'admin@sarrera.local',
      secret: _secret,
      issuer: 'Sarrera Platform',
    );
    _loadServerMfaStatus();
  }

  Future<void> _loadServerMfaStatus() async {
    final status = await _client.fetchMfaStatus();
    if (!mounted || status == null) return;
    final enabled = status['mfa_enabled'] == true;
    final serverSecret = status['mfa_secret']?.toString() ?? '';
    final email = status['email']?.toString() ?? 'admin@sarrera.local';
    setState(() {
      _mfaEnabled = enabled;
      if (enabled && serverSecret.isNotEmpty) {
        _secret = serverSecret;
      }
      _uri = TotpService.getOtpAuthUri(
        userId: email,
        secret: _secret,
        issuer: 'Sarrera Platform',
      );
    });
    ref.read(authProvider.notifier).setMfaEnabled(enabled);
  }

  @override
  void dispose() {
    _otpController.dispose();
    _newPasswordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  String _formatSecret(String secret) {
    final chunks = <String>[];
    for (int i = 0; i < secret.length; i += 4) {
      final end = (i + 4 <= secret.length) ? i + 4 : secret.length;
      chunks.add(secret.substring(i, end));
    }
    return chunks.join(' ');
  }

  Future<void> _activateMfa() async {
    final code = _otpController.text.trim();
    if (code.length != 6) {
      setState(() {
        _errorMessage = 'Introduce el código de 6 dígitos generado por Google Authenticator.';
        _successMessage = null;
      });
      return;
    }

    if (!TotpService.verifyCode(secret: _secret, code: code)) {
      setState(() {
        _errorMessage = 'Código incorrecto o caducado. Verifica la hora de tu dispositivo e inténtalo de nuevo.';
        _successMessage = null;
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _successMessage = null;
    });

    try {
      final ok = await _client.enableMfa(secret: _secret, code: code);
      if (!mounted) return;
      setState(() => _isLoading = false);
      if (ok) {
        setState(() {
          _mfaEnabled = true;
          _isRegenerating = false;
          _otpController.clear();
          _successMessage = 'MFA con Google Authenticator activado correctamente.';
        });
        ref.read(authProvider.notifier).setMfaEnabled(true);
      } else {
        setState(() => _errorMessage = 'No se pudo activar MFA en el servidor.');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = 'Error al activar MFA: $e';
      });
    }
  }

  Future<void> _disableMfa() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _successMessage = null;
    });
    try {
      final ok = await _client.disableMfa();
      if (!mounted) return;
      setState(() => _isLoading = false);
      if (ok) {
        final auth = ref.read(authProvider);
        final newSecret = TotpService.generateSecret(byteLength: 20);
        setState(() {
          _mfaEnabled = false;
          _isRegenerating = false;
          _secret = newSecret;
          _uri = TotpService.getOtpAuthUri(
            userId: auth.userEmail ?? auth.userId ?? 'admin@sarrera.local',
            secret: newSecret,
            issuer: 'Sarrera Platform',
          );
          _successMessage = 'MFA desactivado correctamente.';
        });
        ref.read(authProvider.notifier).setMfaEnabled(false);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = 'Error al desactivar MFA: $e';
      });
    }
  }

  Future<void> _changePassword() async {
    final pw = _newPasswordController.text.trim();
    final confirm = _confirmPasswordController.text.trim();
    if (pw.length < 4) {
      setState(() {
        _errorMessage = 'La nueva contraseña debe tener al menos 4 caracteres.';
        _successMessage = null;
      });
      return;
    }
    if (pw != confirm) {
      setState(() {
        _errorMessage = 'Las contraseñas no coinciden.';
        _successMessage = null;
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _successMessage = null;
    });
    try {
      final ok = await _client.updatePassword(password: pw);
      if (!mounted) return;
      setState(() => _isLoading = false);
      if (ok) {
        _newPasswordController.clear();
        _confirmPasswordController.clear();
        setState(() {
          _successMessage = 'Contraseña actualizada correctamente.';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = 'Error al actualizar la contraseña: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authProvider);
    final showSetup = !_mfaEnabled || _isRegenerating;

    return Dialog(
      backgroundColor: AppTheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppTheme.surfaceBorder),
      ),
      child: Container(
        width: 560,
        padding: const EdgeInsets.all(28),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: _mfaEnabled
                          ? AppTheme.success.withValues(alpha: 0.15)
                          : AppTheme.primary.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      _mfaEnabled ? Icons.verified_user : Icons.security,
                      color: _mfaEnabled ? AppTheme.success : AppTheme.primary,
                      size: 24,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Seguridad de la Cuenta y Google Authenticator (MFA)',
                          style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Cuenta: ${auth.userId ?? "admin"} (${auth.userEmail ?? "admin@sarrera.local"})',
                          style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 18),

              if (_errorMessage != null) ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppTheme.error.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppTheme.error.withValues(alpha: 0.4)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.error_outline, color: AppTheme.error, size: 18),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(_errorMessage!, style: const TextStyle(color: AppTheme.error, fontSize: 12)),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
              ],

              if (_successMessage != null) ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppTheme.success.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppTheme.success.withValues(alpha: 0.4)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.check_circle_outline, color: AppTheme.success, size: 18),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(_successMessage!, style: const TextStyle(color: AppTheme.success, fontSize: 12)),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
              ],

              // Section 1: MFA / Google Authenticator with persistent Switch
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceElevated,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: _mfaEnabled
                        ? AppTheme.success.withValues(alpha: 0.45)
                        : AppTheme.primary.withValues(alpha: 0.35),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          _mfaEnabled ? Icons.verified_user : Icons.shield_outlined,
                          color: _mfaEnabled ? AppTheme.success : AppTheme.primaryLight,
                          size: 20,
                        ),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '1. Switch MFA — Google Authenticator (2FA)',
                                style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                              ),
                              SizedBox(height: 2),
                              Text(
                                'Activa o desactiva el segundo factor TOTP de 6 dígitos para tu cuenta',
                                style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: (_mfaEnabled ? AppTheme.success : AppTheme.textMuted)
                                .withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            _mfaEnabled ? 'MFA ACTIVO' : 'MFA INACTIVO',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              color: _mfaEnabled ? AppTheme.success : AppTheme.textSecondary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Switch(
                          key: const ValueKey('account_security_mfa_switch'),
                          value: _mfaEnabled,
                          activeThumbColor: AppTheme.success,
                          onChanged: _isLoading
                              ? null
                              : (val) async {
                                  if (!val && _mfaEnabled) {
                                    await _disableMfa();
                                  } else if (val && !_mfaEnabled) {
                                    setState(() {
                                      _errorMessage =
                                          'Escanea el código QR e introduce el código de 6 dígitos abajo para confirmar la activación.';
                                    });
                                  }
                                },
                        ),
                      ],
                    ),
                    const Divider(color: AppTheme.surfaceBorder, height: 22),
                    if (_mfaEnabled && !_isRegenerating) ...[
                      Row(
                        children: [
                          const Icon(Icons.check_circle_outline, color: AppTheme.success, size: 18),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              'MFA está ACTIVO. Se solicitará el código de 6 dígitos de Google Authenticator al iniciar sesión.',
                              style: TextStyle(color: AppTheme.success, fontSize: 12, fontWeight: FontWeight.w600),
                            ),
                          ),
                          OutlinedButton.icon(
                            icon: const Icon(Icons.qr_code, size: 16),
                            label: const Text('Ver / Reconfigurar QR', style: TextStyle(fontSize: 12)),
                            onPressed: () {
                              final newSecret = TotpService.generateSecret(byteLength: 20);
                              setState(() {
                                _isRegenerating = true;
                                _secret = newSecret;
                                _uri = TotpService.getOtpAuthUri(
                                  userId: auth.userEmail ?? auth.userId ?? 'admin@sarrera.local',
                                  secret: newSecret,
                                  issuer: 'Sarrera Platform',
                                );
                              });
                            },
                          ),
                        ],
                      ),
                    ] else if (showSetup) ...[
                      const Text(
                        'Escanea este código QR desde la app Google Authenticator (o Authy / Microsoft Authenticator) e introduce el código de 6 dígitos para activar el switch MFA:',
                        style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: QrImageView(
                              data: _uri,
                              version: QrVersions.auto,
                              size: 140.0,
                              backgroundColor: Colors.white,
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Clave Secreta Manual (Base32):',
                                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.textMuted),
                                ),
                                const SizedBox(height: 4),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: AppTheme.surface,
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(color: AppTheme.surfaceBorder),
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          _formatSecret(_secret),
                                          style: const TextStyle(
                                            fontFamily: 'monospace',
                                            fontSize: 12,
                                            fontWeight: FontWeight.bold,
                                            color: AppTheme.accent,
                                          ),
                                        ),
                                      ),
                                      IconButton(
                                        icon: const Icon(Icons.copy, size: 16),
                                        tooltip: 'Copiar secreto Base32',
                                        onPressed: () {
                                          Clipboard.setData(ClipboardData(text: _secret));
                                          ScaffoldMessenger.of(context).showSnackBar(
                                            const SnackBar(content: Text('Secreto Base32 copiado al portapapeles')),
                                          );
                                        },
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 10),
                                const Text(
                                  'Código de verificación (6 dígitos):',
                                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                                ),
                                const SizedBox(height: 6),
                                TextField(
                                  controller: _otpController,
                                  keyboardType: TextInputType.number,
                                  maxLength: 6,
                                  onSubmitted: (_) => _activateMfa(),
                                  decoration: const InputDecoration(
                                    hintText: '123456',
                                    counterText: '',
                                    isDense: true,
                                    prefixIcon: Icon(Icons.phonelink_lock, size: 18),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                SizedBox(
                                  width: double.infinity,
                                  child: ElevatedButton.icon(
                                    onPressed: _isLoading ? null : _activateMfa,
                                    icon: const Icon(Icons.check_circle_outline, size: 16),
                                    label: const Text('Verificar y Activar Switch MFA'),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),

              const Divider(color: AppTheme.surfaceBorder, height: 32),

              // Section 2: Change Password
              const Text(
                '2. Cambiar Contraseña de Acceso',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _newPasswordController,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: 'Nueva Contraseña',
                        prefixIcon: Icon(Icons.lock_outline, size: 18),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _confirmPasswordController,
                      obscureText: true,
                      onSubmitted: (_) => _changePassword(),
                      decoration: const InputDecoration(
                        labelText: 'Confirmar Contraseña',
                        prefixIcon: Icon(Icons.lock_reset, size: 18),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  OutlinedButton(
                    onPressed: _isLoading ? null : _changePassword,
                    child: const Text('Actualizar'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
