import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../database.dart';
import '../sync/sync_outbox_service.dart';
import '../../services/clinical_extraction.dart';
import '../../services/document_extraction.dart';
import '../../services/ollama_service.dart';
import '../../storage/portable_file_storage.dart';

const verified = 'Verified',
    draft = 'Draft',
    failed = 'Failed',
    awaiting = 'Awaiting review';
String importError(Object e) => switch (e) {
  FormatException() => e.message,
  OllamaException() => e.message,
  FileSystemException() =>
    'Cannot access local storage. Check the file and available disk space.',
  _ =>
    'Could not complete this operation. Check the document or local database and retry.',
};

Future<String> _hash(String path) => Isolate.run(
  () async => (await sha256.bind(File(path).openRead()).first).toString(),
);

class MedicalDocumentRepository {
  final WisteriaDatabase db;
  final String patientId;
  final Directory? root;
  MedicalDocumentRepository(this.db, this.patientId, {this.root});
  static const _uuid = Uuid();
  Future<String> _path(String id, String format) async {
    final directory = root ?? await getApplicationSupportDirectory();
    return p.join(
      directory.path,
      'Wisteria',
      'patients',
      Uri.encodeComponent(patientId).replaceAll('.', '%2E'),
      'documents',
      id,
      'original.$format',
    );
  }

  Future<List<MedicalDocument>> all() =>
      (db.select(db.medicalDocuments)
            ..where((d) => d.patientId.equals(patientId))
            ..orderBy([
              (d) => OrderingTerm.desc(d.clinicalDate),
              (d) => OrderingTerm.desc(d.importedAt),
            ]))
          .get();

  /// Lightweight document listing that omits `pages_json` (raw OCR transcripts
  /// and bounding boxes) so opening the history screen stays fast.
  Future<List<MedicalDocument>> listSummaries() => db
      .customSelect(
        '''SELECT id, patient_id, original_name, file_path, format, byte_count,
              checksum, imported_at, clinical_date, title, category, status,
              extraction_json, reviewed_json, notes, failure, verified_at,
              relative_path, storage_object_path, file_sync_status,
              cloud_id, workspace_id, created_at, updated_at, local_revision,
              last_synced_version, sync_status, last_synced_at, deleted_at,
              archived_at
       FROM medical_documents
       WHERE patient_id = ? AND deleted_at IS NULL
       ORDER BY clinical_date DESC, imported_at DESC''',
        variables: [Variable(patientId)],
        readsFrom: {db.medicalDocuments},
      )
      .map((row) => db.medicalDocuments.map(row.data))
      .get();

  /// Loads raw OCR page data for a single document on demand.
  Future<String?> getPagesJson(String id) async {
    final row = await db
        .customSelect(
          'SELECT pages_json FROM medical_documents WHERE patient_id = ? AND id = ?',
          variables: [Variable(patientId), Variable(id)],
          readsFrom: {db.medicalDocuments},
        )
        .getSingleOrNull();
    return row?.readNullable<String>('pages_json');
  }
  // Omit the OCR transcript, boxes and raw model output when building exam
  // context. Only the reviewed fields are used by that workflow.
  Future<List<MedicalDocument>> verifiedHistory() => db
      .customSelect(
        '''SELECT id, patient_id, original_name, file_path, format, byte_count,
              checksum, imported_at, clinical_date, title, category, status,
              reviewed_json, notes, verified_at,
              relative_path, storage_object_path, file_sync_status,
              cloud_id, workspace_id, created_at, updated_at, local_revision,
              last_synced_version, sync_status, last_synced_at, deleted_at,
              archived_at
       FROM medical_documents
       WHERE patient_id = ? AND status = ? AND verified_at IS NOT NULL
         AND clinical_date IS NOT NULL AND reviewed_json IS NOT NULL
         AND deleted_at IS NULL
       ORDER BY clinical_date DESC''',
        variables: [Variable(patientId), const Variable(verified)],
      )
      .map((row) => db.medicalDocuments.map(row.data))
      .get();

  Future<MedicalDocument> get(String id) => (db.select(
    db.medicalDocuments,
  )..where((d) => d.patientId.equals(patientId) & d.id.equals(id))).getSingle();
  Future<void> _update(String id, MedicalDocumentsCompanion values) async {
    final existing = await get(id);
    final outbox = SyncOutboxService(db);
    final workspaceId =
        existing.workspaceId ?? await outbox.getOrCreateDefaultWorkspaceId();
    final cloudId = existing.cloudId ??
        await outbox.getOrCreateCloudId(
          entityType: SyncEntityType.medicalDocument,
          localId: id,
          workspaceId: workspaceId,
        );
    final nextRevision = existing.localRevision + 1;
    final now = DateTime.now().toUtc();

    final enriched = values.copyWith(
      cloudId: Value(cloudId),
      workspaceId: Value(workspaceId),
      updatedAt: Value(now),
      localRevision: Value(nextRevision),
      syncStatus: const Value(SyncState.pending),
    );

    if (await (db.update(db.medicalDocuments)
              ..where((d) => d.patientId.equals(patientId) & d.id.equals(id)))
            .write(enriched) !=
        1) {
      throw const FormatException(
        'This patient record is no longer available.',
      );
    }

    await outbox.enqueueMutation(
      entityType: SyncEntityType.medicalDocument,
      entityId: id,
      cloudId: cloudId,
      workspaceId: workspaceId,
      operation: SyncOperation.upsert,
      localRevision: nextRevision,
      baseCloudVersion: existing.lastSyncedVersion,
    );
  }

