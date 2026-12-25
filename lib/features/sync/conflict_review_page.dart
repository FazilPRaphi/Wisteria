import 'dart:convert';

import 'package:drift/drift.dart' hide Column;
import 'package:flutter/material.dart';

import '../../core/database/database.dart';
import '../../core/sync/sync_engine.dart';
import '../../core/sync/sync_entity_mapper.dart';
import '../../core/theme/wisteria_theme.dart';
import '../shared/wisteria_back_button.dart';

/// Dedicated conflict review interface for manual synchronization conflicts.
///
/// - Ordinary mutable records allow explicit **Use Local**, **Use Cloud**, or
///   field-by-field merged resolution.
/// - Finalized examinations and immutable clinical results never expose
///   generic overwrite actions and must be acknowledged for clinical review.
class ConflictReviewPage extends StatefulWidget {
  final SyncEngine engine;
  final String workspaceId;

  const ConflictReviewPage({
    super.key,
    required this.engine,
    required this.workspaceId,
  });

  @override
  State<ConflictReviewPage> createState() => _ConflictReviewPageState();
}

class _ConflictReviewPageState extends State<ConflictReviewPage> {
  List<SyncConflict> _conflicts = [];
  bool _isLoading = true;
  bool _isBusy = false;
  String? _errorMessage;

  // Per-conflict field choice: fieldName -> 'local' | 'cloud'
  final Map<String, Map<String, String>> _fieldChoices = {};
  final Map<String, TextEditingController> _noteControllers = {};

  @override
  void initState() {
    super.initState();
    _loadConflicts();
  }

  @override
  void dispose() {
    for (final c in _noteControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadConflicts() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    final db = widget.engine.db;
    final rows = await (db.select(db.syncConflicts)
          ..where(
            (c) =>
                c.workspaceId.equals(widget.workspaceId) |
                c.workspaceId.isNull(),
          ))
        .get();
    rows.sort((a, b) => b.detectedAt.compareTo(a.detectedAt));
    if (!mounted) return;
    setState(() {
      _conflicts = rows;
      _isLoading = false;
    });
  }

  TextEditingController _noteFor(String conflictId) =>
      _noteControllers.putIfAbsent(conflictId, TextEditingController.new);

  Future<void> _runAction(Future<void> Function() action) async {
    setState(() {
      _isBusy = true;
      _errorMessage = null;
    });
    try {
      await action();
      await _loadConflicts();
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = e.toString().replaceFirst('Bad state: ', '');
        });
      }
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Map<String, dynamic> _decode(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return const {};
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
                  const WisteriaBackButton(label: 'Back to Sync'),
                  const Spacer(),
                  Text(
                    'Conflict Review',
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
                                'Synchronization Conflicts',
                                style: TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w700,
                                  color: colors.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Review conflicting local and cloud versions explicitly. Wisteria never silently overwrites clinical data.',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  color: colors.textMuted,
                                ),
                              ),
                              if (_errorMessage != null) ...[
                                const SizedBox(height: 16),
                                Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: colors.error.withValues(alpha: 0.1),
                                    border: Border.all(
                                      color: colors.error.withValues(
                                        alpha: 0.5,
                                      ),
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
                              const SizedBox(height: 20),
                              if (_conflicts.isEmpty)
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
                                        'No synchronization conflicts recorded.',
                                        style: TextStyle(
                                          fontSize: 14,
                                          color: colors.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              else
                                ..._conflicts.map(
                                  (c) => _buildConflictCard(colors, c),
                                ),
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

  Widget _buildConflictCard(WisteriaColorPalette colors, SyncConflict conflict) {
    final isOpen =
        conflict.status == 'OPEN' ||
        conflict.status == 'FINALIZATION_CONFLICT';
    final isFinalizedOrImmutable =
        conflict.status == 'FINALIZATION_CONFLICT' ||
        SyncEntityMapper.isImmutable(conflict.entityType);

    final localMap = _decode(conflict.localSnapshotJson);
    final cloudMap = _decode(conflict.cloudSnapshotJson);
    final changedFields = SyncEntityMapper.diffFields(localMap, cloudMap);
    final choices = _fieldChoices.putIfAbsent(
      conflict.id,
      () => {for (final f in changedFields) f: 'cloud'},
    );
    final noteCtrl = _noteFor(conflict.id);

    final badgeColor = !isOpen
        ? colors.success
        : (isFinalizedOrImmutable ? colors.error : colors.warning);

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: colors.surfaceLow,
        border: Border.all(color: badgeColor.withValues(alpha: 0.6)),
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
                      '${conflict.entityType}  •  ${conflict.entityId}',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'Local rev ${conflict.localRevision}  vs  Cloud v${conflict.cloudVersion}  •  Detected ${conflict.detectedAt.toLocal()}',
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
                decoration: BoxDecoration(
                  border: Border.all(color: badgeColor),
                ),
                child: Text(
                  conflict.status,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: badgeColor,
                  ),
                ),
              ),
            ],
          ),

