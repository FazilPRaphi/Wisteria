import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../core/database/database.dart';
import '../../core/database/repositories/medical_document_repository.dart';
import '../../core/database/repositories/patient_repository.dart';
import '../../core/services/clinical_extraction.dart';
import '../../core/services/document_extraction.dart';
import '../../core/services/examination_context.dart';
import '../../core/theme/wisteria_theme.dart';
import '../examinations/examination_details_page.dart';
import '../shared/wisteria_page_route.dart';
import '../shared/wisteria_tooltip.dart';

part 'document_review.dart';

extension _Style on WisteriaColorPalette {
  Color get paper => brightness == Brightness.dark ? surfaceLow : surface;
  Color get accent => brightness == Brightness.dark ? tertiary : primaryMuted;
  TextStyle get heading =>
      TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: textPrimary);
  TextStyle get small =>
      TextStyle(fontSize: 12.5, height: 1.4, color: textSecondary);
  BoxDecoration get frame => BoxDecoration(
    color: paper,
    border: Border.all(color: border),
    borderRadius: BorderRadius.circular(5),
  );
  Widget sheet({required Widget child}) => Material(
    color: paper,
    shape: RoundedRectangleBorder(
      side: BorderSide(color: border),
      borderRadius: BorderRadius.circular(5),
    ),
    child: child,
  );
}

class PatientMedicalHistoryPage extends StatefulWidget {
  final WisteriaDatabase database;
  final String patientId;
  const PatientMedicalHistoryPage({
    super.key,
    required this.database,
    required this.patientId,
  });
  @override
  State<PatientMedicalHistoryPage> createState() => _HistoryState();
}

