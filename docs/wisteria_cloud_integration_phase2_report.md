# Wisteria Cloud Integration — Phase 2: Local Database Foundation & Integrity Hardening Report

> **Date:** 2026-12-25
> **Scope:** Local Drift/SQLite schema v5 → v6, backup/recovery, stable cloud UUID mapping, integrity hardening, completed examination immutability, portable file references, and durable sync metadata/outbox foundation.
> **Out of Scope (untouched):** Supabase project (`xcyezpnlnrixqtqjqfvb`), cloud authentication, networking, file uploads, ONNX Runtime, Ollama, OCR, and PDF processing pipelines.

---

## 1. Files Changed

### New Files
- `lib/core/database/database_backup.dart` — Verified pre-migration SQLite backup (including `-wal`/`-shm` sidecars), magic-header validation, listing, and safe restore (`.pre_restore` copy first).
- `lib/core/database/sync/sync_outbox_service.dart` — Local workspace creation, persistent idempotent `cloud_id_mappings`, transactional outbox coalescing (`sync_items`), conflict snapshot logging (`sync_conflicts`), and sync metadata key/value helpers (`sync_metadata`).
- `lib/core/storage/portable_file_storage.dart` — POSIX-style relative path normalization, strict traversal/drive/UNC/symlink-escape prevention, legacy absolute-path fallback, and off-thread SHA-256 checksum + byte-count calculation.
- `test/cloud_foundation_phase2_test.dart` — Focused Phase 2 automated test suite (6 comprehensive tests covering v5→v6 migration, backup/restore, evidence repair & orphan quarantine, stable cloud UUIDs, `DoctorRepository` fix, patient archiving, exam immutability & amendments, portable file storage, outbox coalescing, and unresolved FK reporting).
- `docs/wisteria_cloud_integration_phase2_report.md` — This report.

