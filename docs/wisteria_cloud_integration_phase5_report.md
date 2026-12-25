# Project Wisteria — Phase 5 Implementation Report

**Phase:** Manual Two-Way Synchronization Engine (Structured Clinical Records)  
**Supabase Dev Project:** `xcyezpnlnrixqtqjqfvb` (no schema changes applied in Phase 5)  
**Local Schema:** Drift v6 (no schema version bump required; reused existing tables)  
**Date:** 2026-12-25  
**Status:** Complete — stopped before Phase 6 (binary file sync & full workspace restoration)

---

## 1. Files Added and Modified

### Added Files
- `lib/core/sync/file_sync_interfaces.dart` — Phase 6 boundary contracts (`FileTransferStatus`, `FileTransferDescriptor`, `FileSyncAdapter`, `WorkspaceRestoreStage`, `WorkspaceRestorationService`).
- `lib/core/sync/sync_transport.dart` — `CloudSyncTransport` interface, `SupabaseCloudSyncTransport` RPC implementation, `SyncRpcException` error classifier (`authExpired`, `unauthorized`, `deviceRevoked`, `networkError`, `validationError`, `serverError`), `RemoteSyncChange`, and `FetchChangesPage`.
- `lib/core/sync/sync_entity_mapper.dart` — explicit dependency-ordered serialization and deserialization across all 16 clinical entities, FK UUID resolution via `cloud_id_mappings`, `ON CONFLICT(id) DO UPDATE` safe upserts, local-only column stripping, and `diffFields()` for conflict review.
- `lib/core/sync/sync_engine.dart` — manual two-way sync engine with workspace mutex lock, `SyncCancellationToken`, initial linking preparation, dependency-ordered uploads, `finalize_examination_bundle` orchestration, dual-cursor paginated downloads with atomic bundle staging, conflict detection/resolution, integrity blocking, and sync history persistence.
- `lib/core/sync/sync_controller.dart` — `ChangeNotifier` UI controller wrapping `SyncEngine` for `SyncNow`, `RetryFailed`, `Cancel`, stats refresh, and explicit offline workspace linking.
- `lib/features/sync/conflict_review_page.dart` — dedicated Conflict Review UI showing side-by-side local vs cloud fields, mutable field-level merge (`Use Local`, `Use Cloud`, `Apply Selected Fields`), and read-only clinical escalation (`Acknowledge for Clinical Review`) for finalized/immutable records.
- `test/phase5_sync_engine_test.dart` — 7 comprehensive tests using a faithful in-memory PostgreSQL RPC simulator covering two-device sync, retry idempotency, concurrent edit preservation, bundle staging, conflict re-detection, integrity blocking, revocation, cancellation, and UI widgets.

### Modified Files
- `lib/core/database/sync/sync_outbox_service.dart` — added `SyncOperation.restore = 'RESTORE'`.
- `lib/core/database/repositories/patient_repository.dart` — fixed `restoreArchivedPatient()` to enqueue `SyncOperation.restore` instead of `SyncOperation.upsert` so restoring an archived patient calls `sync_archive_or_delete_record(..., 'RESTORE')`.
- `lib/core/app/app_startup_controller.dart` — added `reloadActiveWorkspaceRecord()` so UI/scope updates immediately after linking an offline workspace.
- `lib/features/sync/sync_account_page.dart` — replaced Phase 4 placeholder status with functional manual Sync dashboard (live metrics, real progress bar, `Sync Now`, `Cancel Sync`, `Retry Failed`, `Review Conflicts`, `Link Offline Workspace`, `Sign Out`, persisted history, honest file-transfer status notice).
- `test/phase4_auth_pin_workspace_test.dart` — updated one assertion in the standalone `SyncAccountPage` test to match the new Phase 5 file-status copy.

---

## 2. Synchronization Service Architecture

