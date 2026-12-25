import 'dart:io';

import 'package:flutter/widgets.dart';

import '../app/app_startup_controller.dart';
import '../cloud/supabase_auth_service.dart';
import '../security/pin_security_service.dart';
import 'workspace_registry.dart';

/// Exposes the active workspace context (record, isolated storage root,
/// startup controller, PIN service, and optional cloud auth service) down the
/// widget tree without breaking standalone widget tests where it is absent.
///
/// Placed **above** `MaterialApp` in `WisteriaApp` so every pushed route,
/// dialog, and overlay shares the exact same live workspace context.
class WorkspaceScope extends InheritedWidget {
  final WorkspaceRecord? workspace;
  final Directory? storageRoot;
  final AppStartupController? controller;
  final PinSecurityService? pinService;
  final CloudAuthService? cloudAuth;
  final bool isPinEnabled;
  final int autoLockMinutes;
  final bool isCloudConfigured;
  final String? cloudUserId;
  final bool isCloudSessionExpired;

  const WorkspaceScope({
    super.key,
    required this.workspace,
    required this.storageRoot,
    required this.controller,
    required this.pinService,
    required this.cloudAuth,
    this.isPinEnabled = false,
    this.autoLockMinutes = 0,
    this.isCloudConfigured = false,
    this.cloudUserId,
    this.isCloudSessionExpired = true,
    required super.child,
  });

  factory WorkspaceScope.fromController({
    Key? key,
    required AppStartupController controller,
    required Widget child,
  }) {
    final user = controller.currentCloudUser;
    return WorkspaceScope(
      key: key,
      workspace: controller.activeWorkspace,
      storageRoot: controller.storageRoot,
      controller: controller,
      pinService: controller.pinService,
      cloudAuth: controller.cloudAuth,
      isPinEnabled: controller.isPinEnabled,
      autoLockMinutes: controller.autoLockMinutes,
      isCloudConfigured: controller.isCloudConfigured,
      cloudUserId: user?.id,
      isCloudSessionExpired: user?.isSessionExpired ?? true,
      child: child,
    );
  }

  static WorkspaceScope? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<WorkspaceScope>();
  }

  @override
  bool updateShouldNotify(WorkspaceScope oldWidget) {
    return workspace?.workspaceId != oldWidget.workspace?.workspaceId ||
        workspace?.updatedAt != oldWidget.workspace?.updatedAt ||
        storageRoot?.path != oldWidget.storageRoot?.path ||
        controller != oldWidget.controller ||
        isPinEnabled != oldWidget.isPinEnabled ||
        autoLockMinutes != oldWidget.autoLockMinutes ||
        isCloudConfigured != oldWidget.isCloudConfigured ||
        cloudUserId != oldWidget.cloudUserId ||
        isCloudSessionExpired != oldWidget.isCloudSessionExpired;
  }
}
