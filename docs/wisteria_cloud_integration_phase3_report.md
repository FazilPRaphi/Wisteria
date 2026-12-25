# Wisteria Cloud Integration — Phase 3: Supabase Cloud Database Foundation Report

> **Date:** 2026-12-25
> **Status:** **DEPLOYED & VERIFIED ON DEV PROJECT (`xcyezpnlnrixqtqjqfvb`).**
> **Target Project Verified (MCP):** `voidfox08@gmail.com's Project` — ref `xcyezpnlnrixqtqjqfvb`, region `ap-northeast-2` (Seoul), PostgreSQL `17.12` (`ACTIVE_HEALTHY`).
> **Confirmed Decisions:** `medical_documents.pages_json` remains local-only; no compressed OCR Storage objects; manual-only sync; private buckets only; zero Flutter/Dart changes.

---

## 1. Verified Drift v6 → Supabase Mapping

Verified directly against `lib/core/database/tables.dart`, `lib/core/database/database.dart`, `lib/core/database/sync/sync_outbox_service.dart`, and `lib/core/models/system_model_catalog.dart` (schema v6).

| # | Drift v6 Table | Local PK | Cloud Table | Cloud PK (`uuid`/`text`) | Key Differences / Excluded Local Columns |
|---|---|---|---|---|---|
| 1 | `DoctorProfiles` | `'local-doctor'` (preserved) | `public.doctor_profiles` | `uuid` (`cloud_id`) | Omits `document_path`; syncs `document_relative_path`, `document_storage_path`, `document_checksum`, `document_byte_count` |
| 2 | `Patients` | legacy `'patient-<μs>'` or UUID v4 | `public.patients` | `uuid` (`cloud_id`) | Adds `updated_by_user_id`, `updated_by_device_id`; supports `archived_at` |
| 3 | `PreviousMedicalInformations` | Text | `public.previous_medical_informations` | `uuid` (`cloud_id`) | Composite FK `(workspace_id, patient_id)` |
| 4 | `PreviousMedications` | Text | `public.previous_medications` | `uuid` (`cloud_id`) | Composite FK `(workspace_id, patient_id)` |
| 5 | `PreviousTestResults` | Text | `public.previous_test_results` | `uuid` (`cloud_id`) | Composite FK `(workspace_id, patient_id)` |
| 6 | `MedicalDocuments` | UUID v4 | `public.medical_documents` | `uuid` (`cloud_id`) | Omits `file_path`, `failure`, `file_sync_status`, and `pages_json` *(decision flagged in §11)*; partial unique `(workspace_id, patient_id, checksum) WHERE deleted_at IS NULL` |
| 7 | `Examinations` | UUID v4 | `public.examinations` | `uuid` (`cloud_id`) | Adds `completed_at`, `finalized_by_user_id`, `finalized_by_device_id`; immutable once `COMPLETED` |
| 8 | `ExaminationAmendments` | UUID v4 | `public.examination_amendments` | `uuid` (`cloud_id`) | Append-only; adds `author_user_id`, `author_device_id`; composite FK to `examinations` & optional `doctor_profiles` |
| 9 | `MedicalImages` | UUID v4 | `public.medical_images` | `uuid` (`cloud_id`) | Omits `file_path`, `file_sync_status`; syncs `relative_path`, `checksum`, `byte_count`, `storage_object_path` |
| 10 | `MedicalModels` | Slug `text` | `public.medical_models` | Slug `text` | Read-only reference catalog seeded from `SystemModelCatalog` |
| 11 | `ModelVersions` | Slug `text` | `public.model_versions` | Slug `text` | Read-only catalog; omits `file_path` (asset path) & `installation_status` |
| 12 | `ModelRuns` | UUID v4 | `public.model_runs` | `uuid` (`cloud_id`) | Append-only; composite FKs to `examinations`, `medical_images`, and `(model_id, model_version_id)` |
| 13 | `ModelRunResults` | UUID v4 | `public.model_run_results` | `uuid` (`cloud_id`) | Append-only; `raw_model_output` stored as `jsonb` |
| 14 | `ModelFindings` | UUID v4 | `public.model_findings` | `uuid` (`cloud_id`) | Append-only |
| 15 | `AiAnalyses` | UUID v4 | `public.ai_analyses` | `uuid` (`cloud_id`) | Blocked from mutation once parent exam is `COMPLETED` |
| 16 | `Evidence` | UUID v4 | `public.evidence` | `uuid` (`cloud_id`) | Append-only; nullable `analysis_id` + nullable `examination_id` + `CHECK (analysis_id IS NOT NULL OR examination_id IS NOT NULL)`; `content` as `jsonb` |
| 17 | `DoctorReviews` | UUID v4 | `public.doctor_reviews` | `uuid` (`cloud_id`) | Append-only; `finalized_analysis` as `jsonb` |
| 18 | `FinalReports` | UUID v4 | `public.final_reports` | `uuid` (`cloud_id`) | Append-only; omits `file_path`, `file_sync_status`; syncs `relative_path`, `checksum`, `byte_count`, `storage_object_path` |
| — | `LocalWorkspaces`, `CloudIdMappings`, `SyncItems`, `SyncConflicts`, `SyncMetadata`, `IntegrityIssues` | Local-only | **None** | — | Device-local sync bookkeeping & integrity quarantine |