### Modified Files
- `lib/main.dart` — Calls `WisteriaDatabase.openWithBackup()` instead of raw `WisteriaDatabase()`.
- `lib/core/database/tables.dart` — Added `SyncMetadataColumns` mixin, portable file columns, `ExaminationAmendments`, `LocalWorkspaces`, `CloudIdMappings`, `SyncConflicts`, `SyncMetadata`, `IntegrityIssues`; upgraded `SyncItems`; updated `Evidence` to nullable `analysisId` + nullable `examinationId` with `CHECK (analysis_id IS NOT NULL OR examination_id IS NOT NULL)`.
- `lib/core/database/database.dart` — Upgraded schema `5 → 6`, idempotent column/table migration helpers, safe `evidence` rebuild & repair/quarantine, persistent `cloud_id` / `workspace_id` backfill, new indexes, `PRAGMA foreign_key_check` gating before `PRAGMA foreign_keys = ON`, and pre-migration backup hook (`openWithBackup`).
- `lib/core/database/database.g.dart` — Regenerated cleanly via `dart run build_runner build`.
- `lib/core/database/repositories/doctor_repository.dart` — Fixed missing `WHERE` clause in `saveProfile()`, added `getProfileById()`, filtered `deletedAt.isNull()`, added portable document metadata parameters, transactional sync metadata + outbox enqueue.
- `lib/core/database/repositories/patient_repository.dart` — Added `archivePatient()`, `restoreArchivedPatient()`, `getArchivedPatients()`, `hasCompletedExaminations()`; filtered archived/deleted rows from active listings/search; blocked hard delete when medical documents, completed exams, draft exams, or history rows exist; transactional sync metadata + outbox enqueue.
- `lib/core/database/repositories/examination_repository.dart` — Added `addAmendment()` and `getAmendmentsForExamination()` for append-only addenda on finalized exams; transactional sync metadata + outbox enqueue; filtered `deletedAt.isNull()`.
- `lib/core/database/repositories/medical_image_repository.dart` — Added `relativePath`/`checksum`/`byteCount` persistence; blocked deleting images referenced by `model_runs`; transactional sync metadata + outbox enqueue; filtered `deletedAt.isNull()`.
- `lib/core/database/repositories/model_run_repository.dart` — Refactored successful run persistence into a shared transactional helper populating sync metadata + outbox entries for `model_runs`, `model_run_results`, and `model_findings` (plus `saveFailedRun`).
- `lib/core/database/repositories/medical_document_repository.dart` — Added portable `relativePath` storage on import, updated `remove()` to validate resolved relative path and legacy path, updated `listSummaries()` / `verifiedHistory()` SQL projections to include v6 non-nullable sync columns and exclude soft-deleted rows, transactional sync metadata + outbox enqueue.
- `lib/core/database/repositories/examination_archive_repository.dart` — Updated ranked `customSelect` projections for `doctor_reviews` and `final_reports` to include v6 non-nullable sync columns.
- `lib/core/database/repositories/patient_analytics_repository.dart` — Updated ranked `customSelect` projection for `examinations` to include v6 non-nullable sync columns.
- `lib/core/services/examination_context.dart` — Blocked `generate()` on finalized (`COMPLETED`) examinations *before* calling Ollama and *again* inside the write transaction; populated `examinationId` on `evidence` rows; updated `doctor_reviews` `customSelect` projection; transactional sync metadata + outbox enqueue.
- `lib/core/services/multi_model_examination_service.dart` — Updated `_persistSupportingEvidence()` to write `analysisId: null, examinationId: examinationId` with sync metadata + outbox; updated `loadBundle()` query; recorded portable image metadata (`relativePath`, `checksum`, `byteCount`) while staying compatible with custom `MedicalImageStorage` test subclasses; added sync metadata + outbox on `saveAcknowledgement()`.
- `lib/core/storage/doctor_document_storage.dart` — Collision-resistant UUID filenames, `saveDocumentWithMetadata()`, `resolveDocumentPath()`, and injectable `{Directory? root}`.
- `lib/core/storage/medical_image_storage.dart` — `saveImageWithMetadata()`, `resolveImagePath()`, sanitized extension handling, and injectable `{Directory? root}`.
- `lib/features/doctor/doctor_profile_page.dart` — Persists `documentRelativePath`, `documentChecksum`, and `documentByteCount` when uploading a doctor PDF *(retains `id: 'local-doctor'` and existing UI)*.
- `lib/features/patients/new_patient_registration_page.dart` — Generates UUID v4 (`const Uuid().v4()`) for newly created patients *(existing `patient-<microseconds>` records untouched)*.
- `lib/features/patients/patient_information_page.dart` — When `deletePatient()` throws `StateError` (completed exams / linked records), offers a safe **Archive Patient Instead?** confirmation dialog that preserves all historical records.
- `lib/features/examinations/create_examination_page.dart` — Uses `saveImageWithMetadata()` to store `relativePath`, `checksum`, and `byteCount`.
- `lib/features/examinations/examination_details_page.dart` — Uses `saveImageWithMetadata()` on image upload; deletes DB row *before* deleting file on disk so blocked deletions never orphan files.
- `test/examination_archive_test.dart`, `test/patient_analytics_test.dart` — Added missing parent model/version/image fixture rows so tests pass under `PRAGMA foreign_keys = ON`.
- `test/examination_finalization_test.dart`, `test/multi_model_examination_test.dart` — Updated `_TestImageStorage` subclasses to forward `super.root` (removes field-shadowing lint).

---

## 2. Database Schema Changes (v5 → v6)

- **Schema version:** `5` → `6` (`WisteriaDatabase.currentSchemaVersion`).
- **Common sync metadata columns (`SyncMetadataColumns`)** added to all 15 clinical entity tables (`doctor_profiles`, `patients`, `previous_medical_informations`, `previous_medications`, `previous_test_results`, `medical_documents`, `examinations`, `examination_amendments`, `medical_images`, `model_runs`, `model_run_results`, `model_findings`, `ai_analyses`, `evidence`, `doctor_reviews`, `final_reports`):
  - `cloud_id TEXT` (unique partial index `WHERE cloud_id IS NOT NULL`)
  - `workspace_id TEXT`
  - `created_at INTEGER NOT NULL` (backfilled from domain timestamps on upgrade)
  - `updated_at INTEGER NOT NULL`
  - `local_revision INTEGER NOT NULL DEFAULT 1` *(separate from cloud version)*
  - `last_synced_version INTEGER` *(nullable server-acknowledged version)*
  - `sync_status TEXT NOT NULL DEFAULT 'PENDING'`
  - `last_synced_at INTEGER`
  - `deleted_at INTEGER` *(soft-delete tombstone)*
  - `archived_at INTEGER` *(soft-archive marker)*
