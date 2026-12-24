import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core/database/database.dart';
import '../../core/database/repositories/medical_document_repository.dart';
import '../../core/services/examination_context.dart';
import '../../core/services/multi_model_examination_service.dart';
import '../../core/theme/wisteria_theme.dart';
import '../shared/wisteria_back_button.dart';
import '../shared/wisteria_page_route.dart';
import 'mixed_examination_details_page.dart';

String _formatDate(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

/// Dedicated workspace for configuring, running, and reviewing completion of a
/// Multi-Model Examination without any LLM / Ollama / Gemma integration.
class MultiModelExaminationPage extends StatefulWidget {
  final WisteriaDatabase database;
  final String patientId;
  final String patientName;
  final List<RegisteredExamModel> selectedModels;
  final ModelInferenceRunner? inferenceRunner;

  const MultiModelExaminationPage({
    super.key,
    required this.database,
    required this.patientId,
    required this.patientName,
    required this.selectedModels,
    this.inferenceRunner,
  });

  @override
  State<MultiModelExaminationPage> createState() =>
      _MultiModelExaminationPageState();
}

class _DraftSlot {
  final RegisteredExamModel entry;
  File? imageFile;
  String? originalFileName;
  String? savedImageId;
  String? savedImagePath;
  DateTime? imageDate;
  ModelSlotStatus status = ModelSlotStatus.pending;
  ModelExecutionOutput? output;
  String? errorMessage;
  String? lastRunId;

  _DraftSlot(this.entry);

  MultiModelSlotInput toInput() => MultiModelSlotInput(
    entry: entry,
    imageFile: imageFile!,
    originalFileName: originalFileName ?? imageFile!.uri.pathSegments.last,
    savedImageId: savedImageId,
    savedImagePath: savedImagePath,
    imageDate: imageDate,
    status: status,
    output: output,
    errorMessage: errorMessage,
    lastRunId: lastRunId,
  );

  void syncFrom(MultiModelSlotInput input) {
    savedImageId = input.savedImageId;
    savedImagePath = input.savedImagePath;
    imageDate = input.imageDate;
    status = input.status;
    output = input.output;
    errorMessage = input.errorMessage;
    lastRunId = input.lastRunId;
  }
}

class _MultiModelExaminationPageState extends State<MultiModelExaminationPage> {
  late final MultiModelExaminationService _service;
  late final List<_DraftSlot> _slots;
  final _notesController = TextEditingController();

  DateTime _examinationDate = DateTime.now();
  String _historyWindow = '6 Months';
  List<MedicalDocument> _verifiedDocs = [];
  final Set<String> _olderDocIds = {};
  bool _loadingHistory = true;

  bool _running = false;
  bool _showCompletion = false;
  String? _examinationId;
  String? _activeModelId;
  String? _error;

  @override
  void initState() {
    super.initState();
    _service = MultiModelExaminationService(
      widget.database,
      runner: widget.inferenceRunner,
    );
    _slots = [for (final m in widget.selectedModels) _DraftSlot(m)];
    _loadVerifiedHistory();
  }

  @override
  void dispose() {
    _notesController.dispose();
    super.dispose();
  }

  Future<void> _loadVerifiedHistory() async {
    try {
      final docs = await MedicalDocumentRepository(
        widget.database,
        widget.patientId,
      ).verifiedHistory();
      if (!mounted) return;
      setState(() {
        _verifiedDocs = docs;
        _loadingHistory = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingHistory = false);
    }
  }

  bool get _allImagesValid =>
      _slots.every((s) => s.imageFile != null && s.originalFileName != null);

  int get _completedCount =>
      _slots.where((s) => s.status == ModelSlotStatus.completed).length;

  int get _failedCount =>
      _slots.where((s) => s.status == ModelSlotStatus.failed).length;

  int get _cancelledCount =>
      _slots.where((s) => s.status == ModelSlotStatus.cancelled).length;

  int get _finishedCount => _completedCount + _failedCount + _cancelledCount;

  String get _overallStatus {
    if (_running) return 'IN_PROGRESS';
    if (_completedCount == _slots.length) return 'COMPLETED';
    if (_completedCount > 0) return 'PARTIALLY_COMPLETED';
    if (_cancelledCount == _slots.length) return 'CANCELLED';
    if (_failedCount > 0) return 'FAILED';
    return 'DRAFT';
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _examinationDate,
      firstDate: DateTime(2000),
      lastDate: DateTime.now().add(const Duration(days: 1)),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _examinationDate = DateTime(
        picked.year,
        picked.month,
        picked.day,
        _examinationDate.hour,
        _examinationDate.minute,
      );
    });
  }

  Future<void> _pickImageForSlot(_DraftSlot slot) async {
    if (_running) return;
    try {
      final picked = await FilePicker.pickFile(
        dialogTitle: 'Select ${slot.entry.modality} Image for ${slot.entry.model.name}',
        type: FileType.custom,
        allowedExtensions: supportedMedicalImageExtensions,
        windowsOptions: const WindowsOptions(lockParentWindow: true),
      );
      if (picked == null || !mounted) return;
      final path = picked.path;
      if (path == null || path.isEmpty) {
        _snack('Could not access the selected image path.');
        return;
      }
      final file = File(path);
      if (!await file.exists()) {
        _snack('Selected image file does not exist.');
        return;
      }
      if (await file.length() == 0) {
        _snack('Selected image file is empty.');
        return;
      }
      setState(() {
        slot.imageFile = file;
        slot.originalFileName = picked.name;
        slot.savedImageId = null;
        slot.savedImagePath = null;
        slot.imageDate = null;
        slot.status = ModelSlotStatus.pending;
        slot.output = null;
        slot.errorMessage = null;
      });
    } catch (e) {
      _snack('Failed to open image picker: $e');
    }
  }

  void _removeImageForSlot(_DraftSlot slot) {
    if (_running) return;
    setState(() {
      slot.imageFile = null;
      slot.originalFileName = null;
      slot.savedImageId = null;
      slot.savedImagePath = null;
      slot.imageDate = null;
      slot.status = ModelSlotStatus.pending;
      slot.output = null;
      slot.errorMessage = null;
    });
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _runExamination({bool retryFailedOnly = false}) async {
    if (_running) return;
    if (!retryFailedOnly && !_allImagesValid) return;

    setState(() {
      _running = true;
      _error = null;
      _showCompletion = false;
      for (final slot in _slots) {
        if (!retryFailedOnly || slot.status != ModelSlotStatus.completed) {
          slot.status = ModelSlotStatus.pending;
          slot.errorMessage = null;
        }
      }
    });

    final inputs = [for (final s in _slots) s.toInput()];
    try {
      final result = await _service.executeCombinedExamination(
        existingExaminationId: retryFailedOnly ? _examinationId : null,
        patientId: widget.patientId,
        examinationDate: _examinationDate,
        doctorNotes: _notesController.text,
        historyWindow: _historyWindow,
        selectedOlderDocIds: _olderDocIds,
        slots: inputs,
        retryFailedOnly: retryFailedOnly,
        onProgress: (progress) {
          if (!mounted) return;
          setState(() {
            _examinationId = progress.examinationId;
            _activeModelId = progress.activeModelId;
            for (var i = 0; i < _slots.length; i++) {
              _slots[i].syncFrom(progress.slots[i]);
            }
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _examinationId = result.examinationId;
        _activeModelId = null;
        _running = false;
        _showCompletion = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _running = false;
        _activeModelId = null;
        _error = 'Combined examination failed: $e';
      });
    }
  }

  Future<void> _viewDetails() async {
    final examId = _examinationId;
    if (examId == null) return;
    final finalized = await Navigator.push<bool>(
      context,
      WisteriaPageRoute(
        page: MixedExaminationDetailsPage(
          database: widget.database,
          examinationId: examId,
          inferenceRunner: widget.inferenceRunner,
          fromWorkflow: true,
        ),
      ),
    );
    if (finalized == true && mounted) {
      Navigator.pop(context, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = WisteriaColors.of(context);
    return PopScope(
      canPop: !_running,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _running) {
          _snack('Cancel or wait for running inference to complete.');
        }
      },
      child: Scaffold(
        backgroundColor: colors.background,
        body: SafeArea(
          child: Column(
            children: [
              _buildTopBar(colors),
              if (_running) _buildProgressBanner(colors),
              Expanded(
                child: _showCompletion
                    ? _buildCompletionScreen(colors)
                    : _buildWorkspace(colors),
              ),
              if (!_showCompletion) _buildBottomBar(colors),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar(WisteriaColorPalette colors) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
      decoration: BoxDecoration(
        color: colors.surfaceLow,
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          final showTitle = box.maxWidth > 620;
          return Row(
            children: [
              WisteriaBackButton(
                label: showTitle ? 'Model Selection' : 'Back',
                onTap: _running
                    ? null
                    : () => Navigator.of(context).pop(_examinationId != null),
              ),
              if (showTitle) ...[
                const SizedBox(width: 16),
                Container(height: 18, width: 1, color: colors.border),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    _showCompletion
                        ? 'Multi-Model Examination · Complete'
                        : 'Multi-Model Examination Workspace',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: colors.textPrimary,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ] else
                const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: colors.surfaceContainer,
                  border: Border.all(color: colors.border),
                ),
                child: Text(
                  '${widget.patientName} · ${widget.patientId}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: colors.textPrimary,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildProgressBanner(WisteriaColorPalette colors) {
    final ratio = _slots.isEmpty ? 0.0 : _finishedCount / _slots.length;
    final activeSlot = _slots
        .where((s) => s.entry.model.id == _activeModelId)
        .firstOrNull;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
      color: colors.primaryContainer,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  activeSlot == null
                      ? 'Preparing combined examination…'
                      : 'Running ${activeSlot.entry.model.name} ($_finishedCount/${_slots.length} completed)',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: colors.textPrimary,
                  ),
                ),
              ),
              TextButton(
                onPressed: () {
                  _service.requestCancel();
                  _snack('Stopping after the active model finishes…');
                },
                child: const Text('Cancel'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: ratio == 0 ? null : ratio,
            color: colors.primary,
          ),
        ],
      ),
    );
  }

  Widget _buildWorkspace(WisteriaColorPalette colors) {
    final olderDocs = _verifiedDocs.where(
      (d) =>
          d.clinicalDate != null &&
          d.clinicalDate!.isBefore(
            windowStart(_examinationDate, _historyWindow),
          ),
    );

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 28),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1180),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_error != null) ...[
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: colors.error.withValues(alpha: 0.10),
                    border: Border.all(
                      color: colors.error.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Text(
                    _error!,
                    style: TextStyle(color: colors.error, fontSize: 13),
                  ),
                ),
                const SizedBox(height: 16),
              ],
              // Examination details + history context window (no LLM calls)
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: colors.surfaceLow,
                  border: Border.all(color: colors.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Examination Details',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 16,
                      runSpacing: 12,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: colors.textPrimary,
                            side: BorderSide(color: colors.border),
                            shape: const RoundedRectangleBorder(),
                            minimumSize: const Size(0, 40),
                          ),
                          onPressed: _running ? null : _pickDate,
                          icon: const Icon(Icons.event_outlined, size: 16),
                          label: Text(
                            'Examination date · ${_formatDate(_examinationDate)}',
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'History context window:',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: colors.textSecondary,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              height: 40,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              decoration: BoxDecoration(
                                color: colors.surfaceLowest,
                                border: Border.all(color: colors.border),
                              ),
                              alignment: Alignment.center,
                              child: DropdownButtonHideUnderline(
                                child: DropdownButton<String>(
                                  value: _historyWindow,
                                  isDense: true,
                                  dropdownColor: colors.surfaceLow,
                                  items: [
                                    for (final w in windows)
                                      DropdownMenuItem(
                                        value: w,
                                        child: Text(w),
                                      ),
                                  ],
                                  onChanged: _running
                                      ? null
                                      : (v) {
                                          if (v != null) {
                                            setState(() => _historyWindow = v);
                                          }
                                        },
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _notesController,
                      enabled: !_running,
                      minLines: 2,
                      maxLines: 5,
                      style: TextStyle(
                        fontSize: 13,
                        color: colors.textPrimary,
                      ),
                      decoration: const InputDecoration(
                        labelText: "Doctor's examination notes",
                        hintText:
                            'Enter clinical context, symptoms, or observations…',
                        alignLabelWithHint: true,
                      ),
                    ),
                    const SizedBox(height: 10),
                    if (_loadingHistory)
                      Text(
                        'Loading verified medical history…',
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.textMuted,
                        ),
                      )
                    else
                      Text(
                        'Supporting verified documents in store: ${_verifiedDocs.length} '
                        '(attached directly as evidence; no LLM or automated summary is executed).',
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.textSecondary,
                        ),
                      ),
                    if (olderDocs.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: Text(
                          'Include older verified documents (${olderDocs.length})',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: colors.primary,
                          ),
                        ),
                        children: [
                          for (final d in olderDocs)
                            CheckboxListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              value: _olderDocIds.contains(d.id),
                              onChanged: _running
                                  ? null
                                  : (checked) => setState(() {
                                      if (checked == true) {
                                        _olderDocIds.add(d.id);
                                      } else {
                                        _olderDocIds.remove(d.id);
                                      }
                                    }),
                              title: Text(
                                d.title,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: colors.textPrimary,
                                ),
                              ),
                              subtitle: Text(
                                '${d.category} · ${d.clinicalDate == null ? 'Undated' : _formatDate(d.clinicalDate!)}',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: colors.textMuted,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 20),
              Text(
                'Model Image Inputs (${_slots.length})',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: colors.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Upload one image per selected model. Each image is explicitly linked to its model run.',
                style: TextStyle(fontSize: 12.5, color: colors.textSecondary),
              ),
              const SizedBox(height: 12),
              for (final (i, slot) in _slots.indexed) ...[
                if (i > 0) const SizedBox(height: 14),
                _buildSlotCard(colors, slot),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSlotCard(WisteriaColorPalette colors, _DraftSlot slot) {
    final (statusLabel, statusColor) = switch (slot.status) {
      ModelSlotStatus.pending => (
        slot.imageFile == null ? 'Image required' : 'Pending',
        colors.textSecondary,
      ),
      ModelSlotStatus.running => ('Running', colors.primary),
      ModelSlotStatus.completed => (
        'Completed',
        colors.brightness == Brightness.dark
            ? colors.success
            : const Color(0xFF087663),
      ),
      ModelSlotStatus.failed => ('Failed', colors.error),
      ModelSlotStatus.cancelled => ('Cancelled', colors.warning),
    };

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surfaceLow,
        border: Border.all(
          color: slot.status == ModelSlotStatus.running
              ? colors.primary
              : slot.status == ModelSlotStatus.failed
              ? colors.error.withValues(alpha: 0.6)
              : colors.border,
          width: slot.status == ModelSlotStatus.running ? 1.5 : 1,
        ),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth >= 680;
          final preview = Container(
            width: wide ? 172 : double.infinity,
            height: 128,
            decoration: BoxDecoration(
              color: colors.surfaceLowest,
              border: Border.all(color: colors.borderSubtle),
            ),
            child: slot.imageFile == null
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.add_photo_alternate_outlined,
                          size: 28,
                          color: colors.textMuted,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'No image',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: colors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  )
                : Image.file(
                    slot.imageFile!,
                    fit: BoxFit.contain,
                    cacheHeight: 280,
                    errorBuilder: (_, _, _) => Center(
                      child: Text(
                        'Preview unavailable',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: colors.textMuted,
                        ),
                      ),
                    ),
                  ),
          );

          final info = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    slot.entry.model.name,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: colors.textPrimary,
                    ),
                  ),
                  _pill(colors, slot.entry.modality, colors.primary),
                  _pill(colors, statusLabel, statusColor),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'Version: ${slot.entry.versionLabel}  ·  Formats: ${slot.entry.supportedFormatsLabel}',
                style: TextStyle(fontSize: 11.5, color: colors.textMuted),
              ),
              if (slot.originalFileName != null) ...[
                const SizedBox(height: 6),
                Text(
                  'File: ${slot.originalFileName}',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: colors.textPrimary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
              if (slot.status == ModelSlotStatus.completed &&
                  slot.output != null) ...[
                const SizedBox(height: 6),
                Text(
                  'Result: ${slot.output!.prediction} (${(slot.output!.confidence * 100).toStringAsFixed(1)}%)',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: statusColor,
                  ),
                ),
              ],
              if (slot.errorMessage != null) ...[
                const SizedBox(height: 6),
                Text(
                  slot.errorMessage!,
                  style: TextStyle(fontSize: 12, color: colors.error),
                ),
              ],
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  OutlinedButton.icon(
                    key: ValueKey('upload-btn-${slot.entry.model.id}'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: colors.primary,
                      side: BorderSide(color: colors.border),
                      shape: const RoundedRectangleBorder(),
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: _running ? null : () => _pickImageForSlot(slot),
                    icon: Icon(
                      slot.imageFile == null
                          ? Icons.upload_file_outlined
                          : Icons.swap_horiz_rounded,
                      size: 16,
                    ),
                    label: Text(
                      slot.imageFile == null ? 'Upload Image' : 'Replace',
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                  if (slot.imageFile != null)
                    TextButton.icon(
                      style: TextButton.styleFrom(
                        foregroundColor: colors.error,
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: _running
                          ? null
                          : () => _removeImageForSlot(slot),
                      icon: const Icon(Icons.delete_outline, size: 16),
                      label: const Text(
                        'Remove',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                ],
              ),
            ],
          );

          if (wide) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                preview,
                const SizedBox(width: 16),
                Expanded(child: info),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [preview, const SizedBox(height: 12), info],
          );
        },
      ),
    );
  }

  Widget _buildCompletionScreen(WisteriaColorPalette colors) {
    final status = _overallStatus;
    final statusColor = switch (status) {
      'COMPLETED' =>
        colors.brightness == Brightness.dark
            ? colors.success
            : const Color(0xFF087663),
      'PARTIALLY_COMPLETED' => colors.warning,
      _ => colors.error,
    };
    final hasRetryable = _failedCount > 0 || _cancelledCount > 0;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(28),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Container(
            padding: const EdgeInsets.all(28),
            decoration: BoxDecoration(
              color: colors.surfaceLow,
              border: Border.all(color: colors.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 48,
                      height: 48,
                      color: statusColor.withValues(alpha: 0.12),
                      child: Icon(
                        status == 'COMPLETED'
                            ? Icons.task_alt_rounded
                            : status == 'PARTIALLY_COMPLETED'
                            ? Icons.warning_amber_rounded
                            : Icons.error_outline_rounded,
                        color: statusColor,
                        size: 26,
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            status == 'COMPLETED'
                                ? 'Combined Examination Completed'
                                : status == 'PARTIALLY_COMPLETED'
                                ? 'Combined Examination Partially Completed'
                                : 'Combined Examination Incomplete',
                            style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                              color: colors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            '${widget.patientName}  ·  ${_formatDate(_examinationDate)}  ·  Status: $status',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: colors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 22),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    _summaryTile(
                      colors,
                      'Selected models',
                      '${_slots.length}',
                      colors.textPrimary,
                    ),
                    _summaryTile(
                      colors,
                      'Successful inferences',
                      '$_completedCount',
                      colors.brightness == Brightness.dark
                          ? colors.success
                          : const Color(0xFF087663),
                    ),
                    _summaryTile(
                      colors,
                      'Failed inferences',
                      '$_failedCount',
                      _failedCount > 0 ? colors.error : colors.textSecondary,
                    ),
                    if (_cancelledCount > 0)
                      _summaryTile(
                        colors,
                        'Cancelled',
                        '$_cancelledCount',
                        colors.warning,
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colors.surfaceLowest,
                    border: Border.all(color: colors.borderSubtle),
                  ),
                  child: Text(
                    'Individual model confidence scores are kept separate and are never averaged '
                    'into a combined percentage. Review each output and supporting record before acknowledging.',
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.textSecondary,
                      height: 1.4,
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                for (final (i, slot) in _slots.indexed) ...[
                  if (i > 0) Divider(height: 1, color: colors.borderSubtle),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                slot.entry.model.name,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                  color: colors.textPrimary,
                                ),
                              ),
                              Text(
                                slot.status == ModelSlotStatus.completed &&
                                        slot.output != null
                                    ? '${slot.output!.prediction} · ${(slot.output!.confidence * 100).toStringAsFixed(1)}%'
                                    : (slot.errorMessage ?? slot.status.name),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: slot.status == ModelSlotStatus.failed
                                      ? colors.error
                                      : colors.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        _pill(
                          colors,
                          slot.status.name.toUpperCase(),
                          slot.status == ModelSlotStatus.completed
                              ? (colors.brightness == Brightness.dark
                                    ? colors.success
                                    : const Color(0xFF087663))
                              : slot.status == ModelSlotStatus.failed
                              ? colors.error
                              : colors.warning,
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 24),
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  alignment: WrapAlignment.end,
                  children: [
                    if (hasRetryable)
                      OutlinedButton.icon(
                        key: const ValueKey('retry-failed-models'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: colors.warning,
                          side: BorderSide(color: colors.warning),
                          shape: const RoundedRectangleBorder(),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 12,
                          ),
                        ),
                        onPressed: () =>
                            _runExamination(retryFailedOnly: true),
                        icon: const Icon(Icons.refresh_rounded, size: 17),
                        label: const Text('Retry Failed Models'),
                      ),
                    FilledButton.icon(
                      key: const ValueKey('view-mixed-details'),
                      style: FilledButton.styleFrom(
                        backgroundColor: colors.primaryMuted,
                        foregroundColor: colors.textOnPrimary,
                        shape: const RoundedRectangleBorder(),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 13,
                        ),
                      ),
                      onPressed: _examinationId == null ? null : _viewDetails,
                      icon: const Icon(Icons.visibility_outlined, size: 17),
                      label: const Text('View Details'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _summaryTile(
    WisteriaColorPalette colors,
    String label,
    String value,
    Color color,
  ) {
    return Container(
      width: 158,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.surfaceLowest,
        border: Border.all(color: colors.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: TextStyle(fontSize: 11.5, color: colors.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _pill(WisteriaColorPalette colors, String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }

  Widget _buildBottomBar(WisteriaColorPalette colors) {
    final readyCount = _slots.where((s) => s.imageFile != null).length;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
      decoration: BoxDecoration(
        color: colors.surfaceLow,
        border: Border(top: BorderSide(color: colors.border)),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1180),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _allImagesValid
                      ? 'All ${_slots.length} model images uploaded · Ready to execute sequentially'
                      : '$readyCount / ${_slots.length} model images uploaded',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: _allImagesValid
                        ? colors.primary
                        : colors.textSecondary,
                  ),
                ),
              ),
              FilledButton.icon(
                key: const ValueKey('run-combined-exam'),
                style: FilledButton.styleFrom(
                  backgroundColor: colors.primaryMuted,
                  foregroundColor: colors.textOnPrimary,
                  shape: const RoundedRectangleBorder(),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 13,
                  ),
                ),
                onPressed: _allImagesValid && !_running
                    ? () => _runExamination()
                    : null,
                icon: const Icon(Icons.play_arrow_rounded, size: 18),
                label: const Text('Run Combined Examination'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
