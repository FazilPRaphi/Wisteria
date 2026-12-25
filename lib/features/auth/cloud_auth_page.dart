import 'package:flutter/material.dart';

import '../../core/app/app_startup_controller.dart';
import '../../core/cloud/supabase_auth_service.dart';
import '../../core/theme/wisteria_theme.dart';
import '../shared/wisteria_back_button.dart';

enum _AuthViewMode { signIn, register, forgotPassword }

/// Email/password authentication page for optional Wisteria Cloud accounts.
/// Handles missing cloud configuration, unconfirmed email accounts, failed
/// credentials, network errors, and password recovery cleanly.
class CloudAuthPage extends StatefulWidget {
  final AppStartupController controller;
  final CloudAuthInitialTab initialTab;

  /// When `true`, page was pushed on top of an existing workspace (e.g. from
  /// the Sync page) and calls [onAuthenticated] instead of replacing root.
  final bool isModalLinkMode;
  final Future<void> Function(CloudSessionUser user)? onAuthenticated;
  final VoidCallback? onCancel;

  const CloudAuthPage({
    super.key,
    required this.controller,
    this.initialTab = CloudAuthInitialTab.signIn,
    this.isModalLinkMode = false,
    this.onAuthenticated,
    this.onCancel,
  });

  @override
  State<CloudAuthPage> createState() => _CloudAuthPageState();
}

