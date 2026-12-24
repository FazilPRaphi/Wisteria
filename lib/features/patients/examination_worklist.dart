part of 'patient_examination_records_page.dart';

class _ArchiveToolbar extends StatelessWidget {
  final TextEditingController search;
  final String? modality, status;
  final List<String> modalities, statuses;
  final DateTimeRange? range;
  final bool ascending;
  final ValueChanged<String?> onModality, onStatus;
  final VoidCallback onSearch, onDates, onSort, onClear;
  const _ArchiveToolbar({
    required this.search,
    required this.onSearch,
    required this.modality,
    required this.modalities,
    required this.onModality,
    required this.status,
    required this.statuses,
    required this.onStatus,
    required this.range,
    required this.onDates,
    required this.ascending,
    required this.onSort,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final c = WisteriaColors.of(context);
    final controlStyle = Theme.of(
      context,
    ).textTheme.bodyMedium!.copyWith(fontSize: 13, color: c.textPrimary);
    Widget filter(
      String title,
      List<String> options,
      String? value,
      ValueChanged<String?> onChanged,
      double width,
    ) {
      return Container(
        width: width,
        decoration: c.frame,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            key: ValueKey(title),
            isExpanded: true,
            value: value ?? '',
            style: controlStyle,
            dropdownColor: c.paper,
            menuMaxHeight: 350,
            isDense: true,
            icon: Icon(Icons.expand_more, color: c.textSecondary, size: 17),
            items: [
              for (final v in ['', ...options])
                DropdownMenuItem(
                  value: v,
                  child: Text(
                    v.isEmpty
                        ? title
                        : title == 'All statuses'
                        ? _statusLabel(v)
                        : v,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: (v) => onChanged(v == '' ? null : v),
          ),
        ),
      );
    }

    Widget button(IconData icon, String label, VoidCallback action) =>
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: c.textPrimary,
            backgroundColor: c.paper,
            textStyle: controlStyle,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            minimumSize: Size.zero,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(4),
            ),
            side: BorderSide(color: c.border),
          ),
          icon: Icon(icon, size: 16, color: c.textSecondary),
          label: Text(label),
          onPressed: action,
        );
    final field = TextField(
      controller: search,
      onChanged: (_) => onSearch(),
      style: controlStyle,
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: c.paper,
        contentPadding: const EdgeInsets.symmetric(
          vertical: 10,
          horizontal: 10,
        ),
        hintText: 'Search ID, model, finding or notes',
        hintStyle: c.label,
        prefixIcon: Icon(Icons.search, size: 18, color: c.textSecondary),
        prefixIconConstraints: const BoxConstraints(minWidth: 36),
        enabledBorder: OutlineInputBorder(
          borderSide: BorderSide(color: c.border),
          borderRadius: BorderRadius.circular(4),
        ),
        suffixIcon: search.text.isEmpty
            ? null
            : IconButton(
                tooltip: 'Clear search',
                onPressed: () {
                  search.clear();
                  onSearch();
                },
                icon: const Icon(Icons.close, size: 16),
              ),
      ),
    );
    return LayoutBuilder(
      builder: (context, box) {
        final dateWidth = range == null ? 114.0 : 224.0;
        final single = box.maxWidth >= dateWidth + 840;
        final h = math.max(
          38.0,
          MediaQuery.textScalerOf(context).scale(13) * 2 + 12,
        );
        final filters = [
          filter('All modalities', modalities, modality, onModality, 168),
          filter('All statuses', statuses, status, onStatus, 140),
          SizedBox(
            width: dateWidth,
            child: button(
              Icons.date_range_outlined,
              range == null
                  ? 'All dates'
                  : '${_date(range!.start)} – ${_date(range!.end)}',
              onDates,
            ),
          ),
          button(
            ascending ? Icons.arrow_upward : Icons.arrow_downward,
            ascending ? 'Oldest first' : 'Newest first',
            onSort,
          ),
          TextButton.icon(
            style: TextButton.styleFrom(
              foregroundColor: c.accent,
              textStyle: controlStyle,
            ),
            onPressed: onClear,
            icon: const Icon(Icons.filter_alt_off_outlined, size: 16),
            label: const Text('Clear filters'),
          ),
        ];
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: single
                  ? math.min(480, box.maxWidth - dateWidth - 604)
                  : box.maxWidth,
              height: h,
              child: field,
            ),
            for (final control in filters) SizedBox(height: h, child: control),
          ],
        );
      },
    );
  }
}

