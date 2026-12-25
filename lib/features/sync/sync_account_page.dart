import 'package:flutter/material.dart';

import '../../core/app/app_startup_controller.dart';
import '../../core/cloud/supabase_auth_service.dart';
import '../../core/sync/sync_controller.dart';
import '../../core/sync/sync_engine.dart';
import '../../core/theme/wisteria_theme.dart';
import '../../core/workspace/workspace_scope.dart';
import '../auth/cloud_auth_page.dart';
import '../shared/wisteria_back_button.dart';
import '../shared/wisteria_page_route.dart';
import 'conflict_review_page.dart';
import 'failed_operations_page.dart';
import 'integrity_issues_page.dart';

/// Manual Two-Way Synchronization & Cloud Account dashboard (Panel 1 → Sync).
///
/// Phase 5: full explicit user-triggered structured clinical record sync,
/// offline workspace linking, conflict review, cancellation, retry failed,
/// real progress, and honest distinction between structured metadata and
/// Phase 6 binary medical file transfers.
class SyncAccountPage extends StatefulWidget {
  /// Optional injectable controller for tests; in normal execution this page
  /// creates a [SyncController] from the active [WorkspaceScope].
  final SyncController? syncController;

  const SyncAccountPage({super.key, this.syncController});

  @override
  State<SyncAccountPage> createState() => _SyncAccountPageState();
}

