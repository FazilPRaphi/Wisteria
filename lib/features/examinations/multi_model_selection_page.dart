import 'package:flutter/material.dart';

import '../../core/database/database.dart';
import '../../core/services/multi_model_examination_service.dart';
import '../../core/theme/wisteria_theme.dart';
import '../shared/wisteria_back_button.dart';
import '../shared/wisteria_page_route.dart';
import 'multi_model_examination_page.dart';

/// Dedicated model selection page for Multi-Model Examinations.
///
/// Dynamically lists all models registered in Wisteria's model registry
/// (`medical_models`) so future models appear automatically once installed.
class MultiModelSelectionPage extends StatefulWidget {
  final WisteriaDatabase database;
  final String patientId;
  final String patientName;
  final ModelInferenceRunner? inferenceRunner;

  const MultiModelSelectionPage({
    super.key,
    required this.database,
    required this.patientId,
    required this.patientName,
    this.inferenceRunner,
  });

  @override
  State<MultiModelSelectionPage> createState() =>
      _MultiModelSelectionPageState();
}

class _MultiModelSelectionPageState extends State<MultiModelSelectionPage> {
  late final MultiModelExaminationService _service;
  List<RegisteredExamModel> _models = [];
  final Set<String> _selectedIds = {};
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _service = MultiModelExaminationService(
      widget.database,
      runner: widget.inferenceRunner,
    );
    _loadModels();
  }

  Future<void> _loadModels() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final entries = await _service.loadRegisteredModels();
      if (!mounted) return;
      setState(() {
        _models = entries;
        _selectedIds.removeWhere(
          (id) => !entries.any((e) => e.model.id == id && e.isOperational),
        );
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Unable to load registered models: $e';
        _loading = false;
      });
    }
  }

  void _toggleModel(RegisteredExamModel entry) {
    if (!entry.isOperational) return;
    setState(() {
      if (_selectedIds.contains(entry.model.id)) {
        _selectedIds.remove(entry.model.id);
      } else {
        _selectedIds.add(entry.model.id);
      }
    });
  }

  Future<void> _continue() async {
    final chosen = _models
        .where((e) => _selectedIds.contains(e.model.id) && e.isOperational)
        .toList();
    if (chosen.length < 2) return;
    final saved = await Navigator.push<bool>(
      context,
      WisteriaPageRoute(
        page: MultiModelExaminationPage(
          database: widget.database,
          patientId: widget.patientId,
          patientName: widget.patientName,
          selectedModels: chosen,
          inferenceRunner: widget.inferenceRunner,
        ),
      ),
    );
    if (saved == true && mounted) {
      Navigator.pop(context, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = WisteriaColors.of(context);
    final canContinue = _selectedIds.length >= 2;
    final operationalCount = _models.where((m) => m.isOperational).length;

    return Scaffold(
      backgroundColor: colors.background,
      body: SafeArea(
        child: Column(
          children: [
            _buildTopBar(colors),
            Expanded(
              child: _loading
                  ? Center(
                      child: CircularProgressIndicator(color: colors.primary),
                    )
                  : _error != null
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _error!,
                            style: TextStyle(color: colors.error, fontSize: 13),
                          ),
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                            onPressed: _loadModels,
                            icon: const Icon(Icons.refresh, size: 16),
                            label: const Text('Retry'),
                          ),
                        ],
                      ),
                    )
                  : SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(28, 22, 28, 28),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1080),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _buildHeader(colors, operationalCount),
                              const SizedBox(height: 20),
                              if (_models.isEmpty)
                                _buildEmpty(colors)
                              else
                                for (final (index, entry) in _models.indexed) ...[
                                  if (index > 0) const SizedBox(height: 12),
                                  _buildModelCard(colors, entry),
                                ],
                            ],
                          ),
                        ),
                      ),
                    ),
            ),
            _buildBottomBar(colors, canContinue),
          ],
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
                label: showTitle ? 'Specialties' : 'Back',
                onTap: () => Navigator.of(context).pop(),
              ),
              if (showTitle) ...[
                const SizedBox(width: 16),
                Container(height: 18, width: 1, color: colors.border),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    'Multi-Model Examination · Select Models',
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
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.person_outline_rounded,
                      size: 15,
                      color: colors.primary,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '${widget.patientName} · ${widget.patientId}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: colors.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildHeader(WisteriaColorPalette colors, int operationalCount) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: colors.primary.withValues(alpha: 0.12),
            border: Border.all(color: colors.primary.withValues(alpha: 0.3)),
          ),
          child: Icon(Icons.layers_rounded, color: colors.primary, size: 22),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Select Models to Combine',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: colors.textPrimary,
                  letterSpacing: -0.3,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Choose at least two installed, operational models from the local registry '
                '($operationalCount available). Each model retains its own image, preprocessing, '
                'classification labels, and confidence scores.',
                style: TextStyle(
                  fontSize: 13,
                  color: colors.textSecondary,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildEmpty(WisteriaColorPalette colors) {
    return Container(
      padding: const EdgeInsets.all(32),
      decoration: BoxDecoration(
        color: colors.surfaceLow,
        border: Border.all(color: colors.border),
      ),
      child: Column(
        children: [
          Icon(Icons.layers_clear_outlined, size: 36, color: colors.textMuted),
          const SizedBox(height: 10),
          Text(
            'No medical AI models are registered',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: colors.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Install and synchronize at least two models in Doctor & System > Models.',
            style: TextStyle(fontSize: 12.5, color: colors.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _buildModelCard(
    WisteriaColorPalette colors,
    RegisteredExamModel entry,
  ) {
    final enabled = entry.isOperational;
    final selected = _selectedIds.contains(entry.model.id);
    final statusColor = enabled
        ? (colors.brightness == Brightness.dark
              ? colors.success
              : const Color(0xFF087663))
        : colors.textMuted;

    return Material(
      color: selected ? colors.primaryContainer : colors.surfaceLow,
      shape: RoundedRectangleBorder(
        side: BorderSide(
          color: selected ? colors.primary : colors.border,
          width: selected ? 1.5 : 1,
        ),
      ),
      child: InkWell(
        key: ValueKey('multi-model-option-${entry.model.id}'),
        onTap: enabled ? () => _toggleModel(entry) : null,
        hoverColor: colors.primary.withValues(alpha: 0.06),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Checkbox(
                value: selected,
                onChanged: enabled ? (_) => _toggleModel(entry) : null,
                activeColor: colors.primaryMuted,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Opacity(
                  opacity: enabled ? 1.0 : 0.62,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            entry.model.name,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: colors.textPrimary,
                            ),
                          ),
                          _badge(colors, entry.modality, colors.primary),
                          _badge(
                            colors,
                            entry.availabilityLabel,
                            statusColor,
                          ),
                          if (entry.isExperimental)
                            _badge(
                              colors,
                              'Experimental',
                              colors.warning,
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        entry.description,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: colors.textSecondary,
                          height: 1.4,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Task: ${entry.model.task}  ·  Version: ${entry.versionLabel}  ·  Runtime: ${entry.model.runtime}',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: colors.textMuted,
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
    );
  }

  Widget _badge(WisteriaColorPalette colors, String text, Color color) {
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

  Widget _buildBottomBar(WisteriaColorPalette colors, bool canContinue) {
    final count = _selectedIds.length;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
      decoration: BoxDecoration(
        color: colors.surfaceLow,
        border: Border(top: BorderSide(color: colors.border)),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1080),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  count < 2
                      ? '$count selected · Minimum 2 models required'
                      : '$count models selected · Ready to configure images',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: canContinue ? colors.primary : colors.textSecondary,
                  ),
                ),
              ),
              FilledButton.icon(
                key: const ValueKey('multi-model-continue'),
                style: FilledButton.styleFrom(
                  backgroundColor: colors.primaryMuted,
                  foregroundColor: colors.textOnPrimary,
                  shape: const RoundedRectangleBorder(),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 13,
                  ),
                ),
                onPressed: canContinue ? _continue : null,
                icon: const Icon(Icons.arrow_forward_rounded, size: 17),
                label: const Text('Continue'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