  Future<MedicalDocument> prepare(String path, ImportJob job) async {
    job.stage('Preparing document');
    final src = File(path);
    final format = p.extension(path).toLowerCase().replaceFirst('.', '');
    if (!['pdf', 'jpg', 'jpeg', 'png'].contains(format) ||
        await src.length() < 8) {
      throw const FormatException('Select a nonempty PDF, PNG or JPEG file.');
    }
    final header = await src.openRead(0, 8).first;
    if (!(switch (format) {
      'pdf' =>
        ascii.decode(header.take(5).toList(), allowInvalid: true) == '%PDF-',
      'png' =>
        header[0] == 137 &&
            header[1] == 80 &&
            header[2] == 78 &&
            header[3] == 71,
      _ => header[0] == 255 && header[1] == 216 && header[2] == 255,
    })) {
      throw const FormatException(
        'The file content does not match its extension.',
      );
    }
    final checksum = await _hash(path);
    final existing =
        await (db.select(db.medicalDocuments)..where(
              (d) =>
                  d.patientId.equals(patientId) & d.checksum.equals(checksum),
            ))
            .getSingleOrNull();
    if (existing != null) {
      throw FormatException(
        'Already imported: ${existing.title}. Select that record to review or retry.',
      );
    }
    job.check();
    final id = _uuid.v4();
    final target = File(await _path(id, format));
    await target.parent.create(recursive: true);
    try {
      await src.copy(target.path);
      final copied = target.path;
      if (await _hash(copied) != checksum) {
        throw const FormatException('File changed during import. Retry.');
      }
      job.check();
      final bytes = await target.length();
      final relativePath = await PortableFileStorage.toRelativePath(
        target.path,
        root: root,
      );
      return await db.transaction(() async {
        await (db.select(
          db.patients,
        )..where((p) => p.id.equals(patientId))).getSingle();
        final outbox = SyncOutboxService(db);
        final workspaceId = await outbox.getOrCreateDefaultWorkspaceId();
        final cloudId = await outbox.getOrCreateCloudId(
          entityType: SyncEntityType.medicalDocument,
          localId: id,
          workspaceId: workspaceId,
        );
        final now = DateTime.now().toUtc();
        await db
            .into(db.medicalDocuments)
            .insert(
              MedicalDocumentsCompanion.insert(
                id: id,
                patientId: patientId,
                originalName: p.basename(path),
                filePath: target.path,
                format: format,
                byteCount: bytes,
                checksum: checksum,
                importedAt: DateTime.now(),
                title: p.basenameWithoutExtension(path),
                category: 'Other',
                status: draft,
                relativePath: Value(relativePath),
                cloudId: Value(cloudId),
                workspaceId: Value(workspaceId),
                createdAt: Value(now),
                updatedAt: Value(now),
                localRevision: const Value(1),
                syncStatus: const Value(SyncState.pending),
              ),
            );
        await outbox.enqueueMutation(
          entityType: SyncEntityType.medicalDocument,
          entityId: id,
          cloudId: cloudId,
          workspaceId: workspaceId,
          operation: SyncOperation.upsert,
          localRevision: 1,
        );
        return get(id);
      });
    } catch (_) {
      if (await target.exists()) await target.delete();
      rethrow;
    }
  }