class _SyncAccountPageState extends State<SyncAccountPage> {
  SyncController? _ownedController;
  SyncController? _syncController;
  String? _statusMessage;
  bool _isCheckingWorkspaces = false;
  bool _checkedInitialSession = false;
  bool _canLinkCurrentOfflineWorkspace = false;
  CloudSessionUser? _pendingLinkUser;
  CloudWorkspaceSummary? _mismatchedCloudWorkspace;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_syncController != null) return;

    if (widget.syncController != null) {
      _syncController = widget.syncController;
      _syncController!.addListener(_onSyncChanged);
      _syncController!.refreshStats();
      return;
    }

    final scope = WorkspaceScope.maybeOf(context);
    final controller = scope?.controller;
    final db = controller?.database;
    final ws = controller?.activeWorkspace;
    if (controller != null && db != null && ws != null) {
      _ownedController = SyncController.forWorkspace(
        database: db,
        cloudAuth: controller.cloudAuth,
        registry: controller.registry,
        storageRoot: scope?.storageRoot,
        getActiveWorkspace: () =>
            controller.activeWorkspace ?? controller.registry.activeWorkspace ?? ws,
        onWorkspaceLinked: controller.reloadActiveWorkspaceRecord,
      );
      _syncController = _ownedController;
      _syncController!.addListener(_onSyncChanged);
      _syncController!.refreshStats();

      // Re-run workspace linking eligibility when an authenticated cloud
      // session was restored at app startup (not only after a fresh login).
      final user = controller.currentCloudUser;
      if (!_checkedInitialSession &&
          user != null &&
          !user.isSessionExpired &&
          !ws.isCloudLinked &&
          controller.isCloudConfigured) {
        _checkedInitialSession = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _inspectAccountAfterAuth(
              controller,
              user,
              openMismatchDialog: false,
            );
          }
        });
      }
    }
  }

  void _onSyncChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _syncController?.removeListener(_onSyncChanged);
    _ownedController?.dispose();
    super.dispose();
  }

  Future<void> _openConnectCloud(AppStartupController controller) async {
    await Navigator.of(context).push(
      WisteriaPageRoute(
        page: CloudAuthPage(
          controller: controller,
          isModalLinkMode: true,
          onAuthenticated: (user) async {
            if (!mounted) return;
            Navigator.of(context).pop();
            await _inspectAccountAfterAuth(controller, user);
          },
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _inspectAccountAfterAuth(
    AppStartupController controller,
    CloudSessionUser user, {
    bool openMismatchDialog = true,
  }) async {
    final active = controller.activeWorkspace;
    if (active == null) return;

    setState(() {
      _isCheckingWorkspaces = true;
      _statusMessage = null;
      _canLinkCurrentOfflineWorkspace = false;
      _pendingLinkUser = null;
      _mismatchedCloudWorkspace = null;
    });

    try {
      final cloudWorkspaces = await controller.cloudAuth.listMyWorkspaces();
      if (!mounted) return;

      final ownsDifferent = cloudWorkspaces.any(
        (cw) => cw.workspaceId != active.workspaceId,
      );

      if (!active.isCloudLinked && cloudWorkspaces.isEmpty) {
        setState(() {
          _canLinkCurrentOfflineWorkspace = true;
          _pendingLinkUser = user;
          _statusMessage =
              'Signed in as ${user.email}. Your account has no cloud workspace yet. Click "Link Offline Workspace" below to prepare existing records — nothing will be uploaded until you press Sync Now.';
        });
      } else if (!active.isCloudLinked && ownsDifferent) {
        setState(() {
          _mismatchedCloudWorkspace = cloudWorkspaces.first;
          _statusMessage =
              'This cloud account already owns "${cloudWorkspaces.first.name}". Wisteria never auto-merges independent workspaces.';
        });
        if (openMismatchDialog) {
          await _showWorkspaceConflictChoices(
            controller,
            cloudWorkspaces.first,
          );
        }
      } else {
        setState(() {
          _statusMessage =
              'Signed in as ${user.email}. Press Sync Now when you are ready to synchronize structured clinical records.';
        });
      }
      await _syncController?.refreshStats();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusMessage =
            'Signed in as ${user.email}, but could not verify cloud workspace eligibility (${e.runtimeType}). Offline access remains intact.';
      });
    } finally {
      if (mounted) setState(() => _isCheckingWorkspaces = false);
    }
  }

  Future<void> _linkOfflineWorkspace(AppStartupController controller) async {
    final sync = _syncController;
    final user = _pendingLinkUser ?? controller.currentCloudUser;
    if (sync == null || user == null) return;

    setState(() {
      _isCheckingWorkspaces = true;
      _statusMessage = null;
    });

    try {
      final enqueued = await sync.linkOfflineWorkspaceToCloud(user: user);
      if (!mounted) return;
      setState(() {
        _canLinkCurrentOfflineWorkspace = false;
        _pendingLinkUser = null;
        _statusMessage =
            'Workspace linked to ${user.email}. Prepared $enqueued existing record(s) for initial upload. No data has been transferred yet — click Sync Now when ready.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusMessage = 'Could not link offline workspace: $e. Offline access remains intact.';
      });
    } finally {
      if (mounted) setState(() => _isCheckingWorkspaces = false);
    }
  }

  Future<void> _showWorkspaceConflictChoices(
    AppStartupController controller,
    CloudWorkspaceSummary existingCloudWorkspace,
  ) async {
    final colors = WisteriaColors.of(context);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cloud Account Already Owns a Workspace'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Text(
            'This cloud account already owns "${existingCloudWorkspace.name}".\n\n'
            'Wisteria never merges or replaces independent clinical workspaces automatically. '
            'No records have been uploaded or overwritten.',
            style: TextStyle(
              fontSize: 13.5,
              height: 1.5,
              color: colors.textSecondary,
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              setState(() {
                _statusMessage =
                    'Kept your current local workspace untouched. No data was merged or uploaded.';
              });
            },
            child: const Text('Keep Current Local Workspace'),
          ),
          OutlinedButton(
            style: OutlinedButton.styleFrom(
              shape: const RoundedRectangleBorder(
                borderRadius: BorderRadius.zero,
              ),
              side: BorderSide(color: colors.border),
            ),
            onPressed: () async {
              Navigator.of(ctx).pop();
              await controller.signOutCloud();
              if (mounted) {
                setState(() {
                  _statusMessage =
                      'Signed out of cloud account. Local workspace data remains intact.';
                });
              }
            },
            child: const Text('Disconnect Account'),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.of(ctx).pop();
              final user = controller.currentCloudUser;
              if (user != null) {
                await controller.handleCloudAuthenticated(user);
                if (mounted && Navigator.of(context).canPop()) {
                  Navigator.of(context).popUntil((r) => r.isFirst);
                }
              }
            },
            child: const Text('Switch to Cloud Workspace'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = WisteriaColors.of(context);
    final scope = WorkspaceScope.maybeOf(context);
    final controller = scope?.controller;
    final workspace = controller?.activeWorkspace ?? scope?.workspace;
    final cloudUser = controller?.currentCloudUser;
    final isConnected = cloudUser != null && !cloudUser.isSessionExpired;
    final isExpired = cloudUser != null && cloudUser.isSessionExpired;
    final isConfigured = controller?.isCloudConfigured ?? false;
    final sync = _syncController;
    final snap = sync?.snapshot ?? const SyncStatusSnapshot();
    final isSyncing = sync?.isSyncing ?? false;
    final progress = sync?.progress;

    return Scaffold(
      backgroundColor: colors.background,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              child: Row(
                children: [
                  const WisteriaBackButton(),
                  const Spacer(),
                  Text(
                    'Cloud & Sync',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: colors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 32,
                  vertical: 8,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 820),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          'Cloud Account & Synchronization',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w700,
                            color: colors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Manual two-way synchronization for structured clinical records and selected private medical files.',
                          style: TextStyle(
                            fontSize: 13.5,
                            color: colors.textMuted,
                          ),
                        ),
                        const SizedBox(height: 22),

                        // ── Account & Workspace Card ──
                        Container(
                          padding: const EdgeInsets.all(24),
                          decoration: BoxDecoration(
                            color: colors.surfaceLow,
                            border: Border.all(color: colors.border),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    isConnected
                                        ? Icons.cloud_done_outlined
                                        : Icons.cloud_off_outlined,
                                    size: 22,
                                    color: isConnected
                                        ? colors.success
                                        : (isExpired
                                              ? colors.warning
                                              : colors.textMuted),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          isConnected
                                              ? 'Connected to Wisteria Cloud'
                                              : (isExpired
                                                    ? 'Cloud Session Expired'
                                                    : 'Offline Mode (Disconnected)'),
                                          style: TextStyle(
                                            fontSize: 15.5,
                                            fontWeight: FontWeight.w600,
                                            color: colors.textPrimary,
                                          ),
                                        ),
                                        Text(
                                          cloudUser != null
                                              ? cloudUser.email
                                              : 'No cloud account signed in.',
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            color: colors.textMuted,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      border: Border.all(
                                        color: isConnected
                                            ? colors.success
                                            : (isExpired
                                                  ? colors.warning
                                                  : colors.border),
                                      ),
                                    ),
                                    child: Text(
                                      isConnected
                                          ? 'Connected'
                                          : (isExpired
                                                ? 'Re-auth Required'
                                                : 'Disconnected'),
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: isConnected
                                            ? colors.success
                                            : (isExpired
                                                  ? colors.warning
                                                  : colors.textSecondary),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 16),
                              Divider(color: colors.border),
                              const SizedBox(height: 14),
                              _metaRow(
                                colors,
                                'Active Workspace',
                                workspace?.name ?? 'Local Workspace',
                              ),
                              const SizedBox(height: 6),
                              _metaRow(
                                colors,
                                'Workspace Type',
                                (workspace?.isCloudLinked ?? false)
                                    ? 'Cloud-linked (isolated local DB)'
                                    : (workspace?.isLegacy ?? false)
                                    ? 'Legacy Offline Workspace'
                                    : 'Offline Local Workspace',
                              ),
                              const SizedBox(height: 6),
                              _metaRow(
                                colors,
                                'Last Successful Sync',
                                snap.lastSyncAt == null
                                    ? 'Never'
                                    : snap.lastSyncAt!.toLocal().toString(),
                              ),
                              const SizedBox(height: 6),
                              _metaRow(
                                colors,
                                'Last Complete Backup',
                                sync?.lastFullBackupAt == null
                                    ? 'Incomplete / Not yet verified'
                                    : sync!.lastFullBackupAt!
                                          .toLocal()
                                          .toString(),
                              ),
                              const SizedBox(height: 6),
                              _metaRow(
                                colors,
                                'Sync Mode',
                                'Manual only (no auto-sync / no Realtime)',
                              ),

                              if (controller == null) ...[
                                const SizedBox(height: 16),
                                _banner(
                                  colors,
                                  colors.warning,
                                  'Workspace context is unavailable on this route. Return to the dashboard and reopen Cloud & Sync.',
                                ),
                              ] else if (!isConfigured) ...[
                                const SizedBox(height: 16),
                                _banner(
                                  colors,
                                  colors.warning,
                                  controller.cloudAuth.unavailableReason ??
                                      'Cloud configuration is not enabled in this build. Local offline access continues normally.',
                                ),
                              ],

                              if (_statusMessage != null) ...[
                                const SizedBox(height: 14),
                                _banner(colors, colors.primary, _statusMessage!),
                              ],

                              const SizedBox(height: 18),
                              Wrap(
                                spacing: 10,
                                runSpacing: 10,
                                children: [
                                  if (sync != null &&
                                      (workspace?.isCloudLinked ?? false) &&
                                      isConnected &&
                                      !isSyncing)
                                    FilledButton.icon(
                                      key: const Key('sync_now_btn'),
                                      onPressed: () async {
                                        final res = await sync.syncNow();
                                        if (mounted) {
                                          setState(
                                            () => _statusMessage = res.message,
                                          );
                                        }
                                      },
                                      icon: const Icon(
                                        Icons.sync_rounded,
                                        size: 16,
                                      ),
                                      label: const Text('Sync Now'),
                                    ),
                                  if (sync != null && isSyncing)
                                    OutlinedButton.icon(
                                      key: const Key('sync_cancel_btn'),
                                      style: OutlinedButton.styleFrom(
                                        shape: const RoundedRectangleBorder(
                                          borderRadius: BorderRadius.zero,
                                        ),
                                        side: BorderSide(color: colors.warning),
                                        foregroundColor: colors.warning,
                                      ),
                                      onPressed: sync.cancelSync,
                                      icon: const Icon(
                                        Icons.stop_circle_outlined,
                                        size: 16,
                                      ),
                                      label: const Text('Cancel Sync'),
                                    ),
                                  if (sync != null &&
                                      snap.retryableFailedCount > 0 &&
                                      (workspace?.isCloudLinked ?? false) &&
                                      isConnected &&
                                      !isSyncing)
                                    OutlinedButton.icon(
                                      key: const Key('sync_retry_failed_btn'),
                                      style: OutlinedButton.styleFrom(
                                        shape: const RoundedRectangleBorder(
                                          borderRadius: BorderRadius.zero,
                                        ),
                                        side: BorderSide(color: colors.border),
                                      ),
                                      onPressed: () async {
                                        final res = await sync.syncNow(
                                          includeFailed: true,
                                        );
                                        if (mounted) {
                                          setState(
                                            () => _statusMessage = res.message,
                                          );
                                        }
                                      },
                                      icon: const Icon(
                                        Icons.replay_rounded,
                                        size: 16,
                                      ),
                                      label: Text(
                                        'Retry Eligible (${snap.retryableFailedCount})',
                                      ),
                                    ),
                                  if (sync != null &&
                                      workspace != null &&
                                      (snap.failedCount > 0 ||
                                          snap.blockedOutboxCount > 0))
                                    OutlinedButton.icon(
                                      key: const Key(
                                        'sync_review_failed_btn',
                                      ),
                                      style: OutlinedButton.styleFrom(
                                        shape: const RoundedRectangleBorder(
                                          borderRadius: BorderRadius.zero,
                                        ),
                                        side: BorderSide(
                                          color: colors.warning,
                                        ),
                                        foregroundColor: colors.warning,
                                      ),
                                      onPressed: () async {
                                        await Navigator.of(context).push(
                                          WisteriaPageRoute(
                                            page: FailedOperationsPage(
                                              syncController: sync,
                                              workspaceId:
                                                  workspace.workspaceId,
                                            ),
                                          ),
                                        );
                                        await sync.refreshStats();
                                      },
                                      icon: const Icon(
                                        Icons.list_alt_rounded,
                                        size: 16,
                                      ),
                                      label: Text(
                                        'Review Failed / Blocked (${snap.failedCount + snap.blockedOutboxCount})',
                                      ),
                                    ),
                                  if (controller != null &&
                                      _canLinkCurrentOfflineWorkspace &&
                                      isConnected)
                                    FilledButton.icon(
                                      key: const Key('sync_link_workspace_btn'),
                                      onPressed: _isCheckingWorkspaces
                                          ? null
                                          : () => _linkOfflineWorkspace(
                                              controller,
                                            ),
                                      icon: const Icon(
                                        Icons.link_rounded,
                                        size: 16,
                                      ),
                                      label: const Text(
                                        'Link Offline Workspace',
                                      ),
                                    ),
                                  if (controller != null &&
                                      _mismatchedCloudWorkspace != null &&
                                      isConnected)
                                    FilledButton.icon(
                                      key: const Key(
                                        'sync_resolve_mismatch_btn',
                                      ),
                                      onPressed: () =>
                                          _showWorkspaceConflictChoices(
                                            controller,
                                            _mismatchedCloudWorkspace!,
                                          ),
                                      icon: const Icon(
                                        Icons.compare_arrows_rounded,
                                        size: 16,
                                      ),
                                      label: const Text(
                                        'Workspace Mismatch Options',
                                      ),
                                    ),
                                  if (controller != null &&
                                      isConnected &&
                                      !(workspace?.isCloudLinked ?? false) &&
                                      !_canLinkCurrentOfflineWorkspace &&
                                      _mismatchedCloudWorkspace == null)
                                    OutlinedButton.icon(
                                      key: const Key(
                                        'sync_check_eligibility_btn',
                                      ),
                                      style: OutlinedButton.styleFrom(
                                        shape: const RoundedRectangleBorder(
                                          borderRadius: BorderRadius.zero,
                                        ),
                                        side: BorderSide(color: colors.border),
                                      ),
                                      onPressed: _isCheckingWorkspaces
                                          ? null
                                          : () => _inspectAccountAfterAuth(
                                              controller,
                                              cloudUser,
                                              openMismatchDialog: false,
                                            ),
                                      icon: const Icon(
                                        Icons.refresh_rounded,
                                        size: 16,
                                      ),
                                      label: Text(
                                        _isCheckingWorkspaces
                                            ? 'Checking Cloud...'
                                            : 'Check Workspace Linking',
                                      ),
                                    ),
                                  if (sync != null &&
                                      snap.unresolvedIntegrityCount > 0)
                                    OutlinedButton.icon(
                                      key: const Key(
                                        'sync_review_integrity_btn',
                                      ),
                                      style: OutlinedButton.styleFrom(
                                        shape: const RoundedRectangleBorder(
                                          borderRadius: BorderRadius.zero,
                                        ),
                                        side: BorderSide(color: colors.error),
                                        foregroundColor: colors.error,
                                      ),
                                      onPressed: () async {
                                        await Navigator.of(context).push(
                                          WisteriaPageRoute(
                                            page: IntegrityIssuesPage(
                                              database: sync.engine.db,
                                            ),
                                          ),
                                        );
                                        await sync.refreshStats();
                                      },
                                      icon: const Icon(
                                        Icons.health_and_safety_outlined,
                                        size: 16,
                                      ),
                                      label: Text(
                                        'Review Integrity Issues (${snap.unresolvedIntegrityCount})',
                                      ),
                                    ),
                                  if (controller != null && cloudUser == null)
                                    FilledButton.icon(
                                      key: const Key('sync_connect_cloud_btn'),
                                      onPressed: _isCheckingWorkspaces
                                          ? null
                                          : () => _openConnectCloud(controller),
                                      icon: const Icon(
                                        Icons.login_rounded,
                                        size: 16,
                                      ),
                                      label: const Text('Connect Cloud Account'),
                                    ),
                                  if (controller != null && isExpired)
                                    FilledButton.icon(
                                      onPressed: () =>
                                          _openConnectCloud(controller),
                                      icon: const Icon(
                                        Icons.refresh_rounded,
                                        size: 16,
                                      ),
                                      label: const Text('Re-authenticate'),
                                    ),
                                  if (sync != null &&
                                      workspace != null &&
                                      snap.openConflictCount > 0)
                                    OutlinedButton.icon(
                                      key: const Key('sync_review_conflicts_btn'),
                                      style: OutlinedButton.styleFrom(
                                        shape: const RoundedRectangleBorder(
                                          borderRadius: BorderRadius.zero,
                                        ),
                                        side: BorderSide(color: colors.error),
                                        foregroundColor: colors.error,
                                      ),
                                      onPressed: () async {
                                        await Navigator.of(context).push(
                                          WisteriaPageRoute(
                                            page: ConflictReviewPage(
                                              engine: sync.engine,
                                              workspaceId:
                                                  workspace.workspaceId,
                                            ),
                                          ),
                                        );
                                        await sync.refreshStats();
                                      },
                                      icon: const Icon(
                                        Icons.warning_amber_rounded,
                                        size: 16,
                                      ),
                                      label: Text(
                                        'Review Conflicts (${snap.openConflictCount})',
                                      ),
                                    ),
                                  if (controller != null && cloudUser != null)
                                    OutlinedButton.icon(
                                      key: const Key('sync_sign_out_btn'),
                                      style: OutlinedButton.styleFrom(
                                        shape: const RoundedRectangleBorder(
                                          borderRadius: BorderRadius.zero,
                                        ),
                                        side: BorderSide(color: colors.border),
                                      ),
                                      onPressed: isSyncing
                                          ? null
                                          : () async {
                                              await controller.signOutCloud();
                                              if (!mounted) return;
                                              setState(() {
                                                _canLinkCurrentOfflineWorkspace =
                                                    false;
                                                _mismatchedCloudWorkspace =
                                                    null;
                                                _pendingLinkUser = null;
                                                _statusMessage =
                                                    'Signed out of Wisteria Cloud. All local patient records, examinations, and files remain intact on this device.';
                                              });
                                            },
                                      icon: const Icon(
                                        Icons.logout_rounded,
                                        size: 16,
                                      ),
                                      label: const Text('Sign Out'),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),

                        // ── Live Progress (only when actively syncing) ──
                        if (isSyncing && progress != null) ...[
                          const SizedBox(height: 16),
                          Container(
                            padding: const EdgeInsets.all(18),
                            decoration: BoxDecoration(
                              color: colors.surfaceLow,
                              border: Border.all(color: colors.primary),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  progress.message,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: colors.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                LinearProgressIndicator(
                                  value: progress.totalItems > 0
                                      ? (progress.processedItems /
                                                progress.totalItems)
                                            .clamp(0.0, 1.0)
                                      : null,
                                  color: colors.primary,
                                  backgroundColor: colors.surfaceContainer,
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  'Uploaded: ${progress.uploadedCount}  •  Downloaded: ${progress.downloadedCount}  •  Conflicts: ${progress.conflictCount}  •  Failed: ${progress.failedCount}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: colors.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],

                        const SizedBox(height: 18),

                        // ── Metrics Grid ──
                        Wrap(
                          spacing: 12,
                          runSpacing: 12,
                          children: [
                            _statTile(
                              colors,
                              'Pending Local',
                              '${snap.pendingCount}',
                              snap.pendingCount > 0
                                  ? colors.primary
                                  : colors.textSecondary,
                            ),
                            InkWell(
                              onTap: (sync == null || workspace == null)
                                  ? null
                                  : () async {
                                      await Navigator.of(context).push(
                                        WisteriaPageRoute(
                                          page: FailedOperationsPage(
                                            syncController: sync,
                                            workspaceId: workspace.workspaceId,
                                          ),
                                        ),
                                      );
                                      await sync.refreshStats();
                                    },
                              child: _statTile(
                                colors,
                                'Failed Ops',
                                '${snap.failedCount}',
                                snap.failedCount > 0
                                    ? colors.error
                                    : colors.textSecondary,
                              ),
                            ),
                            InkWell(
                              onTap: (sync == null || workspace == null)
                                  ? null
                                  : () async {
                                      await Navigator.of(context).push(
                                        WisteriaPageRoute(
                                          page: FailedOperationsPage(
                                            syncController: sync,
                                            workspaceId: workspace.workspaceId,
                                          ),
                                        ),
                                      );
                                      await sync.refreshStats();
                                    },
                              child: _statTile(
                                colors,
                                'Blocked Ops',
                                '${snap.blockedOutboxCount}',
                                snap.blockedOutboxCount > 0
                                    ? colors.warning
                                    : colors.textSecondary,
                              ),
                            ),
                            _statTile(
                              colors,
                              'Conflicts',
                              '${snap.openConflictCount}',
                              snap.openConflictCount > 0
                                  ? colors.warning
                                  : colors.textSecondary,
                            ),
                            _statTile(
                              colors,
                              'File Uploads',
                              '${sync?.fileCounts.pendingUploads ?? 0}',
                              (sync?.fileCounts.pendingUploads ?? 0) > 0
                                  ? colors.primary
                                  : colors.textSecondary,
                            ),
                            _statTile(
                              colors,
                              'File Downloads',
                              '${sync?.fileCounts.pendingDownloads ?? 0}',
                              (sync?.fileCounts.pendingDownloads ?? 0) > 0
                                  ? colors.primary
                                  : colors.textSecondary,
                            ),
                            _statTile(
                              colors,
                              'Synced Files',
                              '${sync?.fileCounts.syncedFiles ?? 0}',
                              colors.success,
                            ),
                            _statTile(
                              colors,
                              'Missing / Failed Files',
                              '${(sync?.fileCounts.missingFiles ?? 0) + (sync?.fileCounts.failedFiles ?? 0)}',
                              ((sync?.fileCounts.missingFiles ?? 0) +
                                          (sync?.fileCounts.failedFiles ?? 0)) >
                                      0
                                  ? colors.warning
                                  : colors.textSecondary,
                            ),
                            InkWell(
                              onTap: sync == null
                                  ? null
                                  : () async {
                                      await Navigator.of(context).push(
                                        WisteriaPageRoute(
                                          page: IntegrityIssuesPage(
                                            database: sync.engine.db,
                                          ),
                                        ),
                                      );
                                      await sync.refreshStats();
                                    },
                              child: _statTile(
                                colors,
                                'Integrity Blocked',
                                '${snap.unresolvedIntegrityCount}',
                                snap.unresolvedIntegrityCount > 0
                                    ? colors.error
                                    : colors.textSecondary,
                              ),
                            ),
                            _statTile(
                              colors,
                              'Cursor Revision',
                              '${snap.cursorRevision}.${snap.cursorSeq}',
                              colors.textSecondary,
                            ),
                          ],
                        ),

                        if (sync?.fileEngine != null) ...[
                          const SizedBox(height: 18),
                          Container(
                            padding: const EdgeInsets.all(20),
                            decoration: BoxDecoration(
                              color: colors.surfaceLow,
                              border: Border.all(color: colors.border),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'CLOUD BACKUP FILE CATEGORIES',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 1.0,
                                    color: colors.primary,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  'Selected categories upload to private versioned Storage buckets during manual Sync Now and are included in full workspace restoration. Excluded categories stay local-only.',
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 1.4,
                                    color: colors.textMuted,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Wrap(
                                  spacing: 12,
                                  runSpacing: 4,
                                  children: [
                                    _backupToggle(
                                      colors,
                                      'Medical Images',
                                      sync!.backupPrefs.includeMedicalImages,
                                      (v) => sync.setBackupPreferences(
                                        sync.backupPrefs.copyWith(
                                          includeMedicalImages: v,
                                        ),
                                      ),
                                    ),
                                    _backupToggle(
                                      colors,
                                      'Patient Documents & PDFs',
                                      sync.backupPrefs.includeMedicalDocuments,
                                      (v) => sync.setBackupPreferences(
                                        sync.backupPrefs.copyWith(
                                          includeMedicalDocuments: v,
                                        ),
                                      ),
                                    ),
                                    _backupToggle(
                                      colors,
                                      'Doctor Credential PDF',
                                      sync.backupPrefs.includeDoctorAssets,
                                      (v) => sync.setBackupPreferences(
                                        sync.backupPrefs.copyWith(
                                          includeDoctorAssets: v,
                                        ),
                                      ),
                                    ),
                                    _backupToggle(
                                      colors,
                                      'Generated Reports',
                                      sync.backupPrefs.includeFinalReports,
                                      (v) => sync.setBackupPreferences(
                                        sync.backupPrefs.copyWith(
                                          includeFinalReports: v,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],

                        const SizedBox(height: 18),

                        // ── Privacy & Local-Only Scope Notice ──
                        Container(
                          padding: const EdgeInsets.all(18),
                          decoration: BoxDecoration(
                            color: colors.surfaceLow,
                            border: Border.all(color: colors.border),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.shield_outlined,
                                size: 18,
                                color: colors.primary,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'Never uploaded: ONNX/Ollama models, WisChat conversations, local PINs, auth tokens, machine-specific absolute paths, or raw OCR pages_json. Local SQLite databases and files are not encrypted at rest.',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    height: 1.5,
                                    color: colors.textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),

                        if (snap.history.isNotEmpty) ...[
                          const SizedBox(height: 20),
                          Text(
                            'SYNCHRONIZATION HISTORY',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1.0,
                              color: colors.primary,
                            ),
                          ),
                          const SizedBox(height: 10),
                          ...snap.history.take(8).map(
                            (entry) => Container(
                              margin: const EdgeInsets.only(bottom: 8),
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: colors.surfaceLow,
                                border: Border.all(color: colors.borderSubtle),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    entry.isSuccess
                                        ? Icons.check_circle_outline_rounded
                                        : Icons.info_outline_rounded,
                                    size: 16,
                                    color: entry.isSuccess
                                        ? colors.success
                                        : colors.warning,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          entry.message,
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            color: colors.textPrimary,
                                          ),
                                        ),
                                        Text(
                                          '${entry.finishedAt.toLocal()}  •  +${entry.uploadedCount} up / +${entry.downloadedCount} down / ${entry.conflictCount} conflicts / ${entry.failedCount} failed',
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            color: colors.textMuted,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 32),
                      ],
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

  Widget _backupToggle(
    WisteriaColorPalette colors,
    String label,
    bool value,
    ValueChanged<bool> onChanged,
  ) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Checkbox(
          value: value,
          activeColor: colors.primary,
          shape: const RoundedRectangleBorder(borderRadius: BorderRadius.zero),
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
        Text(
          label,
          style: TextStyle(fontSize: 12.5, color: colors.textPrimary),
        ),
      ],
    );
  }

  Widget _banner(WisteriaColorPalette colors, Color accent, String text) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.surfaceLowest,
        border: Border.all(color: accent.withValues(alpha: 0.55)),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12.5,
          height: 1.4,
          color: colors.textSecondary,
        ),
      ),
    );
  }

  Widget _statTile(
    WisteriaColorPalette colors,
    String label,
    String value,
    Color valueColor,
  ) {
    return Container(
      width: 170,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceLow,
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(fontSize: 11.5, color: colors.textMuted),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: valueColor,
            ),
          ),
        ],
      ),
    );
  }

  Widget _metaRow(WisteriaColorPalette colors, String label, String value) {
    return Row(
      children: [
        SizedBox(
          width: 170,
          child: Text(
            label,
            style: TextStyle(fontSize: 12.5, color: colors.textMuted),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: colors.textPrimary,
            ),
          ),
        ),
      ],
    );
  }
}
