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
  Color get violet => dark ? const Color(0xffc1adff) : const Color(0xff6546ad);
  Color get done => dark ? success : const Color(0xff087663);
  Color get waiting => dark ? warning : const Color(0xff915d14);

  TextStyle get heading =>
      TextStyle(color: textPrimary, fontSize: 15, fontWeight: FontWeight.w700);
  TextStyle get label =>
      TextStyle(color: textSecondary, fontSize: 12, height: 1.35);
  BoxDecoration get frame => BoxDecoration(
    color: panel,
    borderRadius: BorderRadius.circular(5),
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
  bool _loading = true, _error = false;
  String? _category, _statusFilter, _focus, _model;
  DateTimeRange? _range;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final patient = await PatientRepository(
        widget.database,
      ).getPatientById(widget.patientId);
      final data = await PatientAnalyticsRepository(
        widget.database,
      ).load(widget.patientId);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = false;
        _patient = patient;
        _all = data;
        if (!data.any((s) => s.category == _category)) _category = null;
        if (!data.any((s) => s.status == _statusFilter)) _statusFilter = null;
        if (data.isEmpty) _range = null;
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
                  horizontal: 18,
                  vertical: 9,
                ),
                child: Row(
                  children: [
                    const WisteriaBackButton(label: 'Patient Dashboard'),
                    if (MediaQuery.sizeOf(context).width > 500) ...[
                      Container(
                        width: 1,
                        height: 18,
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
                    ],
                  ],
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
    final data = _all.where(_matches).toList();
    final groups = <String, List<Screening>>{};
    for (final row in data) {
      (groups[row.category] ??= []).add(row);
    }
    final categories = groups.keys.toList()
      ..sort((a, b) => groups[b]!.length.compareTo(groups[a]!.length));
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
    final available = _all.map((s) => s.category).toSet().toList()..sort();
    final statuses = _all.map((s) => s.status).toSet().toList()..sort();
    final pending = data.where((s) => s.pending).length;
    final metrics = [
      ('Total examinations', data.length, Icons.assignment_outlined, c.violet),
      (
        'Completed examinations',
        data.where((s) => s.completed).length,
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
          _History(
            data: data,
            onView: (row) => _open(
              ExaminationDetailsPage(
                database: widget.database,
                examinationId: row.exam.id,
              ),
            ),
          ),
        ],
      ],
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
    return Wrap(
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
                fontSize: 21,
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