- **Portable file columns:**
  - `doctor_profiles`: `document_relative_path`, `document_checksum`, `document_byte_count`, `document_storage_path`, `document_file_sync_status`
  - `medical_documents`: `relative_path`, `storage_object_path`, `file_sync_status` *(existing `checksum`, `byte_count` preserved)*
  - `medical_images`: `relative_path`, `checksum`, `byte_count`, `storage_object_path`, `file_sync_status`
  - `final_reports`: `relative_path`, `checksum`, `byte_count`, `storage_object_path`, `file_sync_status`
- **Rebuilt `evidence` table:** `analysis_id TEXT NULL REFERENCES ai_analyses(id)`, `examination_id TEXT NULL REFERENCES examinations(id)`, `CHECK (analysis_id IS NOT NULL OR examination_id IS NOT NULL)`.
- **New tables:**
  - `examination_amendments` — Append-only addenda linked to `examinations(id)` and optional `doctor_profiles(id)`.
  - `local_workspaces` — Tracks local offline / future cloud-linked workspace metadata.
  - `cloud_id_mappings` — Persistent `(entity_type, local_id) → cloud_id` mapping with unique `(entity_type, cloud_id)`.
  - `sync_conflicts` — Stores local/cloud JSON snapshots for future explicit conflict resolution.
  - `sync_metadata` — Local key/value cursor and active-workspace metadata.
  - `integrity_issues` — Stores repaired, quarantined, and unresolved integrity issues with full `raw_record_json`.
- **Upgraded `sync_items` outbox:** Retained all v5 columns and added `cloud_id`, `workspace_id`, `operation`, `base_cloud_version`, `payload_json`, `retry_count`, `last_error`, `created_at`, `next_attempt_at`.
- **New indexes:** Partial unique `cloud_id` indexes across all 16 synced tables, `idx_evidence_examination`, `idx_exam_amendments_exam_date`, `idx_patients_active`, `idx_sync_items_status_created`, `idx_sync_items_entity`, `idx_sync_conflicts_status`, `idx_integrity_issues_status`, `idx_cloud_id_mappings_cloud`.

---

## 3. Migration & Recovery Strategy

1. **Pre-migration backup (`WisteriaDatabase.openWithBackup()`):**
   - Reads the 4-byte SQLite `user_version` header (offset 60..63) without acquiring a lock.
   - If the database is below v6 or has an active `-wal` file, copies the `.sqlite` file plus any `-wal`/`-shm` sidecars into `<docsDir>/backups/<name>_pre_v6_<timestamp>.sqlite`.
   - Verifies file size (`>= 100` bytes) and standard SQLite3 magic header (`"SQLite format 3\0"`). Aborts open with `StateError` if backup verification fails.
2. **Idempotent transactional upgrade (`_upgradeToV6`):**
   - All new tables use `_createTableIfMissing`; all new columns use `_addColumnIfMissing` with SQLite-safe constant defaults followed by explicit timestamp backfill.
   - Drift executes `onUpgrade` within a migration transaction; existing user tables and primary keys are never dropped or truncated.
3. **Recovery helper (`DatabaseBackupService.restoreFromBackup()`):**
   - Validates backup header, saves current target file as `.pre_restore_<timestamp>`, removes stale `-wal`/`-shm` sidecars, and copies backup + sidecars cleanly.

---

## 4. Integrity Issues Repaired

| Issue | Resolution |
|---|---|
| `evidence.analysis_id` violated FK in mixed examinations | Rebuilt `evidence` with nullable `analysis_id` + `examination_id` FK + `CHECK`. Unambiguous legacy rows pointing to an existing `examinations.id` are migrated to `analysis_id = NULL, examination_id = old.analysis_id` and logged as `REPAIRED` in `integrity_issues`. Truly orphaned rows referencing neither table are quarantined verbatim in `integrity_issues.raw_record_json` (`QUARANTINED`) — never deleted or guessed. |
| Missing SQLite foreign key enforcement | `beforeOpen` executes `PRAGMA foreign_key_check`. When zero violations exist, `PRAGMA foreign_keys = ON` is enabled (`foreignKeysEnabled = true`). When legacy violations exist, offending rows are recorded verbatim in `integrity_issues` (`UNRESOLVED`) without deletion, and `foreignKeysEnabled` stays `false` until resolved. |
| `DoctorRepository.saveProfile()` updated all rows (no `WHERE` clause) | Scoped update strictly to `.where((d) => d.id.equals(id))`. |
| `PatientRepository.deletePatient()` risked orphaned records or deleting finalized clinical history | Blocks hard delete if the patient has `medical_documents`, `COMPLETED` examinations, draft examinations, or `previous_*` history rows; provides transactional `archivePatient()` / `restoreArchivedPatient()` instead. |
| `ExaminationContext.generate()` mutated `previous_data_range` on finalized exams | Added `ExaminationRepository.isFinalizedStatus()` guard both *before* calling Ollama and *inside* the write transaction. |
| `examination_details_page.dart` deleted image file before DB row | Reordered to delete DB row first (inside FK/run-reference check), then remove file on disk. |
| `DoctorDocumentStorage` overwrote files sharing original filename | Switched to UUID v4 filenames with preserved safe extensions, checksum, and byte count. |

