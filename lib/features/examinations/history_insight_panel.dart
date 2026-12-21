import 'dart:convert';
import 'package:drift/drift.dart' show OrderingTerm;
import 'package:flutter/material.dart';

import '../../core/database/database.dart';
import '../../core/database/repositories/medical_document_repository.dart';
import '../../core/services/clinical_extraction.dart';
import '../../core/services/document_extraction.dart';
import '../../core/services/examination_context.dart';
import '../../core/theme/wisteria_theme.dart';

class HistoryInsightPanel extends StatefulWidget {
  final WisteriaDatabase database;
  final String examinationId;
  final Json? prediction;
  final TextEditingController? notes;
  const HistoryInsightPanel({
    super.key,
    required this.database,
    required this.examinationId,
    this.prediction,
    this.notes,
  });
  @override
  State<HistoryInsightPanel> createState() => _HistoryInsightPanelState();
}

class _HistoryInsightPanelState extends State<HistoryInsightPanel> {
  Examination? exam;
  AiAnalyse? analysis;
  List<MedicalDocument> documents = [];
  List<EvidenceData> evidence = [];
  final older = <String>{};
  String range = '6 Months';
  String? error;
  bool busy = false;
  WisteriaDatabase get db => widget.database;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final row = await (db.select(
        db.examinations,
      )..where((e) => e.id.equals(widget.examinationId))).getSingle();
      final docs = await MedicalDocumentRepository(
        db,
        row.patientId,
      ).verifiedHistory();
      final last =
          await (db.select(db.aiAnalyses)
                ..where((a) => a.examinationId.equals(row.id))
                ..orderBy([(a) => OrderingTerm.desc(a.generatedAt)])
                ..limit(1))
              .getSingleOrNull();
      final refs = last == null
          ? <EvidenceData>[]
          : await (db.select(
              db.evidence,
            )..where((e) => e.analysisId.equals(last.id))).get();
      if (!mounted) return;
      setState(() {
        exam = row;
        analysis = last;
        documents = docs;
        evidence = refs;
        if (windows.contains(row.previousDataRange)) {
          range = row.previousDataRange;
        }
      });
    } catch (e) {
      if (mounted) setState(() => error = importError(e));
    }
  }

  Future<void> generate() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await ExaminationContext(db).generate(
        widget.examinationId,
        window: range,
        older: older,
        notes: widget.notes?.text,
        currentPrediction: widget.prediction,
      );
      if (mounted) await load();
    } catch (e) {
      if (mounted) setState(() => error = importError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = WisteriaColors.of(context);
    final previous = documents.where(
      (d) =>
          d.status == verified &&
          d.clinicalDate != null &&
          d.clinicalDate!.isBefore(windowStart(exam!.examinationDate, range)),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Material(
        color: c.surfaceLow,
        shape: Border.all(color: c.border),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Clinical insight with history',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: c.textPrimary,
                  fontSize: 15,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                'Use saved patient history and verified documents. The generated draft requires clinician review.',
                style: TextStyle(color: c.textSecondary, fontSize: 12),
              ),
              if (exam != null) ...[
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text('Previous'),
                    for (final w in windows)
                      ChoiceChip(
                        label: Text(w),
                        selected: range == w,
                        onSelected: busy
                            ? null
                            : (_) => setState(() {
                                range = w;
                                older.clear();
                              }),
                      ),
                  ],
                ),
                if (previous.isNotEmpty)
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: Text(
                      'Include older records (${older.length})',
                      style: const TextStyle(fontSize: 13),
                    ),
                    children: [
                      for (final d in previous)
                        CheckboxListTile(
                          dense: true,
                          title: Text(d.title),
                          subtitle: Text(dayKey(d.clinicalDate!)),
                          value: older.contains(d.id),
                          onChanged: busy
                              ? null
                              : (v) => setState(() {
                                  if (v == true) {
                                    older.add(d.id);
                                  } else {
                                    older.remove(d.id);
                                  }
                                }),
                        ),
                    ],
                  ),
                FilledButton.icon(
                  onPressed: busy ? null : generate,
                  icon: const Icon(Icons.auto_awesome_outlined, size: 16),
                  label: Text(
                    busy ? 'Generating locally…' : 'Generate clinical insight',
                  ),
                ),
                if (busy) const LinearProgressIndicator(),
              ],
              if (error != null) Text(error!, style: TextStyle(color: c.error)),
              if (analysis case final a?) ...[
                const Divider(),
                Text(
                  'Last saved AI draft · ${a.contextWindow} · ${a.generatedAt.toLocal().toString().substring(0, 16)}',
                  style: TextStyle(color: c.textSecondary, fontSize: 12),
                ),
                const SizedBox(height: 6),
                SelectableText(a.summary ?? ''),
                if (a.uncertainty?.isNotEmpty == true)
                  Text(
                    a.uncertainty!,
                    style: TextStyle(color: c.textSecondary),
                  ),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: const Text('Source snapshots'),
                  children: [
                    for (final ref in evidence)
                      ListTile(
                        dense: true,
                        title: Text(
                          '${ref.relevance == null ? '' : '[${ref.relevance}] '}${ref.sourceType} · ${ref.sourceDate == null ? '' : dayKey(ref.sourceDate!)}',
                        ),
                        subtitle: SelectableText(_source(ref.content)),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String _source(String text) {
    try {
      final obj = jsonDecode(text) as Map;
      return [
        obj['title'],
        obj['detail'],
        obj['type'],
        obj['notes'],
        obj['onnx'],
      ].where((v) => v != null).join('\n');
    } catch (_) {
      return text;
    }
  }
}
