import 'dart:io';

import 'package:flutter/material.dart';

import '../../core/database/database.dart';
import '../../core/services/multi_model_examination_service.dart';
import '../../core/theme/wisteria_theme.dart';
import '../patients/patient_examination_records_page.dart';
import '../patients/patient_medical_history_page.dart'
    show showOriginalDocumentDialog;
import '../shared/wisteria_back_button.dart';
import '../shared/wisteria_page_route.dart';

String _fmtDateTime(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}  '
    '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

String _fmtDate(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

/// Dedicated results, chained timeline, supporting evidence, and doctor
/// acknowledgement page for a combined (`Mixed`) examination.
///
/// Explicitly contains NO LLM / Ollama / Gemma / WisChat integration.
class MixedExaminationDetailsPage extends StatefulWidget {
  final WisteriaDatabase database;
  final String examinationId;
  final ModelInferenceRunner? inferenceRunner;
  final bool fromWorkflow;

  const MixedExaminationDetailsPage({
    super.key,
    required this.database,
    required this.examinationId,
    this.inferenceRunner,
    this.fromWorkflow = false,
  });

  @override
  State<MixedExaminationDetailsPage> createState() =>
      _MixedExaminationDetailsPageState();
}

class _MixedExaminationDetailsPageState
    extends State<MixedExaminationDetailsPage> {
  late final MultiModelExaminationService _service;
  final _observationsController = TextEditingController();
  final _correctionsController = TextEditingController();

  MixedExaminationBundle? _bundle;
  bool _loading = true;
  bool _retrying = false;
  bool _savingAck = false;
  bool _ackConfirmed = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _service = MultiModelExaminationService(
      widget.database,
      runner: widget.inferenceRunner,
    );
    _load();
  }

  @override
  void dispose() {
    _observationsController.dispose();
    _correctionsController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final bundle = await _service.loadBundle(widget.examinationId);
      if (!mounted) return;
      setState(() {
        _bundle = bundle;
        _loading = false;
        _error = bundle == null ? 'Combined examination not found.' : null;
        final ack = bundle?.acknowledgement;
        if (ack != null) {
          _ackConfirmed = ack.acknowledged;
          _observationsController.text = ack.observations;
          _correctionsController.text = ack.corrections;
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Unable to load combined examination: $e';
        _loading = false;
      });
    }
  }

  Future<void> _retryFailed() async {
    final bundle = _bundle;
    if (bundle == null || bundle.isFinalized || _retrying) return;
    final failed = bundle.latestRunsByModel.where((r) => r.isFailed).toList();
    if (failed.isEmpty) return;

    setState(() => _retrying = true);
    try {
      await _service.retryFailedPersistedRuns(
        examinationId: widget.examinationId,
        failedRuns: failed,
      );
      if (!mounted) return;
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Failed model retry complete.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Retry failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  Future<void> _saveAcknowledgement() async {
    final bundle = _bundle;
    if (bundle == null || bundle.isFinalized || !_ackConfirmed || _savingAck) {
      return;
    }

    setState(() => _savingAck = true);
    try {
      await _service.saveAcknowledgement(
        examinationId: widget.examinationId,
        observations: _observationsController.text,
        corrections: _correctionsController.text,
        failedRunCount: bundle.failedModelCount,
        incompleteRunCount: bundle.incompleteModelCount,
        finalize: true,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Examination finalized and acknowledgement saved.'),
        ),
      );
      if (widget.fromWorkflow) {
        Navigator.pop(context, true);
      } else {
        await Navigator.of(context).pushReplacement(
          WisteriaPageRoute(
            page: PatientExaminationRecordsPage(
              database: widget.database,
              patientId: bundle.examination.patientId,
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to save acknowledgement: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _savingAck = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = WisteriaColors.of(context);
    final bundle = _bundle;

    return Scaffold(
      backgroundColor: colors.background,
      body: SafeArea(
        child: Column(
          children: [
            _buildTopBar(colors, bundle),
            if (_retrying || _savingAck)
              LinearProgressIndicator(color: colors.primary),
            Expanded(
              child: _loading
                  ? Center(
                      child: CircularProgressIndicator(color: colors.primary),
                    )
                  : _error != null || bundle == null
                  ? Center(
                      child: TextButton.icon(
                        onPressed: _load,
                        icon: const Icon(Icons.refresh),
                        label: Text(_error ?? 'Unable to load. Retry'),
                      ),
                    )
                  : SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(24, 20, 24, 36),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1180),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _buildOverviewCard(colors, bundle),
                              const SizedBox(height: 18),
                              _buildModelResultsSection(colors, bundle),
                              const SizedBox(height: 18),
                              _buildEvidenceSection(colors, bundle),
                              const SizedBox(height: 18),
                              _buildTimelineSection(colors, bundle),
                              const SizedBox(height: 18),
                              _buildAcknowledgementSection(colors, bundle),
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

  Widget _buildTopBar(
    WisteriaColorPalette colors,
    MixedExaminationBundle? bundle,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
      decoration: BoxDecoration(
        color: colors.surfaceLow,
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: Row(
        children: [
          const WisteriaBackButton(label: 'Back'),
          const SizedBox(width: 16),
          Container(height: 18, width: 1, color: colors.border),
          const SizedBox(width: 16),
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    'Combined Examination Details',
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                      color: colors.textPrimary,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 10),
                _badge(colors, 'Mixed', colors.primary),
                if (bundle != null && bundle.isFinalized) ...[
                  const SizedBox(width: 8),
                  _badge(colors, 'READ-ONLY', colors.textSecondary),
                ],
              ],
            ),
          ),
          if (bundle != null &&
              !bundle.isFinalized &&
              bundle.failedModelCount > 0)
            OutlinedButton.icon(
              key: const ValueKey('details-retry-failed'),
              style: OutlinedButton.styleFrom(
                foregroundColor: colors.warning,
                side: BorderSide(color: colors.warning),
                shape: const RoundedRectangleBorder(),
                visualDensity: VisualDensity.compact,
              ),
              onPressed: _retrying ? null : _retryFailed,
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text('Retry Failed Models'),
            ),
        ],
      ),
    );
  }

  Widget _buildOverviewCard(
    WisteriaColorPalette colors,
    MixedExaminationBundle bundle,
  ) {
    final exam = bundle.examination;
    final patient = bundle.patient;
    final statusColor = _statusColor(colors, exam.status);

    return _sectionCard(
      colors,
      title: 'Examination Overview',
      icon: Icons.layers_rounded,
      trailing: _badge(colors, exam.status, statusColor),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 28,
            runSpacing: 12,
            children: [
              _metaField(
                colors,
                'Patient',
                patient == null
                    ? exam.patientId
                    : '${patient.name} · ${patient.id}',
              ),
              _metaField(
                colors,
                'Examination date',
                _fmtDateTime(exam.examinationDate),
              ),
              _metaField(colors, 'Examination ID', exam.id),
              _metaField(colors, 'Category', exam.examinationType),
              _metaField(
                colors,
                'Model runs',
                '${bundle.completedModelCount} / ${bundle.latestRunsByModel.length} succeeded',
              ),
              _metaField(
                colors,
                'History window',
                exam.previousDataRange.isEmpty ? '—' : exam.previousDataRange,
              ),
            ],
          ),
          const SizedBox(height: 14),
          Divider(height: 1, color: colors.borderSubtle),
          const SizedBox(height: 12),
          Text(
            "Doctor's Examination Notes",
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: colors.textSecondary,
            ),
          ),
          const SizedBox(height: 4),
          SelectableText(
            exam.doctorNotes?.trim().isNotEmpty == true
                ? exam.doctorNotes!.trim()
                : 'No notes recorded.',
            style: TextStyle(
              fontSize: 13,
              color: colors.textPrimary,
              height: 1.45,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildModelResultsSection(
    WisteriaColorPalette colors,
    MixedExaminationBundle bundle,
  ) {
    final runs = bundle.latestRunsByModel;
    return _sectionCard(
      colors,
      title: 'Individual Model Results (${runs.length})',
      icon: Icons.analytics_outlined,
      subtitle:
          'Each model prediction and confidence score is displayed independently. Scores are not merged.',
      child: runs.isEmpty
          ? Text(
              'No model runs recorded for this examination.',
              style: TextStyle(fontSize: 13, color: colors.textSecondary),
            )
          : Column(
              children: [
                for (final (i, run) in runs.indexed) ...[
                  if (i > 0) const SizedBox(height: 12),
                  _buildRunExpansionCard(colors, run, initiallyExpanded: i == 0),
                ],
              ],
            ),
    );
  }

  Widget _buildRunExpansionCard(
    WisteriaColorPalette colors,
    MixedRunDetail detail, {
    required bool initiallyExpanded,
  }) {
    final statusColor = detail.isSuccess
        ? (colors.brightness == Brightness.dark
              ? colors.success
              : const Color(0xFF087663))
        : detail.isFailed
        ? colors.error
        : colors.warning;
    final statusLabel = detail.isSuccess
        ? 'COMPLETED'
        : detail.isFailed
        ? 'FAILED'
        : (detail.result?.status ?? 'PENDING');
    final scores = detail.classScores.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return Material(
      color: colors.surfaceLowest,
      shape: RoundedRectangleBorder(side: BorderSide(color: colors.border)),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          key: ValueKey('mixed-run-${detail.run.modelId}'),
          initiallyExpanded: initiallyExpanded,
          tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          title: Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                detail.modelName,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: colors.textPrimary,
                ),
              ),
              _badge(colors, 'v${detail.versionLabel}', colors.textSecondary),
              _badge(colors, detail.modality, colors.primary),
              _badge(colors, statusLabel, statusColor),
              if (detail.isExperimental)
                _badge(colors, 'Experimental', colors.warning),
            ],
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              detail.isSuccess
                  ? 'Prediction: ${detail.prediction ?? '—'}  ·  Confidence: ${detail.confidence == null ? '—' : '${(detail.confidence! * 100).toStringAsFixed(1)}%'}  ·  ${_fmtDateTime(detail.run.executionTimestamp)}'
                  : 'Error: ${detail.errorMessage ?? 'Inference did not complete.'}  ·  ${_fmtDateTime(detail.run.executionTimestamp)}',
              style: TextStyle(
                fontSize: 12,
                color: detail.isFailed ? colors.error : colors.textSecondary,
              ),
            ),
          ),
          children: [
            Divider(height: 1, color: colors.borderSubtle),
            const SizedBox(height: 14),
            LayoutBuilder(
              builder: (context, box) {
                final wide = box.maxWidth >= 660;
                final imageBox = Container(
                  width: wide ? 220 : double.infinity,
                  height: 170,
                  decoration: BoxDecoration(
                    color: colors.surfaceLow,
                    border: Border.all(color: colors.borderSubtle),
                  ),
                  child: detail.image == null
                      ? Center(
                          child: Text(
                            'Input image unavailable',
                            style: TextStyle(
                              fontSize: 12,
                              color: colors.textMuted,
                            ),
                          ),
                        )
                      : Image.file(
                          File(detail.image!.filePath),
                          fit: BoxFit.contain,
                          cacheHeight: 340,
                          errorBuilder: (_, _, _) => Center(
                            child: Text(
                              'Local image file missing',
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.textMuted,
                              ),
                            ),
                          ),
                        ),
                );
                final resultsPanel = Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (detail.isSuccess) ...[
                      Wrap(
                        spacing: 24,
                        runSpacing: 8,
                        children: [
                          _metaField(
                            colors,
                            'Prediction',
                            detail.prediction ?? '—',
                          ),
                          _metaField(
                            colors,
                            'Confidence',
                            detail.confidence == null
                                ? '—'
                                : '${(detail.confidence! * 100).toStringAsFixed(1)}%',
                          ),
                          _metaField(
                            colors,
                            'Executed',
                            _fmtDateTime(detail.run.executionTimestamp),
                          ),
                        ],
                      ),
                      if (scores.isNotEmpty) ...[
                        const SizedBox(height: 14),
                        Text(
                          'Class Probabilities',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: colors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 8),
                        for (final entry in scores)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 7),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      entry.key,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: colors.textPrimary,
                                        fontWeight:
                                            entry.key == detail.prediction
                                            ? FontWeight.w700
                                            : FontWeight.w400,
                                      ),
                                    ),
                                    Text(
                                      '${(entry.value * 100).toStringAsFixed(1)}%',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: colors.textSecondary,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 3),
                                LinearProgressIndicator(
                                  value: entry.value.clamp(0.0, 1.0),
                                  minHeight: 5,
                                  backgroundColor: colors.surfaceContainer,
                                  color: entry.key == detail.prediction
                                      ? colors.primary
                                      : colors.textMuted,
                                ),
                              ],
                            ),
                          ),
                      ],
                    ] else ...[
                      Text(
                        detail.errorMessage ?? 'Model inference failed.',
                        style: TextStyle(fontSize: 13, color: colors.error),
                      ),
                    ],
                  ],
                );
                if (wide) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      imageBox,
                      const SizedBox(width: 18),
                      Expanded(child: resultsPanel),
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    imageBox,
                    const SizedBox(height: 14),
                    resultsPanel,
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEvidenceSection(
    WisteriaColorPalette colors,
    MixedExaminationBundle bundle,
  ) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: colors.surfaceLow,
        border: Border(
          left: BorderSide(color: colors.secondary, width: 3),
          top: BorderSide(color: colors.border),
          right: BorderSide(color: colors.border),
          bottom: BorderSide(color: colors.border),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.folder_copy_outlined,
                size: 19,
                color: colors.secondary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Supporting Medical Evidence (${bundle.evidence.length})',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: colors.textPrimary,
                      ),
                    ),
                    Text(
                      'Historical clinical records only — visually separated from current AI model outputs. No LLM summary applied.',
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (bundle.evidence.isEmpty)
            Text(
              'No supporting verified medical records fell within the selected history window.',
              style: TextStyle(fontSize: 13, color: colors.textSecondary),
            )
          else
            for (final (i, item) in bundle.evidence.indexed) ...[
              if (i > 0) Divider(height: 20, color: colors.borderSubtle),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            _badge(colors, item.sourceType, colors.secondary),
                            Text(
                              item.sourceDate == null
                                  ? 'Undated'
                                  : _fmtDate(item.sourceDate!),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: colors.textSecondary,
                              ),
                            ),
                            Text(
                              item.title,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: colors.textPrimary,
                              ),
                            ),
                          ],
                        ),
                        if (item.detail.trim().isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            item.detail,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: colors.textSecondary,
                              height: 1.4,
                            ),
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (item.document != null) ...[
                    const SizedBox(width: 12),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: colors.primary,
                        side: BorderSide(color: colors.border),
                        shape: const RoundedRectangleBorder(),
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () => showOriginalDocumentDialog(
                        context,
                        filePath: item.document!.filePath,
                        title: item.document!.originalName,
                        format: item.document!.format,
                      ),
                      icon: const Icon(Icons.open_in_new, size: 15),
                      label: const Text(
                        'View Original',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ],
              ),
            ],
        ],
      ),
    );
  }

  Widget _buildTimelineSection(
    WisteriaColorPalette colors,
    MixedExaminationBundle bundle,
  ) {
    final steps = <(String, String, String, Color)>[
      (
        '1. Examination Created',
        _fmtDateTime(bundle.examination.examinationDate),
        'Combined (${bundle.examination.examinationType}) examination · ID ${bundle.examination.id}',
        colors.primary,
      ),
      (
        '2. Uploaded Medical Images (${bundle.images.length})',
        bundle.images.isEmpty
            ? '—'
            : _fmtDateTime(bundle.images.first.clinicalDate),
        bundle.images.isEmpty
            ? 'No images recorded.'
            : bundle.images
                  .map((img) => '${img.modality}: ${img.originalFileName}')
                  .join(' · '),
        colors.primary,
      ),
      (
        '3. Model Inference Operations (${bundle.allRuns.length} run${bundle.allRuns.length == 1 ? '' : 's'})',
        bundle.allRuns.isEmpty
            ? '—'
            : _fmtDateTime(bundle.allRuns.first.run.executionTimestamp),
        bundle.latestRunsByModel.map((r) => r.modelName).join(', '),
        colors.primary,
      ),
      (
        '4. Individual Inference Results',
        bundle.examination.status,
        '${bundle.completedModelCount} succeeded, ${bundle.failedModelCount} failed',
        _statusColor(colors, bundle.examination.status),
      ),
      (
        '5. Supporting Medical History (${bundle.evidence.length})',
        bundle.examination.previousDataRange.isEmpty
            ? '—'
            : 'Window: ${bundle.examination.previousDataRange}',
        bundle.evidence.isEmpty
            ? 'No historical records linked.'
            : bundle.evidence.map((e) => e.title).take(4).join(', '),
        colors.secondary,
      ),
      (
        '6. Doctor Acknowledgement',
        bundle.acknowledgement == null
            ? 'Pending review'
            : _fmtDateTime(bundle.acknowledgement!.reviewedAt),
        bundle.acknowledgement == null
            ? 'Clinician acknowledgement has not been recorded yet.'
            : 'Status: ${bundle.acknowledgement!.reviewStatus}',
        bundle.acknowledgement == null
            ? colors.warning
            : (colors.brightness == Brightness.dark
                  ? colors.success
                  : const Color(0xFF087663)),
      ),
    ];

    return _sectionCard(
      colors,
      title: 'Chained Examination Timeline',
      icon: Icons.timeline_rounded,
      child: Column(
        children: [
          for (final (i, (title, meta, detail, dotColor)) in steps.indexed)
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: 24,
                    child: Column(
                      children: [
                        Container(
                          width: 1.5,
                          height: 8,
                          color: i == 0 ? Colors.transparent : colors.border,
                        ),
                        Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            color: dotColor,
                            shape: BoxShape.circle,
                          ),
                        ),
                        Expanded(
                          child: Container(
                            width: 1.5,
                            color: i == steps.length - 1
                                ? Colors.transparent
                                : colors.border,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 10,
                            runSpacing: 2,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                title,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  color: colors.textPrimary,
                                ),
                              ),
                              Text(
                                meta,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: colors.textMuted,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            detail,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: colors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildAcknowledgementSection(
    WisteriaColorPalette colors,
    MixedExaminationBundle bundle,
  ) {
    final ack = bundle.acknowledgement;
    final hasIssues =
        bundle.failedModelCount > 0 || bundle.incompleteModelCount > 0;
    final ackColor = ack == null
        ? colors.warning
        : ack.reviewStatus == 'PARTIALLY_ACKNOWLEDGED'
        ? colors.warning
        : (colors.brightness == Brightness.dark
              ? colors.success
              : const Color(0xFF087663));

    final isFinalized = bundle.isFinalized;
    return _sectionCard(
      colors,
      title: 'Doctor Acknowledgement',
      icon: Icons.verified_user_outlined,
      trailing: _badge(
        colors,
        ack == null ? 'Pending review' : ack.reviewStatus,
        ackColor,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (hasIssues && !isFinalized) ...[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colors.warning.withValues(alpha: 0.10),
                border: Border.all(
                  color: colors.warning.withValues(alpha: 0.45),
                ),
              ),
              child: Text(
                'Notice: ${bundle.failedModelCount} failed and ${bundle.incompleteModelCount} incomplete model run(s) remain. '
                'You may retry failed models before acknowledging.',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: colors.textPrimary,
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (ack != null) ...[
            Text(
              'Acknowledged on ${_fmtDateTime(ack.reviewedAt)}',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: ackColor,
              ),
            ),
            const SizedBox(height: 10),
          ],
          TextField(
            controller: _observationsController,
            readOnly: isFinalized,
            minLines: 2,
            maxLines: 5,
            style: TextStyle(fontSize: 13, color: colors.textPrimary),
            decoration: const InputDecoration(
              labelText: "Doctor's observations",
              hintText: 'Document clinical review observations…',
              alignLabelWithHint: true,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _correctionsController,
            readOnly: isFinalized,
            minLines: 2,
            maxLines: 4,
            style: TextStyle(fontSize: 13, color: colors.textPrimary),
            decoration: const InputDecoration(
              labelText: 'Corrections or additional findings',
              hintText: 'Note any disagreements or supplemental findings…',
              alignLabelWithHint: true,
            ),
          ),
          const SizedBox(height: 10),
          Material(
            color: Colors.transparent,
            child: CheckboxListTile(
              key: const ValueKey('doctor-ack-checkbox'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _ackConfirmed,
              onChanged: isFinalized
                  ? null
                  : (v) => setState(() => _ackConfirmed = v ?? false),
              activeColor: colors.primaryMuted,
              title: Text(
                'I have reviewed all individual model results and supporting evidence. '
                'I acknowledge that review does not imply AI predictions are clinically correct.',
                style: TextStyle(
                  fontSize: 12.5,
                  color: colors.textPrimary,
                  height: 1.35,
                ),
              ),
            ),
          ),
          if (!isFinalized) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                key: const ValueKey('save-doctor-ack'),
                style: FilledButton.styleFrom(
                  backgroundColor: colors.primaryMuted,
                  foregroundColor: colors.textOnPrimary,
                  shape: const RoundedRectangleBorder(),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 12,
                  ),
                ),
                onPressed: _ackConfirmed && !_savingAck
                    ? _saveAcknowledgement
                    : null,
                icon: const Icon(Icons.check_rounded, size: 17),
                label: const Text('Save Acknowledgement'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _sectionCard(
    WisteriaColorPalette colors, {
    required String title,
    required IconData icon,
    String? subtitle,
    Widget? trailing,
    required Widget child,
  }) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: colors.surfaceLow,
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, size: 19, color: colors.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: colors.textPrimary,
                      ),
                    ),
                    if (subtitle != null)
                      Text(
                        subtitle,
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: 16),
          child,
        ],
      ),
    );
  }

  Widget _metaField(WisteriaColorPalette colors, String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: TextStyle(fontSize: 11.5, color: colors.textMuted)),
        const SizedBox(height: 2),
        SelectableText(
          value,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: colors.textPrimary,
          ),
        ),
      ],
    );
  }

  Widget _badge(WisteriaColorPalette colors, String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }

  Color _statusColor(WisteriaColorPalette colors, String status) {
    switch (status.toUpperCase()) {
      case 'COMPLETED':
        return colors.brightness == Brightness.dark
            ? colors.success
            : const Color(0xFF087663);
      case 'PARTIALLY_COMPLETED':
      case 'IN_PROGRESS':
        return colors.warning;
      case 'FAILED':
        return colors.error;
      default:
        return colors.textSecondary;
    }
  }
}