class _Status extends StatelessWidget {
  final ArchiveEntry entry;
  const _Status(this.entry);
  @override
  Widget build(BuildContext context) {
    final c = WisteriaColors.of(context);
    final s = entry.screening;
    final color = s.completed
        ? (c.dark ? c.success : const Color(0xff16715d))
        : s.pending
        ? (c.dark ? c.warning : const Color(0xff895919))
        : c.textSecondary;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          s.completed
              ? Icons.check_circle_outline
              : s.pending
              ? Icons.schedule
              : Icons.info_outline,
          color: color,
          size: 14,
        ),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            _statusLabel(s.status),
            style: c.label.copyWith(color: color, fontWeight: FontWeight.w600),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}

IconData _modalityIcon(String value) {
  final type = value.toLowerCase();
  if (type.contains('mri')) return Icons.donut_large;
  if (type.contains('ray')) return Icons.scanner_outlined;
  if (type.contains('retin') || type.contains('fundus')) {
    return Icons.visibility_outlined;
  }
  if (type.contains('dermo')) return Icons.biotech_outlined;
  return Icons.image_outlined;
}

typedef _RecordAction = void Function(ArchiveEntry entry, _Action action);

class _Worklist extends StatefulWidget {
  final List<ArchiveEntry> rows;
  final String selectedId;
  final bool previewOpen, ascending;
  final VoidCallback onToggle, onSort;
  final _RecordAction onAction;
  const _Worklist({
    super.key,
    required this.rows,
    required this.selectedId,
    required this.previewOpen,
    required this.onAction,
    required this.onToggle,
    required this.ascending,
    required this.onSort,
  });
  @override
  State<_Worklist> createState() => _WorklistState();
}

class _WorklistState extends State<_Worklist> {
  final _horizontal = ScrollController();
  final _vertical = ScrollController();

  @override
  void dispose() {
    _horizontal.dispose();
    _vertical.dispose();
    super.dispose();
  }

