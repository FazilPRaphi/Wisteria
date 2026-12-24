import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../../core/database/database.dart';
import '../../core/database/repositories/patient_analytics_repository.dart';
import '../../core/database/repositories/patient_repository.dart';
import '../../core/theme/wisteria_theme.dart';
import '../examinations/create_examination_page.dart';
import '../examinations/examination_details_page.dart';
import '../shared/wisteria_back_button.dart';
import '../shared/wisteria_page_route.dart';
import '../shared/wisteria_tooltip.dart';

part 'patient_analytics_charts.dart';
part 'patient_analytics_history.dart';

String _date(DateTime d) => '${_two(d.day)}/${_two(d.month)}/${d.year}';
String _two(int n) => n.toString().padLeft(2, '0');
String _time(DateTime d) => '${_two(d.hour)}:${_two(d.minute)}';
String _status(String value) =>
    value[0] + value.substring(1).toLowerCase().replaceAll('_', ' ');

extension _AnalyticsColors on WisteriaColorPalette {
  bool get dark => brightness == Brightness.dark;
  Color get panel => dark ? surfaceLow : surface;
  Color get violet => dark ? tertiary : primaryMuted;
  Color get done => dark ? success : const Color(0xff087663);
  Color get waiting => dark ? warning : const Color(0xff915d14);

  TextStyle get heading =>
      TextStyle(color: textPrimary, fontSize: 15, fontWeight: FontWeight.w700);
  TextStyle get label =>
      TextStyle(color: textSecondary, fontSize: 12, height: 1.35);
  BoxDecoration get frame => BoxDecoration(
    color: panel,
    border: Border.all(color: border),
  );
}

class PatientAnalyticsPage extends StatefulWidget {
  final WisteriaDatabase database;
  final String patientId;
  const PatientAnalyticsPage({
    super.key,
    required this.database,
    required this.patientId,
  });
  @override
  State<PatientAnalyticsPage> createState() => _PatientAnalyticsPageState();
}

class _PatientAnalyticsPageState extends State<PatientAnalyticsPage> {
  Patient? _patient;
  List<Screening> _all = [];
  List<String> _available = [];
  List<String> _statuses = [];
  List<Screening> _filtered = [];
  Map<String, List<Screening>> _groups = {};
  List<String> _categories = [];
  int _completedCount = 0;
  int _pendingCount = 0;
  bool _loading = true, _error = false;
  String? _category, _statusFilter, _focus, _model;
  DateTimeRange? _range;
  Animation<double>? _routeAnimation;

