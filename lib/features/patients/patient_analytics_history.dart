part of 'patient_analytics_page.dart';

class _PatientAnalyticsHistoryPage extends StatelessWidget {
  final String patientName;
  final String patientId;
  final List<Screening> data;
  final String filterSummary;
  final ValueChanged<Screening> onView;

  const _PatientAnalyticsHistoryPage({
    required this.patientName,
    required this.patientId,
    required this.data,
    required this.filterSummary,
    required this.onView,
  });

  @override
  Widget build(BuildContext context) {
    final c = WisteriaColors.of(context);
    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        child: DefaultTextStyle.merge(
          style: TextStyle(fontSize: 13, color: c.textPrimary),
          child: Column(
            children: [
              Container(
                color: c.panel,
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    const WisteriaBackButton(label: 'Patient Analytics'),
                    Container(
                      width: 1,
                      height: 20,
                      color: c.border,
                      margin: const EdgeInsets.symmetric(horizontal: 16),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Examination History',
                            style: c.heading,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            '$patientName  ·  ID $patientId  ·  $filterSummary',
                            style: c.label.copyWith(fontSize: 11.5),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: c.border),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(22, 16, 22, 24),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1320),
                      child: _History(
                        data: data,
                        onView: onView,
                      ),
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
}

/// Keep wide clinical tables and dense plots scrollable independently of
/// the page's vertical scrollbar, including on a mouse-only workstation.
class _HorizontalViewport extends StatefulWidget {
  final Widget child;
  const _HorizontalViewport({required this.child});
  @override
  State<_HorizontalViewport> createState() => _HorizontalViewportState();
}

class _HorizontalViewportState extends State<_HorizontalViewport> {
  final _controller = ScrollController();
  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ScrollConfiguration(
    behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
    child: Scrollbar(
      controller: _controller,
      thumbVisibility: true,
      interactive: true,
      child: SingleChildScrollView(
        controller: _controller,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.only(bottom: 8),
        child: widget.child,
      ),
    ),
  );
}

class _History extends StatefulWidget {
  final List<Screening> data;
  final ValueChanged<Screening> onView;
  const _History({required this.data, required this.onView});
  @override
  State<_History> createState() => _HistoryState();
}

class _HistoryState extends State<_History> {
  static const _limit = 12;
  static const _columns = [
    ('Examination date', 17),
    ('Screening category', 18),
    ('Medical model', 23),
    ('AI prediction', 16),
    ('Confidence', 13),
    ('Status', 12),
    ('Action', 8),
  ];
  int _sort = 0, _page = 0;
  bool _ascending = false;
  late List<Screening> _sorted;

  @override
  void initState() {
    super.initState();
    _resort();
  }

  @override
  void didUpdateWidget(_History oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.data, oldWidget.data)) {
      final changed =
          widget.data.length != oldWidget.data.length ||
          widget.data.indexed.any((item) => item.$2 != oldWidget.data[item.$1]);
      if (changed) {
        _page = 0;
        _resort();
      }
    }
  }

  void _resort() {
    _sorted = widget.data.toList()..sort(_compare);
  }

  int _compare(Screening a, Screening b) {
    final diff = switch (_sort) {
      1 => a.category.compareTo(b.category),
      2 => (a.model ?? '').compareTo(b.model ?? ''),
      3 => a.classification.compareTo(b.classification),
      4 => (a.confidence ?? -1).compareTo(b.confidence ?? -1),
      5 => a.status.compareTo(b.status),
      _ => a.exam.examinationDate.compareTo(b.exam.examinationDate),
    };
    if (diff == 0) {
      return b.exam.examinationDate.compareTo(a.exam.examinationDate);
    }
    return _ascending ? diff : -diff;
  }

  @override
  Widget build(BuildContext context) {
    final c = WisteriaColors.of(context);
    final rows = _sorted;
    final start = _page * _limit;
    final end = math.min(rows.length, start + _limit);
    return Container(
      decoration: c.frame,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              runSpacing: 5,
              spacing: 10,
              children: [
                Text('Examination history', style: c.heading),
                Text(
                  'Latest run per exam   ·   AI predictions require clinician review',
                  style: c.label,
                ),
              ],
            ),
          ),
          if (rows.isEmpty)
            Padding(
              padding: const EdgeInsets.all(26),
              child: Text(
                'No examinations match these filters. Adjust the dates, category or status.',
                textAlign: TextAlign.center,
                style: c.label,
              ),
            )
          else ...[
            LayoutBuilder(
              builder: (context, box) => _HorizontalViewport(
                child: SizedBox(
                  width: math.max(
                    box.maxWidth,
                    970 * MediaQuery.textScalerOf(context).scale(13) / 13,
                  ),
                  child: Column(
                    children: [
                      Material(
                        color: c.dark ? c.surfaceContainer : c.surfaceLow,
                        child: Row(
                          children: [
                            for (final (i, col) in _columns.indexed)
                              Expanded(
                                flex: col.$2,
                                child: InkWell(
                                  onTap: i == 6
                                      ? null
                                      : () => setState(() {
                                          _ascending = _sort == i
                                              ? !_ascending
                                              : true;
                                          _sort = i;
                                          _page = 0;
                                          _resort();
                                        }),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 10,
                                    ),
                                    child: Row(
                                      children: [
                                        Flexible(
                                          child: Text(
                                            col.$1,
                                            style: c.label.copyWith(
                                              fontWeight: FontWeight.w600,
                                              color: i == _sort
                                                  ? c.violet
                                                  : c.textSecondary,
                                            ),
                                          ),
                                        ),
                                        if (i != 6) ...[
                                          const SizedBox(width: 4),
                                          Icon(
                                            i != _sort
                                                ? Icons.unfold_more
                                                : _ascending
                                                ? Icons.arrow_upward
                                                : Icons.arrow_downward,
                                            size: 14,
                                            color: i == _sort
                                                ? c.violet
                                                : c.textMuted,
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      for (final row in rows.getRange(start, end)) _row(c, row),
                    ],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 10, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${start + 1}–$end of ${rows.length} examinations',
                      style: c.label,
                    ),
                  ),
                  if (rows.length > _limit) ...[
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: 'Previous page',
                      onPressed: start > 0
                          ? () => setState(() => _page--)
                          : null,
                      icon: const Icon(Icons.chevron_left, size: 18),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: 'Next page',
                      onPressed: end < rows.length
                          ? () => setState(() => _page++)
                          : null,
                      icon: const Icon(Icons.chevron_right, size: 18),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _row(WisteriaColorPalette c, Screening row) {
    final date = row.exam.examinationDate;
    final statusColor = row.completed
        ? c.done
        : row.pending
        ? c.waiting
        : c.textSecondary;
    Widget cell(String text, {Color? color}) => WisteriaTooltip(
      message: text,
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 12.5, color: color ?? c.textPrimary),
      ),
    );
    final content = [
      cell('${_date(date)}  ${_time(date)}'),
      cell(row.category),
      cell(
        [row.model ?? '—', if (row.version != null) row.version!].join(' · '),
      ),
      cell(
        row.classification,
        color: row.prediction != null ? c.violet : c.textSecondary,
      ),
      cell(row.confidenceLabel),
      Row(
        children: [
          Icon(
            row.completed
                ? Icons.check_circle_outline
                : row.pending
                ? Icons.schedule
                : Icons.info_outline,
            size: 14,
            color: statusColor,
          ),
          const SizedBox(width: 5),
          Expanded(child: cell(_status(row.status), color: statusColor)),
        ],
      ),
      Row(
        children: [
          Flexible(
            child: Text(
              'View',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: c.violet,
              ),
            ),
          ),
          const SizedBox(width: 4),
          Icon(Icons.arrow_outward, size: 14, color: c.violet),
        ],
      ),
    ];
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: ValueKey('exam-${row.exam.id}'),
        onTap: () => widget.onView(row),
        hoverColor: c.violet.withValues(alpha: .07),
        child: Container(
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: c.borderSubtle)),
          ),
          child: Row(
            children: [
              for (final (i, child) in content.indexed)
                Expanded(
                  flex: _columns[i].$2,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 12,
                    ),
                    child: child,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