  Widget _cells(List<Widget> children) {
    const flex = [12, 16, 14, 18, 15, 13, 9];
    return Row(
      children: [
        for (final (index, child) in children.indexed)
          if (index == children.length - 1)
            SizedBox(width: 76, child: child)
          else
            Expanded(
              flex: flex[index],
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: child,
              ),
            ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = WisteriaColors.of(context);
    final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
    return Container(
      decoration: c.frame,
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Examinations (${widget.rows.length})',
                    style: c.section,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                TextButton.icon(
                  onPressed: widget.onToggle,
                  style: TextButton.styleFrom(
                    foregroundColor: c.accent,
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: Icon(
                    widget.previewOpen
                        ? Icons.last_page
                        : Icons.view_sidebar_outlined,
                    size: 16,
                  ),
                  label: Text(
                    widget.previewOpen ? 'Hide preview' : 'Preview',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) {
                final width = math.max(box.maxWidth, 866.0 * scale);
                final header = Material(
                  color: c.dark ? c.surfaceContainer : c.surfaceLow,
                  child: DefaultTextStyle.merge(
                    style: c.label.copyWith(fontWeight: FontWeight.w600),
                    child: Container(
                      height: 38 * scale,
                      decoration: BoxDecoration(
                        border: Border.symmetric(
                          horizontal: BorderSide(color: c.border),
                        ),
                      ),
                      child: _cells([
                        const Text('Exam ID'),
                        const Text('Modality'),
                        InkWell(
                          onTap: widget.onSort,
                          child: Row(
                            children: [
                              const Flexible(child: Text('Date / time')),
                              const SizedBox(width: 3),
                              Icon(
                                widget.ascending
                                    ? Icons.arrow_upward
                                    : Icons.arrow_downward,
                                size: 13,
                                color: c.accent,
                              ),
                            ],
                          ),
                        ),
                        const Text('Model'),
                        const Text('AI finding'),
                        const Text('Status'),
                        const Text('Report'),
                        const Center(child: Text('Actions')),
                      ]),
                    ),
                  ),
                );
                return ScrollConfiguration(
                  behavior: ScrollConfiguration.of(
                    context,
                  ).copyWith(scrollbars: false),
                  child: Scrollbar(
                    controller: _horizontal,
                    thumbVisibility: true,
                    notificationPredicate: (n) =>
                        n.metrics.axis == Axis.horizontal,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      controller: _horizontal,
                      padding: EdgeInsets.only(
                        bottom: width > box.maxWidth ? 10 : 0,
                      ),
                      child: SizedBox(
                        width: width,
                        child: Column(
                          children: [
                            header,
                            Expanded(
                              child: Scrollbar(
                                controller: _vertical,
                                thumbVisibility: true,
                                child: ListView.builder(
                                  controller: _vertical,
                                  itemExtent: 52 * scale,
                                  itemCount: widget.rows.length,
                                  itemBuilder: (context, index) =>
                                      _row(c, widget.rows[index]),
                                ),
                              ),
                            ),
                          ],
                        ),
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

  Widget _row(WisteriaColorPalette c, ArchiveEntry entry) {
    final s = entry.screening;
    final id = entry.exam.id;
    final date = entry.exam.examinationDate;
    final selected = id == widget.selectedId;
    final open = s.pending ? 'Resume examination' : 'Open examination';
    void act(_Action action) => widget.onAction(entry, action);
    Widget cell(String text, {Color? color, String? tooltip}) =>
        WisteriaTooltip(
          message: tooltip ?? text,
          child: Text(
            text,
            style: c.label.copyWith(
              color: color ?? c.textPrimary,
              fontSize: 12.5,
            ),
            overflow: TextOverflow.ellipsis,
            maxLines: 1,
          ),
        );
    return Semantics(
      selected: selected,
      child: Material(
        color: selected ? c.tint : c.paper,
        child: InkWell(
          key: ValueKey('record-$id'),
          onTap: () => act(_Action.preview),
          focusColor: c.primary.withValues(alpha: .15),
          hoverColor: c.primary.withValues(alpha: .07),
          child: Container(
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: c.borderSubtle),
                left: BorderSide(
                  width: 3,
                  color: selected ? c.accent : Colors.transparent,
                ),
              ),
            ),
            child: _cells([
              cell(
                id.length > 10 ? '${id.substring(0, 8)}…' : id,
                color: c.accent,
                tooltip: id,
              ),
              Row(
                children: [
                  Icon(
                    entry.isMixed
                        ? Icons.layers_rounded
                        : _modalityIcon(entry.modality),
                    size: 16,
                    color: entry.isMixed ? c.accent : c.textSecondary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: entry.isMixed
                        ? WisteriaTooltip(
                            message: entry.includedModels.isEmpty
                                ? 'Mixed examination'
                                : 'Mixed: ${entry.includedModels.join(', ')}',
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: c.accent.withValues(alpha: .10),
                                border: Border.all(
                                  color: c.accent.withValues(alpha: .35),
                                ),
                              ),
                              child: Text(
                                'Mixed',
                                style: c.label.copyWith(
                                  color: c.accent,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 11.5,
                                ),
                                overflow: TextOverflow.ellipsis,
                                maxLines: 1,
                              ),
                            ),
                          )
                        : cell(entry.modality),
                  ),
                ],
              ),
              Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  cell(_date(date)),
                  Text(_time(date), style: c.label),
                ],
              ),
              cell(
                entry.isMixed
                    ? (entry.includedModels.isEmpty
                          ? 'Multiple models'
                          : entry.includedModels.join(', '))
                    : (s.model ?? '—'),
              ),
              cell(
                entry.isMixed
                    ? '${entry.completedModels}/${entry.totalModels} runs · ${entry.acknowledgementLabel}'
                    : s.classification,
                color: entry.isMixed
                    ? c.accent
                    : (s.prediction == null ? c.textSecondary : c.textPrimary),
              ),
              _Status(entry),
              if (entry.hasReport)
                InkWell(
                  onTap: () => act(_Action.report),
                  child: cell(
                    entry.reportLabel,
                    color: c.accent,
                    tooltip: 'View final report',
                  ),
                )
              else
                cell(entry.reportLabel, color: c.textSecondary),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    tooltip: open,
                    onPressed: () => act(_Action.open),
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      s.pending ? Icons.play_arrow_outlined : Icons.open_in_new,
                      size: 17,
                      color: c.accent,
                    ),
                  ),
                  SizedBox(
                    width: 32,
                    child: PopupMenuButton<_Action>(
                      tooltip: 'Record actions',
                      padding: EdgeInsets.zero,
                      icon: Icon(
                        Icons.more_vert,
                        size: 18,
                        color: c.textSecondary,
                      ),
                      color: c.paper,
                      onSelected: act,
                      itemBuilder: (context) => [
                        const PopupMenuItem(
                          value: _Action.preview,
                          child: Text('Preview examination'),
                        ),
                        PopupMenuItem(value: _Action.open, child: Text(open)),
                        if (entry.hasReport)
                          const PopupMenuItem(
                            value: _Action.report,
                            child: Text('View final report'),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