  Future<MedicalDocument> process(
    String id,
    ImportJob job, {
    DocumentExtraction? reader,
    ClinicalExtraction? extractor,
  }) async {
    final doc = await get(id);
    if (doc.status == verified) {
      throw const FormatException(
        'Save as a draft before reprocessing a verified document.',
      );
    }
    try {
      final path = doc.filePath;
      job.check();
      if (await _hash(path) != doc.checksum) {
        throw const FormatException(
          'Stored source differs from the imported file.',
        );
      }
      final pages = doc.pagesJson == null
          ? await (reader ?? DocumentExtraction()).extract(path, job)
          : (jsonDecode(doc.pagesJson!) as List).cast<Json>();
      job.check();
      if (doc.pagesJson == null) {
        await _update(
          id,
          MedicalDocumentsCompanion(pagesJson: Value(jsonEncode(pages))),
        );
      }
      final result = await (extractor ?? ClinicalExtraction(OllamaService()))
          .analyze(pages, job);
      job.check();
      final candidates = facts(
        result,
      ).where((f) => dateKinds.contains(f['kind'])).toList();
      final events = candidates.where((f) => f['kind'] != 'Report issue');
      final dates = (events.isEmpty ? candidates : events)
          .map((f) => clinicalDay(f['name']))
          .toSet();
      final proposed = dates.length == 1 ? dates.first : null;
      final category = result['category'];
      await _update(
        id,
        MedicalDocumentsCompanion(
          extractionJson: Value(jsonEncode(result)),
          reviewedJson: const Value(null),
          status: const Value(awaiting),
          failure: const Value(null),
          title: Value(result['title'] ?? doc.title),
          category: Value(
            categories.contains(category) ? category : doc.category,
          ),
          clinicalDate: Value(
            doc.clinicalDate ??
                (proposed?.isAfter(DateTime.now()) == false ? proposed : null),
          ),
        ),
      );
    } catch (error) {
      await _update(
        id,
        MedicalDocumentsCompanion(
          status: Value(job.stopped ? draft : failed),
          failure: Value(
            job.stopped ? 'Processing cancelled.' : importError(error),
          ),
        ),
      );
    }
    return get(id);
  }

  Future<void> save(
    String id, {
    required String title,
    required String category,
    required DateTime? date,
    required String notes,
    required Json data,
    required bool verify,
  }) async {
    final doc = await get(id);
    if (title.trim().isEmpty) {
      throw const FormatException('Enter a document title.');
    }
    if (verify &&
        (doc.extractionJson == null ||
            date == null ||
            date.isAfter(DateTime.now()) ||
            doc.failure != null ||
            ((data['insight'] ?? '') as String).trim().isEmpty)) {
      throw const FormatException(
        'Complete extraction, insight and clinical date before verifying.',
      );
    }
    if (verify && await _hash(doc.filePath) != doc.checksum) {
      throw const FormatException(
        'The source file has changed. Verification blocked.',
      );
    }
    await _update(
      id,
      MedicalDocumentsCompanion(
        title: Value(title.trim()),
        category: Value(category),
        clinicalDate: Value(date),
        notes: Value(notes.trim()),
        reviewedJson: Value(jsonEncode(data)),
        status: Value(verify ? verified : draft),
        verifiedAt: Value(verify ? DateTime.now() : null),
      ),
    );
  }

  Future<void> remove(String id) async {
    final doc = await get(id);
    final legacyExpectedPath = await _path(id, doc.format);
    final resolvedPath = await PortableFileStorage.resolvePath(
      relativePath: doc.relativePath,
      legacyAbsolutePath: doc.filePath,
      root: root,
    );
    final path = resolvedPath ?? legacyExpectedPath;
    if ((doc.filePath != legacyExpectedPath && path != legacyExpectedPath) ||
        !Uuid.isValidUUID(fromString: id) ||
        !['pdf', 'png', 'jpg', 'jpeg'].contains(doc.format)) {
      throw const FormatException(
        'Source is outside managed document storage.',
      );
    }
    final file = File(path);
    File? held;
    try {
      await db.transaction(() async {
        final ref =
            await (db.select(db.evidence)
                  ..where((r) => r.sourceId.equals(id))
                  ..limit(1))
                .getSingleOrNull();
        if (ref != null) {
          throw const FormatException(
            'This record is cited by a saved examination. Delete is blocked to preserve its evidence.',
          );
        }
        if (await file.exists()) held = await file.rename('$path.deleting');
        final outbox = SyncOutboxService(db);
        final workspaceId =
            doc.workspaceId ?? await outbox.getOrCreateDefaultWorkspaceId();
        final cloudId = doc.cloudId ??
            await outbox.getOrCreateCloudId(
              entityType: SyncEntityType.medicalDocument,
              localId: id,
              workspaceId: workspaceId,
            );
        await (db.delete(
          db.medicalDocuments,
        )..where((d) => d.id.equals(id) & d.patientId.equals(patientId))).go();
        if (doc.lastSyncedVersion != null) {
          await outbox.enqueueMutation(
            entityType: SyncEntityType.medicalDocument,
            entityId: id,
            cloudId: cloudId,
            workspaceId: workspaceId,
            operation: SyncOperation.delete,
            localRevision: doc.localRevision + 1,
            baseCloudVersion: doc.lastSyncedVersion,
          );
        }
      });
    } catch (_) {
      await held?.rename(path);
      rethrow;
    }
    await held?.delete();
    if (await file.parent.exists() && await file.parent.list().isEmpty) {
      await file.parent.delete();
    }
  }
}
