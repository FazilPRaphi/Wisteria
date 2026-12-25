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
import '../../core/workspace/workspace_scope.dart';
import '../examinations/examination_details_page.dart';
import '../shared/wisteria_back_button.dart';
import '../shared/wisteria_page_route.dart';
import '../shared/wisteria_tooltip.dart';

part 'document_review.dart';

extension _Style on WisteriaColorPalette {
  bool get isDark => brightness == Brightness.dark;
  Color get paper => isDark ? surfaceLow : surface;
  Color get accent => isDark ? tertiary : primaryMuted;
  Color get subtleBg => isDark ? surfaceLowest : surfaceLow;
  TextStyle get heading =>
      TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: textPrimary);
  TextStyle get small =>
      TextStyle(fontSize: 12.5, height: 1.4, color: textSecondary);
  BoxDecoration get frame => BoxDecoration(
    color: paper,
    border: Border.all(color: border),
  );
  Widget sheet({required Widget child}) => Material(
    color: paper,
    shape: RoundedRectangleBorder(side: BorderSide(color: border)),
    child: child,
  );
  Color statusColor(String status) {
    if (status == verified) return isDark ? success : const Color(0xff087663);
    if (status == failed) return error;
    if (status == awaiting) return isDark ? warning : const Color(0xff915d14);
    return textSecondary;
  }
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

typedef _DocMeta = ({String insight, String search});

class _HistoryState extends State<PatientMedicalHistoryPage> {
  late MedicalDocumentRepository repo;
  bool _depsInitialized = false;
  final search = TextEditingController();
  final pending = <String, _ReviewEdits>{};
  Patient? patient;
  List<MedicalDocument> docs = [];
  Map<String, _DocMeta> _docMeta = {};
  List<ClinicalEvent> events = [];
  bool _eventsLoaded = false, _eventsLoading = false;
  bool loading = true, oldest = false;
  String? error, category, status, measurement, _eventsError;
  DateTimeRange? range;
  int tab = 0;
  int _verifiedCount = 0;
  DateTime? _latestVerified;
  String? stage;
  ImportJob? job;
  Animation<double>? _routeAnimation;
  Map<String, List<Measurement>>? _cachedTrends;
  String? _cachedTrendsKey;

  @override
  void initState() {
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _routeAnimation ??= ModalRoute.of(context)?.animation;
    if (!_depsInitialized) {
      _depsInitialized = true;
      repo = MedicalDocumentRepository(
        widget.database,
        widget.patientId,
        root: WorkspaceScope.maybeOf(context)?.storageRoot,
      );
      _load(waitForTransition: true);
    }
  }

  @override
  void dispose() {
    job?.cancel();
    search.dispose();
    super.dispose();
  }

  Map<String, _DocMeta> _buildMeta(List<MedicalDocument> records) {
    final map = <String, _DocMeta>{};
    for (final d in records) {
      final raw = d.reviewedJson ?? d.extractionJson;
      final insight = raw == null
          ? 'Extraction needed'
          : (readData(raw)['insight'] ?? 'Extraction needed').toString();
      final text =
          '${d.title} ${d.category} ${d.originalName} ${d.notes ?? ''} ${raw ?? ''}'
              .toLowerCase();
      map[d.id] = (insight: insight, search: text);
    }
    return map;
  }

