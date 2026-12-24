part of 'patient_medical_history_page.dart';

typedef _ReviewEdits = ({
  String title,
  String category,
  DateTime? date,
  String insight,
  String notes,
  List<Json> entries,
});

class _DocumentReviewPage extends StatefulWidget {
  final MedicalDocument doc;
  final Map<String, _ReviewEdits> pending;
  final Patient patient;
  final MedicalDocumentRepository repo;
  final Future<void> Function() reload;
  final VoidCallback? retry;
  const _DocumentReviewPage({
    required this.doc,
    required this.pending,
    required this.repo,
    required this.patient,
    required this.reload,
    this.retry,
  });
  @override
  State<_DocumentReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends State<_DocumentReviewPage> {
  final title = TextEditingController(),
      insight = TextEditingController(),
      notes = TextEditingController();
  late MedicalDocument doc = widget.doc;
  late String category;
  late List<Json> entries;
  late List<Json> pages;
  bool _hasEmptyPage = false;
  bool _hasLowConfidence = false;
  bool _pagesLoading = false;
  bool _pagesLoaded = false;
  late Json original;
  DateTime? date;
  bool split = false, busy = false, deleting = false;
  String? error;

  @override
  void initState() {
    super.initState();
    reset();
    final edits = widget.pending[doc.id];
    if (edits != null) {
      title.text = edits.title;
      category = edits.category;
      date = edits.date;
      insight.text = edits.insight;
      notes.text = edits.notes;
      entries = edits.entries;
    }
    if (doc.pagesJson == null && doc.extractionJson != null) {
      _loadPages();
    }
  }

  void _setPages(String? raw) {
    final decoded = raw == null
        ? <Json>[]
        : (jsonDecode(raw) as List).cast<Json>();
    var empty = false;
    var lowConf = false;
    for (final p in decoded) {
      if ((p['text'] as String).trim().isEmpty) empty = true;
      final blocks = p['blocks'] as List?;
      if (blocks != null && !lowConf) {
        for (final b in blocks) {
          if ((b['confidence'] as num) < .85) {
            lowConf = true;
            break;
          }
        }
      }
      if (empty && lowConf) break;
    }
    pages = decoded;
    _hasEmptyPage = empty;
    _hasLowConfidence = lowConf;
    _pagesLoaded = true;
  }

  Future<void> _loadPages() async {
    if (_pagesLoading) return;
    _pagesLoading = true;
    try {
      final raw = await widget.repo.getPagesJson(doc.id);
      if (!mounted) return;
      setState(() {
        _setPages(raw);
        _pagesLoading = false;
      });
    } catch (_) {
      if (mounted) _pagesLoading = false;
    }
  }

  void changed([String? _]) {
    final dirty = widget.pending.containsKey(doc.id);
    widget.pending[doc.id] = (
      title: title.text,
      category: category,
      date: date,
      insight: insight.text,
      notes: notes.text,
      entries: entries,
    );
    if (!dirty) setState(() {});
  }

  void chooseDate(DateTime picked) {
    setState(() => date = picked);
    changed();
  }

  void reset() {
    original = readData(doc.extractionJson);
    final current = readData(doc.reviewedJson ?? doc.extractionJson);
    title.text = doc.title;
    category = doc.category;
    date = doc.clinicalDate;
    insight.text = current['insight'] ?? '';
    notes.text = doc.notes ?? '';
    entries = facts(current).toList();
    if (doc.pagesJson != null) {
      _setPages(doc.pagesJson);
    } else if (!_pagesLoaded) {
      pages = [];
      _hasEmptyPage = false;
      _hasLowConfidence = false;
    }
    error = null;
  }

  @override
  void dispose() {
    title.dispose();
    notes.dispose();
    insight.dispose();
    super.dispose();
  }

  Future<bool> confirm(String heading, String body, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(heading),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> save(bool verify) async {
    if (verify &&
        (date == null ||
            date!.isAfter(DateTime.now()) ||
            insight.text.trim().isEmpty)) {
      setState(
        () => error = 'Enter an insight and confirm a valid clinical date.',
      );
      return;
    }
    if (verify &&
        !await confirm(
          'Verify this record?',
          'I checked the source, patient identity (${widget.patient.name} · ${widget.patient.id}), clinical date (${dayKey(date!)}), findings, units and corrections. Use this record in future examinations.',
          'Verify and save',
        )) {
      return;
    }
    if (!mounted) return;
    setState(() {
      busy = true;
      deleting = false;
      error = null;
    });
    try {
      await widget.repo.save(
        doc.id,
        title: title.text,
        category: category,
        date: date,
        notes: notes.text,
        data: {'insight': insight.text.trim(), 'facts': entries},
        verify: verify,
      );
      if (!mounted) return;
      widget.pending.remove(doc.id);
      await widget.reload();
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => error = importError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> remove() async {
    if (!await confirm(
      'Delete medical record?',
      'Delete “${doc.title}” and its managed source copy permanently? The file originally selected will remain untouched.',
      'Delete record',
    )) {
      return;
    }
    if (!mounted) return;
    setState(() {
      busy = true;
      deleting = true;
      split = false;
    });
    try {
      await widget.repo.remove(doc.id);
      if (!mounted) return;
      widget.pending.remove(doc.id);
      await widget.reload();
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => error = importError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: date != null && !date!.isAfter(DateTime.now()) ? date : null,
      firstDate: DateTime(1000),
      lastDate: DateTime.now(),
    );
    if (mounted && picked != null) chooseDate(picked);
  }

  Future<void> edit([Json? fact]) async {
    final item = Json.from(fact ?? {'kind': 'Finding'});
    final updated = await showDialog<Json>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) {
          return AlertDialog(
            title: Text(
              fact == null
                  ? 'Add clinical information'
                  : 'Correct clinical information',
            ),
            content: SizedBox(
              width: 470,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DropdownButton<String>(
                      value: item['kind'],
                      isExpanded: true,
                      items: [
                        for (final k in factKinds)
                          DropdownMenuItem(value: k, child: Text(k)),
                      ],
                      onChanged: (v) => refresh(() => item['kind'] = v),
                    ),
                    for (final key in factFields.where((f) => f != 'excerpt'))
                      if (key == 'name' ||
                          (item['kind'] == 'Lab' &&
                              ['value', 'unit', 'range'].contains(key)) ||
                          (item['kind'] == 'Medication' &&
                              ['dose', 'frequency'].contains(key)) ||
                          item[key] != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: TextFormField(
                            key: ValueKey(key),
                            initialValue: item[key],
                            maxLines: null,
                            decoration: InputDecoration(
                              labelText: key == 'name'
                                  ? 'Name or documented information'
                                  : key == 'range'
                                  ? 'Reference range'
                                  : key[0].toUpperCase() + key.substring(1),
                            ),
                            onChanged: (v) => item[key] = v.trim(),
                          ),
                        ),
                    if (fact?['excerpt'] != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: SelectableText(
                          'Source · page ${fact!['page']}\n${fact['excerpt']}',
                        ),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              if (fact != null)
                TextButton(
                  onPressed: () => Navigator.pop(ctx, <String, dynamic>{}),
                  child: const Text('Remove'),
                ),
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () {
                  if ((item['name'] ?? '').toString().trim().isEmpty) {
                    refresh(() => item['name'] = '');
                    return;
                  }
                  Navigator.pop(ctx, item);
                },
                child: const Text('Apply'),
              ),
            ],
          );
        },
      ),
    );
    if (updated == null || !mounted) return;
    setState(() {
      if (fact != null) entries.remove(fact);
      if (updated.isNotEmpty) entries.add(updated);
    });
    changed();
  }

  void view() => showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      insetPadding: const EdgeInsets.all(24),
      child: Column(
        children: [
          ListTile(
            title: Text(doc.originalName),
            trailing: IconButton(
              tooltip: 'Close',
              onPressed: () => Navigator.pop(ctx),
              icon: const Icon(Icons.close),
            ),
          ),
          Expanded(child: _Source(doc)),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final c = WisteriaColors.of(context);
    final dates = entries.where((e) => dateKinds.contains(e['kind'])).toList();
    final names = entries
        .where((e) => e['kind'] == 'Patient')
        .map((e) => e['name'].toString())
        .toSet();
    final warnings = <String>[
      if (doc.failure != null) doc.failure!,
      if (names.isEmpty) 'Patient identity not extracted. Check the source.',
      if (names.any(
        (name) =>
            name.trim().toLowerCase() !=
            widget.patient.name.trim().toLowerCase(),
      ))
        'Patient name differs from the chart: ${names.join(', ')}. Verify identity.',
      if (date == null)
        'Clinical date required. Select a date before verification.',
      if (dates.length > 1 || dates.any((e) => clinicalDay(e['name']) == null))
        'Confirm the relevant clinical date from the source.',
      if (entries.any(
        (e) =>
            e['kind'] == 'Lab' &&
            ((e['value'] ?? '').isEmpty || (e['unit'] ?? '').isEmpty),
      ))
        'Incomplete lab values or units need review.',
      if (entries.any(
        (e) =>
            e['kind'] == 'Medication' &&
            ((e['dose'] ?? '').isEmpty || (e['frequency'] ?? '').isEmpty),
      ))
        'Medication dose or frequency missing. Check the original.',
      if (_hasEmptyPage) 'One or more pages have no readable text.',
      if (_hasLowConfidence)
        'Low OCR confidence. Check flagged lines in the transcript.',
      ...List<String>.from(original['warnings'] ?? []),
    ];
    final dirty = widget.pending.containsKey(doc.id);
    final statusLabel = dirty ? 'Unsaved changes' : doc.status;
    final statusColor = dirty ? c.warning : c.statusColor(doc.status);

    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) {
            final canCompare = box.maxWidth >= 980;
            final formContent = Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: split && canCompare ? double.infinity : 920,
                ),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
                  children: [
                    if (warnings.isNotEmpty) ...[
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: c.warning.withValues(alpha: .08),
                          border: Border(
                            left: BorderSide(color: c.warning, width: 3),
                            top: BorderSide(color: c.warning.withValues(alpha: .3)),
                            right: BorderSide(color: c.warning.withValues(alpha: .3)),
                            bottom: BorderSide(color: c.warning.withValues(alpha: .3)),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.warning_amber_rounded,
                                  size: 16,
                                  color: c.warning,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  'Review checklist (${warnings.length})',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: c.textPrimary,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            for (final w in warnings)
                              Padding(
                                padding: const EdgeInsets.only(top: 3),
                                child: Text(
                                  '•  $w',
                                  style: c.small.copyWith(color: c.textPrimary),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                    _sectionCard(
                      c,
                      'Record Details',
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            controller: title,
                            onChanged: changed,
                            style: c.heading,
                            decoration: const InputDecoration(
                              labelText: 'Document title',
                            ),
                          ),
                          const SizedBox(height: 14),
                          Wrap(
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 12,
                            runSpacing: 10,
                            children: [
                              Container(
                                width: 200,
                                height: 42,
                                decoration: c.frame,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                alignment: Alignment.center,
                                child: DropdownButtonHideUnderline(
                                  child: DropdownButton<String>(
                                    value: category,
                                    isExpanded: true,
                                    isDense: true,
                                    dropdownColor: c.paper,
                                    items: [
                                      for (final name in categories)
                                        DropdownMenuItem(
                                          value: name,
                                          child: Text(name),
                                        ),
                                    ],
                                    onChanged: (v) {
                                      setState(() => category = v!);
                                      changed();
                                    },
                                  ),
                                ),
                              ),
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: c.textPrimary,
                                  side: BorderSide(color: c.border),
                                  shape: const RoundedRectangleBorder(),
                                  minimumSize: const Size(0, 42),
                                ),
                                onPressed: pickDate,
                                icon: const Icon(Icons.event, size: 16),
                                label: Text(
                                  date == null
                                      ? 'Set clinical date'
                                      : 'Clinical date · ${dayKey(date!)}',
                                ),
                              ),
                              TextButton(
                                onPressed: () => chooseDate(
                                  DateUtils.dateOnly(DateTime.now()),
                                ),
                                child: const Text('Today'),
                              ),
                            ],
                          ),
                          if (dates.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                for (final e in dates)
                                  ActionChip(
                                    label: Text("${e['kind']} · ${e['name']}"),
                                    onPressed: () async {
                                      final candidate = clinicalDay(e['name']);
                                      if (candidate == null ||
                                          candidate.isAfter(DateTime.now())) {
                                        await pickDate();
                                      } else {
                                        chooseDate(candidate);
                                      }
                                    },
                                  ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    _sectionCard(
                      c,
                      'Clinical Summary',
                      TextField(
                        controller: insight,
                        onChanged: changed,
                        minLines: 3,
                        maxLines: 10,
                        decoration: const InputDecoration(
                          labelText: 'Clinical insight · review against source',
                          alignLabelWithHint: true,
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    _sectionCard(
                      c,
                      'Extracted Clinical Facts',
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final kind in factKinds)
                            if (entries.any((e) => e['kind'] == kind) &&
                                !dateKinds.contains(kind) &&
                                kind != 'Title' &&
                                kind != 'Category') ...[
                              Padding(
                                padding: const EdgeInsets.only(top: 6, bottom: 2),
                                child: Text(
                                  kind,
                                  style: c.small.copyWith(
                                    color: c.accent,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              for (final item in entries.where(
                                (e) => e['kind'] == kind,
                              ))
                                ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(describe(item)),
                                  subtitle: Text(
                                    item['excerpt'] == null
                                        ? 'Doctor entry'
                                        : 'Page ${item['page']} · ${item['excerpt']}',
                                    style: c.small,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  trailing: const Icon(
                                    Icons.edit_outlined,
                                    size: 16,
                                  ),
                                  onTap: () => edit(item),
                                ),
                              Divider(color: c.borderSubtle),
                            ],
                          const SizedBox(height: 4),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: c.accent,
                                side: BorderSide(color: c.border),
                                shape: const RoundedRectangleBorder(),
                              ),
                              onPressed: () => edit(),
                              icon: const Icon(Icons.add, size: 16),
                              label: const Text('Add clinical information'),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    _sectionCard(
                      c,
                      'Doctor Notes & Source Document',
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            controller: notes,
                            onChanged: changed,
                            minLines: 2,
                            maxLines: 6,
                            decoration: const InputDecoration(
                              labelText: 'Doctor corrections and notes',
                            ),
                          ),
                          const SizedBox(height: 16),
                          Divider(height: 1, color: c.borderSubtle),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(doc.originalName, style: c.heading),
                                    Text(
                                      'Imported ${dayKey(doc.importedAt)}   ·   ${doc.format.toUpperCase()}   ·   ${doc.byteCount} bytes',
                                      style: c.small,
                                    ),
                                  ],
                                ),
                              ),
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: c.textPrimary,
                                  side: BorderSide(color: c.border),
                                  shape: const RoundedRectangleBorder(),
                                ),
                                onPressed: view,
                                icon: const Icon(Icons.open_in_new, size: 16),
                                label: const Text('View Original Document'),
                              ),
                            ],
                          ),
                          if (pages.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            ExpansionTile(
                              title: Text(
                                'Extracted text & OCR confidence (${pages.length} page${pages.length == 1 ? '' : 's'})',
                                style: c.small.copyWith(
                                  color: c.textPrimary,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              tilePadding: EdgeInsets.zero,
                              children: [
                                for (final page in pages)
                                  ListTile(
                                    contentPadding: EdgeInsets.zero,
                                    title: Text(
                                      "Page ${page['page']} · ${page['method']}",
                                    ),
                                    subtitle: SelectableText(
                                      (page['blocks'] as List?)?.isNotEmpty ==
                                              true
                                          ? [
                                              for (final b in page['blocks'])
                                                "${b['confidence'] < .85 ? '⚠ ' : ''}${(b['confidence'] * 100).toStringAsFixed(1)}%  ${b['text']}",
                                            ].join('\n')
                                          : page['text'],
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );

            return Column(
              children: [
                Container(
                  decoration: BoxDecoration(
                    color: c.paper,
                    border: Border(bottom: BorderSide(color: c.border)),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      const WisteriaBackButton(label: 'Medical History'),
                      const SizedBox(width: 16),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: statusColor.withValues(alpha: .10),
                          border: Border.all(
                            color: statusColor.withValues(alpha: .35),
                          ),
                        ),
                        child: Text(
                          statusLabel,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: statusColor,
                          ),
                        ),
                      ),
                      const Spacer(),
                      if (canCompare)
                        TextButton.icon(
                          onPressed: () => setState(() => split = !split),
                          icon: const Icon(Icons.vertical_split, size: 17),
                          label: Text(
                            split ? 'Close comparison' : 'Compare source',
                          ),
                        ),
                      IconButton(
                        onPressed: busy ? null : remove,
                        tooltip: 'Delete medical record',
                        icon: Icon(
                          Icons.delete_outline,
                          color: c.textSecondary,
                          size: 19,
                        ),
                      ),
                    ],
                  ),
                ),
                if (busy) ...[
                  LinearProgressIndicator(color: c.accent),
                  Container(
                    width: double.infinity,
                    color: c.primaryContainer,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 6,
                    ),
                    child: Text(
                      deleting
                          ? 'Deleting medical record…'
                          : 'Saving medical record…',
                      style: c.small.copyWith(color: c.textPrimary),
                    ),
                  ),
                ],
                Expanded(
                  child: split && canCompare
                      ? Row(
                          children: [
                            Expanded(child: formContent),
                            VerticalDivider(width: 1, color: c.border),
                            Expanded(child: _Source(doc)),
                          ],
                        )
                      : formContent,
                ),
                Container(
                  decoration: BoxDecoration(
                    color: c.paper,
                    border: Border(top: BorderSide(color: c.border)),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 12,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (error != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(
                            error!,
                            style: TextStyle(color: c.error, fontSize: 12.5),
                          ),
                        ),
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          FilledButton(
                            onPressed:
                                busy ||
                                    doc.extractionJson == null ||
                                    doc.failure != null
                                ? null
                                : () => save(true),
                            child: const Text('Save Verified Record'),
                          ),
                          OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              shape: const RoundedRectangleBorder(),
                              side: BorderSide(color: c.border),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 18,
                                vertical: 13,
                              ),
                            ),
                            onPressed: busy ? null : () => save(false),
                            child: const Text('Save Draft'),
                          ),
                          if (doc.status != verified)
                            TextButton(
                              onPressed: busy || widget.retry == null
                                  ? null
                                  : () async {
                                      if ((doc.reviewedJson == null &&
                                              !widget.pending.containsKey(
                                                doc.id,
                                              )) ||
                                          await confirm(
                                            'Retry extraction?',
                                            'Replace draft corrections with the new extraction?',
                                            'Retry',
                                          )) {
                                        if (mounted) {
                                          widget.pending.remove(doc.id);
                                          setState(reset);
                                          widget.retry?.call();
                                        }
                                      }
                                    },
                              child: const Text('Retry Extraction'),
                            ),
                          TextButton(
                            onPressed: busy
                                ? null
                                : () {
                                    widget.pending.remove(doc.id);
                                    setState(reset);
                                    Navigator.pop(context);
                                  },
                            child: const Text('Cancel'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _sectionCard(WisteriaColorPalette c, String title, Widget child) {
    return c.sheet(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: c.heading),
            const SizedBox(height: 12),
            child,
          ],
        ),
      ),
    );
  }
}

/// Opens Wisteria's offline full-page PDF/image viewer dialog for any local
/// supporting medical document (PDF, PNG, JPG, JPEG).
Future<void> showOriginalDocumentDialog(
  BuildContext context, {
  required String filePath,
  required String title,
  required String format,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      insetPadding: const EdgeInsets.all(24),
      child: Column(
        children: [
          ListTile(
            title: Text(title),
            trailing: IconButton(
              tooltip: 'Close',
              onPressed: () => Navigator.pop(ctx),
              icon: const Icon(Icons.close),
            ),
          ),
          Expanded(
            child: _Source.raw(filePath: filePath, format: format),
          ),
        ],
      ),
    ),
  );
}

class _Source extends StatefulWidget {
  final String filePath;
  final String format;
  _Source(MedicalDocument doc)
    : filePath = doc.filePath,
      format = doc.format;
  const _Source.raw({required this.filePath, required this.format});
  @override
  State<_Source> createState() => _SourceState();
}

class _SourceState extends State<_Source> {
  final pdf = PdfViewerController();
  final imageTransform = TransformationController();
  double _imageScale = 1.0;

  @override
  void initState() {
    super.initState();
    pdf.addListener(_onPdfChanged);
    imageTransform.addListener(_onImageTransformChanged);
  }

  @override
  void dispose() {
    pdf.removeListener(_onPdfChanged);
    imageTransform.removeListener(_onImageTransformChanged);
    imageTransform.dispose();
    super.dispose();
  }

  void _onPdfChanged() {
    if (mounted) setState(() {});
  }

  void _onImageTransformChanged() {
    final next = imageTransform.value.getMaxScaleOnAxis();
    if (mounted && (next - _imageScale).abs() > 0.01) {
      setState(() => _imageScale = next);
    }
  }

  void _zoomImageBy(double factor) {
    final next = (_imageScale * factor).clamp(0.5, 10.0);
    final ratio = next / _imageScale;
    imageTransform.value = imageTransform.value.clone()
      ..scaleByDouble(ratio, ratio, 1, 1);
  }

  void _resetImageZoom() {
    imageTransform.value = Matrix4.identity();
  }

  void _fitPdfPage() {
    if (!pdf.isReady || pdf.layout.pageLayouts.isEmpty) return;
    final page = (pdf.pageNumber ?? 1).clamp(1, pdf.layout.pageLayouts.length);
    final fitScale = pdf.alternativeFitScale ?? pdf.coverScale;
    final pageRect = pdf.layout.pageLayouts[page - 1];
    pdf.setZoom(pageRect.center, fitScale);
  }

  void _goToPage(int page) {
    if (!pdf.isReady || pdf.layout.pageLayouts.isEmpty) return;
    final target = page.clamp(1, pdf.pageCount);
    final fitScale = pdf.alternativeFitScale ?? pdf.coverScale;
    final pageRect = pdf.layout.pageLayouts[target - 1];
    final current = pdf.currentZoom;
    if ((current - fitScale).abs() < 0.02) {
      pdf.setZoom(pageRect.center, fitScale);
    } else {
      pdf.goToPage(pageNumber: target, anchor: PdfPageAnchor.all);
    }
  }

  Widget _toolbarButton({
    required WisteriaColorPalette c,
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
  }) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      visualDensity: VisualDensity.compact,
      color: c.textPrimary,
      disabledColor: c.textMuted,
      icon: Icon(icon, size: 19),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = WisteriaColors.of(context);
    final canvasColor = c.isDark
        ? const Color(0xFF1F1F1F)
        : const Color(0xFFE5EAEE);

    if (widget.format != 'pdf') {
      return Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: c.paper,
              border: Border(
                top: BorderSide(color: c.borderSubtle),
                bottom: BorderSide(color: c.border),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _toolbarButton(
                  c: c,
                  icon: Icons.remove_rounded,
                  tooltip: 'Zoom out',
                  onPressed: _imageScale > 0.52
                      ? () => _zoomImageBy(0.8)
                      : null,
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    '${(_imageScale * 100).round()}%',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: c.textPrimary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                _toolbarButton(
                  c: c,
                  icon: Icons.add_rounded,
                  tooltip: 'Zoom in',
                  onPressed: _imageScale < 9.9 ? () => _zoomImageBy(1.25) : null,
                ),
                const SizedBox(width: 8),
                _toolbarButton(
                  c: c,
                  icon: Icons.fit_screen_rounded,
                  tooltip: 'Fit to screen',
                  onPressed: _resetImageZoom,
                ),
              ],
            ),
          ),
          Expanded(
            child: ColoredBox(
              color: canvasColor,
              child: InteractiveViewer(
                transformationController: imageTransform,
                minScale: .5,
                maxScale: 10,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Image.file(
                      File(widget.filePath),
                      fit: BoxFit.contain,
                      errorBuilder: (_, _, _) =>
                          const Center(child: Text('Image unavailable')),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    final ready = pdf.isReady;
    final page = ready ? (pdf.pageNumber ?? 1) : 1;
    final total = ready ? pdf.pageCount : 0;
    final fitZoom = ready ? (pdf.alternativeFitScale ?? pdf.coverScale) : 1.0;
    final relativePercent = ready && fitZoom > 0
        ? (pdf.currentZoom / fitZoom * 100).round()
        : 100;

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: c.paper,
            border: Border(
              top: BorderSide(color: c.borderSubtle),
              bottom: BorderSide(color: c.border),
            ),
          ),
          child: Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 4,
            runSpacing: 4,
            children: [
              _toolbarButton(
                c: c,
                icon: Icons.chevron_left_rounded,
                tooltip: 'Previous page',
                onPressed: ready && page > 1 ? () => _goToPage(page - 1) : null,
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: c.subtleBg,
                  border: Border.all(color: c.borderSubtle),
                ),
                child: Text(
                  ready ? '$page / $total' : '— / —',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: c.textPrimary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              _toolbarButton(
                c: c,
                icon: Icons.chevron_right_rounded,
                tooltip: 'Next page',
                onPressed: ready && page < total
                    ? () => _goToPage(page + 1)
                    : null,
              ),
              Container(
                width: 1,
                height: 20,
                color: c.border,
                margin: const EdgeInsets.symmetric(horizontal: 8),
              ),
              _toolbarButton(
                c: c,
                icon: Icons.remove_rounded,
                tooltip: 'Zoom out',
                onPressed: ready && relativePercent > 100
                    ? () => pdf.zoomDown()
                    : null,
              ),
              SizedBox(
                width: 48,
                child: Text(
                  '$relativePercent%',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: c.textPrimary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              _toolbarButton(
                c: c,
                icon: Icons.add_rounded,
                tooltip: 'Zoom in',
                onPressed: ready ? () => pdf.zoomUp() : null,
              ),
              _toolbarButton(
                c: c,
                icon: Icons.fit_screen_rounded,
                tooltip: 'Fit full page',
                onPressed: ready ? _fitPdfPage : null,
              ),
            ],
          ),
        ),
        Expanded(
          child: PdfViewer.file(
            widget.filePath,
            controller: pdf,
            params: PdfViewerParams(
              margin: 16,
              backgroundColor: canvasColor,
              pageAnchor: PdfPageAnchor.all,
              sizeDelegateProvider: PdfViewerSizeDelegateProviderLegacy(
                useAlternativeFitScaleAsMinScale: true,
                calculateInitialZoom:
                    (document, controller, fitZoom, coverZoom) => fitZoom,
              ),
              onViewerReady: (document, controller) {
                if (controller.layout.pageLayouts.isEmpty) return;
                final fitScale =
                    controller.alternativeFitScale ?? controller.coverScale;
                controller.setZoom(
                  controller.layout.pageLayouts.first.center,
                  fitScale,
                  duration: Duration.zero,
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}
