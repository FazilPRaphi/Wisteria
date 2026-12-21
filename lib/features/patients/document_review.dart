part of 'patient_medical_history_page.dart';

typedef _ReviewEdits = ({
  String title,
  String category,
  DateTime? date,
  String insight,
  String notes,
  List<Json> entries,
});

class _DocumentReview extends StatefulWidget {
  final MedicalDocument doc;
  final Map<String, _ReviewEdits> pending;
  final Patient patient;
  final MedicalDocumentRepository repo;
  final Future<void> Function() reload;
  final VoidCallback? retry, back;
  const _DocumentReview({
    super.key,
    required this.doc,
    required this.pending,
    required this.repo,
    required this.patient,
    required this.reload,
    this.retry,
    this.back,
  });
  @override
  State<_DocumentReview> createState() => _ReviewState();
}

class _ReviewState extends State<_DocumentReview> {
  final title = TextEditingController(),
      insight = TextEditingController(),
      notes = TextEditingController();
  MedicalDocument get doc => widget.doc;
  late String category;
  late List<Json> entries;
  late List<Json> pages;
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
    pages = (jsonDecode(doc.pagesJson ?? '[]') as List).cast<Json>();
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
      if (pages.any((p) => (p['text'] as String).trim().isEmpty))
        'One or more pages have no readable text.',
      if (pages.any(
        (p) => ((p['blocks'] ?? []) as List).any((b) => b['confidence'] < .85),
      ))
        'Low OCR confidence. Check flagged lines in the transcript.',
      ...List<String>.from(original['warnings'] ?? []),
    ];
    return LayoutBuilder(
      builder: (context, box) {
        final canCompare = box.maxWidth >= 800;
        final form = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (busy) ...[
              const LinearProgressIndicator(),
              Text(
                deleting
                    ? 'Deleting medical record…'
                    : 'Saving medical record…',
                style: c.small,
              ),
            ],
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (widget.back != null)
                        TextButton.icon(
                          onPressed: widget.back,
                          icon: const Icon(Icons.arrow_back, size: 16),
                          label: const Text('Records'),
                        ),
                      Text(
                        widget.pending.containsKey(doc.id)
                            ? 'Unsaved changes'
                            : doc.status,
                        style: c.heading.copyWith(color: c.accent),
                      ),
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
                          size: 18,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: title,
                    onChanged: changed,
                    style: c.heading,
                    decoration: const InputDecoration(
                      labelText: 'Document title',
                    ),
                  ),
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 12,
                    children: [
                      DropdownButton<String>(
                        value: category,
                        items: [
                          for (final name in categories)
                            DropdownMenuItem(value: name, child: Text(name)),
                        ],
                        onChanged: (v) {
                          setState(() => category = v!);
                          changed();
                        },
                      ),
                      OutlinedButton.icon(
                        onPressed: pickDate,
                        icon: const Icon(Icons.event, size: 16),
                        label: Text(
                          date == null
                              ? 'Set clinical date'
                              : 'Clinical date · ${dayKey(date!)}',
                        ),
                      ),
                      TextButton(
                        onPressed: () =>
                            chooseDate(DateUtils.dateOnly(DateTime.now())),
                        child: const Text('Today'),
                      ),
                    ],
                  ),
                  if (dates.isNotEmpty)
                    Wrap(
                      spacing: 6,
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
                  if (warnings.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.all(10),
                      margin: const EdgeInsets.symmetric(vertical: 8),
                      color: c.warning.withValues(alpha: .09),
                      child: Text(
                        warnings.join('\n'),
                        style: c.small.copyWith(color: c.textPrimary),
                      ),
                    ),
                  const SizedBox(height: 12),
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
                  const SizedBox(height: 14),
                  for (final kind in factKinds)
                    if (entries.any((e) => e['kind'] == kind) &&
                        !dateKinds.contains(kind) &&
                        kind != 'Title' &&
                        kind != 'Category') ...[
                      Text(kind, style: c.heading),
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
                          trailing: const Icon(Icons.edit_outlined, size: 16),
                          onTap: () => edit(item),
                        ),
                      const Divider(),
                    ],
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => edit(),
                      icon: const Icon(Icons.add, size: 16),
                      label: const Text('Add clinical information'),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: notes,
                    onChanged: changed,
                    minLines: 2,
                    maxLines: 6,
                    decoration: const InputDecoration(
                      labelText: 'Doctor corrections and notes',
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(doc.originalName, style: c.heading),
                  Text(
                    'Imported ${dayKey(doc.importedAt)}   ·   ${doc.format.toUpperCase()}   ·   ${doc.byteCount} bytes',
                    style: c.small,
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: view,
                      icon: const Icon(Icons.open_in_new, size: 16),
                      label: const Text('View Original Document'),
                    ),
                  ),
                  if (pages.isNotEmpty)
                    ExpansionTile(
                      title: const Text('Extracted text & OCR confidence'),
                      tilePadding: EdgeInsets.zero,
                      children: [
                        for (final page in pages)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              "Page ${page['page']} · ${page['method']}",
                            ),
                            subtitle: SelectableText(
                              (page['blocks'] as List?)?.isNotEmpty == true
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
              ),
            ),
            Divider(height: 1, color: c.border),
            if (error != null) Text(error!, style: TextStyle(color: c.error)),
            Padding(
              padding: const EdgeInsets.all(10),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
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
                    onPressed: busy ? null : () => save(false),
                    child: const Text('Save Draft'),
                  ),
                  if (doc.status != verified)
                    TextButton(
                      onPressed: busy || widget.retry == null
                          ? null
                          : () async {
                              if ((doc.reviewedJson == null &&
                                      !widget.pending.containsKey(doc.id)) ||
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
                            widget.back?.call();
                          },
                    child: const Text('Cancel'),
                  ),
                ],
              ),
            ),
          ],
        );
        return c.sheet(
          child: split && canCompare
              ? Row(
                  children: [
                    Expanded(child: form),
                    VerticalDivider(width: 1, color: c.border),
                    Expanded(child: _Source(doc)),
                  ],
                )
              : form,
        );
      },
    );
  }
}