- **Reused Infrastructure:** No duplicate sync tables or databases were created. Phase 5 reuses Drift v6's `local_workspaces`, `cloud_id_mappings`, `sync_items`, `sync_conflicts`, `sync_metadata`, and `integrity_issues`.
- **Single Execution Model:** Strict manual invocation only (`Sync Now` / `Retry Failed`). Zero background timers, zero automatic sync triggers, zero Realtime subscriptions.
- **Workspace Mutex:** `SyncEngine._activeWorkspaceLocks` prevents overlapping synchronization sessions on the same workspace even across multiple controller instances.
- **Cancellation:** `SyncCancellationToken` is checked before every upload item, between transient retries, and between download pages. Cancelled operations keep remaining pending mutations and never advance cursors past uncommitted work.
- **Error Classification:** `SyncRpcException` separates retryable transient network/5xx failures (bounded max 2 retries strictly within the user-initiated run) from terminal `authExpired`, `deviceRevoked`, `unauthorized`, and `validationError` failures.

---

## 3. Entity and RPC Mappings

| Order | Entity Type | Local Table | Upload RPC | Mutable? | Archive / Delete? | Excluded Local-Only Fields |
|---|---|---|---|---|---|---|
| 1 | `doctor_profile` | `doctor_profiles` | `sync_create_record` / `sync_update_record` | Yes | No | `document_path`, `document_file_sync_status` |
| 2 | `patient` | `patients` | `sync_create_record` / `sync_update_record` / `sync_archive_or_delete_record` | Yes | Yes | sync metadata |
| 3 | `previous_medical_information` | `previous_medical_informations` | `sync_create_record` / `sync_update_record` | Yes | No | sync metadata |
| 4 | `previous_medication` | `previous_medications` | `sync_create_record` / `sync_update_record` | Yes | No | sync metadata |
| 5 | `previous_test_result` | `previous_test_results` | `sync_create_record` / `sync_update_record` | Yes | No | sync metadata |
| 6 | `medical_document` | `medical_documents` | `sync_create_record` / `sync_update_record` / `sync_archive_or_delete_record` | Yes | Yes | `file_path`, `pages_json`, `failure`, `file_sync_status` |
| 7 | `examination` | `examinations` | `sync_create_record` (`DRAFT`) / `sync_update_record` (`DRAFT`) / `finalize_examination_bundle` (`COMPLETED`) | Draft only | No | sync metadata |
| 8 | `medical_image` | `medical_images` | `sync_create_record` | Immutable | No | `file_path`, `file_sync_status` |
| 9 | `model_run` | `model_runs` | `sync_create_record` | Immutable | No | sync metadata (keeps catalog `model_id`/`model_version_id`) |
| 10 | `model_run_result` | `model_run_results` | `sync_create_record` | Immutable | No | sync metadata |
| 11 | `model_finding` | `model_findings` | `sync_create_record` | Immutable | No | sync metadata |
| 12 | `ai_analysis` | `ai_analyses` | `sync_create_record` | Immutable | No | sync metadata |
| 13 | `evidence` | `evidence` | `sync_create_record` | Immutable | No | sync metadata |
| 14 | `doctor_review` | `doctor_reviews` | `finalize_examination_bundle` / `sync_create_record` | Immutable | No | sync metadata |
| 15 | `final_report` | `final_reports` | `finalize_examination_bundle` / `sync_create_record` | Immutable | No | `file_path`, `file_sync_status` |
| 16 | `examination_amendment` | `examination_amendments` | `sync_create_record` | Append-only | No | sync metadata |

**Outbox Audit Result:** Confirmed all clinical repositories (`doctor_repository`, `patient_repository`, `examination_repository`, `medical_document_repository`, `medical_image_repository`, `model_run_repository`) and services (`examination_context`, `multi_model_examination_service`) enqueue mutations transactionally. Fixed the one discovered gap: `PatientRepository.restoreArchivedPatient()` now enqueues `SyncOperation.restore`.

---

## 4. Initial Upload Workflow

When an offline workspace is linked to a cloud account with no existing cloud workspace:
1. `create_workspace` and `register_workspace_device` execute using the existing local workspace UUID.
2. `prepareOfflineWorkspaceForLinking()` updates `local_workspaces` to `CLOUD` mode **without copying or deleting any local records**, re-parents existing `PENDING`/`FAILED` outbox rows to the linked workspace ID, and enqueues every eligible unsynced record (`last_synced_version IS NULL`) in dependency order with persistent `cloud_id` mappings.
3. Zero clinical records leave the device until the doctor explicitly clicks **Sync Now**.
4. During initial upload, `local-doctor` and legacy `patient-<ts>` primary keys remain untouched locally while cloud UUIDs are sent to Supabase.