class _CloudAuthPageState extends State<CloudAuthPage> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();

  late _AuthViewMode _mode;
  bool _obscurePassword = true;
  bool _isBusy = false;
  String? _errorMessage;
  String? _infoMessage;

  @override
  void initState() {
    super.initState();
    _mode = widget.initialTab == CloudAuthInitialTab.register
        ? _AuthViewMode.register
        : _AuthViewMode.signIn;
    _emailController.text = widget.controller.onboardingDraft.email;
    _errorMessage = widget.controller.statusMessage;
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _isBusy = true;
      _errorMessage = null;
      _infoMessage = null;
    });

    final auth = widget.controller.cloudAuth;
    final email = _emailController.text.trim();
    final password = _passwordController.text;

    if (_mode == _AuthViewMode.forgotPassword) {
      final res = await auth.sendPasswordResetEmail(email);
      if (!mounted) return;
      setState(() {
        _isBusy = false;
        if (res.status == CloudAuthStatus.authenticated) {
          _infoMessage = res.message;
        } else {
          _errorMessage = res.message;
        }
      });
      return;
    }

    final CloudAuthResult res = _mode == _AuthViewMode.register
        ? await auth.signUp(
            email: email,
            password: password,
            fullName: widget.controller.onboardingDraft.doctorName,
          )
        : await auth.signInWithPassword(email: email, password: password);

    if (!mounted) return;

    if (res.status == CloudAuthStatus.emailConfirmationRequired) {
      setState(() {
        _isBusy = false;
        _mode = _AuthViewMode.signIn;
        _infoMessage = res.message;
      });
      return;
    }

    if (!res.isAuthenticated || res.user == null) {
      setState(() {
        _isBusy = false;
        _errorMessage = res.message;
      });
      return;
    }

    if (widget.onAuthenticated != null) {
      await widget.onAuthenticated!(res.user!);
      if (mounted) {
        setState(() => _isBusy = false);
      }
      return;
    }

    await widget.controller.handleCloudAuthenticated(res.user!);
    if (mounted) {
      setState(() {
        _isBusy = false;
        _errorMessage = widget.controller.statusMessage;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = WisteriaColors.of(context);
    final configured = widget.controller.isCloudConfigured;

    final title = switch (_mode) {
      _AuthViewMode.signIn => 'Sign in to Wisteria Cloud',
      _AuthViewMode.register => 'Create a Cloud Account',
      _AuthViewMode.forgotPassword => 'Reset Password',
    };

    return Scaffold(
      backgroundColor: colors.background,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              child: Row(
                children: [
                  WisteriaBackButton(
                    label: widget.isModalLinkMode ? 'Back' : 'Welcome',
                    onTap: _isBusy
                        ? null
                        : (widget.onCancel ??
                              () {
                                if (widget.isModalLinkMode) {
                                  Navigator.of(context).pop();
                                } else {
                                  widget.controller.backFromSubflow();
                                }
                              }),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 16,
                  ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 460),
                    child: Container(
                      padding: const EdgeInsets.all(32),
                      decoration: BoxDecoration(
                        color: colors.surfaceLow,
                        border: Border.all(color: colors.border),
                      ),
                      child: Form(
                        key: _formKey,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              title,
                              style: TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w700,
                                color: colors.textPrimary,
                                letterSpacing: -0.2,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              _mode == _AuthViewMode.forgotPassword
                                  ? 'Enter your email address to receive a password recovery link.'
                                  : 'Optional cloud authentication for backup and multi-device access. Local AI remains offline.',
                              style: TextStyle(
                                fontSize: 13,
                                color: colors.textMuted,
                                height: 1.45,
                              ),
                            ),

                            if (!configured) ...[
                              const SizedBox(height: 18),
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: colors.surfaceLowest,
                                  border: Border.all(
                                    color: colors.warning.withValues(
                                      alpha: 0.5,
                                    ),
                                  ),
                                ),
                                child: Text(
                                  widget.controller.cloudAuth
                                          .unavailableReason ??
                                      'Cloud configuration is missing on this build. Launch with --dart-define-from-file=config/supabase.local.json or continue offline.',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: colors.textSecondary,
                                    height: 1.4,
                                  ),
                                ),
                              ),
                            ],

                            if (_errorMessage != null) ...[
                              const SizedBox(height: 18),
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: colors.error.withValues(alpha: 0.1),
                                  border: Border.all(
                                    color: colors.error.withValues(alpha: 0.5),
                                  ),
                                ),
                                child: Text(
                                  _errorMessage!,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: colors.error,
                                  ),
                                ),
                              ),
                            ],

                            if (_infoMessage != null) ...[
                              const SizedBox(height: 18),
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: colors.success.withValues(alpha: 0.1),
                                  border: Border.all(
                                    color: colors.success.withValues(
                                      alpha: 0.5,
                                    ),
                                  ),
                                ),
                                child: Text(
                                  _infoMessage!,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: colors.success,
                                  ),
                                ),
                              ),
                            ],

                            const SizedBox(height: 24),
                            TextFormField(
                              key: const Key('cloud_auth_email_field'),
                              controller: _emailController,
                              autofocus: true,
                              keyboardType: TextInputType.emailAddress,
                              textInputAction:
                                  _mode == _AuthViewMode.forgotPassword
                                  ? TextInputAction.done
                                  : TextInputAction.next,
                              onFieldSubmitted: (_) {
                                if (_mode == _AuthViewMode.forgotPassword) {
                                  _submit();
                                }
                              },
                              decoration: const InputDecoration(
                                labelText: 'Email Address',
                                hintText: 'doctor@clinic.org',
                              ),
                              validator: (v) {
                                final val = (v ?? '').trim();
                                if (val.isEmpty ||
                                    !val.contains('@') ||
                                    !val.contains('.')) {
                                  return 'Enter a valid email address.';
                                }
                                return null;
                              },
                            ),

                            if (_mode != _AuthViewMode.forgotPassword) ...[
                              const SizedBox(height: 14),
                              TextFormField(
                                key: const Key('cloud_auth_password_field'),
                                controller: _passwordController,
                                obscureText: _obscurePassword,
                                textInputAction: _mode == _AuthViewMode.register
                                    ? TextInputAction.next
                                    : TextInputAction.done,
                                onFieldSubmitted: (_) {
                                  if (_mode == _AuthViewMode.signIn) _submit();
                                },
                                decoration: InputDecoration(
                                  labelText: 'Password',
                                  suffixIcon: IconButton(
                                    tooltip: _obscurePassword
                                        ? 'Show password'
                                        : 'Hide password',
                                    icon: Icon(
                                      _obscurePassword
                                          ? Icons.visibility_outlined
                                          : Icons.visibility_off_outlined,
                                      size: 18,
                                    ),
                                    onPressed: () => setState(
                                      () => _obscurePassword =
                                          !_obscurePassword,
                                    ),
                                  ),
                                ),
                                validator: (v) {
                                  final val = v ?? '';
                                  if (val.isEmpty) return 'Enter your password.';
                                  if (_mode == _AuthViewMode.register &&
                                      val.length < 8) {
                                    return 'Password must be at least 8 characters.';
                                  }
                                  return null;
                                },
                              ),
                            ],

                            if (_mode == _AuthViewMode.register) ...[
                              const SizedBox(height: 14),
                              TextFormField(
                                key: const Key(
                                  'cloud_auth_confirm_password_field',
                                ),
                                controller: _confirmPasswordController,
                                obscureText: _obscurePassword,
                                textInputAction: TextInputAction.done,
                                onFieldSubmitted: (_) => _submit(),
                                decoration: const InputDecoration(
                                  labelText: 'Confirm Password',
                                ),
                                validator: (v) {
                                  if (v != _passwordController.text) {
                                    return 'Passwords do not match.';
                                  }
                                  return null;
                                },
                              ),
                            ],

                            if (_mode == _AuthViewMode.signIn) ...[
                              const SizedBox(height: 6),
                              Align(
                                alignment: Alignment.centerRight,
                                child: TextButton(
                                  onPressed: _isBusy
                                      ? null
                                      : () => setState(() {
                                          _mode = _AuthViewMode.forgotPassword;
                                          _errorMessage = null;
                                          _infoMessage = null;
                                        }),
                                  child: const Text('Forgot password?'),
                                ),
                              ),
                            ] else
                              const SizedBox(height: 20),

                            FilledButton(
                              key: const Key('cloud_auth_submit_btn'),
                              onPressed: (_isBusy || !configured)
                                  ? null
                                  : _submit,
                              child: _isBusy
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : Text(switch (_mode) {
                                      _AuthViewMode.signIn => 'Sign In',
                                      _AuthViewMode.register => 'Create Account',
                                      _AuthViewMode.forgotPassword =>
                                        'Send Reset Link',
                                    }),
                            ),

                            const SizedBox(height: 16),
                            Divider(color: colors.border),
                            const SizedBox(height: 8),

                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                if (_mode == _AuthViewMode.signIn)
                                  TextButton(
                                    onPressed: _isBusy
                                        ? null
                                        : () => setState(() {
                                            _mode = _AuthViewMode.register;
                                            _errorMessage = null;
                                            _infoMessage = null;
                                          }),
                                    child: const Text('Need an account? Register'),
                                  )
                                else
                                  TextButton(
                                    onPressed: _isBusy
                                        ? null
                                        : () => setState(() {
                                            _mode = _AuthViewMode.signIn;
                                            _errorMessage = null;
                                            _infoMessage = null;
                                          }),
                                    child: const Text(
                                      'Already have an account? Sign in',
                                    ),
                                  ),
                              ],
                            ),

                            if (!widget.isModalLinkMode)
                              TextButton(
                                onPressed: _isBusy
                                    ? null
                                    : widget.controller.startOfflineOnboarding,
                                child: const Text('Start Offline Instead'),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
