import 'package:flutter/material.dart';

import '../../core/app/app_startup_controller.dart';
import '../../core/sync/file_sync_interfaces.dart';
import '../../core/sync/supabase_file_sync_adapter.dart';
import '../../core/sync/sync_engine.dart';
import '../../core/sync/sync_transport.dart';
import '../../core/sync/workspace_restoration_engine.dart';
import '../../core/theme/wisteria_theme.dart';

/// Complete 7-stage checkpointed cloud workspace restoration screen.
///
/// Displays genuine transfer progress, stage status, records restored, files
/// downloaded, bytes transferred, failed/unavailable files, Cancel, and
/// Resume/Retry. Never fakes progress or marks incomplete workspaces ready.
class WorkspaceRestorePage extends StatefulWidget {
  final AppStartupController controller;
  final CloudSyncTransport? transport;
  final FileSyncAdapter? fileAdapter;

  static const List<({WorkspaceRestoreStage stage, String title, String description})>
  plannedStages = [
    (
      stage: WorkspaceRestoreStage.connecting,
      title: 'Connecting to Wisteria Cloud',
      description: 'Verify authenticated session, ownership, and register this device.',
    ),
    (
      stage: WorkspaceRestoreStage.doctorProfile,
      title: 'Downloading doctor information',
      description: 'Restore doctor profile and clinic metadata.',
    ),
    (
      stage: WorkspaceRestoreStage.patients,
      title: 'Restoring patient records',
      description: 'Restore patient demographics and archive markers.',
    ),
    (
      stage: WorkspaceRestoreStage.medicalHistory,
      title: 'Restoring medical history',
      description: 'Restore prior conditions, medications, tests, and documents.',
    ),
    (
      stage: WorkspaceRestoreStage.examinationsAndFindings,
      title: 'Restoring examinations and findings',
      description: 'Restore examinations, AI results, evidence, reviews, and amendments.',
    ),
    (
      stage: WorkspaceRestoreStage.medicalFiles,
      title: 'Downloading available medical files',
      description: 'Download images, PDFs, reports, and verify SHA-256 checksums.',
    ),
    (
      stage: WorkspaceRestoreStage.databaseVerification,
      title: 'Verifying the local database',
      description: 'Reconcile concurrent changes and run SQLite FK/integrity checks.',
    ),
  ];

  const WorkspaceRestorePage({
    super.key,
    required this.controller,
    this.transport,
    this.fileAdapter,
  });

  @override
  State<WorkspaceRestorePage> createState() => _WorkspaceRestorePageState();
}

class _WorkspaceRestorePageState extends State<WorkspaceRestorePage> {
  SyncCancellationToken? _cancelToken;
  WorkspaceRestoreProgress? _progress;
  RestorationResult? _result;
  bool _isRestoring = false;

