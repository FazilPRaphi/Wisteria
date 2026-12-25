import 'package:flutter/material.dart';

import '../../core/app/app_startup_controller.dart';
import '../../core/theme/wisteria_theme.dart';

/// First-launch welcome screen shown strictly when no configured local
/// workspace exists on this device.
class WelcomePage extends StatelessWidget {
  final AppStartupController controller;

  const WelcomePage({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final colors = WisteriaColors.of(context);
    final cloudAvailable = controller.isCloudConfigured;

    return Scaffold(
      backgroundColor: colors.background,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 40),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 920),
              child: Container(
                decoration: BoxDecoration(
                  color: colors.surfaceLow,
                  border: Border.all(color: colors.border),
                ),
                child: IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // ── Left Brand Panel ──
                      Expanded(
                        flex: 5,
                        child: Container(
                          padding: const EdgeInsets.all(40),
                          decoration: BoxDecoration(
                            gradient: colors.heroGradient,
                            border: Border(
                              right: BorderSide(color: colors.border),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Image.asset(
                                    'assets/logo/logo.png',
                                    height: 44,
                                    errorBuilder: (_, _, _) => Icon(
                                      Icons.local_hospital_rounded,
                                      size: 40,
                                      color: colors.primary,
                                    ),
                                  ),
                                  const SizedBox(height: 28),
                                  Text(
                                    'Wisteria',
                                    style: TextStyle(
                                      fontSize: 34,
                                      fontWeight: FontWeight.w700,
                                      color: colors.textPrimary,
                                      letterSpacing: -0.6,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    'Clinical AI Workstation',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w500,
                                      color: colors.primary,
                                    ),
                                  ),
                                  const SizedBox(height: 20),
                                  Text(
                                    'Offline-first diagnostic imaging, local medical AI inference, and patient records. Optionally connect a Wisteria Cloud account for manual backup and multi-device access.',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      height: 1.55,
                                      color: colors.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 40),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  _FeatureRow(
                                    colors: colors,
                                    icon: Icons.memory_rounded,
                                    label: '100% local ONNX & Ollama inference',
                                  ),
                                  const SizedBox(height: 10),
                                  _FeatureRow(
                                    colors: colors,
                                    icon: Icons.lock_outline_rounded,
                                    label: 'Device-specific local PIN lock',
                                  ),
                                  const SizedBox(height: 10),
                                  _FeatureRow(
                                    colors: colors,
                                    icon: Icons.sync_rounded,
                                    label: 'Manual-only cloud synchronization',
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),

                      // ── Right Action Panel ──
                      Expanded(
                        flex: 6,
                        child: Padding(
                          padding: const EdgeInsets.all(40),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    'Get Started',
                                    style: TextStyle(
                                      fontSize: 22,
                                      fontWeight: FontWeight.w700,
                                      color: colors.textPrimary,
                                      letterSpacing: -0.2,
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: 'Toggle Light / Dark theme',
                                    onPressed:
                                        WisteriaThemeController.toggleTheme,
                                    icon: Icon(
                                      Theme.of(context).brightness ==
                                              Brightness.dark
                                          ? Icons.light_mode_outlined
                                          : Icons.dark_mode_outlined,
                                      size: 20,
                                      color: colors.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'Choose how you want to initialize this workstation. You can link an offline workspace to Wisteria Cloud later.',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  height: 1.5,
                                  color: colors.textMuted,
                                ),
                              ),
                              const SizedBox(height: 28),

                              if (!cloudAvailable) ...[
                                Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: colors.surfaceLowest,
                                    border: Border.all(
                                      color: colors.warning.withValues(
                                        alpha: 0.45,
                                      ),
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        Icons.cloud_off_rounded,
                                        size: 18,
                                        color: colors.warning,
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          controller.cloudAuth
                                                  .unavailableReason ??
                                              'Cloud configuration is unavailable on this build. Start Offline works without internet.',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: colors.textSecondary,
                                            height: 1.4,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 20),
                              ],

                              // Primary: Start Offline (or Sign in if cloud configured)
                              _ActionCardButton(
                                key: const Key('welcome_sign_in_btn'),
                                colors: colors,
                                icon: Icons.login_rounded,
                                title: 'Sign in to Cloud',
                                subtitle: cloudAvailable
                                    ? 'Access or restore your existing Wisteria Cloud workspace.'
                                    : 'Requires Supabase configuration on this build.',
                                isPrimary: cloudAvailable,
                                onPressed: () => controller.openCloudAuth(
                                  tab: CloudAuthInitialTab.signIn,
                                ),
                              ),
                              const SizedBox(height: 12),

                              _ActionCardButton(
                                key: const Key('welcome_start_offline_btn'),
                                colors: colors,
                                icon: Icons.computer_rounded,
                                title: 'Start Offline',
                                subtitle:
                                    'Set up your doctor profile locally. No account or internet needed.',
                                isPrimary: !cloudAvailable,
                                onPressed: controller.startOfflineOnboarding,
                              ),
                              const SizedBox(height: 12),

                              _ActionCardButton(
                                key: const Key('welcome_create_account_btn'),
                                colors: colors,
                                icon: Icons.person_add_outlined,
                                title: 'Create a Cloud Account',
                                subtitle: cloudAvailable
                                    ? 'Register a new Wisteria Cloud doctor account.'
                                    : 'Requires Supabase configuration on this build.',
                                isPrimary: false,
                                onPressed: () => controller.openCloudAuth(
                                  tab: CloudAuthInitialTab.register,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FeatureRow extends StatelessWidget {
  final WisteriaColorPalette colors;
  final IconData icon;
  final String label;

  const _FeatureRow({
    required this.colors,
    required this.icon,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 16, color: colors.primary),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            label,
            style: TextStyle(fontSize: 12.5, color: colors.textSecondary),
          ),
        ),
      ],
    );
  }
}

class _ActionCardButton extends StatelessWidget {
  final WisteriaColorPalette colors;
  final IconData icon;
  final String title;
  final String subtitle;
  final bool isPrimary;
  final VoidCallback onPressed;

  const _ActionCardButton({
    super.key,
    required this.colors,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.isPrimary,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: isPrimary ? colors.primaryMuted : colors.surfaceLowest,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.zero,
        side: BorderSide(
          color: isPrimary ? colors.primary : colors.border,
          width: 1,
        ),
      ),
      child: InkWell(
        onTap: onPressed,
        hoverColor: isPrimary
            ? colors.primary.withValues(alpha: 0.25)
            : colors.primary.withValues(alpha: 0.08),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
          child: Row(
            children: [
              Icon(
                icon,
                size: 20,
                color: isPrimary ? colors.textOnPrimary : colors.primary,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: isPrimary
                            ? colors.textOnPrimary
                            : colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12,
                        color: isPrimary
                            ? colors.textOnPrimary.withValues(alpha: 0.85)
                            : colors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.arrow_forward_rounded,
                size: 18,
                color: isPrimary ? colors.textOnPrimary : colors.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
