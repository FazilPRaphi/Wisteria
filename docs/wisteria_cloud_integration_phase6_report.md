# Project Wisteria — Phase 6 Implementation Report

**Phase:** Binary Medical File Synchronization and Complete Workspace Restoration  
**Supabase Dev Project:** `xcyezpnlnrixqtqjqfvb` (no schema changes required in Phase 6)  
**Local Schema:** Drift v6 (reused existing portable metadata & `sync_metadata` tables)  
**Date:** 2026-12-25  
**Status:** Complete — **not yet declared production-ready** (see Sections 11–13)

---

## 1. Files Added and Modified

### Added Files
- `lib/core/sync/storage_path_builder.dart` — authoritative bucket constants, MIME-type restrictions, size limits, immutable content-addressed path builders, cross-workspace/traversal regex validators matching deployed migration `0007`, and safe workspace-scoped destination resolver.
- `lib/core/sync/supabase_file_sync_adapter.dart` — production `FileSyncAdapter` over private versioned Supabase Storage buckets (`upsert: false`, post-upload SHA-256 verification, idempotent `409` recovery, `.part` staging downloads with atomic rename, zero public or persistent signed URLs).
- `lib/core/sync/binary_file_sync_engine.dart` — manual binary upload/download engine honoring `FileBackupPreferences`, transitive orphan/quarantine blocking, legacy checksum/relative-path backfill (without moving existing files), immutable-row protection, and full status tracking.
- `lib/core/sync/workspace_restoration_engine.dart` — complete checkpointed 7-stage `WorkspaceRestorationEngine` driving isolated restoration, device registration, change-log replay, binary restoration, concurrent edit reconciliation, SQLite integrity/FK verification, and checkpoint clearing.
- `test/phase6_file_sync_and_restore_test.dart` — unit and end-to-end multi-device restoration tests covering path rules, cross-workspace denial, MIME checks, legacy backfill, 3-file upload → fresh isolated 7-stage restoration, SHA-256 corruption rejection, category exclusion, and zero-duplicate resync.

### Modified Files
- `lib/core/sync/file_sync_interfaces.dart` — expanded `FileTransferStatus` with all 10 explicit states (`LOCAL_ONLY`, `METADATA_ONLY`, `PENDING_UPLOAD`, `UPLOADING`, `PENDING_DOWNLOAD`, `DOWNLOADING`, `SYNCED`, `FAILED`, `BLOCKED`, `MISSING`), added `FileBackupCategory`, `FileBackupPreferences`, `FileTransferSummary`, `WorkspaceRestoreProgress`, and `listObjects()` on `FileSyncAdapter`.
- `lib/core/sync/sync_controller.dart` — integrated `BinaryFileSyncEngine` into the single explicit **Sync Now** workflow (structured records first → eligible binary uploads/downloads), added backup preferences persistence, file counts, and `lastFullBackupAt`.
- `lib/core/app/app_startup_controller.dart` — added `databaseOpener`, `catalogSyncer`, and `completeRestorationAndOfferPin()` so verified restorations always offer device-specific PIN setup before opening the dashboard.
- `lib/features/auth/workspace_restore_page.dart` — replaced Phase 4 placeholder with functional interactive 7-stage restoration UI (confirmation prompt, real progress bar, records/files/bytes counts, failed/unavailable disclosures, Cancel & Save Checkpoint, Resume/Retry, Continue to PIN Setup).
- `lib/features/sync/sync_account_page.dart` — added **File Uploads**, **File Downloads**, **Synced Files**, **Missing / Failed Files**, **Last Complete Backup**, **Cloud Backup File Categories** toggles, privacy/local-only scope disclosure, and removed outdated Phase 5/6 placeholder text.
- `test/phase4_auth_pin_workspace_test.dart` & `test/phase5_sync_engine_test.dart` — updated 3 assertions matching the replaced Phase 6 UI copy.

---

## 2. File Synchronization Architecture