class _Source extends StatefulWidget {
  final MedicalDocument doc;
  const _Source(this.doc);
  @override
  State<_Source> createState() => _SourceState();
}

class _SourceState extends State<_Source> {
  final pdf = PdfViewerController();
  @override
  Widget build(BuildContext context) {
    final d = widget.doc;
    if (d.format != 'pdf') {
      return InteractiveViewer(
        minScale: .5,
        maxScale: 10,
        child: Image.file(
          File(d.filePath),
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) =>
              const Center(child: Text('Image unavailable')),
        ),
      );
    }
    return Column(
      children: [
        Wrap(
          children: [
            IconButton(
              tooltip: 'Previous page',
              onPressed: () {
                if (pdf.isReady && (pdf.pageNumber ?? 1) > 1) {
                  pdf.goToPage(pageNumber: pdf.pageNumber! - 1);
                }
              },
              icon: const Icon(Icons.chevron_left),
            ),
            IconButton(
              tooltip: 'Next page',
              onPressed: () {
                if (pdf.isReady && (pdf.pageNumber ?? 1) < pdf.pageCount) {
                  pdf.goToPage(pageNumber: (pdf.pageNumber ?? 1) + 1);
                }
              },
              icon: const Icon(Icons.chevron_right),
            ),
            IconButton(
              tooltip: 'Zoom out',
              onPressed: () {
                if (pdf.isReady) pdf.zoomDown();
              },
              icon: const Icon(Icons.zoom_out),
            ),
            IconButton(
              tooltip: 'Zoom in',
              onPressed: () {
                if (pdf.isReady) pdf.zoomUp();
              },
              icon: const Icon(Icons.zoom_in),
            ),
          ],
        ),
        Expanded(child: PdfViewer.file(d.filePath, controller: pdf)),
      ],
    );
  }
}
