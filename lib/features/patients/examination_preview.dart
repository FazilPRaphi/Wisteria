part of 'patient_examination_records_page.dart';

class _Preview extends StatelessWidget {
  final ArchiveEntry entry;
  final VoidCallback onClose;
  final ValueChanged<_Action> onAction;
  const _Preview({
    super.key,
    required this.entry,
    required this.onClose,
    required this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final c = WisteriaColors.of(context);
    final s = entry.screening;
    final exam = entry.exam;
    final review = entry.review;
    final image = entry.image;
    final valueStyle = c.label.copyWith(color: c.textPrimary, fontSize: 13);
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 6),
      child: Text(text, style: c.section),
    );
    Widget field(String name, String? text) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 100, child: Text(name, style: c.label)),
          Expanded(
            child: Text(
              text?.trim().isNotEmpty == true ? text! : '—',
              style: valueStyle,
            ),
          ),
        ],
      ),
    );
    Widget block(String? text, String empty) => text?.trim().isNotEmpty == true
        ? SelectableText(text!.trim(), style: valueStyle)
        : Text(empty, style: c.label);

    return Container(
      decoration: c.frame,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 5, 4),
            child: Row(
              children: [
                Expanded(child: Text('Examination preview', style: c.section)),
                IconButton(
                  tooltip: 'Close preview',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.close, size: 17, color: c.textSecondary),
                  onPressed: onClose,
                ),
              ],
            ),
          ),
          Divider(height: 1, color: c.border),
          Expanded(
            child: SingleChildScrollView(
              primary: false,
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      Text(entry.modality, style: c.section),
                      _Status(entry),
                    ],
                  ),
                  const SizedBox(height: 6),
                  SelectableText('ID  ${exam.id}', style: c.label),
                  const SizedBox(height: 6),
                  field(
                    'Examination',
                    '${_date(exam.examinationDate)}   ${_time(exam.examinationDate)}',
                  ),
                  if (image != null) ...[
                    field(
                      'Clinical date',
                      '${_date(image.clinicalDate)}   ${_time(image.clinicalDate)}',
                    ),
                    const SizedBox(height: 8),
                    Container(
                      height: 146,
                      color: c.dark ? c.background : c.surfaceLow,
                      child: Image.file(
                        File(image.filePath),
                        fit: BoxFit.contain,
                        cacheHeight: 360,
                        semanticLabel: 'Stored clinical image',
                        errorBuilder: (context, error, trace) => Center(
                          child: Text(
                            'Local image unavailable',
                            style: c.label,
                          ),
                        ),
                      ),
                    ),
                  ] else
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        s.inputImageId == null
                            ? 'No image recorded'
                            : 'Model input image unavailable',
                        style: c.label,
                      ),
                    ),
                  field(
                    'Final report',
                    entry.hasReport
                        ? 'Available · ${entry.reportLabel}'
                        : entry.report == null
                        ? 'Not recorded'
                        : 'File unavailable',
                  ),
                  const SizedBox(height: 10),
                  Divider(height: 1, color: c.border),
                  if (entry.isMixed) ...[
                    heading('Combined models · Mixed'),
                    field(
                      'Completed runs',
                      '${entry.completedModels} / ${entry.totalModels}',
                    ),
                    if (entry.failedModels > 0)
                      field('Failed runs', '${entry.failedModels}'),
                    field(
                      'Included models',
                      entry.includedModels.isEmpty
                          ? 'Multiple models'
                          : entry.includedModels.join(', '),
                    ),
                    field('Acknowledgement', entry.acknowledgementLabel),
                    Text(
                      'Individual model predictions and confidence scores are kept separate. Open exam to review all results.',
                      style: c.label,
                    ),
                  ] else ...[
                    heading('AI findings · latest run'),
                    if (s.modelId == null)
                      Text('No model run recorded.', style: c.label)
                    else ...[
                      field(
                        'Model',
                        [s.model, s.version].whereType<String>().join(' · '),
                      ),
                      if (s.runStatus == 'SUCCESS') ...[
                        field('Prediction', s.prediction),
                        field('Confidence', s.confidenceLabel),
                        if (s.confidence != null)
                          Text(
                            'Model confidence applies only to this prediction.',
                            style: c.label,
                          ),
                      ] else
                        field('Run status', s.runStatus ?? 'No result'),
                    ],
                  ],
                  const SizedBox(height: 14),
                  Divider(height: 1, color: c.border),
                  heading('Doctor review'),
                  if (review != null) ...[
                    field('Review status', review.reviewStatus),
                    field(
                      'Reviewed',
                      '${_date(review.reviewedAt)}   ${_time(review.reviewedAt)}',
                    ),
                    block(review.finalizedAnalysis, 'No conclusion recorded.'),
                  ] else
                    Text('No doctor review recorded.', style: c.label),
                  heading('Examination notes'),
                  block(exam.doctorNotes, 'No notes recorded.'),
                ],
              ),
            ),
          ),
          Divider(height: 1, color: c.border),
          Padding(
            padding: const EdgeInsets.all(10),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: c.primaryMuted,
                    foregroundColor: c.textOnPrimary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(4),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () => onAction(_Action.open),
                  icon: Icon(
                    s.pending ? Icons.play_arrow_outlined : Icons.open_in_new,
                    size: 16,
                  ),
                  label: Text(s.pending ? 'Resume exam' : 'Open exam'),
                ),
                if (entry.hasReport)
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: c.accent,
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () => onAction(_Action.report),
                    icon: const Icon(Icons.description_outlined, size: 16),
                    label: const Text('View report'),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

Future<void> _showReport(BuildContext context, ArchiveEntry entry) async {
  final report = entry.report;
  if (report == null || !entry.hasReport) return;
  final c = WisteriaColors.of(context);
  await showDialog<void>(
    context: context,
    builder: (context) => Dialog(
      backgroundColor: c.paper,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 880, maxHeight: 900),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 12, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Final report', style: c.section),
                        Text(
                          'Exam ${entry.exam.id}   ·   ${_date(report.generatedAt)}  ${_time(report.generatedAt)}',
                          style: c.label,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close report',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: c.border),
            if (entry.hasPdf)
              Expanded(child: PdfViewer.file(report.filePath))
            else
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: SelectableText(
                    report.finalizedAnalysis,
                    style: TextStyle(
                      fontSize: 14,
                      color: c.textPrimary,
                      height: 1.6,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}