- **Independent Statuses:** Structured `sync_status` remains strictly separate from file `file_sync_status` / `document_file_sync_status`. Supported states: `LOCAL_ONLY`, `METADATA_ONLY`, `PENDING_UPLOAD`, `UPLOADING`, `PENDING_DOWNLOAD`, `DOWNLOADING`, `SYNCED`, `FAILED`, `BLOCKED`, `MISSING`.
- **Supported Categories & Private Buckets:**
  - Medical examination images → `wisteria-medical-media` (25 MiB; `image/jpeg`, `image/png`, `image/webp`, `image/bmp`).
  - Patient medical PDFs & images → `wisteria-medical-docs` (50 MiB; `application/pdf`, `image/jpeg`, `image/png`).
  - Generated report PDFs → `wisteria-reports` (25 MiB; `application/pdf`).
  - Doctor credential PDF → `wisteria-doctor-assets` (25 MiB; `application/pdf`).
- **Backup Category Controls:** Stored per workspace under `sync_metadata` (`backup_prefs.<wsId>`). Disabled categories stay `LOCAL_ONLY` and are never uploaded or downloaded automatically.
- **Legacy Metadata Backfill:** Read-only inspection of `wisteria_v2.sqlite` confirmed legacy files lacked `checksum` / `relative_path` (`doctor_profiles`: 1 path / 0 checksum / 0 rel; `medical_documents`: 1 path / 1 checksum / 0 rel; `medical_images`: 17 paths / 0 checksum / 0 rel). `BinaryFileSyncEngine` computes missing SHA-256, byte count, and POSIX relative path on eligible files during explicit upload without moving or altering original files.
- **Quarantine Exclusion:** Reuses `SyncEngine.loadBlockedEntityReasons()` so files under orphaned examinations/patients remain `BLOCKED` and never upload.
- **Never Uploaded:** ONNX models, Ollama models, WisChat conversations, local PINs, auth tokens, machine-specific absolute paths, and raw OCR `pages_json`.

---

## 3. Storage Object Path and Authorization Strategy

Paths match deployed migration `20261225100007_wisteria_private_storage.sql` verbatim:

- `wisteria-medical-media`: `<workspace_uuid>/patients/<patient_uuid>/examinations/<exam_uuid>/images/<image_uuid>/<sha256>.<ext>`
- `wisteria-medical-docs`: `<workspace_uuid>/patients/<patient_uuid>/documents/<doc_uuid>/<sha256>.<ext>`
- `wisteria-reports`: `<workspace_uuid>/patients/<patient_uuid>/examinations/<exam_uuid>/reports/<report_uuid>/<sha256>.pdf`
- `wisteria-doctor-assets`: `<workspace_uuid>/doctor/<doctor_uuid>/documents/<sha256>.pdf`