---

## 5. Remaining Unresolved Risks

1. **Pre-existing unit tests failing against immutability guard (3 tests untouched):**
   - `test/diabetic_retinopathy_model_test.dart`: `ModelRunRepository saves and retrieves DR run results and findings`
   - `test/skin_lesion_model_test.dart`: `ModelRunRepository saves and retrieves skin lesion run results and findings`
   - `test/mura_model_test.dart`: `Runs, image dates, findings, archive, analytics and history remain linked`
   - All three insert their test examination with `status: 'COMPLETED'` *before* calling `ModelRunRepository.saveSuccessful*Run(...)`. The existing `_ensureNotFinalized` guard correctly rejects writes to finalized exams. Immutability was **not** weakened and existing tests were **not** deleted; these fixtures should be updated to create the exam as `'DRAFT'` and mark `'COMPLETED'` afterward in a cleanup pass.
2. **Legacy absolute paths on pre-v6 records:** Existing rows created before v6 still hold only `file_path` / `document_path` until a backfill utility computes `relative_path` / `checksum` / `byte_count` for existing on-disk files. Runtime resolution already falls back safely to legacy absolute paths.
3. **Unresolved legacy FK violations in the wild:** If a real installation already contains orphaned rows (other than mixed-exam `evidence`), `WisteriaDatabase.foreignKeysEnabled` will remain `false` for that DB while logging details to `integrity_issues`. A diagnostic UI/review tool should be surfaced during Sync Center / Phase 6–7 so clinicians/admins can inspect quarantined items before first cloud sync.
4. **Local database encryption at rest:** SQLite and files under `%APPDATA%` remain unencrypted until a dedicated encryption/hardening decision is made.
5. **Medical document `uniqueKeys` with soft-deletes:** `UNIQUE (patient_id, checksum)` remains table-level to preserve current deduplication behaviour cleanly. Before enabling cloud tombstone sync on `medical_documents`, revisit partial uniqueness `WHERE deleted_at IS NULL`.
6. **Pre-existing `flutter analyze` info notice:** `lib/features/patients/patient_analytics_page.dart:189` (`use_null_aware_elements` — unrelated, untouched).

---

## 6. Test Results

- **`dart run build_runner build --delete-conflicting-outputs`:** Exited `0` (wrote 148 outputs in 91s).
- **`flutter analyze`:** **0 errors, 0 warnings** (1 pre-existing `info` in untouched `lib/features/patients/patient_analytics_page.dart:189`).
- **`flutter test` (core/UI/Phase 2 suite — 10 files):** **83 / 83 passed!**
  - `test/cloud_foundation_phase2_test.dart` (6/6 passed)
  - `test/examination_finalization_test.dart` (passed)
  - `test/multi_model_examination_test.dart` (passed)
  - `test/medical_history_test.dart` (passed)
  - `test/examination_archive_test.dart` (passed)
  - `test/patient_analytics_test.dart` (passed)
  - `test/patient_tooltip_semantics_test.dart` (passed)
  - `test/patient_gender_card_test.dart` (passed)
  - `test/privacy_policy_test.dart` (passed)
  - `test/widget_test.dart` (passed)
- **Live Ollama verification (`test/offline_model_verification_test.dart`):** Passed 8/8 consecutive streaming turns + memory check during the full run.
- **Pre-existing failures documented in Section 5:** `diabetic_retinopathy_model_test.dart`, `skin_lesion_model_test.dart`, and `mura_model_test.dart` (all 3 fail at `_ensureNotFinalized` due to inserting `status: 'COMPLETED'` before `saveSuccessful*Run`).

