import 'package:flutter/material.dart';

import '../../core/app/app_startup_controller.dart';
import '../../core/theme/wisteria_theme.dart';
import '../shared/wisteria_back_button.dart';

/// Shared doctor profile onboarding form used for both:
/// - **Offline onboarding** (`isCloudMode == false`) — never contacts Supabase.
/// - **New cloud account onboarding** (`isCloudMode == true`) — idempotently
///   creates the cloud workspace & registers this device.
///
/// Reuses the exact DoctorProfile field model and preserves entered fields when
/// switching back to Cloud Auth.
class DoctorOnboardingPage extends StatefulWidget {
  final AppStartupController controller;
  final bool isCloudMode;

  const DoctorOnboardingPage({
    super.key,
    required this.controller,
    required this.isCloudMode,
  });

  @override
  State<DoctorOnboardingPage> createState() => _DoctorOnboardingPageState();
}

class _DoctorOnboardingPageState extends State<DoctorOnboardingPage> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _nameController;
  late final TextEditingController _specializationController;
  late final TextEditingController _clinicNameController;
  late final TextEditingController _clinicAddressController;
  late final TextEditingController _clinicPhoneController;
  late final TextEditingController _emailController;
  late final TextEditingController _signatureController;

  bool _isSaving = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    final draft = widget.controller.onboardingDraft;
    final defaultEmail = draft.email.isNotEmpty
        ? draft.email
        : (widget.isCloudMode
              ? (widget.controller.currentCloudUser?.email ?? '')
              : '');

    _nameController = TextEditingController(text: draft.doctorName);
    _specializationController = TextEditingController(
      text: draft.specialization,
    );
    _clinicNameController = TextEditingController(text: draft.clinicName);
    _clinicAddressController = TextEditingController(text: draft.clinicAddress);
    _clinicPhoneController = TextEditingController(
      text: draft.clinicPhoneNumber,
    );
    _emailController = TextEditingController(text: defaultEmail);
    _signatureController = TextEditingController(text: draft.signature);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _specializationController.dispose();
    _clinicNameController.dispose();
    _clinicAddressController.dispose();
    _clinicPhoneController.dispose();
    _emailController.dispose();
    _signatureController.dispose();
    super.dispose();
  }

  DoctorOnboardingDraft _buildDraft() {
    return widget.controller.onboardingDraft.copyWith(
      doctorName: _nameController.text,
      specialization: _specializationController.text,
      clinicName: _clinicNameController.text,
      clinicAddress: _clinicAddressController.text,
      clinicPhoneNumber: _clinicPhoneController.text,
      email: _emailController.text,
      signature: _signatureController.text,
    );
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });

    try {
      final draft = _buildDraft();
      if (widget.isCloudMode) {
        await widget.controller.completeCloudOnboarding(draft);
      } else {
        await widget.controller.completeOfflineOnboarding(draft);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _errorMessage = e.toString().replaceFirst('Bad state: ', '');
      });
    }
  }

  void _openCloudSignInPreservingDraft() {
    widget.controller.openCloudAuth(
      tab: CloudAuthInitialTab.signIn,
      preserveDraft: _buildDraft(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = WisteriaColors.of(context);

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
                    label: widget.isCloudMode ? 'Sign Out' : 'Back',
                    onTap: _isSaving
                        ? null
                        : () async {
                            widget.controller.saveDraftInMemory(_buildDraft());
                            if (widget.isCloudMode) {
                              await widget.controller.signOutCloud();
                            }
                            await widget.controller.backFromSubflow();
                          },
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: colors.surfaceLowest,
                      border: Border.all(color: colors.border),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          widget.isCloudMode
                              ? Icons.cloud_done_outlined
                              : Icons.computer_rounded,
                          size: 14,
                          color: colors.primary,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          widget.isCloudMode
                              ? 'Cloud Workspace Setup'
                              : 'Offline Workspace Setup',
                          style: TextStyle(
                            fontSize: 12,
                            color: colors.textSecondary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 32,
                  vertical: 12,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 740),
                    child: Form(
                      key: _formKey,
                      child: Container(
                        padding: const EdgeInsets.all(32),
                        decoration: BoxDecoration(
                          color: colors.surfaceLow,
                          border: Border.all(color: colors.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              widget.isCloudMode
                                  ? 'Set Up Your Cloud Doctor Profile'
                                  : 'Create Your Doctor Profile',
                              style: TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w700,
                                color: colors.textPrimary,
                                letterSpacing: -0.2,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              widget.isCloudMode
                                  ? 'This initializes an isolated local database linked to your Wisteria Cloud account (${widget.controller.currentCloudUser?.email ?? ''}).'
                                  : 'Your profile and patient records stay strictly on this device. No cloud account is created.',
                              style: TextStyle(
                                fontSize: 13.5,
                                color: colors.textMuted,
                                height: 1.45,
                              ),
                            ),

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
                                    fontSize: 13,
                                    color: colors.error,
                                  ),
                                ),
                              ),
                            ],

                            const SizedBox(height: 24),

                            _buildSectionLabel(colors, 'DOCTOR INFORMATION'),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Expanded(
                                  child: TextFormField(
                                    key: const Key('onboarding_doctor_name'),
                                    controller: _nameController,
                                    textInputAction: TextInputAction.next,
                                    decoration: const InputDecoration(
                                      labelText: 'Doctor Name *',
                                      hintText: 'Dr. Jane Doe',
                                    ),
                                    validator: (v) {
                                      if (v == null || v.trim().isEmpty) {
                                        return 'Doctor name is required.';
                                      }
                                      return null;
                                    },
                                  ),
                                ),
                                const SizedBox(width: 16),
                                Expanded(
                                  child: TextFormField(
                                    key: const Key('onboarding_specialization'),
                                    controller: _specializationController,
                                    textInputAction: TextInputAction.next,
                                    decoration: const InputDecoration(
                                      labelText: 'Specialization',
                                      hintText: 'e.g. Radiology, Cardiology',
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 14),
                            Row(
                              children: [
                                Expanded(
                                  child: TextFormField(
                                    key: const Key('onboarding_email'),
                                    controller: _emailController,
                                    textInputAction: TextInputAction.next,
                                    keyboardType: TextInputType.emailAddress,
                                    decoration: const InputDecoration(
                                      labelText: 'Contact Email',
                                      hintText: 'doctor@clinic.org',
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 16),
                                Expanded(
                                  child: TextFormField(
                                    key: const Key('onboarding_signature'),
                                    controller: _signatureController,
                                    textInputAction: TextInputAction.next,
                                    decoration: const InputDecoration(
                                      labelText: 'Report Signature Text',
                                      hintText: 'e.g. Dr. Jane Doe, MD',
                                    ),
                                  ),
                                ),
                              ],
                            ),

                            const SizedBox(height: 24),
                            _buildSectionLabel(
                              colors,
                              'CLINIC & PROFESSIONAL DETAILS',
                            ),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Expanded(
                                  child: TextFormField(
                                    key: const Key('onboarding_clinic_name'),
                                    controller: _clinicNameController,
                                    textInputAction: TextInputAction.next,
                                    decoration: const InputDecoration(
                                      labelText: 'Clinic / Hospital Name',
                                      hintText: 'City Medical Center',
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 16),
                                Expanded(
                                  child: TextFormField(
                                    key: const Key('onboarding_clinic_phone'),
                                    controller: _clinicPhoneController,
                                    textInputAction: TextInputAction.next,
                                    keyboardType: TextInputType.phone,
                                    decoration: const InputDecoration(
                                      labelText: 'Clinic Phone Number',
                                      hintText: '+1 555 010 2030',
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 14),
                            TextFormField(
                              key: const Key('onboarding_clinic_address'),
                              controller: _clinicAddressController,
                              maxLines: 2,
                              decoration: const InputDecoration(
                                labelText: 'Clinic Address',
                                hintText: 'Street, city, postal code',
                              ),
                            ),

                            const SizedBox(height: 28),
                            Wrap(
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 12,
                              runSpacing: 12,
                              children: [
                                if (!widget.isCloudMode)
                                  TextButton(
                                    key: const Key(
                                      'onboarding_already_have_cloud_btn',
                                    ),
                                    onPressed: _isSaving
                                        ? null
                                        : _openCloudSignInPreservingDraft,
                                    child: const Text(
                                      'Already have a cloud account? Sign in',
                                    ),
                                  )
                                else
                                  const SizedBox.shrink(),
                                FilledButton(
                                  key: const Key('onboarding_submit_btn'),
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
                                      : Text(
                                          widget.isCloudMode
                                              ? 'Create Cloud Workspace'
                                              : 'Save & Continue',
                                        ),
                                ),
                              ],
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

  Widget _buildSectionLabel(WisteriaColorPalette colors, String text) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w700,
        letterSpacing: 1.0,
        color: colors.primary,
      ),
    );
  }
}