---

## 2. Proposed Cloud Schema Architecture

- **Tenancy:** `public.workspaces`, `public.workspace_members`, `public.workspace_devices`
- **Reference Catalog (read-only):** `public.medical_models`, `public.model_versions`
- **Clinical Entities (16 tables):** Mirror Drift v6 with `server_version`, `server_revision`, `created_at`, `updated_at`, `deleted_at`, `archived_at`, `updated_by_user_id`, `updated_by_device_id`.
- **Synchronization & Audit Infrastructure:** `public.sync_change_log`, `public.sync_mutations` *(no client access)*, `public.examination_finalization_conflicts`.
- **Private Helper Schema:** `wisteria_private` (not exposed via PostgREST) holding authorization helpers, revision allocator, change-log appender, storage path parser, and trigger functions.

---

## 3. SQL Migration Files (`supabase/migrations/`)

| Order | File | Purpose |
|---|---|---|
| 1 | `supabase/migrations/20261225100001_wisteria_tenancy_and_security_hardening.sql` | Creates `wisteria_private`, remediates `public.rls_auto_enable()` grants (`0028`/`0029`), creates `workspaces`, `workspace_members`, `workspace_devices`, and auth helpers. |
| 2 | `supabase/migrations/20261225100002_wisteria_reference_models.sql` | Creates read-only `medical_models` & `model_versions`, seeded with the exact 5 models from `SystemModelCatalog`. |
| 3 | `supabase/migrations/20261225100003_wisteria_clinical_schema.sql` | Creates all 16 clinical tables with composite workspace-scoped FKs, checks, and indexes. |
| 4 | `supabase/migrations/20261225100004_wisteria_sync_infrastructure.sql` | Creates `sync_change_log`, `sync_mutations`, `examination_finalization_conflicts`, and row-locked revision allocator helpers. |
| 5 | `supabase/migrations/20261225100005_wisteria_examination_immutability.sql` | Attaches hard-delete blocks, append-only update blocks, `COMPLETED` examination immutability triggers, and patient delete guards. |
| 6 | `supabase/migrations/20261225100006_wisteria_sync_rpcs_and_grants.sql` | Revokes broad defaults, grants `SELECT`-only to `authenticated`, creates RLS policies (`TO authenticated`), and defines typed, non-dynamic-SQL sync RPCs. |
| 7 | `supabase/migrations/20261225100007_wisteria_private_storage.sql` | Creates 4 private buckets with MIME/size limits and strict immutable content-addressed path RLS policies. |