  Future<void> _startOrResume() async {
    final ws = widget.controller.activeWorkspace;
    if (ws == null) return;

    setState(() {
      _isRestoring = true;
      _result = null;
      _cancelToken = SyncCancellationToken();
      _progress = const WorkspaceRestoreProgress(
        stage: WorkspaceRestoreStage.connecting,
        message: 'Starting workspace restoration...',
      );
    });

    final engine = WorkspaceRestorationEngine(
      registry: widget.controller.registry,
      cloudAuth: widget.controller.cloudAuth,
      transport: widget.transport ?? const SupabaseCloudSyncTransport(),
      fileAdapter: widget.fileAdapter ?? const SupabaseFileSyncAdapter(),
      openDatabase: widget.controller.databaseOpener,
      syncCatalog: widget.controller.catalogSyncer,
    );

    final res = await engine.restore(
      workspace: ws,
      cancel: _cancelToken,
      onProgress: (p) {
        if (mounted) setState(() => _progress = p);
      },
    );

    if (!mounted) return;
    setState(() {
      _isRestoring = false;
      _cancelToken = null;
      _result = res;
    });
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final colors = WisteriaColors.of(context);
    final ws =
        widget.controller.pendingRestoreWorkspace ??
        widget.controller.activeWorkspace;
    final currentIdx = _progress == null
        ? -1
        : WorkspaceRestorePage.plannedStages.indexWhere(
            (s) => s.stage == _progress!.stage,
          );
    final doneAll = _result?.ok == true;

    return Scaffold(
      backgroundColor: colors.background,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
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
                        Icon(
                          Icons.cloud_download_outlined,
                          size: 26,
                          color: colors.primary,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                doneAll
                                    ? 'Workspace Restored'
                                    : 'Workspace Restoration Required',
                                style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w700,
                                  color: colors.textPrimary,
                                ),
                              ),
                              if (ws != null)
                                Text(
                                  widget.controller.activeWorkspace?.name ??
                                      'Cloud Workspace',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: colors.textMuted,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),

                    if (_progress == null && _result == null)
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: colors.surfaceLowest,
                          border: Border.all(color: colors.border),
                        ),
                        child: Text(
                          'Confirm to restore this cloud workspace into an isolated local database on this device. Existing unrelated workspaces will not be modified, and another device\'s PIN is never copied.',
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.45,
                            color: colors.textSecondary,
                          ),
                        ),
                      ),

                    if (_isRestoring && _progress != null) ...[
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: colors.surfaceLowest,
                          border: Border.all(color: colors.primary),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _progress!.message,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: colors.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 10),
                            LinearProgressIndicator(
                              value: _progress!.totalFiles > 0 &&
                                      _progress!.stage ==
                                          WorkspaceRestoreStage.medicalFiles
                                  ? (_progress!.filesDownloaded /
                                            _progress!.totalFiles)
                                        .clamp(0.0, 1.0)
                                  : null,
                              color: colors.primary,
                              backgroundColor: colors.surfaceContainer,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'Records: ${_progress!.structuredRecordsRestored}  •  '
                              'Files: ${_progress!.filesDownloaded}${_progress!.totalFiles > 0 ? "/${_progress!.totalFiles}" : ""}  •  '
                              'Transferred: ${_formatBytes(_progress!.bytesTransferred)}',
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],

                    if (_result != null) ...[
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: colors.surfaceLowest,
                          border: Border.all(
                            color: doneAll ? colors.success : colors.warning,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _result!.message,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: doneAll ? colors.success : colors.warning,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Records restored: ${_result!.structuredRecordsRestored}  •  '
                              'Files verified: ${_result!.filesDownloaded}  •  '
                              'Excluded (optional): ${_result!.excludedFiles}  •  '
                              'Unavailable: ${_result!.unavailableFiles}  •  '
                              'Failed: ${_result!.failedFiles}  •  '
                              'Bytes: ${_formatBytes(_result!.bytesTransferred)}',
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],

                    const SizedBox(height: 22),
                    Text(
                      'RESTORATION STAGES',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.0,
                        color: colors.primary,
                      ),
                    ),
                    const SizedBox(height: 10),

                    ...WorkspaceRestorePage.plannedStages.indexed.map((entry) {
                      final (index, stage) = entry;
                      final status = doneAll
                          ? 'Done'
                          : (index < currentIdx
                                ? 'Done'
                                : (index == currentIdx && _isRestoring
                                      ? 'Running'
                                      : 'Pending'));
                      final color = status == 'Done'
                          ? colors.success
                          : (status == 'Running'
                                ? colors.primary
                                : colors.textMuted);
                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 11,
                        ),
                        decoration: BoxDecoration(
                          color: colors.surfaceLowest,
                          border: Border.all(
                            color: status == 'Running'
                                ? colors.primary
                                : colors.borderSubtle,
                          ),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 24,
                              height: 24,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                border: Border.all(color: color),
                              ),
                              child: Text(
                                '${index + 1}',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: color,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    stage.title,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                      color: colors.textPrimary,
                                    ),
                                  ),
                                  Text(
                                    stage.description,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: colors.textMuted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Text(
                              status,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: color,
                              ),
                            ),
                          ],
                        ),
                      );
                    }),

                    const SizedBox(height: 18),
                    Wrap(
                      spacing: 12,
                      runSpacing: 10,
                      children: [
                        if (doneAll)
                          FilledButton.icon(
                            key: const Key('restore_continue_pin_btn'),
                            onPressed: () {
                              final activeId =
                                  widget.controller.activeWorkspace?.workspaceId;
                              if (activeId != null) {
                                widget.controller
                                    .completeRestorationAndOfferPin(activeId);
                              }
                            },
                            icon: const Icon(Icons.lock_outline_rounded, size: 16),
                            label: const Text('Continue to PIN Setup'),
                          )
                        else if (_isRestoring)
                          OutlinedButton.icon(
                            key: const Key('restore_cancel_btn'),
                            style: OutlinedButton.styleFrom(
                              shape: const RoundedRectangleBorder(
                                borderRadius: BorderRadius.zero,
                              ),
                              side: BorderSide(color: colors.warning),
                              foregroundColor: colors.warning,
                            ),
                            onPressed: () => _cancelToken?.cancel(),
                            icon: const Icon(
                              Icons.stop_circle_outlined,
                              size: 16,
                            ),
                            label: const Text('Cancel & Save Checkpoint'),
                          )
                        else
                          FilledButton.icon(
                            key: const Key('restore_start_btn'),
                            onPressed: _startOrResume,
                            icon: const Icon(
                              Icons.cloud_download_rounded,
                              size: 16,
                            ),
                            label: Text(
                              _result == null
                                  ? 'Start Restoration'
                                  : 'Resume / Retry Restoration',
                            ),
                          ),
                        if (!_isRestoring && !doneAll)
                          OutlinedButton(
                            key: const Key('restore_sign_out_btn'),
                            style: OutlinedButton.styleFrom(
                              shape: const RoundedRectangleBorder(
                                borderRadius: BorderRadius.zero,
                              ),
                              side: BorderSide(color: colors.border),
                            ),
                            onPressed: () => widget.controller.signOutCloud(),
                            child: const Text('Sign Out & Back to Welcome'),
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
    );
  }
}
