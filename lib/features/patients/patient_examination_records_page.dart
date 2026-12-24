import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../core/database/database.dart';
import '../../core/database/repositories/examination_archive_repository.dart';
import '../../core/database/repositories/patient_repository.dart';
import '../../core/services/multi_model_examination_service.dart'
    show mixedExaminationType;
import '../../core/theme/wisteria_theme.dart';
import '../examinations/create_examination_page.dart';
import '../examinations/examination_details_page.dart';
import '../shared/wisteria_page_route.dart';
import '../shared/wisteria_tooltip.dart';

part 'examination_worklist.dart';
part 'examination_preview.dart';

String _two(int value) => value.toString().padLeft(2, '0');
String _date(DateTime d) => '${_two(d.day)}/${_two(d.month)}/${d.year}';
String _time(DateTime d) => '${_two(d.hour)}:${_two(d.minute)}';
String _statusLabel(String s) =>
    s[0] + s.substring(1).toLowerCase().replaceAll('_', ' ');

extension _ArchiveStyle on WisteriaColorPalette {
  bool get dark => brightness == Brightness.dark;
  Color get paper => dark ? surfaceLow : surface;
  Color get accent => dark ? tertiary : primaryMuted;
  Color get tint =>
      dark ? primaryContainer : primaryContainer.withValues(alpha: .7);
  TextStyle get label =>
      TextStyle(fontSize: 12, color: textSecondary, height: 1.35);
  TextStyle get section =>
      TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: textPrimary);
  BoxDecoration get frame => BoxDecoration(
    color: paper,
    border: Border.all(color: border),
    borderRadius: BorderRadius.circular(4),
  );
}

class PatientExaminationRecordsPage extends StatefulWidget {
  final WisteriaDatabase database;
  final String patientId;
  const PatientExaminationRecordsPage({
    super.key,
    required this.database,
    required this.patientId,
  });

  @override
  State<PatientExaminationRecordsPage> createState() =>
      _PatientExaminationRecordsPageState();
}

enum _Action { preview, open, report }