Verification script: `supabase/tests/wisteria_phase3_verification.sql` (transactional `BEGIN ... ROLLBACK` synthetic test suite).

---

## 4. Workspace Isolation Model

- **MVP Access Policy:** Single doctor owns a workspace (`workspaces.owner_user_id = auth.uid()` AND `workspace_members.role = 'owner'` AND `status = 'active'`).
- **Single-Owner Invariant:** Partial unique index `idx_workspace_members_single_owner` ensures at most one active owner per workspace.
- **Future Multi-Clinician Ready:** `workspace_members` schema already includes `role IN ('owner', 'clinician', 'viewer')`, `status`, and `invited_by_user_id`, while MVP RLS & RPCs strictly enforce `is_workspace_owner()`.
- **Cross-Workspace FK Protection:** Every workspace-owned table defines `UNIQUE (workspace_id, id)` and uses composite FKs `(workspace_id, parent_id) → parent (workspace_id, id)`, making cross-workspace references impossible in PostgreSQL.
- **Device Authorization:** Every mutating sync RPC verifies `wisteria_private.is_active_device(workspace_id, device_id)` when `device_id` is supplied, blocking revoked devices immediately.

---

## 5. RLS & Database Grant Design

### Verified Live Default Privileges (`xcyezpnlnrixqtqjqfvb`)
- `postgres` role default table grants in `public` are `{postgres=arwdDxtm, anon=Dxtm, authenticated=Dxtm, service_role=Dxtm}` — **automatic `SELECT/INSERT/UPDATE/DELETE` is indeed disabled** for `anon` and `authenticated`.
- `postgres` role default function grants in `public` are `{postgres=X/postgres}`.
- `public.rls_auto_enable()` currently grants `EXECUTE` to `PUBLIC` — causing advisor warnings `0028` and `0029`. Migration `0001` revokes `EXECUTE` from `PUBLIC, anon, authenticated` without affecting the `ensure_rls` event trigger.

### Target Grant Matrix
| Role | Clinical & Tenancy Tables | `sync_mutations` | Public Sync RPCs | `wisteria_private.*` |
|---|---|---|---|---|
| `PUBLIC` / `anon` | **NONE** | **NONE** | **NONE** | **NONE** |
| `authenticated` | `SELECT` only (RLS-scoped to owner) | **NONE** | `EXECUTE` (explicit list) | Helpers only (`is_workspace_owner`, `is_active_device`, `storage_object_workspace_id`) |
| `postgres` / `service_role` | Full (owner/admin) | Full | Full | Full |

- All RLS policies use `TO authenticated`, `(select auth.uid())`, and never consult `user_metadata`.
- All `SECURITY DEFINER` functions pin `SET search_path = ''`, schema-qualify all identifiers, and validate `auth.uid()` + `is_workspace_owner()` explicitly.
- **Zero dynamic SQL** in any RPC function.

---

## 6. Synchronization Revision & Change-Log Design

### Why NOT an ordinary PostgreSQL sequence?
A plain `nextval()` allows Transaction A (`seq=10`) to commit *after* Transaction B (`seq=11`). A client pulling `> 9` sees `11`, advances its cursor to `11`, and **permanently skips `10`**.

### Chosen Design: Row-Locked Per-Workspace Revision Counter
- Each workspace row owns `sync_revision bigint NOT NULL DEFAULT 0`.
- Every write RPC acquires the workspace row lock via `UPDATE public.workspaces SET sync_revision = sync_revision + 1 ... RETURNING sync_revision` inside the writing transaction.
- Concurrent writes to the **same** workspace commit in **strict ascending `sync_revision` order** (different workspaces never block each other).
- Multi-row atomic bundles (e.g. `finalize_examination_bundle`) share **one** `revision` with incrementing `seq_in_revision`.
- Clients pull via `public.fetch_workspace_changes(ws_id, after_revision, after_seq, limit)` using tuple comparison `(revision, seq_in_revision) > (after_revision, after_seq)` — gap-safe, clock-skew-proof, paginated (`has_more`, `next_revision`, `next_seq`), and tombstone-preserving.