          if (isFinalizedOrImmutable && isOpen) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colors.error.withValues(alpha: 0.08),
                border: Border.all(color: colors.error.withValues(alpha: 0.4)),
              ),
              child: Text(
                'Escalated for clinical review: finalized examinations and immutable clinical results cannot be overwritten. Both artifacts remain preserved for review; append an examination amendment if a correction is required.',
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.4,
                  color: colors.textPrimary,
                ),
              ),
            ),
          ],

          const SizedBox(height: 14),

          if (changedFields.isNotEmpty) ...[
            Container(
              decoration: BoxDecoration(
                color: colors.surfaceLowest,
                border: Border.all(color: colors.borderSubtle),
              ),
              child: Column(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    color: colors.surfaceContainer,
                    child: Row(
                      children: [
                        Expanded(
                          flex: 2,
                          child: Text(
                            'FIELD',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: colors.textMuted,
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 3,
                          child: Text(
                            'LOCAL',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: colors.textMuted,
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 3,
                          child: Text(
                            'CLOUD',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: colors.textMuted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  ...changedFields.map((field) {
                    final localText = _displayValue(localMap[field]);
                    final cloudText = _displayValue(cloudMap[field]);
                    final selected = choices[field] ?? 'cloud';
                    final allowPick = isOpen && !isFinalizedOrImmutable;

                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        border: Border(
                          top: BorderSide(color: colors.borderSubtle),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            flex: 2,
                            child: Text(
                              field,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: colors.textPrimary,
                              ),
                            ),
                          ),
                          Expanded(
                            flex: 3,
                            child: InkWell(
                              onTap: allowPick
                                  ? () => setState(
                                      () => choices[field] = 'local',
                                    )
                                  : null,
                              child: Container(
                                margin: const EdgeInsets.only(right: 8),
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  border: Border.all(
                                    color: allowPick && selected == 'local'
                                        ? colors.primary
                                        : colors.borderSubtle,
                                  ),
                                ),
                                child: Text(
                                  localText,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: colors.textSecondary,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          Expanded(
                            flex: 3,
                            child: InkWell(
                              onTap: allowPick
                                  ? () => setState(
                                      () => choices[field] = 'cloud',
                                    )
                                  : null,
                              child: Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  border: Border.all(
                                    color: allowPick && selected == 'cloud'
                                        ? colors.primary
                                        : colors.borderSubtle,
                                  ),
                                ),
                                child: Text(
                                  cloudText,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: colors.textSecondary,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  }),
                ],
              ),
            ),
            const SizedBox(height: 14),
          ],

          if (isOpen) ...[
            TextField(
              controller: noteCtrl,
              decoration: const InputDecoration(
                labelText: 'Resolution / Clinical Review Note (optional)',
                hintText: 'Record rationale for audit trail',
              ),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: isFinalizedOrImmutable
                  ? [
                      FilledButton.icon(
                        key: Key('conflict_ack_${conflict.id}'),
                        onPressed: _isBusy
                            ? null
                            : () => _runAction(
                                () => widget.engine
                                    .acknowledgeClinicalReviewConflict(
                                      conflict.id,
                                      resolutionNote:
                                          noteCtrl.text.trim().isEmpty
                                          ? 'Escalated and acknowledged for clinical review.'
                                          : noteCtrl.text.trim(),
                                    ),
                              ),
                        icon: const Icon(Icons.fact_check_outlined, size: 16),
                        label: const Text('Acknowledge for Clinical Review'),
                      ),
                    ]
                  : [
                      OutlinedButton(
                        key: Key('conflict_use_local_${conflict.id}'),
                        style: OutlinedButton.styleFrom(
                          shape: const RoundedRectangleBorder(
                            borderRadius: BorderRadius.zero,
                          ),
                          side: BorderSide(color: colors.border),
                        ),
                        onPressed: _isBusy
                            ? null
                            : () => _runAction(
                                () => widget.engine.resolveConflictUseLocal(
                                  conflict.id,
                                  resolutionNote: noteCtrl.text.trim().isEmpty
                                      ? null
                                      : noteCtrl.text.trim(),
                                ),
                              ),
                        child: const Text('Use Local Version'),
                      ),
                      OutlinedButton(
                        key: Key('conflict_use_cloud_${conflict.id}'),
                        style: OutlinedButton.styleFrom(
                          shape: const RoundedRectangleBorder(
                            borderRadius: BorderRadius.zero,
                          ),
                          side: BorderSide(color: colors.border),
                        ),
                        onPressed: _isBusy
                            ? null
                            : () => _runAction(
                                () => widget.engine.resolveConflictUseCloud(
                                  conflict.id,
                                  resolutionNote: noteCtrl.text.trim().isEmpty
                                      ? null
                                      : noteCtrl.text.trim(),
                                ),
                              ),
                        child: const Text('Use Cloud Version'),
                      ),
                      if (changedFields.isNotEmpty)
                        FilledButton(
                          key: Key('conflict_apply_merge_${conflict.id}'),
                          onPressed: _isBusy
                              ? null
                              : () {
                                  final merged = <String, dynamic>{};
                                  for (final f in changedFields) {
                                    merged[f] =
                                        (choices[f] ?? 'cloud') == 'local'
                                        ? localMap[f]
                                        : cloudMap[f];
                                  }
                                  _runAction(
                                    () => widget.engine
                                        .resolveConflictMergedFields(
                                          conflict.id,
                                          merged,
                                          resolutionNote:
                                              noteCtrl.text.trim().isEmpty
                                              ? null
                                              : noteCtrl.text.trim(),
                                        ),
                                  );
                                },
                          child: const Text('Apply Selected Fields'),
                        ),
                    ],
            ),
          ] else if (conflict.resolutionNote != null &&
              conflict.resolutionNote!.isNotEmpty) ...[
            Text(
              'Resolution note: ${conflict.resolutionNote}',
              style: TextStyle(fontSize: 12.5, color: colors.textSecondary),
            ),
          ],
        ],
      ),
    );
  }

  String _displayValue(Object? val) {
    if (val == null) return '(empty)';
    if (val is Map || val is List) return jsonEncode(val);
    final s = val.toString();
    return s.isEmpty ? '(empty)' : s;
  }
}