---

## 5. Incremental Synchronization Workflow

An explicit **Sync Now** run executes:
1. Validate workspace is cloud-linked to the active authenticated user (`user.id == workspace.cloudUserId`).
2. Validate session is not expired and device registration succeeds (`register_workspace_device`).
3. Load `UNRESOLVED` / `QUARANTINED` entries from `integrity_issues` to block affected records from upload.
4. Acquire workspace mutex lock.
5. Process pending (and optionally failed, via **Retry Failed**) outbox rows in dependency order.
6. Finalize locally `COMPLETED` examinations atomically via `finalize_examination_bundle` after children upload and before amendments upload.
7. Pull remote changes via paginated `fetch_workspace_changes`.
8. Persist updated cursors, last sync timestamp (on clean success), and bounded sync history (`sync_history.<workspaceId>`, max 20 runs).

---

## 6. Cursor and Transaction Handling

- **Dual Cursor Separation:** `_downloadChanges()` maintains an in-memory fetch cursor (`fetchRev`, `fetchSeq`) advancing across server pages, separate from the persisted SQLite cursor (`sync_cursor_rev.<wsId>`, `sync_cursor_seq.<wsId>`).
- **Atomic Bundle Staging:** Because finalized examination bundles share one server `revision` with incrementing `seq_in_revision`, whenever `hasMore == true` the trailing `revision` group is held back in memory until the next page completes that revision. Complete revisions are applied together in **one SQLite transaction** along with the cursor update.
- **No Echo Mutations:** `SyncEntityMapper.applyRemoteChange()` writes directly via parameterized `INSERT ... ON CONFLICT(id) DO UPDATE` (never `INSERT OR REPLACE`, avoiding destructive deletes under `PRAGMA foreign_keys = ON`) and emits zero outbound `sync_items` rows.
- **Echo Protection:** During the download pass of the same sync run, rows already acknowledged as `SYNCED` at `>= serverVersion`, rows with an open `CONFLICT`, and rows with a newer `PENDING` local edit on top of `<= serverVersion` are skipped without overwriting.

---

## 7. Idempotency and Recovery Strategy

- Every `sync_items` row carries a persistent UUID v4 `id` reused verbatim as `p_mutation_id` across retries.
- If the server commits a mutation but the network response drops, retrying replays the exact same `p_mutation_id`; PostgreSQL's `sync_mutations` returns the original result with `replayed: true` and no duplicate row or extra version bump.
- Finalization bundles persist a deterministic mutation UUID in `sync_metadata` (`finalize_bundle_mut.<examLocalId>`) cleared only after local acknowledgement.
- **Concurrent Edit Protection:** Before calling the RPC, `uploadedRevision` is snapshotted. If the doctor edits the record locally while the upload is in flight (`currentRev > uploadedRevision`), acknowledgement updates `last_synced_version` only, keeps `sync_status = 'PENDING'`, and rotates the outbox item's `id` to a new UUID v4 so the next sync sends the newer edit as a fresh mutation against the updated server version.

---

## 8. Conflict Resolution Implementation

- **Detection:** Atomic CAS version mismatch on upload (`status: 'CONFLICT'`) or local divergence on download (`localSyncStatus == 'PENDING'` and `remoteVersion > lastSyncedVersion`) writes both full snapshots into `sync_conflicts` and marks the record `CONFLICT`.
- **Mutable Records (`ConflictReviewPage`):**
  - Displays record type, ID, local revision vs cloud server version, and a field-by-field diff table.
  - Supports **Use Local Version**, **Use Cloud Version**, and per-field **Apply Selected Fields** with an optional audit resolution note.
  - Resolutions enqueue a fresh mutation targeting `conflict.cloudVersion`; if the server advances again before the next sync, CAS detects the new conflict instead of overwriting.
- **Finalized Examinations / Immutable Records:**
  - Generic overwrite buttons are **completely absent** in UI and rejected at the service layer (`_loadMutableConflict`).
  - Both local and cloud artifacts are preserved under status `FINALIZATION_CONFLICT` with **Acknowledge for Clinical Review** only; subsequent corrections must be appended as `examination_amendments`.

