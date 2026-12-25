import 'package:drift/drift.dart' hide Column;
import 'package:flutter/material.dart';

import '../../core/database/database.dart';
import '../../core/database/sync/sync_outbox_service.dart';
import '../../core/sync/sync_controller.dart';
import '../../core/sync/sync_engine.dart';
import '../../core/theme/wisteria_theme.dart';
import '../shared/wisteria_back_button.dart';
import 'integrity_issues_page.dart';

/// Read-only diagnostic & retry-eligibility screen for `FAILED` and `BLOCKED`
/// synchronization outbox items.
///
/// Clearly separates:
/// - **Blocked (Quarantined / Dependency)** — never retried automatically or via
///   Retry Failed; preserved locally.
/// - **Permanent Validation Failure** — requires data correction, not blind retry.
/// - **Transient / Retryable Failure** — eligible for Retry Failed.
class FailedOperationsPage extends StatefulWidget {
  final SyncController syncController;
  final String workspaceId;

  const FailedOperationsPage({
    super.key,
    required this.syncController,
    required this.workspaceId,
  });

  @override
  State<FailedOperationsPage> createState() => _FailedOperationsPageState();
}

class _FailedOperationsPageState extends State<FailedOperationsPage> {
  List<SyncItem> _items = [];
  Map<String, String> _blockedReasons = {};
  bool _isLoading = true;
  bool _isRetrying = false;
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _isLoading = true);
    final engine = widget.syncController.engine;
    await engine.reclassifyBlockedOutboxItems(widget.workspaceId);
    final reasons = await engine.loadBlockedEntityReasons();
    final rows = await (engine.db.select(engine.db.syncItems)
          ..where(
            (s) =>
                (s.syncStatus.equals(SyncState.failed) |
                    s.syncStatus.equals(SyncState.blocked)) &
                (s.workspaceId.equals(widget.workspaceId) |
                    s.workspaceId.isNull()),
          ))
        .get();
    rows.sort((a, b) => a.entityType.compareTo(b.entityType));

    if (!mounted) return;
    setState(() {
      _items = rows;
      _blockedReasons = reasons;
      _isLoading = false;
    });
    await widget.syncController.refreshStats();
  }

  Future<void> _retryEligible() async {
    setState(() {
      _isRetrying = true;
      _statusMessage = null;
    });
    final res = await widget.syncController.syncNow(includeFailed: true);
    await _load();
    if (!mounted) return;
    setState(() {
      _isRetrying = false;
      _statusMessage = res.message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = WisteriaColors.of(context);
    final retryableCount = _items
        .where((i) => SyncEngine.isRetryEligible(i))
        .length;
    final blockedCount = _items
        .where((i) => i.syncStatus == SyncState.blocked)
        .length;
    final permanentCount = _items
        .where(
          (i) =>
              i.syncStatus == SyncState.failed &&
              !SyncEngine.isRetryEligible(i),
        )
        .length;

    return Scaffold(
      backgroundColor: colors.background,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              child: Row(
                children: [
                  const WisteriaBackButton(label: 'Back to Sync'),
                  const Spacer(),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      shape: const RoundedRectangleBorder(
                        borderRadius: BorderRadius.zero,
                      ),
                      side: BorderSide(color: colors.border),
                    ),
                    onPressed: _isRetrying
                        ? null
                        : () async {
                            await Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => IntegrityIssuesPage(
                                  database: widget.syncController.engine.db,
                                ),
                              ),
                            );
                            await _load();
                          },
                    icon: const Icon(
                      Icons.health_and_safety_outlined,
                      size: 16,
                    ),
                    label: const Text('Review Integrity Issues'),
                  ),
                ],
              ),
            ),
            Expanded(
              child: _isLoading
                  ? Center(
                      child: CircularProgressIndicator(color: colors.primary),
                    )
                  : SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 32,
                        vertical: 8,
                      ),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 920),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                'Failed & Blocked Operations',
                                style: TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w700,
                                  color: colors.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '$blockedCount blocked (quarantined/dependency)  •  $permanentCount permanent validation  •  $retryableCount retry-eligible transient',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  color: colors.textMuted,
                                ),
                              ),
                              const SizedBox(height: 14),
                              if (retryableCount > 0)
                                Align(
                                  alignment: Alignment.centerLeft,
                                  child: FilledButton.icon(
                                    key: const Key('failed_retry_eligible_btn'),
                                    onPressed: _isRetrying
                                        ? null
                                        : _retryEligible,
                                    icon: const Icon(
                                      Icons.replay_rounded,
                                      size: 16,
                                    ),
                                    label: Text(
                                      'Retry Eligible Only ($retryableCount)',
                                    ),
                                  ),
                                ),
                              if (_statusMessage != null) ...[
                                const SizedBox(height: 14),
                                Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: colors.surfaceLowest,
                                    border: Border.all(
                                      color: colors.primary.withValues(
                                        alpha: 0.6,
                                      ),
                                    ),
                                  ),
                                  child: Text(
                                    _statusMessage!,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: colors.textPrimary,
                                    ),
                                  ),
                                ),
                              ],
                              const SizedBox(height: 18),
                              if (_items.isEmpty)
                                Container(
                                  padding: const EdgeInsets.all(32),
                                  decoration: BoxDecoration(
                                    color: colors.surfaceLow,
                                    border: Border.all(color: colors.border),
                                  ),
                                  child: Column(
                                    children: [
                                      Icon(
                                        Icons.check_circle_outline_rounded,
                                        size: 32,
                                        color: colors.success,
                                      ),
                                      const SizedBox(height: 10),
                                      Text(
                                        'No failed or blocked sync operations.',
                                        style: TextStyle(
                                          fontSize: 14,
                                          color: colors.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              else
                                ..._items.map(
                                  (item) => _buildItemCard(colors, item),
                                ),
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

  Widget _buildItemCard(WisteriaColorPalette colors, SyncItem item) {
    final category = SyncEngine.classifyFailure(item);
    final blockedKey = '${item.entityType}:${item.entityId}';
    final dependencyReason = _blockedReasons[blockedKey];
    final isRetryable = SyncEngine.isRetryEligible(item);

    final (badgeLabel, badgeColor) = switch (category) {
      SyncFailureCategory.blockedIntegrity => (
        'BLOCKED (LOCAL-ONLY)',
        colors.warning,
      ),
      SyncFailureCategory.permanentValidation => (
        'PERMANENT VALIDATION',
        colors.error,
      ),
      SyncFailureCategory.transient => (
        'RETRYABLE TRANSIENT',
        colors.primary,
      ),
    };

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: colors.surfaceLow,
        border: Border.all(color: badgeColor.withValues(alpha: 0.55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${item.entityType}  •  ${item.operation}  •  ${item.entityId}',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'Retry attempts: ${item.retryCount}  •  Retry eligible: ${isRetryable ? "Yes" : "No"}',
                      style: TextStyle(fontSize: 12, color: colors.textMuted),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(border: Border.all(color: badgeColor)),
                child: Text(
                  badgeLabel,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: badgeColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            dependencyReason ??
                SyncEngine.sanitizeErrorMessage(item.lastError),
            style: TextStyle(
              fontSize: 12.5,
              height: 1.4,
              color: colors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}
