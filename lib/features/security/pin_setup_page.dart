import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app/app_startup_controller.dart';
import '../../core/security/pin_security_service.dart';
import '../../core/theme/wisteria_theme.dart';
import '../shared/wisteria_back_button.dart';

enum PinSetupMode { onboarding, enable, change, disable }

/// Device-specific, workspace-bound PIN configuration page used during:
/// - Post-onboarding optional offer (`PinSetupMode.onboarding`)
/// - Settings → Security (`enable`, `change`, `disable`)
class PinSetupPage extends StatefulWidget {
  final AppStartupController controller;
  final PinSetupMode mode;

  const PinSetupPage({
    super.key,
    required this.controller,
    this.mode = PinSetupMode.onboarding,
  });

  @override
  State<PinSetupPage> createState() => _PinSetupPageState();
}

class _PinSetupPageState extends State<PinSetupPage> {
  final _formKey = GlobalKey<FormState>();
  final _currentPinController = TextEditingController();
  final _newPinController = TextEditingController();
  final _confirmPinController = TextEditingController();

  bool _isSaving = false;
  String? _errorMessage;

  @override
  void dispose() {
    _currentPinController.dispose();
    _newPinController.dispose();
    _confirmPinController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });

    final ws = widget.controller.activeWorkspace;
    if (ws == null) {
      setState(() {
        _isSaving = false;
        _errorMessage = 'No active workspace.';
      });
      return;
    }

    try {
      switch (widget.mode) {
        case PinSetupMode.onboarding:
          await widget.controller.completePinSetup(
            pin: _newPinController.text.trim(),
          );
          return;
        case PinSetupMode.enable:
          await widget.controller.pinService.enablePin(
            ws.workspaceId,
            _newPinController.text.trim(),
          );
          await widget.controller.refreshPinSettings();
          if (mounted) Navigator.of(context).pop(true);
          return;
        case PinSetupMode.change:
          final res = await widget.controller.pinService.changePin(
            workspaceId: ws.workspaceId,
            currentPin: _currentPinController.text.trim(),
            newPin: _newPinController.text.trim(),
          );
          if (!mounted) return;
          if (!res.isSuccess) {
            setState(() {
              _isSaving = false;
              _errorMessage = res.message;
            });
            return;
          }
          await widget.controller.refreshPinSettings();
          if (mounted) Navigator.of(context).pop(true);
          return;
        case PinSetupMode.disable:
          final res = await widget.controller.pinService.disablePin(
            workspaceId: ws.workspaceId,
            currentPin: _currentPinController.text.trim(),
          );
          if (!mounted) return;
          if (!res.isSuccess) {
            setState(() {
              _isSaving = false;
              _errorMessage = res.message;
            });
            return;
          }
          await widget.controller.refreshPinSettings();
          if (mounted) Navigator.of(context).pop(true);
          return;
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _errorMessage = e.toString();
      });
    }
  }

  Future<void> _skipOnboarding() async {
    setState(() => _isSaving = true);
    await widget.controller.completePinSetup(pin: null);
  }

  @override
  Widget build(BuildContext context) {
    final colors = WisteriaColors.of(context);
    final isOnboarding = widget.mode == PinSetupMode.onboarding;
    final needsCurrentPin =
        widget.mode == PinSetupMode.change ||
        widget.mode == PinSetupMode.disable;
    final needsNewPin = widget.mode != PinSetupMode.disable;

    final title = switch (widget.mode) {
      PinSetupMode.onboarding => 'Protect This Workstation With a PIN',
      PinSetupMode.enable => 'Enable Local PIN Protection',
      PinSetupMode.change => 'Change Local PIN',
      PinSetupMode.disable => 'Disable Local PIN Protection',
    };

    return Scaffold(
      backgroundColor: colors.background,
      body: SafeArea(
        child: Column(
          children: [
            if (!isOnboarding)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 16,
                ),
                child: Row(
                  children: [WisteriaBackButton(label: 'Settings')],
                ),
              ),
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 480),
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
                                fontSize: 20,
                                fontWeight: FontWeight.w700,
                                color: colors.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'This PIN is stored only on this device using PBKDF2-HMAC-SHA256 with a unique random salt. It is never synced to Wisteria Cloud.',
                              style: TextStyle(
                                fontSize: 13,
                                height: 1.45,
                                color: colors.textMuted,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: colors.surfaceLowest,
                                border: Border.all(color: colors.borderSubtle),
                              ),
                              child: Text(
                                'Security notice: Local PIN locks access to the Wisteria interface. It does not encrypt the SQLite database or stored medical files at rest.',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  height: 1.4,
                                  color: colors.textSecondary,
                                ),
                              ),
                            ),

                            if (_errorMessage != null) ...[
                              const SizedBox(height: 16),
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

                            const SizedBox(height: 20),

                            if (needsCurrentPin) ...[
                              _pinField(
                                key: const Key('pin_setup_current'),
                                controller: _currentPinController,
                                label: 'Current PIN',
                                validator: (v) =>
                                    PinSecurityService.isValidPinFormat(
                                      (v ?? '').trim(),
                                    )
                                    ? null
                                    : 'Enter your current 4 to 8 digit PIN.',
                              ),
                              const SizedBox(height: 14),
                            ],

                            if (needsNewPin) ...[
                              _pinField(
                                key: const Key('pin_setup_new'),
                                controller: _newPinController,
                                label: widget.mode == PinSetupMode.change
                                    ? 'New PIN (4–8 digits)'
                                    : 'PIN (4–8 digits)',
                                validator: (v) =>
                                    PinSecurityService.isValidPinFormat(
                                      (v ?? '').trim(),
                                    )
                                    ? null
                                    : 'Enter 4 to 8 digits.',
                              ),
                              const SizedBox(height: 14),
                              _pinField(
                                key: const Key('pin_setup_confirm'),
                                controller: _confirmPinController,
                                label: 'Confirm PIN',
                                validator: (v) {
                                  if ((v ?? '').trim() !=
                                      _newPinController.text.trim()) {
                                    return 'PINs do not match.';
                                  }
                                  return null;
                                },
                              ),
                            ],

                            const SizedBox(height: 24),
                            FilledButton(
                              key: const Key('pin_setup_submit_btn'),
                              onPressed: _isSaving ? null : _submit,
                              child: _isSaving
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : Text(switch (widget.mode) {
                                      PinSetupMode.onboarding =>
                                        'Enable PIN & Open Wisteria',
                                      PinSetupMode.enable => 'Enable PIN',
                                      PinSetupMode.change => 'Update PIN',
                                      PinSetupMode.disable =>
                                        'Verify & Disable PIN',
                                    }),
                            ),

                            if (isOnboarding) ...[
                              const SizedBox(height: 10),
                              TextButton(
                                key: const Key('pin_setup_skip_btn'),
                                onPressed: _isSaving ? null : _skipOnboarding,
                                child: const Text('Skip for now'),
                              ),
                            ],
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

  Widget _pinField({
    required Key key,
    required TextEditingController controller,
    required String label,
    required String? Function(String?) validator,
  }) {
    return TextFormField(
      key: key,
      controller: controller,
      obscureText: true,
      keyboardType: TextInputType.number,
      inputFormatters: [
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(8),
      ],
      decoration: InputDecoration(labelText: label),
      validator: validator,
    );
  }
}
