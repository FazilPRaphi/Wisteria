import 'package:flutter/material.dart';

import 'core/app/app_startup_controller.dart';
import 'core/database/database.dart';
import 'core/theme/wisteria_theme.dart';
import 'core/workspace/workspace_scope.dart';
import 'features/auth/cloud_auth_page.dart';
import 'features/auth/workspace_restore_page.dart';
import 'features/onboarding/doctor_onboarding_page.dart';
import 'features/onboarding/welcome_page.dart';
import 'features/security/pin_lock_page.dart';
import 'features/security/pin_setup_page.dart';
import 'features/workspace/workspace_shell.dart';

/// Root routing gate for Wisteria.
///
/// When given an [AppStartupController], routes exclusively according to the
/// centralized startup state machine so locked, unauthenticated, or
/// incomplete workspaces can NEVER mount [WorkspaceShell] via navigation or
/// deep links.
///
/// Keeps a backward-compatible direct [database] constructor for standalone
/// widget tests.
class WisteriaAppShell extends StatelessWidget {
  final WisteriaDatabase? database;
  final AppStartupController? startupController;

  const WisteriaAppShell({
    super.key,
    this.database,
    this.startupController,
  }) : assert(
         database != null || startupController != null,
         'Either database or startupController must be provided.',
       );

  @override
  Widget build(BuildContext context) {
    final controller = startupController;
    if (controller == null) {
      return WorkspaceShell(database: database!);
    }

    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final Widget screen = switch (controller.state) {
          AppStartupState.loading => const _StartupLoadingPage(),
          AppStartupState.welcome => WelcomePage(controller: controller),
          AppStartupState.offlineOnboarding => DoctorOnboardingPage(
            controller: controller,
            isCloudMode: false,
          ),
          AppStartupState.cloudAuth => CloudAuthPage(
            controller: controller,
            initialTab: controller.cloudAuthInitialTab,
          ),
          AppStartupState.cloudOnboarding => DoctorOnboardingPage(
            controller: controller,
            isCloudMode: true,
          ),
          AppStartupState.pinSetup => PinSetupPage(
            controller: controller,
            mode: PinSetupMode.onboarding,
          ),
          AppStartupState.restoreRequired => WorkspaceRestorePage(
            controller: controller,
          ),
          AppStartupState.pinLocked => PinLockPage(controller: controller),
          AppStartupState.ready => WorkspaceShell(
            key: ValueKey(controller.activeWorkspace?.workspaceId ?? 'ready'),
            database: controller.database!,
          ),
        };

        final content = Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (_) => controller.recordUserActivity(),
          onPointerHover: (_) => controller.recordUserActivity(),
          child: screen,
        );

        // Reuse the root WorkspaceScope hoisted above MaterialApp in
        // WisteriaApp; fall back to wrapping locally only when a widget test
        // mounts WisteriaAppShell directly inside a bare MaterialApp.
        if (WorkspaceScope.maybeOf(context) != null) {
          return content;
        }
        return WorkspaceScope.fromController(
          controller: controller,
          child: content,
        );
      },
    );
  }
}

class _StartupLoadingPage extends StatelessWidget {
  const _StartupLoadingPage();

  @override
  Widget build(BuildContext context) {
    final colors = WisteriaColors.of(context);
    return Scaffold(
      backgroundColor: colors.background,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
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
            const SizedBox(height: 20),
            SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: colors.primary,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'Preparing workspace...',
              style: TextStyle(fontSize: 13, color: colors.textMuted),
            ),
          ],
        ),
      ),
    );
  }
}
