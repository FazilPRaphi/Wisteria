import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app/app_startup_controller.dart';
import '../../core/security/pin_security_service.dart';
import '../../core/theme/wisteria_theme.dart';

/// Root-level PIN lock screen. Rendered in place of [WorkspaceShell] whenever
/// the active workspace has local PIN protection enabled and is locked, so
/// navigation/deep-links cannot bypass it.
class PinLockPage extends StatefulWidget {
  final AppStartupController controller;

  const PinLockPage({super.key, required this.controller});

  @override
  State<PinLockPage> createState() => _PinLockPageState();
}

class _PinLockPageState extends State<PinLockPage> {
  final _pinController = TextEditingController();
  final _pinFocusNode = FocusNode();

  bool _isVerifying = false;
  bool _showRecovery = false;
  String? _errorMessage;
  DateTime? _lockedUntil;
  Timer? _countdownTimer;

  // Recovery form controllers (cloud-linked workspaces only)
  final _recoveryEmailController = TextEditingController();
  final _recoveryPasswordController = TextEditingController();
  final _newPinController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _recoveryEmailController.text =
        widget.controller.activeWorkspace?.cloudEmail ?? '';
    _loadInitialLockout();
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _pinController.dispose();
    _pinFocusNode.dispose();
    _recoveryEmailController.dispose();
    _recoveryPasswordController.dispose();
    _newPinController.dispose();
    super.dispose();
  }

  Future<void> _loadInitialLockout() async {
    final ws = widget.controller.activeWorkspace;
    if (ws == null) return;
    final state = await widget.controller.pinService.getLockoutState(
      ws.workspaceId,
    );
    if (!mounted) return;
    if (state.isLockedAt(DateTime.now().toUtc())) {
      setState(() {
        _lockedUntil = state.lockedUntil;
      });
      _startCountdown();
    }
  }

  void _startCountdown() {
    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_lockedUntil == null ||
          !_lockedUntil!.isAfter(DateTime.now().toUtc())) {
        _countdownTimer?.cancel();
        setState(() {
          _lockedUntil = null;
          _errorMessage = null;
        });
      } else {
        setState(() {});
      }
    });
  }

  bool get _isLockedOut =>
      _lockedUntil != null && _lockedUntil!.isAfter(DateTime.now().toUtc());

  int get _remainingSeconds {
    if (_lockedUntil == null) return 0;
    final diff = _lockedUntil!.difference(DateTime.now().toUtc()).inSeconds;
    return diff > 0 ? diff : 0;
  }

  Future<void> _unlock() async {
    final pin = _pinController.text.trim();
    if (!PinSecurityService.isValidPinFormat(pin)) {
      setState(() => _errorMessage = 'Enter your 4 to 8 digit PIN.');
      return;
    }

    setState(() {
      _isVerifying = true;
      _errorMessage = null;
    });

    final result = await widget.controller.unlockWithPin(pin);
    if (!mounted) return;

    if (!result.isSuccess) {
      _pinController.clear();
      setState(() {
        _isVerifying = false;
        _errorMessage = result.message;
        _lockedUntil = result.lockedUntil;
      });
      if (_isLockedOut) _startCountdown();
      _pinFocusNode.requestFocus();
    }
  }

  Future<void> _recoverViaCloud() async {
    final email = _recoveryEmailController.text.trim();
    final password = _recoveryPasswordController.text;
    final newPin = _newPinController.text.trim();

    if (email.isEmpty || password.isEmpty) {
      setState(() {
        _errorMessage = 'Enter the owning cloud account email and password.';
      });
      return;
    }
    if (newPin.isNotEmpty && !PinSecurityService.isValidPinFormat(newPin)) {
      setState(() {
        _errorMessage = 'New PIN must be 4 to 8 digits (or leave blank to disable).';
      });
      return;
    }

    setState(() {
      _isVerifying = true;
      _errorMessage = null;
    });

    final res = await widget.controller.recoverForgottenPinViaCloud(
      email: email,
      password: password,
      newPin: newPin.isEmpty ? null : newPin,
    );
    if (!mounted) return;
    if (!res.isAuthenticated) {
      setState(() {
        _isVerifying = false;
        _errorMessage = res.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = WisteriaColors.of(context);
    final ws = widget.controller.activeWorkspace;
    final isCloudLinked = ws?.isCloudLinked ?? false;

    return Scaffold(
      backgroundColor: colors.background,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Container(
                padding: const EdgeInsets.all(32),
                decoration: BoxDecoration(
                  color: colors.surfaceLow,
                  border: Border.all(color: colors.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: colors.primaryContainer,
                            border: Border.all(color: colors.primary),
                          ),
                          child: Icon(
                            Icons.lock_outline_rounded,
                            size: 20,
                            color: colors.primary,
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _showRecovery
                                    ? 'Recover Workspace PIN'
                                    : 'Workspace Locked',
                                style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w700,
                                  color: colors.textPrimary,
                                ),
                              ),
                              Text(
                                ws?.name ?? 'Local Workspace',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: colors.textMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),

                    const SizedBox(height: 20),

                    if (_errorMessage != null) ...[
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
                          style: TextStyle(fontSize: 12.5, color: colors.error),
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],

                    if (_isLockedOut && !_showRecovery) ...[
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: colors.surfaceLowest,
                          border: Border.all(
                            color: colors.warning.withValues(alpha: 0.55),
                          ),
                        ),
                        child: Text(
                          'Temporary lockout active. Retry in ${_remainingSeconds}s.',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: colors.warning,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],

                    if (!_showRecovery) ...[
                      TextField(
                        key: const Key('pin_lock_input'),
                        controller: _pinController,
                        focusNode: _pinFocusNode,
                        autofocus: true,
                        enabled: !_isVerifying && !_isLockedOut,
                        obscureText: true,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(8),
                        ],
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 22,
                          letterSpacing: 8,
                          fontWeight: FontWeight.w600,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Enter Local PIN',
                          hintText: '••••',
                        ),
                        onSubmitted: (_) => _unlock(),
                      ),
                      const SizedBox(height: 20),
                      FilledButton(
                        key: const Key('pin_lock_unlock_btn'),
                        onPressed: (_isVerifying || _isLockedOut)
                            ? null
                            : _unlock,
                        child: _isVerifying
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Text('Unlock Workspace'),
                      ),
                      const SizedBox(height: 14),
                      Align(
                        alignment: Alignment.center,
                        child: TextButton(
                          key: const Key('pin_lock_forgot_btn'),
                          onPressed: () => setState(() {
                            _showRecovery = true;
                            _errorMessage = null;
                          }),
                          child: const Text('Forgot PIN?'),
                        ),
                      ),
                    ] else if (isCloudLinked) ...[
                      Text(
                        'Re-authenticate with the owning Wisteria Cloud account (${ws?.cloudEmail ?? ''}) to reset or remove this device\'s local PIN. Requires internet access.',
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.45,
                          color: colors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        controller: _recoveryEmailController,
                        keyboardType: TextInputType.emailAddress,
                        decoration: const InputDecoration(
                          labelText: 'Owning Cloud Email',
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _recoveryPasswordController,
                        obscureText: true,
                        decoration: const InputDecoration(
                          labelText: 'Cloud Password',
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _newPinController,
                        obscureText: true,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(8),
                        ],
                        decoration: const InputDecoration(
                          labelText: 'New PIN (optional — blank disables PIN)',
                        ),
                      ),
                      const SizedBox(height: 18),
                      FilledButton(
                        onPressed: _isVerifying ? null : _recoverViaCloud,
                        child: _isVerifying
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Text('Verify Account & Reset PIN'),
                      ),
                      const SizedBox(height: 10),
                      TextButton(
                        onPressed: () => setState(() {
                          _showRecovery = false;
                          _errorMessage = null;
                        }),
                        child: const Text('Back to PIN Entry'),
                      ),
                    ] else ...[
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: colors.surfaceLowest,
                          border: Border.all(color: colors.border),
                        ),
                        child: Text(
                          'This is an offline-only workspace with no linked Wisteria Cloud account. For security, Wisteria does not include a default PIN or hidden bypass.\n\nIf you cannot recall your PIN, contact your workstation administrator to inspect the local database backup before resetting device credentials.',
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.5,
                            color: colors.textSecondary,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          shape: const RoundedRectangleBorder(
                            borderRadius: BorderRadius.zero,
                          ),
                          side: BorderSide(color: colors.border),
                        ),
                        onPressed: () => setState(() {
                          _showRecovery = false;
                          _errorMessage = null;
                        }),
                        child: const Text('Back to PIN Entry'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