---

## 9. Examination Finalization Behaviour

- Cloud `sync_create_record` rejects `status = 'COMPLETED'` directly, so locally finalized examinations not yet on the server are uploaded as `DRAFT`, children (`medical_image`, `model_run`, `model_run_result`, `model_finding`, `ai_analysis`, `evidence`) upload next, then `finalize_examination_bundle` atomically attaches `doctor_review` and `final_report` and transitions to `COMPLETED`.
- Any `examination_amendment` rows upload strictly **after** finalization.
- Downloaded finalized examinations appear locally as `COMPLETED` and read-only; remote `DRAFT` payloads never reopen a locally `COMPLETED` examination.
- Competing offline finalizations trigger `FINALIZATION_CONFLICT`, preserving both devices' artifacts.

---

## 10. Workspace Linking Behaviour

- Signing in from `SyncAccountPage` on an offline workspace checks `list_my_workspaces()`:
  - **Account has no cloud workspace:** exposes **Link Offline Workspace** button; clicking creates the cloud workspace, registers this device, prepares existing unsynced records in the outbox, and transfers **zero** data until **Sync Now**.
  - **Account already owns a different cloud workspace:** opens a non-destructive dialog offering **Keep Current Local Workspace**, **Disconnect Account**, or **Switch to Cloud Workspace**. Never auto-merges independent workspaces.
  - If linking fails, offline access remains completely intact.

---

## 11. Sync UI Implementation

- **`SyncAccountPage`** displays:
  - Connection state (`Connected` / `Re-auth Required` / `Disconnected`), active account, workspace name/type, last successful sync, and sync mode (`Manual only`).
  - Live metric tiles: `Pending Local`, `Failed Ops`, `Conflicts`, `Metadata-only Files`, `Integrity Blocked`, `Cursor Revision`.
  - Real `LinearProgressIndicator` strictly reflecting active `SyncProgress` counts (only rendered while actively syncing).
  - Controls: `Sync Now`, `Cancel Sync`, `Retry Failed (N)`, `Link Offline Workspace`, `Connect Cloud Account`, `Re-authenticate`, `Review Conflicts (N)`, `Sign Out`.
  - Explicit notice distinguishing synchronized structured records from medical files (`LOCAL_ONLY` or `METADATA_ONLY` pending Phase 6).
  - Persisted **Synchronization History** (latest runs with timestamps, counts, and messages).
- **`ConflictReviewPage`** provides full side-by-side review and safe resolution workflows.

---

## 12. Verification & Two-Device Test Results

### Static Analysis
- `flutter analyze`: **0 errors, 0 warnings, 0 new infos** (1 pre-existing info at `lib/features/patients/patient_analytics_page.dart:189`).

### Automated Tests (`89 / 89 passed`, `TEST_EXIT=0`)
- **`test/phase5_sync_engine_test.dart` (7 / 7 passed):**
  1. Initial offline workspace linking prepares records without uploading and preserves legacy IDs (`local-doctor`, `patient-legacy-100`) while stripping `document_path`.
  2. Two-device sync across two separate local Drift databases: upload, download with zero outbound echo mutations, `ARCHIVE` & `RESTORE`, `pages_json` & `file_path` excluded, remote `medical_document` marked `METADATA_ONLY`.
  3. Lost server response after commit retries with the **same `mutation_id`** (no duplicate row or version bump); concurrent local edit during in-flight upload preserves newer `PENDING` edit and uploads cleanly on next sync.
  4. Conflict detection & field-level merged resolution re-detects conflict when server changes again (`v2` → `v3`).
  5. Completed examination atomic bundle finalization + forced `pageLimit = 1` bundle staging + append-only amendments + competing `FINALIZATION_CONFLICT`.
  6. Integrity-blocked records, cancellation without data loss, wrong cloud user (`workspaceMismatch`), and revoked device (`42501`).
  7. Widget tests for `ConflictReviewPage` (mutable merge vs escalated `FINALIZATION_CONFLICT` with zero overwrite buttons) and `SyncAccountPage` (live counts and honest file-transfer notice).