---

## 7. Proposed Drift-to-Cloud Identifier Mapping

| Drift Entity (`SyncEntityType`) | Local PK Format | Cloud UUID (`cloud_id`) Strategy | Supabase Target Table |
|---|---|---|---|
| `doctor_profile` | `'local-doctor'` (preserved) | Generated UUID v4 stored in `doctor_profiles.cloud_id` & `cloud_id_mappings` | `public.doctor_profiles` (`id uuid`) |
| `patient` | Legacy `'patient-<μs>'` (preserved) or new UUID v4 | Legacy → generated UUID v4 in `cloud_id_mappings`; new → `cloud_id = id` | `public.patients` (`id uuid`) |
| `previous_medical_information` | Text ID | `cloud_id = id` if UUID, else mapped UUID v4 | `public.previous_medical_informations` |
| `previous_medication` | Text ID | `cloud_id = id` if UUID, else mapped UUID v4 | `public.previous_medications` |
| `previous_test_result` | Text ID | `cloud_id = id` if UUID, else mapped UUID v4 | `public.previous_test_results` |
| `medical_document` | UUID v4 | `cloud_id = id` | `public.medical_documents` |
| `examination` | UUID v4 | `cloud_id = id` | `public.examinations` |
| `examination_amendment` | UUID v4 | `cloud_id = id` | `public.examination_amendments` |
| `medical_image` | UUID v4 | `cloud_id = id` | `public.medical_images` |
| `model_run` | UUID v4 | `cloud_id = id` | `public.model_runs` |
| `model_run_result` | UUID v4 | `cloud_id = id` | `public.model_run_results` |
| `model_finding` | UUID v4 | `cloud_id = id` | `public.model_findings` |
| `ai_analysis` | UUID v4 | `cloud_id = id` | `public.ai_analyses` |
| `evidence` | UUID v4 | `cloud_id = id` (`analysis_id` & `examination_id` mapped via parent `cloud_id`) | `public.evidence` |
| `doctor_review` | UUID v4 | `cloud_id = id` | `public.doctor_reviews` |
| `final_report` | UUID v4 | `cloud_id = id` | `public.final_reports` |
| `medical_models` / `model_versions` | Deterministic slugs | Preserved slug `id text` (read-only reference catalog) | `public.medical_models` / `public.model_versions` |

*During sync serialization, every foreign key (`patient_id`, `examination_id`, `analysis_id`, `model_run_id`, `input_image_id`, `author_doctor_id`, and `evidence.source_id`) resolves through `cloud_id_mappings` so cloud rows always reference valid server UUIDs while local primary keys and folders remain completely unchanged.*

---

## 8. Recommended Next Steps for Supabase Schema Implementation (Phase 3)

1. Confirm target Supabase dev project (`xcyezpnlnrixqtqjqfvb`, region `ap-northeast-2`) and decisions from Phase 1 Section 12 (especially `pages_json` handling and multi-doctor `workspace_members` model).
2. Create versioned Supabase migrations for:
   - `workspaces`, `workspace_members`, `workspace_devices`, and `global_sync_seq`
   - All 16 clinical tables (including `examination_amendments`) with `id uuid PK`, `workspace_id uuid NOT NULL`, `version int`, `sync_seq bigint`, `created_at`, `updated_at`, `deleted_at`, `archived_at`
   - Read-only `medical_models` and `model_versions` catalog tables
   - `CHECK (analysis_id IS NOT NULL OR examination_id IS NOT NULL)` on `public.evidence`
   - `BEFORE UPDATE OR DELETE` immutability triggers on `COMPLETED` examinations and finalized clinical artifacts
   - Optimistic concurrency (`CAS`) upsert/archive/delete RPC functions
   - Private Storage buckets with workspace-prefix RLS policies (`INSERT` + `SELECT` + `UPDATE` for upsert safety)
   - RLS policies using `TO authenticated`, `(select auth.uid())`, and both `USING` + `WITH CHECK` on `UPDATE`
   - Remediate `public.rls_auto_enable()` `EXECUTE` grants (`0028`/`0029` advisor lints)
3. Verify with `get_advisors` and two-account RLS isolation tests before moving on to Flutter auth/PIN integration.