class _HistoryState extends State<PatientMedicalHistoryPage> {
  late final repo = MedicalDocumentRepository(
    widget.database,
    widget.patientId,
  );
  final search = TextEditingController();
  final pending = <String, _ReviewEdits>{};
  Patient? patient;
  List<MedicalDocument> docs = [];
  List<ClinicalEvent> events = [];
  bool loading = true, oldest = false, showDetail = false;
  String? error, selected, category, status, measurement;
  DateTimeRange? range;
  int tab = 0;
  String? stage;
  ImportJob? job;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    job?.cancel();
    search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final p = await PatientRepository(
        widget.database,
      ).getPatientById(widget.patientId);
      final records = await repo.all();
      final history = await ExaminationContext(
        widget.database,
      ).history(widget.patientId, documents: records);
      if (!mounted) return;
      setState(() {
        patient = p;
        docs = records;
        events = history;
        loading = false;
        error = p == null ? 'Patient not found.' : null;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          error = importError(e);
          loading = false;
        });
      }
    }
  }

  void _reset() {
    category = null;
    status = null;
    range = null;
    search.clear();
    oldest = false;
    showDetail = false;
  }

  void _select(String id) {
    setState(() {
      selected = id;
      showDetail = true;
      tab = 0;
    });
  }

  void _message(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> _leave() async {
    if (pending.isNotEmpty) {
      final discard = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Discard unsaved corrections?'),
          content: Text(
            'You have unsaved changes in ${pending.length} record(s). Save each draft to keep your changes.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep editing'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Discard and leave'),
            ),
          ],
        ),
      );
      if (!mounted || discard != true) return;
    }
    Navigator.pop(context);
  }

  Future<void> _import({MedicalDocument? retry}) async {
    if (job != null) return;
    final failures = <String>[];
    String? first;
    var prefix = '';
    final task = ImportJob((s) {
      if (mounted) setState(() => stage = '$prefix$s');
    });
    setState(() {
      job = task;
      stage = 'Preparing document';
    });
    try {
      final files = retry == null
          ? await FilePicker.pickFiles(
              type: FileType.custom,
              allowedExtensions: ['pdf', 'png', 'jpg', 'jpeg'],
            )
          : <PlatformFile>[];
      final paths = retry != null
          ? [retry.filePath]
          : files.map((f) => f.path).whereType<String>().toList();
      for (final (index, path) in paths.indexed) {
        if (task.stopped) break;
        prefix = paths.length > 1 ? '${index + 1}/${paths.length}   ·   ' : '';
        try {
          final doc = retry ?? await repo.prepare(path, task);
          first ??= doc.id;
          final result = await repo.process(doc.id, task);
          if (result.failure != null) {
            failures.add('${doc.originalName} · ${result.failure}');
          }
        } catch (e) {
          failures.add(importError(e));
        }
      }
    } catch (e) {
      failures.add(importError(e));
    } finally {
      if (mounted) {
        await _load();
        if (mounted) {
          setState(() {
            job = null;
            stage = null;
            if (first != null) {
              _reset();
              tab = 0;
              selected = first;
              showDetail = true;
            }
          });
          if (failures.isNotEmpty) _message(failures.take(3).join('\n'));
        }
      }
    }
  }

  Future<void> _dates() async {
    final d = await showDateRangePicker(
      context: context,
      firstDate: DateTime(1800),
      lastDate: DateTime.now(),
      initialDateRange: range,
      helpText: 'Clinical dates',
      saveText: 'Apply',
      builder: (context, child) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640, maxHeight: 680),
          child: child,
        ),
      ),
    );
    if (d != null && mounted) setState(() => range = d);
  }

  bool _inRange(DateTime? date) {
    final period = range;
    if (period == null) return true;
    if (date == null) return false;
    final day = DateUtils.dateOnly(date);
    return !day.isBefore(period.start) && !day.isAfter(period.end);
  }

  @override
  Widget build(BuildContext context) {
    final c = WisteriaColors.of(context);
    final q = search.text.trim().toLowerCase();
    final filtered = docs
        .where(
          (d) =>
              (category == null || category == d.category) &&
              (status == null || d.status == status) &&
              _inRange(d.clinicalDate) &&
              (q.isEmpty ||
                  '${d.title} ${d.category} ${d.originalName} ${d.notes ?? ''} ${d.reviewedJson ?? d.extractionJson ?? ''}'
                      .toLowerCase()
                      .contains(q)),
        )
        .toList();
    final ordered = oldest ? filtered.reversed.toList() : filtered;
    final active =
        ordered.where((d) => d.id == selected).firstOrNull ??
        ordered.firstOrNull;
    final verifiedCount = docs.where((d) => d.status == verified).length;
    final latest = docs
        .where((d) => d.clinicalDate != null && d.status == verified)
        .firstOrNull
        ?.clinicalDate;
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          color: c.paper,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            runSpacing: 10,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Patient Dashboard',
                    onPressed: _leave,
                    icon: const Icon(Icons.arrow_back, size: 19),
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Medical History & Trends',
                          style: c.heading.copyWith(fontSize: 20),
                        ),
                        if (patient != null)
                          Text(
                            '${patient!.name}   ·   ID  ${widget.patientId}',
                            style: c.small,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              FilledButton.icon(
                onPressed: job == null && patient != null
                    ? () => _import()
                    : null,
                icon: const Icon(Icons.upload_file, size: 17),
                label: const Text('Import Medical Document'),
              ),
            ],
          ),
        ),
        if (stage != null) ...[
          const LinearProgressIndicator(),
          Row(
            children: [
              Expanded(child: Text(stage!)),
              TextButton(
                onPressed: () => job?.cancel(),
                child: const Text('Cancel'),
              ),
            ],
          ),
        ],
        if (!loading && error == null) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 16),
            child: Wrap(
              spacing: 28,
              runSpacing: 8,
              children: [
                for (final (name, value) in [
                  ('Imported', docs.length),
                  ('Verified', verifiedCount),
                  ('Awaiting review', docs.length - verifiedCount),
                  (
                    'Latest verified date',
                    latest == null ? '—' : dayKey(latest),
                  ),
                ])
                  Text.rich(
                    TextSpan(
                      style: c.small,
                      children: [
                        TextSpan(text: '$value  ', style: c.heading),
                        TextSpan(text: name),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          Material(
            color: c.paper,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final (index, name) in [
                    'Medical History',
                    'Clinical Timeline',
                    'Trends',
                  ].indexed)
                    InkWell(
                      onTap: () => setState(() {
                        tab = index;
                        showDetail = false;
                        if (tab != 0) status = null;
                      }),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(
                              color: index == tab
                                  ? c.accent
                                  : Colors.transparent,
                              width: 2,
                            ),
                          ),
                        ),
                        child: Text(
                          name,
                          style: c.heading.copyWith(
                            fontSize: 13,
                            color: index == tab ? c.accent : c.textSecondary,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 244,
                  child: TextField(
                    controller: search,
                    onChanged: (_) => setState(() {}),
                    style: TextStyle(fontSize: 13, color: c.textPrimary),
                    decoration: const InputDecoration(
                      hintText: 'Search medical records',
                      isDense: true,
                      prefixIcon: Icon(Icons.search, size: 17),
                      prefixIconConstraints: BoxConstraints(minWidth: 36),
                    ),
                  ),
                ),
                _drop(
                  c,
                  'All categories',
                  category,
                  categories,
                  (v) => setState(() => category = v),
                ),
                if (tab == 0)
                  _drop(c, 'All statuses', status, [
                    verified,
                    awaiting,
                    draft,
                    failed,
                  ], (v) => setState(() => status = v)),
                OutlinedButton.icon(
                  onPressed: _dates,
                  icon: const Icon(Icons.date_range_outlined, size: 16),
                  label: Text(
                    range == null
                        ? 'Clinical dates'
                        : '${dayKey(range!.start)} – ${dayKey(range!.end)}',
                  ),
                ),
                if (tab != 2)
                  TextButton.icon(
                    onPressed: () => setState(() => oldest = !oldest),
                    icon: Icon(
                      oldest ? Icons.arrow_upward : Icons.arrow_downward,
                      size: 15,
                    ),
                    label: Text(oldest ? 'Oldest first' : 'Newest first'),
                  ),
                TextButton(
                  onPressed: () => setState(_reset),
                  child: const Text('Reset'),
                ),
              ],
            ),
          ),
        ],
      ],
    );
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: Scaffold(
        backgroundColor: c.background,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
            child: LayoutBuilder(
              builder: (context, box) => Column(
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: box.maxHeight * .56),
                    child: SingleChildScrollView(primary: false, child: header),
                  ),
                  Expanded(
                    child: AbsorbPointer(
                      absorbing: job != null,
                      child: loading
                          ? const Center(child: CircularProgressIndicator())
                          : error != null
                          ? Center(
                              child: TextButton(
                                onPressed: _load,
                                child: Text('$error Retry'),
                              ),
                            )
                          : tab == 1
                          ? _timeline(c, filtered, q)
                          : tab == 2
                          ? _trends(c, filtered)
                          : active == null
                          ? Center(
                              child: Text(
                                docs.isEmpty
                                    ? 'Import a PDF or image to start this patient’s history.'
                                    : 'No records match these filters.',
                                style: c.heading,
                              ),
                            )
                          : LayoutBuilder(
                              builder: (context, area) {
                                final compact = area.maxWidth < 860;
                                final list = Container(
                                  decoration: c.frame,
                                  child: ListView.builder(
                                    itemCount: ordered.length,
                                    itemBuilder: (context, i) {
                                      final d = ordered[i];
                                      return Material(
                                        color: d.id == active.id
                                            ? c.primaryContainer
                                            : Colors.transparent,
                                        child: InkWell(
                                          onTap: () => _select(d.id),
                                          child: Container(
                                            padding: const EdgeInsets.all(14),
                                            decoration: BoxDecoration(
                                              border: Border(
                                                bottom: BorderSide(
                                                  color: c.border,
                                                ),
                                              ),
                                            ),
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.stretch,
                                              children: [
                                                Row(
                                                  children: [
                                                    Expanded(
                                                      child: Text(
                                                        d.clinicalDate == null
                                                            ? 'Date needed'
                                                            : dayKey(
                                                                d.clinicalDate!,
                                                              ),
                                                        style: c.small,
                                                      ),
                                                    ),
                                                    Text(
                                                      d.status,
                                                      style: c.small.copyWith(
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        color:
                                                            d.status == failed
                                                            ? c.error
                                                            : d.status ==
                                                                  verified
                                                            ? c.accent
                                                            : c.textSecondary,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                                const SizedBox(height: 5),
                                                Text(
                                                  d.title,
                                                  style: c.heading,
                                                  maxLines: 2,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                                Text(
                                                  d.category,
                                                  style: c.small.copyWith(
                                                    color: c.accent,
                                                  ),
                                                ),
                                                const SizedBox(height: 5),
                                                Text(
                                                  d.failure ??
                                                      readData(
                                                        d.reviewedJson ??
                                                            d.extractionJson,
                                                      )['insight'] ??
                                                      'Extraction needed',
                                                  style: c.small,
                                                  maxLines: 2,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                );
                                final review = _DocumentReview(
                                  key: ValueKey(active),
                                  doc: active,
                                  pending: pending,
                                  repo: repo,
                                  patient: patient!,
                                  reload: _load,
                                  retry: job == null
                                      ? () => _import(retry: active)
                                      : null,
                                  back: compact
                                      ? () => setState(() => showDetail = false)
                                      : null,
                                );
                                if (compact) return showDetail ? review : list;
                                return Row(
                                  children: [
                                    SizedBox(
                                      width: (area.maxWidth * .29).clamp(
                                        284.0,
                                        410.0,
                                      ),
                                      child: list,
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(child: review),
                                  ],
                                );
                              },
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _drop(
    WisteriaColorPalette c,
    String title,
    String? value,
    List<String> items,
    ValueChanged<String?> change,
  ) => Container(
    width: 168,
    decoration: c.frame,
    padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 10),
    child: DropdownButtonHideUnderline(
      child: DropdownButton<String>(
        isDense: true,
        isExpanded: true,
        value: value ?? '',
        dropdownColor: c.paper,
        items: [
          for (final text in ['', ...items])
            DropdownMenuItem(
              value: text,
              child: Text(
                text.isEmpty ? title : text,
                style: c.small.copyWith(color: c.textPrimary),
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
        onChanged: (v) => change(v == '' ? null : v),
      ),
    ),
  );

  Widget _timeline(
    WisteriaColorPalette c,
    List<MedicalDocument> filtered,
    String q,
  ) {
    final ids = filtered.map((d) => d.id).toSet();
    final items = (oldest ? events.reversed : events)
        .where(
          (e) => e.document != null
              ? ids.contains(e.id)
              : category == null &&
                    _inRange(e.date) &&
                    '${e.title} ${e.detail}'.toLowerCase().contains(q),
        )
        .toList();
    if (items.isEmpty) {
      return Center(
        child: Text(
          'No verified documents or clinical events match.',
          style: c.small,
        ),
      );
    }
    return c.sheet(
      child: ListView.separated(
        itemCount: items.length,
        separatorBuilder: (_, _) => Divider(height: 1, color: c.border),
        itemBuilder: (context, i) {
          final e = items[i];
          final internal = e.type == 'Wisteria exam';
          return ListTile(
            contentPadding: const EdgeInsets.symmetric(
              vertical: 6,
              horizontal: 16,
            ),
            leading: Icon(
              internal
                  ? Icons.monitor_heart_outlined
                  : e.document != null
                  ? Icons.description_outlined
                  : Icons.history,
              color: internal ? c.accent : c.textSecondary,
            ),
            title: Text(
              '${e.date == null ? 'Undated' : dayKey(e.date!)}    ·    ${e.document == null ? e.type : 'Imported document'}    ·    ${e.title}',
              style: c.heading,
            ),
            subtitle: Text(
              e.detail,
              style: c.small,
              maxLines: 5,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: e.document != null
                ? () => _select(e.id)
                : internal
                ? () async {
                    await Navigator.push(
                      context,
                      WisteriaPageRoute(
                        page: ExaminationDetailsPage(
                          database: widget.database,
                          examinationId: e.id,
                        ),
                      ),
                    );
                    if (mounted) await _load();
                  }
                : null,
          );
        },
      ),
    );
  }

  Widget _trends(WisteriaColorPalette c, List<MedicalDocument> filtered) {
    final series = trends(filtered);
    if (series.isEmpty) {
      return Center(
        child: Text(
          'Trends require the same verified test and unit on at least two clinical dates.',
          style: c.heading,
        ),
      );
    }
    final name = series.containsKey(measurement)
        ? measurement!
        : series.keys.first;
    final values = series[name]!;
    final min = values.map((v) => v.value).reduce(math.min);
    final max = values.map((v) => v.value).reduce(math.max);
    return c.sheet(
      child: ListView(
        padding: const EdgeInsets.all(18),
        children: [
          Text('Verified measurements', style: c.heading),
          DropdownButton<String>(
            value: name,
            isExpanded: true,
            items: [
              for (final k in series.keys)
                DropdownMenuItem(value: k, child: Text(k)),
            ],
            onChanged: (v) => setState(() => measurement = v),
          ),
          Text(
            'Clinical dates · select a measurement to inspect its source',
            style: c.small,
          ),
          const SizedBox(height: 14),
          SizedBox(
            height: 182,
            child: LayoutBuilder(
              builder: (context, box) {
                final start = values.first.date;
                final span = values.last.date.difference(start).inMilliseconds;
                return Stack(
                  children: [
                    for (final t in [0.0, .5, 1.0])
                      Positioned(
                        left: 0,
                        right: 0,
                        top: t * 140,
                        child: Row(
                          children: [
                            SizedBox(
                              width: 76,
                              child: Text(
                                (max - t * (max - min)).toStringAsPrecision(4),
                                style: c.small,
                              ),
                            ),
                            Expanded(child: Divider(color: c.border)),
                          ],
                        ),
                      ),
                    for (final v in values)
                      Positioned(
                        left:
                            76 +
                            (box.maxWidth - 100) *
                                v.date.difference(start).inMilliseconds /
                                span,
                        top: max == min
                            ? 70
                            : 140 * (max - v.value) / (max - min),
                        child: WisteriaTooltip(
                          message:
                              '${dayKey(v.date)} · ${v.value} · ${v.document.title}',
                          child: InkWell(
                            onTap: () => _select(v.document.id),
                            child: Icon(
                              Icons.circle,
                              color: c.accent,
                              size: 16,
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
          for (final v in values)
            ListTile(
              title: Text('${dayKey(v.date)}    ·    ${v.value}   $name'),
              subtitle: Text(
                '${v.document.title}${v.page == null ? '' : ' · Page ${v.page}'}',
              ),
              trailing: const Icon(Icons.arrow_forward, size: 16),
              onTap: () => _select(v.document.id),
            ),
        ],
      ),
    );
  }
}