class _PatientExaminationRecordsPageState
    extends State<PatientExaminationRecordsPage> {
  static final _whitespace = RegExp(r'\s+');
  final _search = TextEditingController();
  Patient? _patient;
  bool _loading = true,
      _error = false,
      _ascending = false,
      _collapsed = false,
      _overlay = false;
  List<ArchiveEntry> _all = [];
  List<ArchiveEntry> _filtered = [];
  List<String> _modalities = [];
  List<String> _statuses = [];
  int _completedCount = 0;
  int _pendingCount = 0;
  String? _selectedId, _modality, _status;
  DateTimeRange? _range;
  int _revision = 0;
  Animation<double>? _routeAnimation;

  @override
  void initState() {
    super.initState();
    _load(initial: true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _routeAnimation ??= ModalRoute.of(context)?.animation;
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _recomputeMatches() {
    final text = _search.text.trim().toLowerCase();
    final tokens = text.isEmpty ? const <String>[] : text.split(_whitespace);
    final range = _range;
    final source = _ascending ? _all.reversed : _all;
    _filtered = source.where((r) {
      if (_modality != null && r.modality != _modality) return false;
      if (_status != null && r.screening.status != _status) return false;
      if (range != null) {
        final day = DateUtils.dateOnly(r.exam.examinationDate);
        if (day.isBefore(range.start) || day.isAfter(range.end)) return false;
      }
      return tokens.isEmpty || tokens.every(r.searchText.contains);
    }).toList();
  }

  Future<void> _load({bool initial = false}) async {
    if (!initial) {
      setState(() {
        // Keep the existing table mounted when returning from an exam so
        // the doctor can continue at the same scroll position.
        _loading = _all.isEmpty || _error;
        _error = false;
      });
    }
    try {
      final results = await Future.wait([
        PatientRepository(widget.database).getPatientById(widget.patientId),
        ExaminationArchiveRepository(widget.database).load(widget.patientId),
      ]);
      if (initial) {
        await waitForRouteTransition(_routeAnimation);
      }
      if (!mounted) return;
      final patient = results[0] as Patient?;
      final entries = results[1] as List<ArchiveEntry>;
      final modalities = {
        ...entries.map((r) => r.modality),
        mixedExaminationType,
      }.toList()..sort();
      final statuses =
          entries.map((r) => r.screening.status).toSet().toList()..sort();
      var completed = 0;
      var pending = 0;
      for (final r in entries) {
        if (r.screening.completed) {
          completed++;
        } else if (r.screening.pending) {
          pending++;
        }
      }
      setState(() {
        _patient = patient;
        _all = entries;
        _modalities = modalities;
        _statuses = statuses;
        _completedCount = completed;
        _pendingCount = pending;
        _loading = false;
        _error = false;
        if (!modalities.contains(_modality)) _modality = null;
        if (!statuses.contains(_status)) _status = null;
        _recomputeMatches();
      });
    } catch (error, trace) {
      debugPrint('Examination archive: ${error.runtimeType}\n$trace');
      if (mounted) {
        setState(() {
          _loading = false;
          _error = true;
        });
      }
    }
  }

  Future<void> _navigate(Widget page) async {
    await Navigator.push(context, WisteriaPageRoute(page: page));
    if (mounted) await _load();
  }

  void _newExam() {
    final patient = _patient;
    if (patient != null) {
      _navigate(
        CreateExaminationPage(
          database: widget.database,
          patientId: patient.id,
          patientName: patient.name,
        ),
      );
    }
  }

  void _filter(VoidCallback update) => setState(() {
    update();
    _revision++;
    _overlay = false;
    _selectedId = null;
    _recomputeMatches();
  });

  void _clear() => _filter(() {
    _search.clear();
    _modality = null;
    _status = null;
    _range = null;
    _ascending = false;
  });

  Future<void> _pickDates() async {
    final start = _all.last.exam.examinationDate;
    final end = _all.first.exam.examinationDate;
    final chosen = await showDateRangePicker(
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
          constraints: const BoxConstraints(maxWidth: 650, maxHeight: 680),
          child: child,
        ),
      ),
    );
    if (chosen != null && mounted) _filter(() => _range = chosen);
  }

  @override
  Widget build(BuildContext context) {
    final c = WisteriaColors.of(context);
    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) {
            final compact = box.maxWidth < 700;
            final padding = compact ? 10.0 : 18.0;
            final rows = _filtered;
            final modalities = _modalities;
            final statuses = _statuses;
            final tools = Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _header(c, compact),
                if (!_loading && !_error && _patient != null && _all.isNotEmpty)
                  Padding(
                    padding: EdgeInsets.fromLTRB(padding, 12, padding, 12),
                    child: _ArchiveToolbar(
                      search: _search,
                      onSearch: () => _filter(() {}),
                      modality: _modality,
                      modalities: modalities,
                      onModality: (v) => _filter(() => _modality = v),
                      status: _status,
                      statuses: statuses,
                      onStatus: (v) => _filter(() => _status = v),
                      range: _range,
                      onDates: _pickDates,
                      ascending: _ascending,
                      onSort: () => _filter(() => _ascending = !_ascending),
                      onClear: _clear,
                    ),
                  ),
              ],
            );
            return Column(
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: box.maxHeight * .58),
                  child: SingleChildScrollView(primary: false, child: tools),
                ),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(padding, 0, padding, 12),
                    child: _loading
                        ? Center(
                            child: CircularProgressIndicator(color: c.primary),
                          )
                        : _error
                        ? _empty(
                            c,
                            'Unable to load examination records.',
                            'Retry',
                            _load,
                          )
                        : _patient == null
                        ? _empty(
                            c,
                            'Patient record not found.',
                            'Back to dashboard',
                            () => Navigator.pop(context),
                          )
                        : _all.isEmpty
                        ? _empty(
                            c,
                            'No examinations recorded.',
                            'New Examination',
                            _newExam,
                          )
                        : rows.isEmpty
                        ? _empty(
                            c,
                            'No examinations match these filters.',
                            'Clear filters',
                            _clear,
                          )
                        : _workspace(rows),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _header(WisteriaColorPalette c, bool compact) {
    final p = _patient;
    final show = p != null && !_loading && !_error;
    final create = FilledButton.icon(
      style: FilledButton.styleFrom(
        backgroundColor: c.primaryMuted,
        foregroundColor: c.textOnPrimary,
        minimumSize: const Size(0, 37),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
      onPressed: _newExam,
      icon: const Icon(Icons.add, size: 17),
      label: const Text('New Examination'),
    );
    final identity = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Examination Records',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 20,
            color: c.textPrimary,
          ),
        ),
        if (show)
          WisteriaTooltip(
            message: '${p.name} · ${p.id}',
            child: Text(
              '${p.name}   ·   ID  ${p.id}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: c.label,
            ),
          ),
      ],
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 18, 10),
      decoration: BoxDecoration(
        color: c.paper,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IconButton(
                tooltip: 'Patient Dashboard',
                onPressed: () => Navigator.pop(context),
                icon: Icon(Icons.arrow_back, size: 20, color: c.textSecondary),
              ),
              const SizedBox(width: 8),
              Expanded(child: identity),
              if (show && !compact) create,
            ],
          ),
          if (show)
            Padding(
              padding: EdgeInsets.only(left: compact ? 6 : 48, top: 9),
              child: Wrap(
                spacing: 22,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final (title, count) in [
                    ('Total', _all.length),
                    ('Completed', _completedCount),
                    ('Pending', _pendingCount),
                  ])
                    Text.rich(
                      TextSpan(
                        style: c.label,
                        children: [
                          TextSpan(text: '$count  ', style: c.section),
                          TextSpan(text: title),
                        ],
                      ),
                    ),
                  if (compact) create,
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _empty(
    WisteriaColorPalette c,
    String title,
    String label,
    VoidCallback action,
  ) => Center(
    child: SingleChildScrollView(
      primary: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(title, style: c.section),
          const SizedBox(height: 8),
          TextButton(onPressed: action, child: Text(label)),
        ],
      ),
    ),
  );

  Widget _workspace(List<ArchiveEntry> rows) {
    final selected =
        rows.where((r) => r.exam.id == _selectedId).firstOrNull ?? rows.first;
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 1220;
        final visible = wide ? !_collapsed : _overlay;
        void close() => setState(() {
          _overlay = false;
          _collapsed = true;
        });
        void action(ArchiveEntry row, _Action type) {
          switch (type) {
            case _Action.open:
              setState(() => _selectedId = row.exam.id);
              _navigate(
                ExaminationDetailsPage(
                  database: widget.database,
                  examinationId: row.exam.id,
                ),
              );
            case _Action.preview:
              setState(() {
                _selectedId = row.exam.id;
                _collapsed = false;
                _overlay = !wide;
              });
            case _Action.report:
              _showReport(context, row);
          }
        }

        final table = RepaintBoundary(
          child: _Worklist(
            key: ValueKey(_revision),
            rows: rows,
            selectedId: selected.exam.id,
            previewOpen: visible,
            onAction: action,
            onToggle: visible ? close : () => action(selected, _Action.preview),
            ascending: _ascending,
            onSort: () => _filter(() => _ascending = !_ascending),
          ),
        );
        final preview = RepaintBoundary(
          child: SizedBox(
            width: math.min(
              box.maxWidth,
              (box.maxWidth * .26).clamp(324.0, 430.0),
            ),
            child: _Preview(
              key: ValueKey(selected.exam.id),
              entry: selected,
              onClose: close,
              onAction: (a) => action(selected, a),
            ),
          ),
        );
        if (wide) {
          return Row(
            children: [
              Expanded(child: table),
              if (visible) ...[const SizedBox(width: 12), preview],
            ],
          );
        }
        return Stack(
          fit: StackFit.expand,
          children: [
            table,
            if (visible) ...[
              ModalBarrier(
                dismissible: true,
                onDismiss: close,
                color: Colors.black26,
                semanticsLabel: 'Close preview',
              ),
              Align(alignment: Alignment.centerRight, child: preview),
            ],
          ],
        );
      },
    );
  }
}