  Future<void> _loadEvents() async {
    if (_eventsLoading) return;
    setState(() {
      _eventsLoading = true;
      _eventsError = null;
    });
    try {
      final history = await ExaminationContext(
        widget.database,
      ).history(widget.patientId, documents: docs);
      if (!mounted) return;
      setState(() {
        events = history;
        _eventsLoaded = true;
        _eventsLoading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _eventsError = importError(e);
          _eventsLoading = false;
        });
      }
    }
  }

  Future<void> _load({bool waitForTransition = false}) async {
    try {
      final results = await Future.wait([
        PatientRepository(widget.database).getPatientById(widget.patientId),
        repo.listSummaries(),
      ]);
      if (waitForTransition) {
        await waitForRouteTransition(_routeAnimation);
      }
      if (!mounted) return;
      final p = results[0] as Patient?;
      final records = results[1] as List<MedicalDocument>;
      final meta = _buildMeta(records);
      var verifiedCount = 0;
      DateTime? latest;
      for (final d in records) {
        if (d.status == verified) {
          verifiedCount++;
          latest ??= d.clinicalDate;
        }
      }
      setState(() {
        patient = p;
        docs = records;
        _docMeta = meta;
        _verifiedCount = verifiedCount;
        _latestVerified = latest;
        _eventsLoaded = false;
        _eventsError = null;
        _cachedTrends = null;
        _cachedTrendsKey = null;
        loading = false;
        error = p == null ? 'Patient not found.' : null;
      });
      if (tab == 1 && p != null) {
        await _loadEvents();
      }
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
  }

  Future<void> _openDocument(MedicalDocument doc) async {
    if (patient == null) return;
    await Navigator.push<void>(
      context,
      WisteriaPageRoute(
        page: _DocumentReviewPage(
          doc: doc,
          pending: pending,
          repo: repo,
          patient: patient!,
          reload: _load,
          retry: job == null ? () => _import(retry: doc) : null,
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _openDocumentById(String id) async {
    final doc = docs.where((d) => d.id == id).firstOrNull;
    if (doc != null) await _openDocument(doc);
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
    if (mounted) Navigator.pop(context);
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
            }
          });
          if (failures.isNotEmpty) _message(failures.take(3).join('\n'));
          if (first != null && retry == null) {
            await _openDocumentById(first);
          }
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
              (q.isEmpty || (_docMeta[d.id]?.search.contains(q) ?? false)),
        )
        .toList();
    final ordered = oldest ? filtered.reversed.toList() : filtered;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: Scaffold(
        backgroundColor: c.background,
        body: SafeArea(
          child: Column(
            children: [
              _topBar(c),
              if (stage != null) _importBanner(c),
              Expanded(
                child: AbsorbPointer(
                  absorbing: job != null,
                  child: loading
                      ? Center(
                          child: CircularProgressIndicator(color: c.accent),
                        )
                      : error != null
                      ? Center(
                          child: TextButton.icon(
                            onPressed: _load,
                            icon: const Icon(Icons.refresh),
                            label: Text('$error Retry'),
                          ),
                        )
                      : Column(
                          children: [
                            _subNavAndMetrics(c),
                            Expanded(
                              child: Center(
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 1320,
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      20,
                                      14,
                                      20,
                                      18,
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        _filterBar(c),
                                        const SizedBox(height: 14),
                                        Expanded(
                                          child: tab == 1
                                              ? _timeline(c, filtered, q)
                                              : tab == 2
                                              ? _trends(c, filtered)
                                              : _recordsList(c, ordered),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            _bottomImportBar(c),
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

  Widget _bottomImportBar(WisteriaColorPalette c) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: c.paper,
        border: Border(top: BorderSide(color: c.border)),
      ),
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 18),
      child: Center(
        child: FilledButton.icon(
          key: const ValueKey('import-medical-document-btn'),
          style: FilledButton.styleFrom(
            backgroundColor: c.primaryMuted,
            foregroundColor: c.textOnPrimary,
            shape: const RoundedRectangleBorder(),
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 13),
          ),
          onPressed: job == null && patient != null ? () => _import() : null,
          icon: const Icon(Icons.upload_file_outlined, size: 18),
          label: const Text('Import Medical Document'),
        ),
      ),
    );
  }

  Widget _topBar(WisteriaColorPalette c) {
    return Container(
      decoration: BoxDecoration(
        color: c.paper,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      child: LayoutBuilder(
        builder: (context, box) {
          final compact = box.maxWidth < 680;
          return Row(
            children: [
              WisteriaBackButton(label: 'Patient Dashboard', onTap: _leave),
              if (!compact) ...[
                Container(
                  width: 1,
                  height: 22,
                  color: c.border,
                  margin: const EdgeInsets.symmetric(horizontal: 16),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Medical History & Trends',
                        style: c.heading.copyWith(fontSize: 16),
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (patient != null)
                        Text(
                          '${patient!.name}  ·  ID ${widget.patientId}',
                          style: c.small.copyWith(fontSize: 11.5),
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _importBanner(WisteriaColorPalette c) {
    return Container(
      color: c.primaryContainer,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
      child: Column(
        children: [
          LinearProgressIndicator(color: c.accent),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(stage!, style: c.small.copyWith(color: c.textPrimary)),
              ),
              TextButton(
                onPressed: () => job?.cancel(),
                child: const Text('Cancel'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _subNavAndMetrics(WisteriaColorPalette c) {
    final awaitingCount = docs.length - _verifiedCount;
    final items = [
      (Icons.description_outlined, 'Medical History', docs.length),
      (Icons.timeline_outlined, 'Clinical Timeline', null),
      (Icons.show_chart_outlined, 'Trends', null),
    ];
    return Container(
      decoration: BoxDecoration(
        color: c.paper,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1320),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final (index, (icon, label, count)) in items.indexed)
                        InkWell(
                          onTap: () {
                            setState(() {
                              tab = index;
                              if (tab != 0) status = null;
                            });
                            if (index == 1 && !_eventsLoaded) _loadEvents();
                          },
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
                                  width: 2.5,
                                ),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  icon,
                                  size: 16,
                                  color: index == tab
                                      ? c.accent
                                      : c.textSecondary,
                                ),
                                const SizedBox(width: 7),
                                Text(
                                  label,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: index == tab
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: index == tab
                                        ? c.accent
                                        : c.textSecondary,
                                  ),
                                ),
                                if (count != null) ...[
                                  const SizedBox(width: 7),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 1,
                                    ),
                                    decoration: BoxDecoration(
                                      color: index == tab
                                          ? c.primaryContainer
                                          : c.subtleBg,
                                      border: Border.all(color: c.borderSubtle),
                                    ),
                                    child: Text(
                                      '$count',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: index == tab
                                            ? c.accent
                                            : c.textSecondary,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Divider(height: 1, color: c.borderSubtle),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Wrap(
                    spacing: 22,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      _miniStat(c, 'Imported', '${docs.length}', c.textPrimary),
                      _miniStat(
                        c,
                        'Verified',
                        '$_verifiedCount',
                        c.statusColor(verified),
                      ),
                      _miniStat(
                        c,
                        'Pending review',
                        '$awaitingCount',
                        awaitingCount > 0
                            ? c.statusColor(awaiting)
                            : c.textSecondary,
                      ),
                      _miniStat(
                        c,
                        'Latest verified',
                        _latestVerified == null
                            ? '—'
                            : dayKey(_latestVerified!),
                        c.textPrimary,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _miniStat(
    WisteriaColorPalette c,
    String label,
    String value,
    Color color,
  ) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
        const SizedBox(width: 5),
        Text(label, style: c.small.copyWith(fontSize: 12)),
      ],
    );
  }

  Widget _filterBar(WisteriaColorPalette c) {
    return Container(
      decoration: c.frame,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SizedBox(
            width: 260,
            child: TextField(
              controller: search,
              onChanged: (_) => setState(() {}),
              style: TextStyle(fontSize: 13, color: c.textPrimary),
              decoration: InputDecoration(
                hintText: 'Search medical records',
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 9,
                ),
                prefixIcon: const Icon(Icons.search, size: 17),
                prefixIconConstraints: const BoxConstraints(minWidth: 34),
                suffixIcon: search.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        icon: const Icon(Icons.close, size: 15),
                        onPressed: () => setState(() => search.clear()),
                      ),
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
            _drop(
              c,
              'All statuses',
              status,
              [verified, awaiting, draft, failed],
              (v) => setState(() => status = v),
            ),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: c.textPrimary,
              side: BorderSide(color: c.border),
              shape: const RoundedRectangleBorder(),
              minimumSize: const Size(0, 36),
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
            onPressed: _dates,
            icon: Icon(
              Icons.date_range_outlined,
              size: 16,
              color: c.textSecondary,
            ),
            label: Text(
              range == null
                  ? 'Clinical dates'
                  : '${dayKey(range!.start)} – ${dayKey(range!.end)}',
              style: const TextStyle(fontSize: 12.5),
            ),
          ),
          if (tab != 2)
            TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: c.textSecondary,
                visualDensity: VisualDensity.compact,
              ),
              onPressed: () => setState(() => oldest = !oldest),
              icon: Icon(
                oldest ? Icons.arrow_upward : Icons.arrow_downward,
                size: 15,
              ),
              label: Text(
                oldest ? 'Oldest first' : 'Newest first',
                style: const TextStyle(fontSize: 12.5),
              ),
            ),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: c.accent,
              visualDensity: VisualDensity.compact,
            ),
            onPressed: () => setState(_reset),
            child: const Text('Reset', style: TextStyle(fontSize: 12.5)),
          ),
        ],
      ),
    );
  }

  Widget _recordsList(WisteriaColorPalette c, List<MedicalDocument> ordered) {
    if (ordered.isEmpty) {
      return c.sheet(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  docs.isEmpty
                      ? Icons.folder_open_outlined
                      : Icons.filter_list_off_outlined,
                  size: 40,
                  color: c.textMuted,
                ),
                const SizedBox(height: 12),
                Text(
                  docs.isEmpty
                      ? 'No medical documents imported yet'
                      : 'No records match these filters',
                  style: c.heading,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 6),
                Text(
                  docs.isEmpty
                      ? 'Import a PDF or image to extract clinical findings and build this patient’s history.'
                      : 'Try clearing your search or adjusting the selected filters.',
                  style: c.small,
                  textAlign: TextAlign.center,
                ),
                if (docs.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  OutlinedButton(
                    onPressed: () => setState(_reset),
                    child: const Text('Reset filters'),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    return c.sheet(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            decoration: BoxDecoration(
              color: c.subtleBg,
              border: Border(bottom: BorderSide(color: c.border)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Documents (${ordered.length})',
                    style: c.small.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                Text(
                  'Select a document to review, edit or compare source',
                  style: c.small.copyWith(fontSize: 11.5, color: c.textMuted),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView.separated(
              itemCount: ordered.length,
              separatorBuilder: (_, _) =>
                  Divider(height: 1, color: c.borderSubtle),
              itemBuilder: (context, i) {
                final d = ordered[i];
                final dirty = pending.containsKey(d.id);
                final sColor = c.statusColor(d.status);
                return Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: () => _openDocument(d),
                    hoverColor: c.primary.withValues(alpha: .06),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 14,
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 38,
                            height: 38,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: c.subtleBg,
                              border: Border.all(color: c.borderSubtle),
                            ),
                            child: Icon(
                              d.format == 'pdf'
                                  ? Icons.picture_as_pdf_outlined
                                  : Icons.image_outlined,
                              size: 18,
                              color: c.accent,
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        d.title,
                                        style: c.heading,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    _statusBadge(
                                      c,
                                      dirty ? 'Unsaved changes' : d.status,
                                      dirty ? c.warning : sColor,
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Wrap(
                                  spacing: 12,
                                  runSpacing: 2,
                                  children: [
                                    Text(
                                      d.category,
                                      style: c.small.copyWith(
                                        color: c.accent,
                                        fontWeight: FontWeight.w600,
                                        fontSize: 12,
                                      ),
                                    ),
                                    Text(
                                      d.clinicalDate == null
                                          ? 'Date needed'
                                          : dayKey(d.clinicalDate!),
                                      style: c.small.copyWith(fontSize: 12),
                                    ),
                                    Text(
                                      d.format.toUpperCase(),
                                      style: c.small.copyWith(
                                        fontSize: 11.5,
                                        color: c.textMuted,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  d.failure ??
                                      _docMeta[d.id]?.insight ??
                                      'Extraction needed',
                                  style: c.small.copyWith(
                                    color: d.failure != null
                                        ? c.error
                                        : c.textSecondary,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                'Review',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: c.accent,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Icon(
                                Icons.chevron_right,
                                size: 18,
                                color: c.accent,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusBadge(WisteriaColorPalette c, String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .10),
        border: Border.all(color: color.withValues(alpha: .35)),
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

  Widget _drop(
    WisteriaColorPalette c,
    String title,
    String? value,
    List<String> items,
    ValueChanged<String?> change,
  ) => Container(
    width: 168,
    height: 36,
    decoration: c.frame,
    padding: const EdgeInsets.symmetric(horizontal: 10),
    alignment: Alignment.center,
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
    if (_eventsLoading && !_eventsLoaded) {
      return Center(child: CircularProgressIndicator(color: c.accent));
    }
    if (_eventsError != null && !_eventsLoaded) {
      return Center(
        child: TextButton.icon(
          onPressed: _loadEvents,
          icon: const Icon(Icons.refresh),
          label: Text('$_eventsError Retry'),
        ),
      );
    }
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
      return c.sheet(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.timeline_outlined, size: 40, color: c.textMuted),
                const SizedBox(height: 10),
                Text('No clinical events match', style: c.heading),
                const SizedBox(height: 4),
                Text(
                  'Only verified documents and recorded encounters appear on the timeline.',
                  style: c.small,
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),
      );
    }
    return c.sheet(
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 12),
        itemCount: items.length,
        itemBuilder: (context, i) {
          final e = items[i];
          final internal = e.type == 'Wisteria exam';
          final isDoc = e.document != null;
          final badgeColor = internal
              ? c.accent
              : isDoc
              ? (c.isDark ? c.success : const Color(0xff087663))
              : c.textSecondary;
          final clickable = isDoc || internal;
          final typeLabel = isDoc ? 'Imported document' : e.type;
          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 108,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 10, 0),
                    child: Text(
                      e.date == null ? 'Undated' : dayKey(e.date!),
                      textAlign: TextAlign.right,
                      style: c.small.copyWith(
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                        color: c.textPrimary,
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: 30,
                  child: Column(
                    children: [
                      Container(
                        width: 1.5,
                        height: 16,
                        color: i == 0 ? Colors.transparent : c.border,
                      ),
                      Container(
                        width: 12,
                        height: 12,
                        decoration: BoxDecoration(
                          color: badgeColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                      Expanded(
                        child: Container(
                          width: 1.5,
                          color: i == items.length - 1
                              ? Colors.transparent
                              : c.border,
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 6, 16, 10),
                    child: Material(
                      color: c.subtleBg,
                      shape: RoundedRectangleBorder(
                        side: BorderSide(color: c.borderSubtle),
                      ),
                      child: InkWell(
                        onTap: isDoc
                            ? () => _openDocumentById(e.id)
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
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    _statusBadge(c, typeLabel, badgeColor),
                                    const SizedBox(height: 6),
                                    Text(e.title, style: c.heading),
                                    if (e.detail.trim().isNotEmpty) ...[
                                      const SizedBox(height: 4),
                                      Text(
                                        e.detail,
                                        style: c.small,
                                        maxLines: 3,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              if (clickable) ...[
                                const SizedBox(width: 8),
                                Icon(
                                  Icons.chevron_right,
                                  size: 18,
                                  color: c.accent,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _trends(WisteriaColorPalette c, List<MedicalDocument> filtered) {
    final key = filtered.map((d) => d.id).join(',');
    final series = _cachedTrends != null && _cachedTrendsKey == key
        ? _cachedTrends!
        : (_cachedTrends = trends(filtered));
    _cachedTrendsKey = key;
    if (series.isEmpty) {
      return c.sheet(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.show_chart_outlined, size: 42, color: c.textMuted),
                const SizedBox(height: 12),
                Text('No comparable trends yet', style: c.heading),
                const SizedBox(height: 6),
                Text(
                  'Trends require the same verified test and unit on at least two clinical dates.',
                  style: c.small,
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),
      );
    }
    final name = series.containsKey(measurement)
        ? measurement!
        : series.keys.first;
    final values = series[name]!;
    final minVal = values.map((v) => v.value).reduce(math.min);
    final maxVal = values.map((v) => v.value).reduce(math.max);
    final latest = values.last;

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            decoration: c.frame,
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 16,
                  runSpacing: 12,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Verified measurements', style: c.heading),
                        const SizedBox(height: 2),
                        Text(
                          'Clinical dates  ·  select any point to open its source record',
                          style: c.small.copyWith(fontSize: 12),
                        ),
                      ],
                    ),
                    Container(
                      width: 280,
                      height: 38,
                      decoration: c.frame,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      alignment: Alignment.center,
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: name,
                          isExpanded: true,
                          isDense: true,
                          dropdownColor: c.paper,
                          items: [
                            for (final k in series.keys)
                              DropdownMenuItem(
                                value: k,
                                child: Text(
                                  k,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: (v) => setState(() => measurement = v),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    _trendStat(c, 'Latest', latest.value.toStringAsPrecision(4), c.accent),
                    _trendStat(c, 'Lowest', minVal.toStringAsPrecision(4), c.textPrimary),
                    _trendStat(c, 'Highest', maxVal.toStringAsPrecision(4), c.textPrimary),
                    _trendStat(c, 'Readings', '${values.length}', c.textSecondary),
                  ],
                ),
                const SizedBox(height: 20),
                RepaintBoundary(
                  child: _TrendLineChart(
                    values: values,
                    minVal: minVal,
                    maxVal: maxVal,
                    accent: c.accent,
                    gridColor: c.borderSubtle,
                    labelStyle: c.small.copyWith(fontSize: 11.5),
                    onSelect: (id) => _openDocumentById(id),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Container(
            decoration: c.frame,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: c.subtleBg,
                    border: Border(bottom: BorderSide(color: c.border)),
                  ),
                  child: Text(
                    'Source Readings (${values.length})',
                    style: c.small.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                for (final (i, v) in values.reversed.indexed) ...[
                  if (i > 0) Divider(height: 1, color: c.borderSubtle),
                  InkWell(
                    onTap: () => _openDocument(v.document),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 12,
                      ),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 104,
                            child: Text(
                              dayKey(v.date),
                              style: c.small.copyWith(color: c.textPrimary),
                            ),
                          ),
                          SizedBox(
                            width: 96,
                            child: Text(
                              v.value.toStringAsPrecision(4),
                              style: c.heading.copyWith(
                                fontSize: 14,
                                color: c.accent,
                              ),
                            ),
                          ),
                          Expanded(
                            child: Text(
                              '${v.document.title}${v.page == null ? '' : '  ·  Page ${v.page}'}',
                              style: c.small.copyWith(color: c.textPrimary),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Icon(Icons.chevron_right, size: 17, color: c.accent),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _trendStat(
    WisteriaColorPalette c,
    String label,
    String value,
    Color color,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: c.subtleBg,
        border: Border.all(color: c.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: c.small.copyWith(fontSize: 11)),
          const SizedBox(height: 2),
          Text(
            value,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _TrendLineChart extends StatelessWidget {
  final List<Measurement> values;
  final double minVal, maxVal;
  final Color accent, gridColor;
  final TextStyle labelStyle;
  final ValueChanged<String> onSelect;

  const _TrendLineChart({
    required this.values,
    required this.minVal,
    required this.maxVal,
    required this.accent,
    required this.gridColor,
    required this.labelStyle,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    const plotHeight = 190.0;
    const labelWidth = 66.0;
    const bottomSpace = 28.0;
    return SizedBox(
      height: plotHeight + bottomSpace,
      child: LayoutBuilder(
        builder: (context, box) {
          final plotWidth = math.max(120.0, box.maxWidth - labelWidth - 18);
          final start = values.first.date;
          final span = math.max(
            1,
            values.last.date.difference(start).inMilliseconds,
          );
          final range = maxVal - minVal;
          double px(Measurement m) =>
              labelWidth +
              10 +
              (plotWidth - 20) * (m.date.difference(start).inMilliseconds / span);
          double py(Measurement m) => range == 0
              ? plotHeight / 2
              : 16 + (plotHeight - 32) * (maxVal - m.value) / range;
          final points = [for (final m in values) Offset(px(m), py(m))];
          return Stack(
            children: [
              CustomPaint(
                size: Size(box.maxWidth, plotHeight + bottomSpace),
                painter: _TrendPainter(
                  points: points,
                  accent: accent,
                  gridColor: gridColor,
                  left: labelWidth,
                  plotHeight: plotHeight,
                ),
              ),
              for (final t in [0.0, 0.5, 1.0])
                Positioned(
                  left: 0,
                  top: 8 + (plotHeight - 32) * t,
                  width: labelWidth - 8,
                  child: Text(
                    (maxVal - t * range).toStringAsPrecision(4),
                    textAlign: TextAlign.right,
                    style: labelStyle,
                  ),
                ),
              Positioned(
                left: labelWidth,
                top: plotHeight + 8,
                child: Text(dayKey(values.first.date), style: labelStyle),
              ),
              if (values.length > 1)
                Positioned(
                  right: 0,
                  top: plotHeight + 8,
                  child: Text(dayKey(values.last.date), style: labelStyle),
                ),
              for (final (i, m) in values.indexed)
                Positioned(
                  left: points[i].dx - 11,
                  top: points[i].dy - 11,
                  child: WisteriaTooltip(
                    message:
                        '${dayKey(m.date)} · ${m.value} · ${m.document.title}',
                    child: InkWell(
                      onTap: () => onSelect(m.document.id),
                      child: SizedBox.square(
                        dimension: 22,
                        child: Center(
                          child: Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              color: accent,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Theme.of(context).scaffoldBackgroundColor,
                                width: 2,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _TrendPainter extends CustomPainter {
  final List<Offset> points;
  final Color accent, gridColor;
  final double left, plotHeight;

  _TrendPainter({
    required this.points,
    required this.accent,
    required this.gridColor,
    required this.left,
    required this.plotHeight,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (final t in [0.0, 0.5, 1.0]) {
      final y = 16 + (plotHeight - 32) * t;
      canvas.drawLine(Offset(left, y), Offset(size.width, y), gridPaint);
    }
    if (points.length < 2) return;
    final line = Path()..moveTo(points.first.dx, points.first.dy);
    for (final p in points.skip(1)) {
      line.lineTo(p.dx, p.dy);
    }
    final fill = Path.from(line)
      ..lineTo(points.last.dx, plotHeight)
      ..lineTo(points.first.dx, plotHeight)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            accent.withValues(alpha: .20),
            accent.withValues(alpha: .01),
          ],
        ).createShader(Rect.fromLTWH(left, 0, size.width - left, plotHeight)),
    );
    canvas.drawPath(
      line,
      Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_TrendPainter old) =>
      old.points != points || old.accent != accent || old.gridColor != gridColor;
}