  @override
  void initState() {
    super.initState();
    _load(waitForTransition: true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _routeAnimation ??= ModalRoute.of(context)?.animation;
  }

  void _recomputeFiltered() {
    final data = _all.where(_matches).toList();
    final groups = <String, List<Screening>>{};
    var completed = 0;
    var pending = 0;
    for (final row in data) {
      (groups[row.category] ??= []).add(row);
      if (row.completed) {
        completed++;
      } else if (row.pending) {
        pending++;
      }
    }
    final categories = groups.keys.toList()
      ..sort((a, b) => groups[b]!.length.compareTo(groups[a]!.length));
    _filtered = data;
    _groups = groups;
    _categories = categories;
    _completedCount = completed;
    _pendingCount = pending;
  }

  Future<void> _load({bool waitForTransition = false}) async {
    try {
      final results = await Future.wait([
        PatientRepository(widget.database).getPatientById(widget.patientId),
        PatientAnalyticsRepository(
          widget.database,
        ).load(widget.patientId, includeMuraScores: false),
      ]);
      if (waitForTransition) {
        await waitForRouteTransition(_routeAnimation);
      }
      if (!mounted) return;
      final patient = results[0] as Patient?;
      final data = results[1] as List<Screening>;
      final available = data.map((s) => s.category).toSet().toList()..sort();
      final statuses = data.map((s) => s.status).toSet().toList()..sort();
      setState(() {
        _loading = false;
        _error = false;
        _patient = patient;
        _all = data;
        _available = available;
        _statuses = statuses;
        if (!available.contains(_category)) _category = null;
        if (!statuses.contains(_statusFilter)) _statusFilter = null;
        if (data.isEmpty) _range = null;
        _recomputeFiltered();
      });
    } catch (error, stack) {
      debugPrint('Analytics load failed: ${error.runtimeType}\n$stack');
      if (mounted) {
        setState(() {
          _loading = false;
          _error = true;
        });
      }
    }
  }

  Future<void> _open(Widget page) async {
    await Navigator.push(context, WisteriaPageRoute(page: page));
    if (mounted) await _load();
  }

  void _filter(VoidCallback change) => setState(() {
    change();
    _focus = null;
    _model = null;
    _recomputeFiltered();
  });

  Future<void> _dates() async {
    final start = _all.last.exam.examinationDate;
    final end = _all.first.exam.examinationDate;
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(
        math.min(start.year, _range?.start.year ?? start.year),
      ),
      lastDate: DateTime(
        math.max(end.year, _range?.end.year ?? end.year),
        12,
        31,
      ),
      initialDateRange: _range,
      helpText: 'Examination dates',
      saveText: 'Apply',
      builder: (context, child) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640, maxHeight: 680),
          child: child,
        ),
      ),
    );
    if (mounted && range != null) _filter(() => _range = range);
  }

  bool _matches(Screening s) {
    final day = DateUtils.dateOnly(s.exam.examinationDate);
    final range = _range;
    return (_category == null || s.category == _category) &&
        (_statusFilter == null || s.status == _statusFilter) &&
        (range == null ||
            (!day.isBefore(range.start) && !day.isAfter(range.end)));
  }

  Future<void> _openHistorySubPage() async {
    final filterParts = [
      if (_category != null) _category!,
      if (_statusFilter != null) _status(_statusFilter!),
      if (_range != null) '${_date(_range!.start)} – ${_date(_range!.end)}',
    ];
    await Navigator.push(
      context,
      WisteriaPageRoute(
        page: _PatientAnalyticsHistoryPage(
          patientName: _patient?.name ?? 'Patient',
          patientId: widget.patientId,
          data: _filtered,
          filterSummary: filterParts.isEmpty
              ? 'All examinations'
              : filterParts.join('  ·  '),
          onView: (row) => _open(
            ExaminationDetailsPage(
              database: widget.database,
              examinationId: row.exam.id,
            ),
          ),
        ),
      ),
    );
  }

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
                child: LayoutBuilder(
                  builder: (context, barBox) {
                    final showTitle = barBox.maxWidth > 560;
                    final fullButton = barBox.maxWidth > 640;
                    return Row(
                      children: [
                        WisteriaBackButton(
                          label: showTitle ? 'Patient Dashboard' : 'Back',
                        ),
                        if (showTitle) ...[
                          Container(
                            width: 1,
                            height: 20,
                            color: c.border,
                            margin: const EdgeInsets.symmetric(horizontal: 16),
                          ),
                          Expanded(
                            child: Text(
                              'Patient Analytics & Clinical Insights',
                              style: c.heading,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ] else
                          const Spacer(),
                        if (!_loading && !_error && _all.isNotEmpty)
                          Flexible(
                            flex: 0,
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: c.violet,
                                side: BorderSide(color: c.border),
                                shape: const RoundedRectangleBorder(),
                                minimumSize: const Size(0, 36),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                              ),
                              onPressed: _openHistorySubPage,
                              icon: const Icon(
                                Icons.list_alt_outlined,
                                size: 16,
                              ),
                              label: Text(
                                fullButton ? 'Examination History' : 'History',
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12.5),
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
              Divider(height: 1, color: c.border),
              Expanded(
                child: _loading
                    ? Center(child: CircularProgressIndicator(color: c.violet))
                    : _error
                    ? Center(
                        child: TextButton.icon(
                          onPressed: _load,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Unable to load records. Retry'),
                        ),
                      )
                    : LayoutBuilder(
                        builder: (context, box) => SingleChildScrollView(
                          padding: EdgeInsets.fromLTRB(
                            box.maxWidth < 700 ? 12 : 22,
                            14,
                            box.maxWidth < 700 ? 12 : 22,
                            24,
                          ),
                          child: _dashboard(c),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _dashboard(WisteriaColorPalette c) {
    final data = _filtered;
    final groups = _groups;
    final categories = _categories;
    final focus = groups.containsKey(_focus)
        ? _focus
        : categories
                  .where((k) => groups[k]!.any((s) => s.confidence != null))
                  .firstOrNull ??
              categories.firstOrNull;
    final series = groups[focus] ?? <Screening>[];
    final models = {
      for (final s in series)
        if (s.modelId != null) s.modelId!: s.model!,
    };
    final model = models.containsKey(_model)
        ? _model
        : series.where((s) => s.confidence != null).firstOrNull?.modelId ??
              models.keys.firstOrNull;
    final available = _available;
    final statuses = _statuses;
    final pending = _pendingCount;
    final metrics = [
      ('Total examinations', data.length, Icons.assignment_outlined, c.violet),
      (
        'Completed examinations',
        _completedCount,
        Icons.task_alt,
        c.done,
      ),
      ('Pending examinations', pending, Icons.schedule_outlined, c.waiting),
      (
        'Screening categories',
        groups.length,
        Icons.grid_view_outlined,
        c.violet,
      ),
    ];
    void select(String label) => setState(() {
      _focus = label;
      _model = null;
    });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(c),
        const SizedBox(height: 14),
        LayoutBuilder(
          builder: (context, box) {
            final columns = box.maxWidth >= 890
                ? 4
                : box.maxWidth >= 420
                ? 2
                : 1;
            return Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final (title, value, icon, color) in metrics)
                  Container(
                    width: (box.maxWidth - 10 * (columns - 1)) / columns,
                    decoration: c.frame,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Text(
                          '$value',
                          style: TextStyle(
                            fontSize: 25,
                            fontWeight: FontWeight.w700,
                            color: c.textPrimary,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            title,
                            style: c.label.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        Icon(icon, color: color, size: 18),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 12),
        if (_all.isEmpty)
          Container(
            decoration: c.frame,
            padding: const EdgeInsets.all(32),
            child: Column(
              children: [
                Text('No examinations recorded', style: c.heading),
                const SizedBox(height: 12),
                if (_patient != null)
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: c.violet,
                      foregroundColor: c.panel,
                    ),
                    icon: const Icon(Icons.add, size: 17),
                    label: const Text('Begin first examination'),
                    onPressed: () => _open(
                      CreateExaminationPage(
                        database: widget.database,
                        patientId: widget.patientId,
                        patientName: _patient!.name,
                      ),
                    ),
                  ),
              ],
            ),
          )
        else ...[
          Container(
            decoration: c.frame,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 10,
              runSpacing: 8,
              children: [
                Icon(
                  Icons.filter_alt_outlined,
                  size: 18,
                  color: c.textSecondary,
                ),
                _Choice(
                  title: 'Screening category',
                  width: 218,
                  value: _category ?? '',
                  items: {
                    '': 'All screening categories',
                    for (final v in available) v: v,
                  },
                  onChange: (v) =>
                      _filter(() => _category = v.isEmpty ? null : v),
                ),
                OutlinedButton.icon(
                  onPressed: _dates,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: c.textPrimary,
                    side: BorderSide(color: c.border),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(4),
                    ),
                    minimumSize: const Size(0, 36),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    textStyle: Theme.of(
                      context,
                    ).textTheme.labelLarge?.copyWith(fontSize: 13),
                  ),
                  icon: Icon(
                    Icons.date_range_outlined,
                    size: 16,
                    color: c.textSecondary,
                  ),
                  label: Text(
                    _range == null
                        ? 'All dates'
                        : '${_date(_range!.start)} – ${_date(_range!.end)}',
                  ),
                ),
                _Choice(
                  title: 'Examination status',
                  width: 160,
                  value: _statusFilter ?? '',
                  items: {
                    '': 'All statuses',
                    for (final v in statuses) v: _status(v),
                  },
                  onChange: (v) =>
                      _filter(() => _statusFilter = v.isEmpty ? null : v),
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: c.violet,
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () => _filter(() {
                    _category = null;
                    _statusFilter = null;
                    _range = null;
                  }),
                  icon: const Icon(Icons.restart_alt, size: 17),
                  label: const Text('Reset filters'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (focus != null) ...[
            LayoutBuilder(
              builder: (context, box) {
                final side = box.maxWidth >= 990;
                final leftWidth = side
                    ? math.max(454.0, box.maxWidth * .41)
                    : box.maxWidth;
                final narrow = leftWidth < 425;
                final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
                final height =
                    306.0 +
                    math.max(0, categories.length.clamp(0, 7) - 5) * 30 +
                    math.max(0.0, scale - 1) * 150;
                final distribution = SizedBox(
                  width: leftWidth,
                  height: height + (narrow ? 180 : 0),
                  child: _Distribution(
                    categories: categories,
                    counts: groups.map((k, v) => MapEntry(k, v.length)),
                    total: data.length,
                    selected: focus,
                    onSelect: select,
                    stacked: narrow,
                    colors: {
                      for (final k in categories)
                        k: _color(c, available.indexOf(k)),
                    },
                  ),
                );
                final plot = SizedBox(
                  height: height + (box.maxWidth < 570 ? 88 : 0),
                  child: _Confidence(
                    points: series.reversed
                        .where(
                          (s) => s.modelId == model && s.confidence != null,
                        )
                        .toList(),
                    categories: categories,
                    selected: focus,
                    onSelect: select,
                    models: models,
                    model: model,
                    onModel: (v) => setState(() => _model = v),
                  ),
                );
                return side
                    ? Row(
                        children: [
                          distribution,
                          const SizedBox(width: 12),
                          Expanded(child: plot),
                        ],
                      )
                    : Column(
                        children: [
                          distribution,
                          const SizedBox(height: 12),
                          plot,
                        ],
                      );
              },
            ),
            const SizedBox(height: 12),
          ],
          _historyPreviewCard(c, data),
        ],
      ],
    );
  }

  Widget _historyPreviewCard(WisteriaColorPalette c, List<Screening> data) {
    final preview = data.take(3).toList();
    return Container(
      decoration: c.frame,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Examination history', style: c.heading),
                    Text(
                      data.isEmpty
                          ? 'No examinations match these filters.'
                          : 'Showing ${preview.length} of ${data.length} recent examinations',
                      style: c.label,
                    ),
                  ],
                ),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: c.primaryMuted,
                    foregroundColor: c.textOnPrimary,
                    shape: const RoundedRectangleBorder(),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                  ),
                  onPressed: _openHistorySubPage,
                  icon: const Icon(Icons.open_in_new, size: 15),
                  label: const Text(
                    'View full history',
                    style: TextStyle(fontSize: 12.5),
                  ),
                ),
              ],
            ),
          ),
          if (preview.isNotEmpty) ...[
            Divider(height: 1, color: c.border),
            for (final (i, row) in preview.indexed) ...[
              if (i > 0) Divider(height: 1, color: c.borderSubtle),
              InkWell(
                onTap: () => _open(
                  ExaminationDetailsPage(
                    database: widget.database,
                    examinationId: row.exam.id,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 11,
                  ),
                  child: LayoutBuilder(
                    builder: (context, rowBox) {
                      final compact = rowBox.maxWidth < 520;
                      if (compact) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    row.category,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: c.textPrimary,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                Icon(
                                  Icons.chevron_right,
                                  size: 17,
                                  color: c.violet,
                                ),
                              ],
                            ),
                            const SizedBox(height: 3),
                            Wrap(
                              spacing: 12,
                              runSpacing: 2,
                              children: [
                                Text(
                                  '${_date(row.exam.examinationDate)}  ${_time(row.exam.examinationDate)}',
                                  style: c.label,
                                ),
                                Text(
                                  row.classification,
                                  style: c.label.copyWith(
                                    color: row.prediction != null
                                        ? c.violet
                                        : c.textSecondary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Text(
                                  row.confidenceLabel,
                                  style: c.label.copyWith(color: c.textPrimary),
                                ),
                              ],
                            ),
                          ],
                        );
                      }
                      return Row(
                        children: [
                          SizedBox(
                            width: 128,
                            child: Text(
                              '${_date(row.exam.examinationDate)}  ${_time(row.exam.examinationDate)}',
                              style: c.label.copyWith(color: c.textPrimary),
                            ),
                          ),
                          Expanded(
                            child: Text(
                              row.category,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: c.textPrimary,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Text(
                            row.classification,
                            style: c.label.copyWith(
                              color: row.prediction != null
                                  ? c.violet
                                  : c.textSecondary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 12),
                          SizedBox(
                            width: 56,
                            child: Text(
                              row.confidenceLabel,
                              textAlign: TextAlign.end,
                              style: c.label.copyWith(color: c.textPrimary),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Icon(Icons.chevron_right, size: 17, color: c.violet),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _header(WisteriaColorPalette c) {
    final p = _patient;
    final latest = _all.firstOrNull;
    final dob = p?.dateOfBirth;
    final now = DateTime.now();
    final age = dob != null && !dob.isAfter(now)
        ? now.year -
              dob.year -
              (DateTime(now.year, dob.month, dob.day).isAfter(now) ? 1 : 0)
        : p?.age;
    Widget field(String label, String value, {Color? color}) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: c.label),
        const SizedBox(height: 3),
        Text(
          value,
          style: TextStyle(
            fontWeight: FontWeight.w600,
            color: color ?? c.textPrimary,
          ),
        ),
      ],
    );
    return Container(
      decoration: c.frame,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      child: Wrap(
        spacing: 32,
        runSpacing: 12,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                p?.name ?? 'Patient',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: c.textPrimary,
                ),
              ),
              SelectableText('ID  ${widget.patientId}', style: c.label),
            ],
          ),
          if (age != null) field('Age', '$age years'),
          if (p?.bloodGroup?.trim().isNotEmpty == true)
            field('Blood group', p!.bloodGroup!),
          if (latest != null) ...[
            field('Latest examination', _date(latest.exam.examinationDate)),
            field(
              'Latest status',
              _status(latest.status),
              color: latest.completed
                  ? c.done
                  : latest.pending
                  ? c.waiting
                  : null,
            ),
          ],
        ],
      ),
    );
  }
}

class _Choice extends StatelessWidget {
  final String title, value;
  final Map<String, String> items;
  final ValueChanged<String> onChange;
  final double width;
  const _Choice({
    required this.title,
    required this.value,
    required this.items,
    required this.onChange,
    required this.width,
  });

  @override
  Widget build(BuildContext context) {
    final c = WisteriaColors.of(context);
    return WisteriaTooltip(
      message: '$title · ${items[value]}',
      child: Container(
        width: width,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        constraints: const BoxConstraints(minHeight: 36),
        decoration: c.frame,
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            key: ValueKey(title),
            isExpanded: true,
            isDense: true,
            value: value,
            borderRadius: BorderRadius.circular(4),
            menuMaxHeight: 340,
            dropdownColor: c.panel,
            icon: Icon(Icons.expand_more, size: 17, color: c.textSecondary),
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: c.textPrimary,
            ),
            items: [
              for (final entry in items.entries)
                DropdownMenuItem(
                  value: entry.key,
                  child: Text(
                    entry.value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: (v) {
              if (v != null) onChange(v);
            },
          ),
        ),
      ),
    );
  }
}