Live Supabase inspection via MCP confirmed:
- All 4 buckets are **`public = false`**.
- RLS policies on `storage.objects` permit **`SELECT` and `INSERT` only** (`authenticated` workspace owner via `wisteria_private.is_workspace_owner(...)`). Zero `UPDATE` overwrite and zero client `DELETE` policies.
- `WisteriaStorageBuckets.validateObjectPath()` enforces workspace UUID prefix, rejects traversal (`..`, `\`, leading `/`, NUL bytes), rejects cross-workspace paths, and checks the exact regex shape before every transfer.
- `SupabaseFileSyncAdapter` never generates public URLs or persistent signed URLs.

---

## 4. Checksum Verification and Failure Recovery

- **Uploads (`upsert: false`):**
  1. Validates file existence, bucket size limit, MIME type, path rules, and off-UI-thread SHA-256 (`Isolate.run`).
  2. Uploads with `FileOptions(contentType: mime, upsert: false)`.
  3. On `409` / already-exists (e.g., retry after a lost acknowledgement), privately downloads and verifies byte count + SHA-256 rather than overwriting or failing.
  4. Performs post-upload private integrity check before updating local metadata and marking `file_sync_status = 'SYNCED'`.
- **Downloads (`.part` staging):**
  1. Preserves existing verified local files without overwriting; refuses to overwrite unrelated/corrupt files.
  2. Discovers immutable `<sha256>.<ext>` objects via `listObjects()` when legacy server rows lacked `storage_object_path` or `checksum` (zero mutations to immutable clinical rows!).
  3. Downloads into a sibling `.part` temporary file, verifies exact byte count, expected SHA-256, and content-addressed filename digest.
  4. Deletes `.part` on any error or mismatch; atomically renames `.part` → final path only after full verification.
  5. Marks unavailable/excluded server objects `MISSING` and corrupt/interrupted transfers `FAILED` (never falsely `SYNCED`).

---

## 5. Workspace Restoration Architecture

`WorkspaceRestorationEngine.restore()` executes 7 explicit stages into an isolated local SQLite DB (`wisteria_<idNoDashes>.sqlite`) and storage root (`<AppSupport>/Wisteria/workspaces/<id>`):

1. `connecting` — verify authenticated session, workspace ownership, and register the new device (`register_workspace_device`).
2. `doctorProfile` — replay structured change log starting from checkpoint cursor.
3. `patients` — demographics & archive markers.
4. `medicalHistory` — conditions, medications, tests, and medical documents (reconstructing `cloud_id_mappings`).
5. `examinationsAndFindings` — examinations, images metadata, runs, results, findings, analyses, evidence, reviews, reports, amendments.
6. `medicalFiles` — download all available selected medical files via `BinaryFileSyncEngine` with SHA-256 verification; report missing/unavailable files honestly.
7. `databaseVerification` — reconcile any changes committed during restoration, run `PRAGMA integrity_check` and `PRAGMA foreign_key_check`. Only when both pass does it clear the checkpoint and set `needsRestore = false`.

- Never overwrites an existing unrelated workspace.
- Never copies another device's PIN; completion routes straight to `AppStartupState.pinSetup` via `completeRestorationAndOfferPin()`.

---

## 6. Restoration Checkpoint Implementation

- Checkpoints persist inside the isolated target DB's `sync_metadata` under `restore_checkpoint.<workspaceId>`, alongside `sync_cursor_rev.<workspaceId>` and `sync_cursor_seq.<workspaceId>`.
- Cancelling or restarting mid-restoration preserves all committed revision batches and verified downloaded files; tapping **Resume / Retry Restoration** picks up cleanly from the persisted cursor and skips already-verified files.
- While `needsRestore == true`, `WisteriaAppShell` blocks normal dashboard access.

---

## 7. Sync and Restoration UI Changes

- **`WorkspaceRestorePage`:** Confirmation banner, **Start Restoration** / **Resume / Retry Restoration**, **Cancel & Save Checkpoint**, real progress bar during file transfers, live stage statuses (`Pending` / `Running` / `Done`), record/file/byte counters, unavailable/failed file disclosure, **Continue to PIN Setup** (only after Stage 7 passes), and **Sign Out & Back to Welcome**.
- **`SyncAccountPage`:** Live tiles for `Pending Local`, `Failed Ops`, `Blocked Ops`, `Conflicts`, `File Uploads`, `File Downloads`, `Synced Files`, `Missing / Failed Files`, `Integrity Blocked`, and `Cursor Revision`; **Last Complete Backup** metadata; configurable **Cloud Backup File Categories** checkboxes; single manual **Sync Now** workflow; and explicit privacy/encryption disclosure.

---

## 8. Backend Modifications Required or Proposed

**Zero backend migrations were required or applied in Phase 6.** All 4 private buckets and owner-only `SELECT`/`INSERT` RLS policies deployed in migration `20261225104716` (`0007`) already enforce immutability, MIME types, size limits, and workspace isolation. Migrations `0001`–`0007` were not reapplied.

**Optional Future Enhancement (not applied; requires explicit approval before production):**
- Consider a dedicated append-only `public.storage_object_manifest` table + RPC for server-side tracking of uploaded `(workspace_id, entity_type, entity_id, bucket, object_path, sha256, byte_count)` so devices don't need `storage.objects` `list()` to discover legacy immutable file paths without checksums, plus enforcing active device registration (`is_active_device`) directly inside Storage RLS policies (currently Storage RLS verifies `is_workspace_owner`, not `is_active_device`).

---

## 9. Storage Integration Test Results

- Automated verification in [phase6_file_sync_and_restore_test.dart](file:///d:/Wisteria/wisteria/test/phase6_file_sync_and_restore_test.dart):
  - **Path/MIME/cross-workspace validation:** passed (valid media path accepted, cross-workspace rejected, `..` traversal rejected, PDF rejected from `wisteria-medical-media`, PNG rejected from `wisteria-doctor-assets`).
  - **3-file upload & backfill:** doctor credential PDF (missing checksum/rel path backfilled), examination PNG, and medical document PDF uploaded with `lastFullBackupAt` populated.
  - **Corrupt download rejection:** bit-flipped bytes discarded, `.part` deleted, `file_sync_status` marked `FAILED`, `file_path` remained empty.
  - **Excluded category respect:** `includeMedicalImages: false` skipped transfer cleanly (`downloadedFiles == 0`, `failedFiles == 0`).
- **Live Supabase Storage upload/download with two authenticated synthetic accounts:** **NOT executed in this automated run** (no synthetic test account credentials/password tokens were provisioned in the local environment). Must be run manually against `xcyezpnlnrixqtqjqfvb` using `config/supabase.local.json` and two synthetic test accounts before production release.

---

## 10. Fresh-Workspace Restoration & Regression Test Results

- **Fresh Device B 7-stage restoration test:** passed — restored completed examination, reconstructed `cloud_id_mappings`, downloaded and SHA-256 verified all 3 synthetic files into isolated `supportB` / `docsB`, verified `needsRestore == false`, verified restored files exist on disk, and confirmed second sync produced **0 uploads / 0 downloads**.
- **Combined automated regression suite:** **97 / 97 passed** (`phase6_file_sync_and_restore_test.dart`: **3/3**; earlier combined run covering `phase5_1_orphan_blocking_test.dart`, `phase5_sync_engine_test.dart`, `phase4_auth_pin_workspace_test.dart`, `cloud_foundation_phase2_test.dart`, `examination_finalization_test.dart`, `multi_model_examination_test.dart`, `medical_history_test.dart`, `examination_archive_test.dart`, `patient_analytics_test.dart`, `widget_test.dart`: **94/94** passed).
- **`flutter analyze`:** **0 errors, 0 warnings, 0 new infos** (1 pre-existing info at `lib/features/patients/patient_analytics_page.dart:189`).
- **`flutter build windows --debug --dart-define-from-file=config/supabase.local.json`:** **Succeeded (`BUILD_EXIT=0`, 33.1s)** → `build\windows\x64\runner\Debug\wisteria.exe`.

---

## 11. Remaining Limitations and Security Concerns

1. **No encryption at rest yet:** Local SQLite DBs, medical images, PDFs, reports, and WisChat files are protected by OS user-profile permissions and Wisteria's UI PIN gate — not SQLCipher or app-level file encryption.
2. **Live two-session Supabase Storage test pending:** Needs manual execution with two synthetic accounts against `xcyezpnlnrixqtqjqfvb` (testing MIME rejection, size limit, cross-workspace HTTP 403, concurrent sessions, and interrupted transfer).
3. **Storage RLS checks workspace owner, not revoked device:** A revoked device with a still-valid JWT is blocked by clinical RPCs (`is_active_device`), but `storage.objects` policies currently check `is_workspace_owner` only.
4. **Device disk-space pre-check:** Windows free-disk-space probing is not wired yet before large downloads.
5. **Pre-existing legacy model test fixtures:** The 3 untouched single-model test files documented since Phase 2 (`diabetic_retinopathy_model_test.dart`, `skin_lesion_model_test.dart`, `mura_model_test.dart`) insert `COMPLETED` before inference and were intentionally left intact rather than weakening immutability.

---

## 12. Synthetic Test-Data Cleanup Status

- Read-only Supabase MCP query on `xcyezpnlnrixqtqjqfvb`: `SELECT bucket_id, COUNT(*) FROM storage.objects GROUP BY bucket_id` returned **`[]` (0 synthetic objects)** across all 4 buckets.
- All automated Phase 6 tests used isolated temp directories (`Directory.systemTemp`) and cleaned them up in `tearDown`.

---

## 13. Requirements for Final Security Hardening & Production Readiness

1. Implement or mandate **encryption at rest** (BitLocker + SQLCipher or equivalent protected key derivation) for real clinical PHI deployments.
2. Execute **live two-account synthetic integration tests** against `xcyezpnlnrixqtqjqfvb` covering Storage MIME/size/cross-workspace rejection, interrupted uploads/downloads, and concurrent session conflict handling; clean up synthetic test data afterwards.
3. Enable **Supabase Auth email confirmation**, strong password rules, redirect URLs, and leaked-password protection on the production project.
4. Optionally add a reviewed `storage_object_manifest` table and tighten Storage RLS to check `is_active_device`.
5. Complete visual QA across dark/light themes, keyboard focus order, and desktop DPI scaling, plus formalize an offline forgotten-PIN backup recovery SOP.
6. Update the 3 pre-existing legacy single-model test fixtures to insert `DRAFT` before running inference (preserving completed-examination immutability).