- **`test/phase4_auth_pin_workspace_test.dart` (15 / 15 passed)** including real `WisteriaApp` dashboard → Settings / Sync navigation regression tests.
- **Existing regression suites (67 / 67 passed):** `cloud_foundation_phase2_test.dart`, `examination_finalization_test.dart`, `multi_model_examination_test.dart`, `medical_history_test.dart`, `examination_archive_test.dart`, `patient_analytics_test.dart`, `widget_test.dart`.

### Native Windows Build
- `flutter build windows --debug --dart-define-from-file=config/supabase.local.json`: **Succeeded (`BUILD_EXIT=0`, 18.1s)** → `build\windows\x64\runner\Debug\wisteria.exe`.

### Migration History Reconciliation (Verified via Supabase MCP `list_migrations`)
No backend migrations were required for Phase 5. The existing 7 deployed migrations match the repository files identically by name, differing only in timestamp prefix generated by `apply_migration`:

| Local Repo File | Remote Applied Version | Name |
|---|---|---|
| `20261225100001_...` | `20261225104454` | `wisteria_tenancy_and_security_hardening` |
| `20261225100002_...` | `20261225104507` | `wisteria_reference_models` |
| `20261225100003_...` | `20261225104534` | `wisteria_clinical_schema` |
| `20261225100004_...` | `20261225104545` | `wisteria_sync_infrastructure` |
| `20261225100005_...` | `20261225104557` | `wisteria_examination_immutability` |
| `20261225100006_...` | `20261225104704` | `wisteria_sync_rpcs_and_grants` |
| `20261225100007_...` | `20261225104716` | `wisteria_private_storage` |

Do not re-apply migrations 0001–0007 in future phases; any Phase 6 backend migration must use a timestamp after `20261225104716`.

---

## 13. Remaining Limitations

1. **No binary file transfers yet:** Medical images, original PDFs, generated final reports, and doctor asset binaries are NOT uploaded or downloaded in Phase 5; metadata-only remote records stay `METADATA_ONLY`.
2. **Complete cloud restoration deferred to Phase 6:** `WorkspaceRestorePage` remains honestly paused until both structured replay and checksum-verified Storage downloads are connected.
3. **Live multi-session Supabase concurrency test:** Phase 5 verified two-device logic against an in-memory RPC simulator faithfully matching `0006`. Live end-to-end tests using two separate authenticated synthetic Supabase sessions against `xcyezpnlnrixqtqjqfvb` should be executed before production release.
4. **Encryption at rest:** Local SQLite databases and files remain unencrypted at rest (documented since Phase 4).
5. **Cross-workspace manual merge:** Linking an offline workspace to a cloud account that already owns a different workspace intentionally offers keep/disconnect/switch rather than automated merging.
6. **Pre-existing non-Phase-5 test files:** 3 legacy single-model tests (`diabetic_retinopathy_model_test.dart`, `skin_lesion_model_test.dart`, `mura_model_test.dart`) insert `COMPLETED` before inference and remain untouched.

---

## 14. Requirements for Phase 6 (Binary File Sync & Complete Workspace Restoration)

1. Implement `FileSyncAdapter` over the 4 private versioned Supabase Storage buckets (`wisteria-medical-media`, `wisteria-medical-docs`, `wisteria-reports`, `wisteria-doctor-assets`).
2. Upload/download immutable versioned object paths with SHA-256 checksum verification and transition `file_sync_status` (`LOCAL_ONLY` → `PENDING_UPLOAD` → `SYNCED`, and `METADATA_ONLY` → `PENDING_DOWNLOAD` → `SYNCED`) only after verified completion.
3. Implement safe retry/resume, cancellation, and disk-space/size-limit validation matching bucket constraints.
4. Implement the full 7-stage `WorkspaceRestorationService` driving `WorkspaceRestorePage`: download structured records via `fetch_workspace_changes`, restore binaries with checksum verification, run SQLite foreign-key/integrity verification, and mark `needsRestore = false` only after all stages succeed.
5. Keep `medical_documents.pages_json` local-only (re-run OCR on demand from downloaded original PDFs).
6. Run live two-session end-to-end verification against synthetic accounts on `xcyezpnlnrixqtqjqfvb` and clean up synthetic test data afterwards.