---

## 7. Conflict Detection & Idempotency Strategy

- **Idempotency:** Clients send a stable `p_mutation_id uuid` per queued outbox operation. Stored in `public.sync_mutations (workspace_id, mutation_id)` atomically with the write. Replaying the same `mutation_id` returns the original `result_json` with `"replayed": true` without duplicating records or incrementing `server_version`.
- **Optimistic CAS Updates:** `sync_update_record` and `sync_archive_or_delete_record` require `p_expected_version` (mapped from Drift's `lastSyncedVersion`). Under row lock, mismatched versions return structured `{"status": "CONFLICT", "server_version": ..., "server_record": ...}` without overwriting data.
- **Supported Mutable Entities:** `doctor_profile`, `patient`, `previous_medical_information`, `previous_medication`, `previous_test_result`, `medical_document`, draft `examination`.
- **Append-Only / Immutable Entities:** `examination_amendment`, `model_run`, `model_run_result`, `model_finding`, `evidence`, `doctor_review`, `final_report`, and any `COMPLETED` `examination`.
- **Concurrent Finalization:** If two devices finalize the same draft offline, the first wins as `COMPLETED` and the second is stored verbatim inside `public.examination_finalization_conflicts` returning `status = 'FINALIZATION_CONFLICT'` — **both devices' clinical records are preserved**.

---

## 8. Storage Architecture

All 4 buckets are **strictly private** (`public = false`) with `versioning_status = 'ENABLED'`, MIME restrictions, and size limits:

| Bucket | Size Limit | Allowed MIME Types | Immutable Path Pattern |
|---|---|---|---|
| `wisteria-medical-media` | 25 MiB | `image/jpeg`, `image/png`, `image/webp`, `image/bmp` | `<ws_uuid>/patients/<patient_uuid>/examinations/<exam_uuid>/images/<image_uuid>/<sha256>.<ext>` |
| `wisteria-medical-docs` | 50 MiB | `application/pdf`, `image/jpeg`, `image/png` | `<ws_uuid>/patients/<patient_uuid>/documents/<doc_uuid>/<sha256>.<ext>` |
| `wisteria-reports` | 25 MiB | `application/pdf` | `<ws_uuid>/patients/<patient_uuid>/examinations/<exam_uuid>/reports/<report_uuid>/<sha256>.pdf` |
| `wisteria-doctor-assets` | 25 MiB | `application/pdf` | `<ws_uuid>/doctor/<doctor_uuid>/documents/<sha256>.pdf` |

- `SELECT` and `INSERT` policies validate leading workspace UUID token via `wisteria_private.storage_object_workspace_id(name)` and exact strict regex (`8-4-4-4-12` UUID segments + 64-hex SHA-256).
- **No `UPDATE` (overwrite) and no client `DELETE` policies** — accidental overwrites and deletions of medical files are prevented at the Storage layer.

---

## 9. Examination Immutability Strategy

Enforced at **two independent layers**:
1. **PostgreSQL Triggers (`0005`):**
   - `BEFORE UPDATE` on `examinations`: rejects any change once `OLD.status = 'COMPLETED'`.
   - `BEFORE INSERT OR UPDATE` on `medical_images` and `ai_analyses`: checks parent exam status (with explicit `TG_OP = 'INSERT'` branching so `OLD` is never referenced on insert).
   - `BEFORE UPDATE` on append-only tables (`examination_amendments`, `model_runs`, `model_run_results`, `model_findings`, `evidence`, `doctor_reviews`, `final_reports`, `sync_change_log`).
   - `BEFORE DELETE` on all 18 clinical/audit tables.
   - `BEFORE UPDATE` on `patients`: blocks `deleted_at` tombstone when `COMPLETED` exams exist; permits `archived_at` without touching child exam history.
2. **Transactional RPCs (`0006`):**
   - `sync_create_record` and `sync_update_record` reject setting `status = 'COMPLETED'` directly — completion must go through `finalize_examination_bundle`.
   - `finalize_examination_bundle` atomically finalizes the exam + review + report under one workspace revision and preserves competing offline finalizations in `examination_finalization_conflicts`.

---

## 10. Test Plan & Current Verification Status

### [Verified] Local Phase 2 / Pre-Apply Status
- Phase 2 automated test suite (10 files, **83/83 tests**) passed earlier; no Flutter/Dart code was modified in Phase 3.
- All 7 SQL migrations and the verification script were manually audited for:
  - `OLD` assignment safety in PL/pgSQL `INSERT OR UPDATE` triggers *(fixed in `0005`)*.
  - Composite FK `ON DELETE RESTRICT` safety on `workspace_devices` *(fixed in `0003` & `0004`)*.
  - Active-device authorization checks in all 4 mutating RPCs *(fixed in `0006`)*.
  - Mutable `previous_*` update branches in `sync_update_record` *(fixed in `0006`)*.
  - Strict `8-4-4-4-12` UUID regexes in Storage policies *(fixed in `0007`)*.
  - Zero dynamic SQL inside client-callable RPCs.

### [Pending Post-Approval] Synthetic SQL Verification (`supabase/tests/wisteria_phase3_verification.sql`)
Covers all 12 required scenarios inside a rolled-back transaction (`BEGIN ... ROLLBACK`):
1. Two-doctor isolation (`doctor-a` vs `doctor-b`).
2. Cross-workspace composite FK rejection.
3. Unauthorized membership / role escalation denial.
4. Anonymous role access denial.
5. CAS version conflict detection without overwrite.
6. Idempotent mutation retry replay.
7. Paginated `fetch_workspace_changes` cursor correctness.
8. `COMPLETED` examination immutability & concurrent finalization conflict preservation.
9. Append-only `examination_amendments` insertion.
10. Patient archival preserving completed exams (delete rejected).
11. Private storage RLS isolation.
12. Revoked device authorization denial.

*(Additional multi-session concurrency test recommended after apply: open two parallel `psql` connections calling `sync_create_record` simultaneously on the same workspace to verify row-locked revision serialization leaves zero skipped rows.)*

### Recheck of Phase 2 Unresolved Risks
- **Unresolved local FK integrity issues:** Any local workspace with `WisteriaDatabase.foreignKeysEnabled == false` or `unresolvedIntegrityIssueCount > 0` MUST be blocked from cloud upload in the future Phase 5 sync engine until resolved/quarantined.
- **SQLite backup consistency:** `DatabaseBackupService.createPreMigrationBackup()` copies `-wal`/`-shm` sidecars before Drift opens. For live-open backups (later phases), prefer SQLite `VACUUM INTO` so snapshots are always consistent without sidecar copies.
- **Pre-existing 3 model unit test failures (`diabetic_retinopathy`, `skin_lesion`, `mura`):** Remain documented from Phase 2; fix their test fixtures in a separate cleanup commit (do not weaken immutability).
- **Pre-v6 legacy absolute file paths:** Require a local metadata backfill pass (computing `relative_path`, `checksum`, `byte_count`) prior to Phase 6 file uploads.

---

## 11. Security Risks & Unresolved Decisions

| # | Item | Risk / Decision Needed | Recommendation |
|---|---|---|---|
| 1 | **Data residency** | Project `xcyezpnlnrixqtqjqfvb` is in `ap-northeast-2` (Seoul). | Confirm acceptable for dev/synthetic data; review regional compliance/BAA before any real patient PHI. |
| 2 | **`medical_documents.pages_json`** | Omitted from `public.medical_documents` to avoid bloating Postgres rows with large OCR bounding boxes. | Keep local-only (re-extractable from synced original PDF/image) or store compressed JSON in `wisteria-medical-docs` later. |
| 3 | **`sync_change_log` payload retention** | Stores full JSON snapshots per revision — grows with heavy edits. | Acceptable for MVP single-doctor workloads; add optional snapshot compaction/archival only after multi-year telemetry. |
| 4 | **`sync_mutations` retention** | Retains idempotency records indefinitely so late retries stay safe. | Safe for MVP; optional TTL pruning (e.g. >90 days) can be added later once client queue confirms delivery. |
| 5 | **Conflict resolution RPC** | `examination_finalization_conflicts` has `OPEN`/`ACKNOWLEDGED` state, no client-facing resolve RPC yet. | Add `acknowledge_finalization_conflict` RPC in Phase 5 alongside the Sync Center UI. |
| 6 | **Direct table `SELECT` vs RPC reads** | `authenticated` has `SELECT` on clinical tables (RLS owner-only) for restore/inspection flexibility. | Safe because RLS strictly scopes every row to `is_workspace_owner(workspace_id)` and writes are impossible directly. |
| 7 | **Pre-flight backup / recovery on live apply** | First-time apply targets an **empty** `public` schema (0 tables, 0 buckets) — zero existing cloud data at risk. | Recoverable via standard DROP migration or Supabase PITR if needed later; none of the 7 migrations drop or alter existing user data. |

---

## 12. Deployment & Post-Deployment Verification Results (`xcyezpnlnrixqtqjqfvb`)

### 12.1 Successfully Applied Migrations

All 7 migrations were applied in exact order via Supabase MCP `apply_migration` after verifying empty pre-flight state (`0` migrations, `0` public tables, `0` storage buckets):

| # | Supabase Recorded Version | Migration Name / Repo File | Result |
|---|---|---|---|
| 1 | `20261225104454` | `20261225100001_wisteria_tenancy_and_security_hardening` | `success: true` |
| 2 | `20261225104507` | `20261225100002_wisteria_reference_models` | `success: true` |
| 3 | `20261225104534` | `20261225100003_wisteria_clinical_schema` | `success: true` |
| 4 | `20261225104545` | `20261225100004_wisteria_sync_infrastructure` | `success: true` |
| 5 | `20261225104557` | `20261225100005_wisteria_examination_immutability` | `success: true` |
| 6 | `20261225104704` | `20261225100006_wisteria_sync_rpcs_and_grants` | `success: true` |
| 7 | `20261225104716` | `20261225100007_wisteria_private_storage` | `success: true` |

> *Note:* During pre-apply review, a duplicate `UPDATE` branch inside `sync_create_record` in migration `0006` was identified and removed in the repository file before applying. The SQL applied to Supabase matches the repository files verbatim.

### 12.2 Deployed Tables, RLS & Seeded Data

- **24 tables in `public`** — **all 24 have `rls_enabled: true`:**
  - Tenancy (3): `workspaces`, `workspace_members`, `workspace_devices`
  - Reference catalog (2, seeded): `medical_models` (`5` rows), `model_versions` (`5` rows)
  - Clinical (16): `doctor_profiles`, `patients`, `previous_medical_informations`, `previous_medications`, `previous_test_results`, `medical_documents`, `examinations`, `examination_amendments`, `medical_images`, `model_runs`, `model_run_results`, `model_findings`, `ai_analyses`, `evidence`, `doctor_reviews`, `final_reports`
  - Sync & audit (3): `sync_change_log`, `sync_mutations` *(no client access)*, `examination_finalization_conflicts`
- **28 RLS policies deployed** (`23` in `public` + `5` in `storage.objects`), all scoped `TO {authenticated}`.
- **Explicit grants verified:**
  - `PUBLIC` / `anon` table grants in `public`: **`0`**
  - `PUBLIC` / `anon` routine execute grants in `public`: **`0`**
  - `authenticated` table grants: **`SELECT` only** on the 23 readable tables (`0` grants on `sync_mutations`; `0` direct `INSERT`/`UPDATE`/`DELETE`/`TRUNCATE` grants).
  - `public.rls_auto_enable()`: `EXECUTE` restricted to **`postgres` only** (both pre-existing `0028` and `0029` warnings cleared).

### 12.3 Deployed Functions & RPCs

- **Public RPCs (`8`):** `create_workspace`, `register_workspace_device`, `list_my_workspaces` (`SECURITY INVOKER`), `fetch_workspace_changes`, `sync_create_record`, `sync_update_record`, `sync_archive_or_delete_record`, `finalize_examination_bundle`.
- **Platform event trigger helper (`1`):** `public.rls_auto_enable` (`SECURITY DEFINER`, `postgres`-only `EXECUTE`).
- **Private helpers (`11` in non-exposed `wisteria_private`):** `is_workspace_owner`, `is_active_device`, `next_workspace_revision`, `append_change_log`, `storage_object_workspace_id`, `prevent_hard_delete`, `prevent_append_only_update`, `enforce_examination_immutability`, `enforce_exam_child_immutability`, `enforce_patient_delete_guard`, `enforce_immutable_identity`.

### 12.4 Deployed Storage Buckets (all `public = false`, `versioning_status = 'ENABLED'`)

| Bucket ID | `file_size_limit` | `allowed_mime_types` |
|---|---|---|
| `wisteria-medical-media` | `26214400` (25 MiB) | `image/jpeg`, `image/png`, `image/webp`, `image/bmp` |
| `wisteria-medical-docs` | `52428800` (50 MiB) | `application/pdf`, `image/jpeg`, `image/png` |
| `wisteria-reports` | `26214400` (25 MiB) | `application/pdf` |
| `wisteria-doctor-assets` | `26214400` (25 MiB) | `application/pdf` |

### 12.5 Synthetic Verification Results (`BEGIN ... ROLLBACK`)

Result: **`ALL_8_SUITES_PASSED`** (zero errors):
- ✅ Anonymous `SELECT` and `create_workspace` denied (`insufficient_privilege`).
- ✅ Doctor A workspace + 2 devices created; direct `INSERT` on `patients` and `workspace_members` denied.
- ✅ Idempotent `sync_create_record` retry returned `"replayed": true` with identical `server_revision`.
- ✅ CAS conflict detection: stale `expected_version=1` returned `CONFLICT` preserving Dev1's v2 record.
- ✅ Atomic `finalize_examination_bundle`: first finalized as `COMPLETED`; competing finalize preserved in `examination_finalization_conflicts` returning `FINALIZATION_CONFLICT`.
- ✅ `COMPLETED` examination update returned `REJECTED_IMMUTABLE`.
- ✅ Append-only `examination_amendment` inserted cleanly against completed exam.
- ✅ Deleting patient with `COMPLETED` exam returned `REJECTED_IMMUTABLE`; `ARCHIVE` returned `ARCHIVED`.
- ✅ `fetch_workspace_changes` paginated accurately (`count=2`, `has_more=true`, page 2 returned remaining rows).
- ✅ Doctor B isolated from Doctor A rows and change log (`0` rows visible; RPC denied).
- ✅ Cross-workspace composite FK rejected (`foreign_key_violation`).
- ✅ Revoked device blocked from `sync_create_record` (`insufficient_privilege`).
- ✅ Doctor B blocked from uploading into Doctor A's private Storage prefix (`insufficient_privilege`).

### 12.6 Confirmation That Synthetic Test Data Was Removed

Post-rollback counts verified directly on `xcyezpnlnrixqtqjqfvb`:
- `auth.users`: `0`
- `public.workspaces`: `0`
- `public.patients`: `0`
- `public.examinations`: `0`
- `public.sync_change_log`: `0`
- `public.sync_mutations`: `0`
- `public.examination_finalization_conflicts`: `0`
- `storage.objects`: `0`
- `public.medical_models`: `5` (seeded reference catalog)
- `public.model_versions`: `5` (seeded reference catalog)

### 12.7 Security & Performance Advisor Results

- **Security Advisors:**
  - **0 `ERROR`**, **0 `anon` (`0028`) warnings**. *(Pre-existing `0028`/`0029` warnings on `public.rls_auto_enable()` are resolved.)*
  - **1 `INFO` (`0008_rls_enabled_no_policy`):** `public.sync_mutations` has RLS enabled with no policies. **Intentional default-deny** — clients have zero privileges on this internal idempotency table.
  - **7 `WARN` (`0029_authenticated_security_definer_function_executable`):** The 7 intentionally client-callable `SECURITY DEFINER` RPCs (`create_workspace`, `register_workspace_device`, `fetch_workspace_changes`, `sync_create_record`, `sync_update_record`, `sync_archive_or_delete_record`, `finalize_examination_bundle`). Each pins `SET search_path = ''`, validates `auth.uid()`, checks `is_workspace_owner()` / `is_active_device()`, uses zero dynamic SQL, and denies `PUBLIC`/`anon`. *(Remediation URL: [0029](https://supabase.com/docs/guides/database/database-linter?lint=0029_authenticated_security_definer_function_executable))*
- **Performance Advisors:**
  - **0 `ERROR`**, **0 `WARN`**.
  - **47 `INFO` (`0001_unindexed_foreign_keys`):** Mostly audit columns (`updated_by_user_id`, `updated_by_device_id`, `actor_user_id`, `actor_device_id`) and reference FKs (`model_runs.model_id`). Because users/devices are never hard-deleted, these are low-impact today; `model_runs (workspace_id, input_image_id)` and `examination_finalization_conflicts (workspace_id, examination_id)` are good optional index candidates in a future tuning pass. *(Remediation URL: [0001](https://supabase.com/docs/guides/database/database-linter?lint=0001_unindexed_foreign_keys))*
  - **40 `INFO` (`0005_unused_index`):** Expected on a newly deployed empty database. *(Remediation URL: [0005](https://supabase.com/docs/guides/database/database-linter?lint=0005_unused_index))*

### 12.8 Remaining Risks & Honest Testing Notes

1. **True parallel two-session concurrency test pending:** Supabase MCP `execute_sql` executes individual SQL calls over HTTP, so it cannot hold two simultaneous interactive sessions mid-transaction to prove lock blocking under live concurrency. The schema guarantees strict commit ordering via the row lock in `wisteria_private.next_workspace_revision` (`UPDATE public.workspaces SET sync_revision = sync_revision + 1 ...`), and a quick two-terminal `psql` concurrency test is recommended when ready before production launch.
2. **Storage HTTP upload test pending:** Row-level Storage policy rejection was verified against `storage.objects`; actual signed/authenticated binary upload + MIME/size rejection through the Supabase Storage REST API should be verified in Phase 6 when client media sync is added.
3. **Migration filename timestamp mismatch (cosmetic):** Supabase MCP `apply_migration` assigns server UTC timestamps (`20261225104454`–`20261225104716`) while storing our full migration names (`20261225100001_...`–`20261225100007_...`). Record both in CI/CLI workflows to avoid re-applying if using `supabase db push` later.
4. **Data residency:** Dev project `xcyezpnlnrixqtqjqfvb` is hosted in `ap-northeast-2` (Seoul); confirm regional compliance before storing real patient PHI.
5. **Pre-existing Phase 2 items remain open:** 3 model test fixtures (`diabetic_retinopathy`, `skin_lesion`, `mura`), legacy absolute file path metadata backfill, and blocking upload for workspaces with `unresolvedIntegrityIssueCount > 0`.

---

**Phase 3 complete. Stopping here before Phase 4 (Flutter auth, onboarding, PIN, and networking).**
