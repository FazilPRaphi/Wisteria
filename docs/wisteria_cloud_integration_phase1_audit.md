# Wisteria Cloud Integration — Phase 1: Architecture Audit

> **Status:** Read-only inspection complete. No application code, database tables, cloud settings, or storage resources were modified during the audit (`git status -s` clean).
>
> **Audit Date:** 2026-12-25
> **Conventions:** Findings are explicitly tagged **[Verified]** (directly observed in the codebase or Supabase MCP output) or **[Recommendation]** (proposed target architecture).

---

## Table of Contents

1. [Supabase Development Project Inspection](#1-supabase-development-project-inspection)
2. [Existing Database Schema & Local Storage](#2-existing-database-schema--local-storage)
3. [Existing Application Startup, Onboarding, Auth & Sync Flow](#3-existing-application-startup-onboarding-auth--sync-flow)
4. [Reusable Services & Components](#4-reusable-services--components)
5. [Required Local Database Changes (Drift v5 → v6+)](#5-required-local-database-changes-drift-v5--v6)
6. [Proposed Drift ↔ Supabase Mapping](#6-proposed-drift--supabase-mapping)
7. [Tables & Fields That Should Remain Local-Only](#7-tables--fields-that-should-remain-local-only)
8. [Migration Risks Affecting Existing Installations](#8-migration-risks-affecting-existing-installations)
9. [Proposed Synchronization Strategy](#9-proposed-synchronization-strategy)
10. [Security Concerns & Checklist](#10-security-concerns--checklist)
11. [Recommended Phased Implementation Plan](#11-recommended-phased-implementation-plan)
12. [Open Decisions Required Before Phase 2](#12-open-decisions-required-before-phase-2)

---

## 1. Supabase Development Project Inspection

### [Verified] Project Metadata (via Supabase MCP)

| Property | Value |
|---|---|
| **Project Name** | `voidfox08@gmail.com's Project` *(only project returned by `list_projects`; confirm this is the intended Wisteria dev project)* |
| **Project Ref** | `xcyezpnlnrixqtqjqfvb` |
| **Organization ID / Slug** | `mpujcblejkddlaneprhd` |
| **Region** | `ap-northeast-2` (Seoul) |
| **Status** | `ACTIVE_HEALTHY` |
| **Postgres Engine** | `17` (`17.12.0.012`, GA) |
| **Created At** | `2026-12-25T03:24:51.705311Z` |

### [Verified] Current Cloud State

| Area | Finding |
|---|---|
| `public` tables | **None (0 tables)** |
| Schemas present | `auth`, `extensions`, `graphql`, `graphql_public`, `public`, `realtime`, `storage`, `vault` |
| Migrations | **None (`[]`)** |
| RLS policies (`public`, `storage`) | **None (`[]`)** |
| Storage buckets | **None (`[]`)** |
| `public` functions | Only `public.rls_auto_enable()` (`SECURITY DEFINER`, returns `event_trigger`) |
| Event triggers | `ensure_rls` (`ddl_command_end` → `public.rls_auto_enable()`), plus Supabase platform triggers (`issue_graphql_placeholder`, `issue_pg_cron_access`, `issue_pg_graphql_access`, `issue_pg_net_access`, `pgrst_ddl_watch`, `pgrst_drop_watch`) |
| Installed extensions | `plpgsql` (`1.0`, `pg_catalog`), `pgcrypto` (`1.3`, `extensions`), `uuid-ossp` (`1.1`, `extensions`), `pg_stat_statements` (`1.11`, `extensions`), `supabase_vault` (`0.3.2`, `vault`) |
| Auth table metadata | `auth.users` reports `rows: 0` in `list_tables` metadata *(no user rows, emails, or credentials were queried)* |
| Performance advisors | **0 lints** |
| Security advisors | **2 `WARN` lints** on `public.rls_auto_enable()`: `anon_security_definer_function_executable` (`0028`) and `authenticated_security_definer_function_executable` (`0029`) |

Advisor remediation links:
- https://supabase.com/docs/guides/database/database-linter?lint=0028_anon_security_definer_function_executable
- https://supabase.com/docs/guides/database/database-linter?lint=0029_authenticated_security_definer_function_executable

> **Note:** `public.rls_auto_enable()` automatically runs `ALTER TABLE ... ENABLE ROW LEVEL SECURITY` on every newly created table in `public`. Explicit `ALTER TABLE ... ENABLE ROW LEVEL SECURITY` statements should still be included in all migrations for clarity and portability.

---

## 2. Existing Database Schema & Local Storage

### [Verified] Drift Database Configuration

- **Source files:**
  - `lib/core/database/database.dart` (lines 8–85)
  - `lib/core/database/tables.dart` (lines 1–422)
- **Database name:** `'wisteria_v2'` via `driftDatabase(name: 'wisteria_v2')` (single global SQLite file per installation)
- **Schema version:** `5`
- **Migration strategy:**
  - `onCreate`: `await m.createAll();`
  - `onUpgrade`:
    - `from < 2`: adds `doctor_profiles.email`, `doctor_profiles.document_path`, `doctor_profiles.document_file_name`
    - `from < 3`: adds `patients.gender`
    - `from < 4`: adds `patients.date_of_birth`
    - `from < 5`: creates `medical_documents`
  - `beforeOpen`: creates **13 secondary indexes** (`CREATE INDEX IF NOT EXISTS`):
    1. `idx_examinations_patient_date` on `examinations (patient_id, examination_date DESC, id DESC)`
    2. `idx_medical_images_exam_date` on `medical_images (examination_id, clinical_date, id)`
    3. `idx_model_runs_exam_ts` on `model_runs (examination_id, execution_timestamp DESC, id DESC)`
    4. `idx_model_run_results_run` on `model_run_results (model_run_id)`
    5. `idx_model_findings_result_label` on `model_findings (model_run_result_id, label, id)`
    6. `idx_doctor_reviews_exam_date` on `doctor_reviews (examination_id, reviewed_at DESC, id DESC)`
    7. `idx_final_reports_exam_date` on `final_reports (examination_id, generated_at DESC, id DESC)`
    8. `idx_medical_documents_patient_date` on `medical_documents (patient_id, clinical_date DESC, imported_at DESC)`
    9. `idx_prev_med_info_patient` on `previous_medical_informations (patient_id)`
    10. `idx_prev_meds_patient` on `previous_medications (patient_id)`
    11. `idx_prev_tests_patient` on `previous_test_results (patient_id)`
    12. `idx_evidence_analysis` on `evidence (analysis_id)`
    13. `idx_evidence_source` on `evidence (source_id)`
  - **CRITICAL:** `PRAGMA foreign_keys = ON` is **not** executed in `beforeOpen`. SQLite does not currently enforce any declared `.references(...)` foreign keys at runtime.

### [Verified] All 18 Drift Tables

All primary keys are `TextColumn`. Nullable columns are marked with `?`.

| # | Table | Primary Key | Declared FKs / Unique Keys | Columns | Current ID Generation |
|---|---|---|---|---|---|
| 1 | `DoctorProfiles` | `id` | — | `id`, `doctorName`, `specialization?`, `clinicName?`, `clinicAddress?`, `clinicPhoneNumber?`, `email?`, `signature?` *(plain text, not image)*, `documentPath?`, `documentFileName?` | **Hardcoded `'local-doctor'`** (`lib/features/doctor/doctor_profile_page.dart:86,176`) |
| 2 | `Patients` | `id` | — | `id`, `name`, `phoneNumber?`, `age?` (`int`), `dateOfBirth?` (`datetime`), `bloodGroup?`, `gender?`, `otherContact?`, `address?` | **Non-UUID `'patient-<microseconds>'`** (`lib/features/patients/new_patient_registration_page.dart:138`) |
| 3 | `PreviousMedicalInformations` | `id` | FK `patientId → Patients.id` | `id`, `patientId`, `title`, `description`, `source?`, `dateOrPeriod?` (`datetime`) | *No writer in `lib/` (read-only in `examination_context.dart:118`)* |
| 4 | `PreviousMedications` | `id` | FK `patientId → Patients.id` | `id`, `patientId`, `medicineName`, `dosage?`, `duration?`, `reasonOrCondition?`, `source?`, `dateOrPeriod?` (`datetime`) | *No writer in `lib/` (read-only in `examination_context.dart:121`)* |
| 5 | `PreviousTestResults` | `id` | FK `patientId → Patients.id` | `id`, `patientId`, `testName`, `category?`, `dateTaken?` (`datetime`), `hospitalOrClinic?`, `summary?`, `keyFindings?` | *No writer in `lib/` (read-only in `examination_context.dart:124`)* |
| 6 | `MedicalDocuments` | `id` | FK `patientId → Patients.id`; **Unique `(patientId, checksum)`** | `id`, `patientId`, `originalName`, `filePath`, `format`, `byteCount` (`int`), `checksum` (SHA-256 hex), `importedAt` (`datetime`), `clinicalDate?`, `title`, `category`, `status`, `pagesJson?`, `extractionJson?`, `reviewedJson?`, `notes?`, `failure?`, `verifiedAt?` | **UUID v4** (`lib/core/database/repositories/medical_document_repository.dart:152`) |
| 7 | `Examinations` | `id` | FK `patientId → Patients.id` | `id`, `patientId`, `examinationType`, `examinationDate` (`datetime`), `doctorNotes?`, `previousDataRange`, `status` | **UUID v4** (`create_examination_page.dart:287`, `multi_model_examination_service.dart:557`) |
| 8 | `MedicalImages` | `id` | FK `examinationId → Examinations.id` | `id`, `examinationId`, `filePath`, `originalFileName`, `fileFormat`, `modality`, `clinicalDate` (`datetime`) | **UUID v4** (`create_examination_page.dart:311`, `examination_details_page.dart:572`) |
| 9 | `MedicalModels` | `id` | — | `id`, `name`, `description?`, `task`, `modality`, `runtime` | **Deterministic slug** (e.g. `'wisteria-pneumonia-resnet18'`, `system_model_catalog.dart`) |
| 10 | `ModelVersions` | `id` | FK `modelId → MedicalModels.id` | `id`, `modelId`, `version`, `filePath` (asset path), `checksum`, `compatibility?`, `installationStatus` | **Deterministic slug** (`'<modelId>-v1'`, `model_registry_service.dart:59`) |
| 11 | `ModelRuns` | `id` | FK `examinationId → Examinations.id`, `modelId → MedicalModels.id`, `modelVersionId → ModelVersions.id`, `inputImageId → MedicalImages.id` | `id`, `examinationId`, `modelId`, `modelVersionId`, `inputImageId`, `inputImageDate` (`datetime`), `executionTimestamp` (`datetime`) | **UUID v4** |
| 12 | `ModelRunResults` | `id` | FK `modelRunId → ModelRuns.id` | `id`, `modelRunId`, `status`, `confidence?` (`text`), `uncertainty?` (`text`), `rawModelOutput?` (JSON `text`) | **UUID v4** |
| 13 | `ModelFindings` | `id` | FK `modelRunResultId → ModelRunResults.id` | `id`, `modelRunResultId`, `label`, `value`, `confidence?` (`text`) | **UUID v4** |
| 14 | `AiAnalyses` | `id` | FK `examinationId → Examinations.id` | `id`, `examinationId`, `generatedAt` (`datetime`), `ollamaModel`, `contextWindow`, `summary?`, `uncertainty?`, `status` | **UUID v4** (`examination_context.dart:381`) |
| 15 | `Evidence` | `id` | FK `analysisId → AiAnalyses.id` *(violated by mixed exams — see Section 8)* | `id`, `analysisId`, `sourceType`, `sourceId` *(polymorphic: doc/condition/med/test/exam ID)*, `sourceDate?`, `content` (JSON `text`), `relevance?` | **UUID v4** |
| 16 | `DoctorReviews` | `id` | FK `examinationId → Examinations.id` | `id`, `examinationId`, `reviewStatus`, `reviewedAt` (`datetime`), `finalizedAnalysis` (JSON `text`) | **UUID v4** (`multi_model_examination_service.dart:1083`) |
| 17 | `FinalReports` | `id` | FK `examinationId → Examinations.id` | `id`, `examinationId`, `generatedAt` (`datetime`), `filePath`, `finalizedAnalysis` | *No writer in `lib/` (read-only in `examination_archive_repository.dart:89`)* |
| 18 | `SyncItems` | `id` | — *(unused scaffold)* | `id`, `entityId`, `entityType`, `localVersion` (`int`), `cloudVersion?` (`int`), `syncStatus`, `updatedAt` (`datetime`) | *Completely unused in `lib/` (declared only in `tables.dart` & `database.dart`)* |

### [Verified] Non-Drift Local File Storage (under `getApplicationSupportDirectory()`)

| Data Type | Storage Path Pattern | Source File | Notes / Risks |
|---|---|---|---|
| Doctor credentials PDF | `<AppSupport>/Wisteria/doctor/documents/<originalFileName>` | `lib/core/storage/doctor_document_storage.dart:10-20` | Uses raw original filename — **no UUID, overwrites on collision** |
| Examination images | `<AppSupport>/Wisteria/patients/<patientId>/examinations/<examinationId>/images/<uuid>.<ext>` | `lib/core/storage/medical_image_storage.dart:25-41` | `patientId` is **not** URL-encoded |
| Patient medical documents | `<AppSupport>/Wisteria/patients/<encodedPatientId>/documents/<docId>/original.<format>` | `lib/core/database/repositories/medical_document_repository.dart:38-49` | `remove()` strictly compares `doc.filePath == _path(id, doc.format)` |
| Doctor signature | Inline text in `doctor_profiles.signature` | `lib/features/doctor/doctor_profile_page.dart:956` | Plain text string, not an image file |
| Final reports | Path column `final_reports.file_path` | `lib/core/database/repositories/examination_archive_repository.dart:175` | No PDF writer/generator exists yet |
| Theme preference | `<AppSupport>/theme_mode.txt` | `lib/core/theme/wisteria_theme.dart:277-306` | Plain text (`light`, `dark`, `system`) |
| WisChat persistence | `wischat_memories.json`, `wischat_conversations.json`, `wischat_active_conv_id.txt`, `wischat_history.json` (legacy), `wischat_draft.txt`, `wischat_sidebar_state.txt` | `lib/features/offline_model/wischat_storage.dart:85-96` | Completely outside Drift; local JSON/text files |
| ONNX models | Bundled assets under `assets/models/*.onnx` | `lib/core/models/system_model_catalog.dart` | Loaded via `rootBundle`; MURA also verifies file size & SHA-256 |

### [Verified] Existing Dependencies (`pubspec.yaml`)

- **Relevant & already installed:**
  - `drift: ^2.35.0`, `drift_flutter: ^0.3.1` (`drift_dev: ^2.35.0`, `build_runner: ^2.15.1`)
  - `uuid: ^4.6.0`
  - `crypto: ^3.0.7`
  - `path_provider: ^2.1.6`, `path: ^1.9.1`
  - `file_picker: ^13.1.0`
  - `pdfrx: ^2.4.8`
  - `image: ^4.10.1`
  - `flutter_onnxruntime: ^1.8.5`
  - `pp_ocr: ^0.5.5`
  - `flutter_markdown: ^0.7.7+1`, `flutter_svg: ^2.3.0`
- **Not yet installed (needed for target architecture):**
  - `supabase_flutter` (Supabase auth, PostgREST, Storage)
  - `flutter_secure_storage` (or Windows Credential Manager / DPAPI integration)
  - A password/PIN KDF library (e.g. `cryptography` for Argon2id/PBKDF2)
  - Optional: `connectivity_plus` (manual sync can also rely directly on socket/HTTP error handling)

---

## 3. Existing Application Startup, Onboarding, Auth & Sync Flow

### [Verified] Startup Sequence & Navigation Architecture

1. **`main()`** (`lib/main.dart:8-15`):
   - `WidgetsFlutterBinding.ensureInitialized()`
   - `await WisteriaThemeController.init()` (reads `theme_mode.txt`)
   - `final database = WisteriaDatabase()` (single global `'wisteria_v2'`)
   - `await ModelRegistryService(database).synchronizeCatalog()` (idempotently upserts 5 bundled ONNX models & versions)
   - `runApp(WisteriaApp(database: database))`
2. **`WisteriaApp`** → **`WisteriaAppShell`** (`lib/app_shell.dart:5-14`) → **`WorkspaceShell`** (`lib/features/workspace/workspace_shell.dart:15-135`).
3. **`WorkspaceShell`** renders a **3-panel horizontal `PageView`**:
   - **Panel 0 — `MainWorkspacePanel`** (`lib/features/workspace/main_workspace_panel.dart`): Greeting (`"Welcome back, Dr <firstName>"` via `watchProfile()`, fallback `"Welcome back, Doctor"`) and two hero cards (**New Patient**, **Registered Patients**).
   - **Panel 1 — `SystemWorkspacePanel`** (`lib/features/workspace/system_workspace_panel.dart`): 2×2 grid — **Doctor Profile**, **Settings**, **Models**, **Sync**.
   - **Panel 2 — `WisChatPage`** (`lib/features/offline_model/offline_model_page.dart`): Local Ollama chat (`http://localhost:11434`, default `gemma3:4b`).
4. **Onboarding / Doctor profile creation:** No welcome screen or forced onboarding exists. Users can register patients immediately without creating a doctor profile. Editing happens optionally in `DoctorProfilePage` (saves with hardcoded `id: 'local-doctor'`).
5. **Authentication, PIN & security:** **None exists.** No login screen, no session management, no PIN lock, no local database encryption.
6. **Synchronization UI & services:** Only the unused `SyncItems` table schema and the **Sync** card in `SystemWorkspacePanel`, which navigates to `PlaceholderPage(title: 'Data Synchronization', subtitle: 'Synchronize clinical data across your workstations.')`.
7. **Local AI independence:** `OllamaService.structured()` (`lib/core/services/ollama_service.dart:153-166`) enforces local-only hosts (`localhost`, `127.0.0.1`, `::1`), sets `client.findProxy = (_) => 'DIRECT'`, disables redirects, and rejects model tags containing `'cloud'`. ONNX inference and `pp_ocr` execute purely locally.

---

## 4. Reusable Services & Components

| Component | Path | Reuse Value |
|---|---|---|
| `WisteriaDatabase` + Repositories | `lib/core/database/database.dart`, `lib/core/database/repositories/*` | Clean boundary for centralizing sync-queue writes, version bumps, soft-delete filtering, and immutability guards. |
| `ModelRegistryService` & `SystemModelCatalog` | `lib/core/services/model_registry_service.dart`, `lib/core/models/system_model_catalog.dart` | Authoritative local catalog with SHA-256 verification pattern; keeps local model availability decoupled from cloud sync. |
| `MedicalDocumentRepository` | `lib/core/database/repositories/medical_document_repository.dart` | Already computes SHA-256 checksums in an isolate, records `byteCount`, deduplicates per `(patientId, checksum)`, checks citation references before deletion, and uses atomic rename-before-delete. |
| `ExaminationRepository.isFinalizedStatus()` | `lib/core/database/repositories/examination_repository.dart:10-15` | Existing immutability guard (`status == 'COMPLETED'`), reused by `MedicalImageRepository`, `ModelRunRepository`, and `MultiModelExaminationService`. |
| `MedicalImageStorage` & `DoctorDocumentStorage` | `lib/core/storage/medical_image_storage.dart`, `lib/core/storage/doctor_document_storage.dart` | Clean seams for introducing relative paths, UUID filenames, checksums, and device-independent resolution. |
| `WisteriaThemeController`, `WisteriaColors`, `WisteriaPageRoute`, `WisteriaBackButton` | `lib/core/theme/wisteria_theme.dart`, `lib/features/shared/*` | Ready for building Welcome, Auth, PIN, Workspace Linking, Restore Progress, and Sync Center UI consistently (0px corners, light/dark themes). |
| `uuid`, `crypto`, `path`, `path_provider` | `pubspec.yaml` | Directly reusable for UUID v4 IDs, SHA-256 checks, path normalization, and local storage access. |
| `OllamaService` (strict local mode) | `lib/core/services/ollama_service.dart` | Already guarantees zero cloud dependency for AI inference. |

---

## 5. Required Local Database Changes (Drift v5 → v6+)

### [Recommendation] Schema Additions & Structural Fixes

1. **Common sync metadata columns** on every synced entity table (`doctor_profiles`, `patients`, `previous_medical_informations`, `previous_medications`, `previous_test_results`, `medical_documents`, `examinations`, `medical_images`, `model_runs`, `model_run_results`, `model_findings`, `ai_analyses`, `evidence`, `doctor_reviews`, `final_reports`):
   - `workspace_id` (`TEXT NULL` during unlinked legacy migration, or populated with a local workspace UUID created on first launch and rebound on linking)
   - `sync_version` (`INTEGER NOT NULL DEFAULT 1`) — optimistic concurrency counter mirrored with cloud `version`
   - `created_at` (`DATETIME NOT NULL`) — UTC timestamp
   - `updated_at` (`DATETIME NOT NULL`) — UTC timestamp
   - `deleted_at` (`DATETIME NULL`) — soft-delete tombstone
   - `sync_status` (`TEXT NOT NULL DEFAULT 'PENDING'`) — `'SYNCED' | 'PENDING' | 'CONFLICT' | 'FAILED'`
   - `server_sync_seq` (`INTEGER NULL`) — last confirmed server cursor value
   - `last_synced_at` (`DATETIME NULL`)

2. **UUID normalization & legacy ID migration:**
   - Add a `local_id_migrations` mapping table for rewriting legacy `'local-doctor'` and `'patient-<microseconds>'` records to UUID v4 cleanly (preserving all child FK references and renaming patient folders on disk).
   - Update `NewPatientRegistrationPage` to generate `Uuid().v4()`.
   - Update `DoctorProfilePage` to use a persisted UUID instead of hardcoded `'local-doctor'`.

3. **File & media portability columns:**
   - `doctor_profiles`: add `document_relative_path?`, `document_storage_path?`, `document_checksum?`, `document_byte_count?`, `document_sync_status?`.
   - `medical_images`: add `relative_path?`, `storage_object_path?`, `checksum?`, `byte_count?`, `mime_type?`, `file_sync_status?` (`'LOCAL_ONLY' | 'UPLOAD_PENDING' | 'SYNCED' | 'DOWNLOAD_PENDING' | 'MISSING'`).
   - `medical_documents`: add `relative_path?`, `storage_object_path?`, `file_sync_status?` (`checksum` and `byte_count` already exist).
   - `final_reports`: add `relative_path?`, `storage_object_path?`, `checksum?`, `byte_count?`, `file_sync_status?`.

4. **Fix `evidence` relationship for mixed examinations:**
   - Currently `MultiModelExaminationService._persistSupportingEvidence()` (`lib/core/services/multi_model_examination_service.dart:833-880`) inserts `analysis_id = examinationId` with **no** matching row in `ai_analyses`.
   - **Recommended fix:** Add nullable `examination_id` FK (`→ examinations.id`), make `analysis_id` nullable (`→ ai_analyses.id`), enforce `CHECK (analysis_id IS NOT NULL OR examination_id IS NOT NULL)`, and backfill existing mixed-exam evidence rows. *(Alternative: a dedicated `examination_supporting_evidence` table.)*

5. **Persistent sync outbox & local state tables (upgrade/replace `SyncItems`):**
   - `sync_queue`: `id` (UUID), `workspace_id`, `entity_type`, `entity_id`, `operation` (`'UPSERT' | 'DELETE' | 'UPLOAD_FILE'`), `base_version` (`int?`), `payload_version` (`int`), `status` (`'PENDING' | 'IN_FLIGHT' | 'DONE' | 'FAILED' | 'CONFLICT'`), `retry_count` (`int`), `last_error` (`text?`), `created_at`, `updated_at`, `next_attempt_at?`.
   - `sync_conflicts`: `id`, `entity_type`, `entity_id`, `local_version`, `cloud_version`, `local_snapshot_json`, `cloud_snapshot_json`, `detected_at`, `resolved_at?`, `resolution?`.
   - `sync_state`: `workspace_id`, `table_name`, `last_pulled_seq` (`int`), `last_pulled_at`, `last_sync_at`, `last_sync_status`, `last_sync_error?`.
   - `app_workspaces`: `workspace_id` (UUID), `mode` (`'OFFLINE' | 'CLOUD'`), `cloud_user_id?`, `email?`, `db_name`, `is_active`, `onboarding_completed`, `linked_at?`, `last_restored_at?`, `created_at`.

6. **Database integrity & repository bug fixes:**
   - Enable `PRAGMA foreign_keys = ON` in `beforeOpen` **after** repairing `evidence` and replacing hard deletes with soft deletes / explicit cleanup.
   - Fix `DoctorRepository.saveProfile()` (`lib/core/database/repositories/doctor_repository.dart:48`) — currently updates all rows with no `WHERE` clause.
   - Guard `ExaminationContext.generate()` (`lib/core/services/examination_context.dart:397-401`) so it cannot mutate `examinations.previous_data_range` when `isFinalized(examId)` is true.
   - Replace `MedicalDocuments` table-level unique constraint `(patient_id, checksum)` with a **partial unique index** `WHERE deleted_at IS NULL` so soft-deleted documents can be re-imported.

---

## 6. Proposed Drift ↔ Supabase Mapping

### [Recommendation] Cloud Tenancy & Sync Support Tables

- **`public.workspaces`**
  - `id uuid PRIMARY KEY`
  - `owner_user_id uuid NOT NULL REFERENCES auth.users(id)`
  - `name text`
  - `created_at timestamptz NOT NULL DEFAULT now()`
  - `updated_at timestamptz NOT NULL DEFAULT now()`
  - `archived_at timestamptz NULL`
- **`public.workspace_members`** *(supports single-owner MVP now and multi-clinician clinics later)*
  - `workspace_id uuid NOT NULL REFERENCES public.workspaces(id)`
  - `user_id uuid NOT NULL REFERENCES auth.users(id)`
  - `role text NOT NULL CHECK (role IN ('owner', 'clinician', 'viewer'))`
  - `created_at timestamptz NOT NULL DEFAULT now()`
  - `PRIMARY KEY (workspace_id, user_id)`
- **`public.workspace_devices`** *(optional device tracking & diagnostics)*
  - `id uuid PRIMARY KEY`
  - `workspace_id uuid NOT NULL REFERENCES public.workspaces(id)`
  - `user_id uuid NOT NULL REFERENCES auth.users(id)`
  - `device_name text`, `platform text`
  - `last_sync_at timestamptz NULL`, `created_at timestamptz NOT NULL DEFAULT now()`
- **Global sequence for incremental pulls:**
  - `CREATE SEQUENCE public.global_sync_seq;`
  - Every synced table includes `sync_seq bigint NOT NULL DEFAULT nextval('public.global_sync_seq')`, refreshed by a `BEFORE INSERT OR UPDATE` trigger so cursor pulls are gap-safe and immune to client clock skew.

### [Recommendation] Clinical Entity Table Mapping Matrix

Common columns added to every synced clinical table in Postgres:
`id uuid PRIMARY KEY`, `workspace_id uuid NOT NULL REFERENCES public.workspaces(id)`, `version integer NOT NULL DEFAULT 1`, `sync_seq bigint NOT NULL`, `created_at timestamptz NOT NULL`, `updated_at timestamptz NOT NULL`, `deleted_at timestamptz NULL`, `updated_by_user_id uuid NULL`, `updated_by_device_id uuid NULL`.

| Drift Table | Supabase Table | Key Type Mapping & Notes |
|---|---|---|
| `DoctorProfiles` | `public.doctor_profiles` | `id` → `uuid` (migrated from `'local-doctor'`); `document_storage_path text?`, `document_file_name text?`, `document_checksum text?`, `document_byte_count bigint?`. **Omit** local `document_path`. |
| `Patients` | `public.patients` | `id` → `uuid` (migrated from `'patient-<μs>'`); `date_of_birth date/timestamptz?`; `age integer?`. |
| `PreviousMedicalInformations` | `public.previous_medical_informations` | `patient_id uuid FK → patients(id)`; `date_or_period timestamptz?`. |
| `PreviousMedications` | `public.previous_medications` | `patient_id uuid FK → patients(id)`; `date_or_period timestamptz?`. |
| `PreviousTestResults` | `public.previous_test_results` | `patient_id uuid FK → patients(id)`; `date_taken timestamptz?`. |
| `MedicalDocuments` | `public.medical_documents` | `patient_id uuid FK`; `byte_count bigint`; `checksum text`; `imported_at/clinical_date/verified_at timestamptz`; `extraction_json/reviewed_json jsonb?` *(see Section 7 for `pages_json`)*; `storage_object_path text?`. Partial unique index `(workspace_id, patient_id, checksum) WHERE deleted_at IS NULL`. **Omit** local `file_path`. |
| `Examinations` | `public.examinations` | `patient_id uuid FK`; `examination_date timestamptz`; `status text`; `completed_at timestamptz?`; `finalized_by_user_id uuid?`. Postgres trigger blocks mutation/delete once `status = 'COMPLETED'`. |
| `MedicalImages` | `public.medical_images` | `examination_id uuid FK`; `clinical_date timestamptz`; `storage_object_path text?`; `checksum text?`; `byte_count bigint?`; `mime_type text?`. **Omit** local `file_path`. |
| `MedicalModels` | `public.medical_models` | Read-only global reference catalog (`id text PK`, slug IDs preserved). Not user-writable. |
| `ModelVersions` | `public.model_versions` | Read-only global reference catalog (`id text PK`, `model_id text FK`, `version`, `checksum`, `compatibility`). **Omit** local `file_path` and `installation_status`. |
| `ModelRuns` | `public.model_runs` | `examination_id uuid FK`; `model_id text FK`; `model_version_id text FK`; `input_image_id uuid FK → medical_images(id)` (`ON DELETE RESTRICT` + soft-delete images). |
| `ModelRunResults` | `public.model_run_results` | `model_run_id uuid FK`; `confidence double precision?` or `text?`; `raw_model_output jsonb?`. |
| `ModelFindings` | `public.model_findings` | `model_run_result_id uuid FK`; `confidence double precision?` or `text?`. |
| `AiAnalyses` | `public.ai_analyses` | `examination_id uuid FK`; `generated_at timestamptz`; `ollama_model text`; `context_window text`. |
| `Evidence` | `public.evidence` | `analysis_id uuid? FK → ai_analyses(id)`; `examination_id uuid? FK → examinations(id)` (`CHECK` at least one non-null); `source_type text`; `source_id uuid` (polymorphic); `content jsonb`. |
| `DoctorReviews` | `public.doctor_reviews` | `examination_id uuid FK`; `reviewed_at timestamptz`; `finalized_analysis jsonb` (or `text`). Append-only once parent exam is `COMPLETED`. |
| `FinalReports` | `public.final_reports` | `examination_id uuid FK`; `generated_at timestamptz`; `storage_object_path text?`; `checksum text?`; `byte_count bigint?`; `finalized_analysis text`. **Omit** local `file_path`. |
| `SyncItems` | **None (local-only)** | Local sync outbox/queue only. |

### [Recommendation] Supabase Storage Buckets (All Private)

| Bucket ID | Object Key Layout | Allowed MIME Types |
|---|---|---|
| `wisteria-medical-media` | `<workspace_id>/patients/<patient_id>/examinations/<exam_id>/images/<image_id>.<ext>` | `image/jpeg`, `image/png`, `image/webp`, `image/bmp` |
| `wisteria-medical-docs` | `<workspace_id>/patients/<patient_id>/documents/<document_id>/original.<ext>` | `application/pdf`, `image/jpeg`, `image/png` |
| `wisteria-reports` | `<workspace_id>/patients/<patient_id>/examinations/<exam_id>/reports/<report_id>.pdf` | `application/pdf` |
| `wisteria-doctor-assets` | `<workspace_id>/doctor/<doctor_profile_id>/documents/<uuid>.pdf` | `application/pdf` |

*(Alternatively, a single private bucket `wisteria-files` with those top-level prefixes simplifies bucket policy management while retaining strict prefix-based RLS.)*

---

## 7. Tables & Fields That Should Remain Local-Only

| Item | Reason |
|---|---|
| `sync_queue` (replacing `SyncItems`), `sync_state`, `sync_conflicts`, `app_workspaces`, `local_id_migrations` | Device-local synchronization bookkeeping and cursor state. |
| Local PIN hash, salt, KDF parameters, lockout counter, auto-lock timeout | Requirement: **device-specific local PIN protection**; never transmit or store PIN material in Supabase. |
| `theme_mode.txt` | Device UI preference. |
| `wischat_*` files (`wischat_memories.json`, `wischat_conversations.json`, `wischat_active_conv_id.txt`, `wischat_history.json`, `wischat_draft.txt`, `wischat_sidebar_state.txt`) | Local Ollama chat history/drafts outside clinical record scope *(confirm in Section 12)*. |
| Absolute local paths (`doctor_profiles.document_path`, `medical_documents.file_path`, `medical_images.file_path`, `final_reports.file_path`, `model_versions.file_path`) | Machine-specific Windows paths are invalid across devices. Sync `storage_object_path` / relative paths instead. |
| `model_versions.installation_status` | Reflects whether the ONNX asset is installed & checksum-verified on **this** machine. |
| `medical_documents.failure` / `file_sync_status` | Transient local processing and transfer states. |
| Ollama endpoint URL, local model tags, ONNX runtime configuration | Local AI inference must stay completely independent of cloud state. |
| **Decision item:** `medical_documents.pages_json` | Raw OCR transcripts and bounding boxes can be very large. Either keep local-only (re-extractable from synced source file) or store compressed in Storage rather than Postgres rows. |

---

## 8. Migration Risks Affecting Existing Installations

| Severity | Verified Finding | Impact on Cloud Sync / Multi-Device | Mitigation |
|---|---|---|---|
| **High** | `PRAGMA foreign_keys = ON` is absent (`lib/core/database/database.dart:62-81`) | Existing DBs may already contain orphaned rows (deleted images referenced by `model_runs`, deleted patients leaving orphan exams/images, etc.). Postgres FK checks will reject invalid uploads. | Run a pre-sync / v6 integrity audit & repair pass before enabling FKs or syncing. |
| **High** | `evidence.analysis_id = examinationId` (`lib/core/services/multi_model_examination_service.dart:833-870`) | Directly violates `evidence.analysis_id → ai_analyses.id` FK in Postgres. | Make `analysis_id` nullable, add `examination_id` FK, add `CHECK` constraint, backfill existing rows. |
| **High** | Non-UUID PKs: `'local-doctor'` and `'patient-<microseconds>'` | Cannot cast to Postgres `uuid`; collision risk when linking offline workspaces or merging across devices. | One-time transactional migration rewriting IDs to UUID v4 across all child tables + renaming on-disk patient folders. |
| **High** | Absolute Windows paths in DB + strict path equality check (`lib/core/database/repositories/medical_document_repository.dart:310-316`) | Files synced to another Windows user/machine fail `doc.filePath == _path(id, doc.format)` and break verification/deletion/viewing. | Store relative paths under `<AppSupport>/Wisteria/` and resolve against the current device's root at runtime (with fallback for legacy absolute paths). |
| **Medium** | `DoctorDocumentStorage` saves by raw original filename | Replacing or uploading a PDF with the same filename silently overwrites the previous file on disk. | Switch to UUID filenames + SHA-256 checksums. |
| **Medium** | `MedicalImageStorage` does not URL-encode `patientId` (unlike `MedicalDocumentRepository`) | Inconsistent path conventions across repositories. | Unified once `patientId` uses UUID v4. |
| **Medium** | `DoctorRepository.saveProfile()` updates without a `WHERE` clause (`lib/core/database/repositories/doctor_repository.dart:48`) | Would overwrite all rows if multiple profiles ever existed. | Always scope `UPDATE` with `.where((t) => t.id.equals(id))`. |
| **Medium** | Single hardcoded DB name `'wisteria_v2'` | Signing into Account B on a machine previously used by Account A risks mixing or exposing clinical records. | Isolate each workspace in its own SQLite DB (`wisteria_<workspace_id>.sqlite`) + folder (`Wisteria/workspaces/<workspace_id>/...`), preserving `wisteria_v2` as legacy offline workspace. |
| **Medium** | `MedicalDocuments` unique constraint `(patient_id, checksum)` lacks soft-delete filter | Soft-deleting a document prevents re-importing the same file later. | Replace with partial unique index `WHERE deleted_at IS NULL` in both SQLite and Postgres. |
| **Medium** | `ExaminationContext.generate()` updates `previous_data_range` without checking `isFinalized()` | Could mutate a `COMPLETED` examination and fail server immutability checks. | Guard update with `isFinalized(examId)` and disable regenerate controls on finalized exams. |
| **Low** | `patient_information_page.dart` warning says deleting a patient removes all child records, while `PatientRepository.deletePatient()` only checks `medical_documents` and deletes the `patients` row | Leaves orphaned exams/images/runs when FKs are disabled. | Implement cascading soft-delete inside a transaction (or block deletion when `COMPLETED` exams exist — see Section 12). |
| **Low** | `ModelRunResults.confidence` & `ModelFindings.confidence` are stored as `TEXT` | Minor friction with numeric analytics in Postgres. | Keep `text` or safely parse/cast to `double precision` during sync mapping. |

---

## 9. Proposed Synchronization Strategy

### [Recommendation] Core Principles

- **Manual-only execution:** Sync runs **only** when triggered by the user (**Sync Now**, **Restore Workspace**, or **Link Offline Workspace**). No background timers, no Realtime subscriptions, and zero impact on offline AI inference.
- **Dependency-ordered FK DAG:** Process entities in strict topological order:
  1. `doctor_profiles`
  2. `patients`
  3. `previous_medical_informations`, `previous_medications`, `previous_test_results`
  4. `medical_documents` *(metadata)*
  5. `examinations`
  6. `medical_images` *(metadata)*
  7. `model_runs` → `model_run_results` → `model_findings`
  8. `ai_analyses` → `evidence`
  9. `doctor_reviews` → `final_reports`
  *(Deletions propagate as soft-delete tombstones via `deleted_at`.)*

### [Recommendation] Two-Phase Pipeline (Push → Pull → Media)

1. **Pre-flight:** Validate active Supabase session (refresh JWT if needed), confirm `workspace_id` matches the authenticated account, acquire an in-process sync lock.
2. **Push (Optimistic Concurrency / CAS):**
   - For each item in `sync_queue` (in DAG order):
     - Call a Postgres RPC (or conditional `UPDATE ... WHERE id = $1 AND workspace_id = $2 AND version = $3`) supplying `expected_version` (`base_version`).
     - If row does not exist on server → insert with `version = 1`, assign server `sync_seq`.
     - If `server.version == expected_version` → update, increment `version = version + 1`, assign new `sync_seq`.
     - If `server.version != expected_version` → return **conflict** with server row; save into local `sync_conflicts`, set `sync_status = 'CONFLICT'`, do **not** overwrite silently.
     - If target examination is `COMPLETED` on server → reject mutation and record immutable-record rejection.
3. **Pull (Cursor-Based Incremental):**
   - For each table (in DAG order), query:
     `WHERE workspace_id = :ws AND sync_seq > :last_pulled_seq ORDER BY sync_seq ASC LIMIT :pageSize`
   - Apply inside a local Drift transaction.
   - If a pulled row matches a local row with `sync_status == 'PENDING'`, record a conflict in `sync_conflicts` rather than silently overwriting local edits.
   - Advance `sync_state.last_pulled_seq` **only after** the transaction commits.
4. **Media Sync (Decoupled, Checksum-Verified, Retryable):**
   - **Uploads:** After metadata row succeeds, upload bytes to private Supabase Storage at `storage_object_path`. Verify SHA-256 checksum matches DB `checksum` before uploading. Keep metadata intact if upload fails so the user can retry on next manual sync.
   - **Downloads:**
     - Full restore mode downloads files with staged progress (table count, row count, file/byte progress, cancel & resume support).
     - Lazy/on-demand download fetches and SHA-256 verifies a file when the user opens a record marked `MISSING` locally.

### [Recommendation] Key Lifecycle Flows

- **First-launch Welcome page:**
  - *Start Offline* → creates local offline workspace (`mode = 'OFFLINE'`, local UUID `workspace_id`), optional doctor profile creation, optional device PIN setup.
  - *Cloud Login / Sign Up* → Supabase email/password auth → if an existing cloud workspace is found, launch **Restore Workspace** with progress tracking; otherwise create a new cloud workspace + doctor profile onboarding. Optional device PIN setup.
- **Linking an existing offline workspace to a cloud account:**
  1. Sign in / sign up via Supabase email/password.
  2. Run local integrity check & legacy UUID migration (`'local-doctor'`, `'patient-<μs>'`, `evidence`, relative paths).
  3. Create or select target cloud workspace. If cloud workspace already contains data, warn explicitly and run conflict detection (never silently overwrite).
  4. Stamp `workspace_id` onto local rows, enqueue all active rows and media into `sync_queue`, execute Push + Media Upload with progress tracking.
- **Conflict resolution rules:**
  - Mutable entities (`doctor_profiles`, `patients`, `previous_*`, draft `examinations`, draft `medical_documents`): explicit user choice (**Keep Local** re-queues with server `version` as `base_version`; **Use Cloud** applies server snapshot and clears conflict).
  - Immutable / append-only records (`COMPLETED` examinations, `model_runs`, `model_run_results`, `model_findings`, `doctor_reviews`, `final_reports`): server rejects edits; if two devices finalized the same draft offline, preserve both audit artifacts or escalate for manual clinical review.

---

## 10. Security Concerns & Checklist

### [Verified] Current Security Gaps

- **No authentication or local screen lock:** Anyone accessing the Windows user profile can launch Wisteria and read all patient data.
- **Unencrypted local storage:** `wisteria_v2` SQLite database and all medical images/PDFs under `%APPDATA%` are plaintext on disk.
- **Existing Supabase advisor warnings:** `public.rls_auto_enable()` is `SECURITY DEFINER` and currently reports `EXECUTE` accessible to `anon` and `authenticated` (`0028`, `0029`). Revoking `EXECUTE` from `PUBLIC`, `anon`, and `authenticated` is recommended hardening.

### [Recommendation] Target Security Controls

1. **RLS & Workspace Isolation (Supabase Security Checklist):**
   - Enable RLS on every table in `public`.
   - Use `TO authenticated` on every policy (never deprecated `auth.role()`).
   - Never authorize using `user_metadata` / `raw_user_meta_data` (user-editable). Derive authorization strictly from `workspace_members` keyed by `(select auth.uid())`.
   - Include both `USING` and `WITH CHECK` clauses on all `UPDATE` policies so rows cannot be reassigned to another `workspace_id`.
   - Ensure every table with `UPDATE` also has a matching `SELECT` policy.
   - Index `workspace_id` and `(workspace_id, user_id)` on `workspace_members` and all child tables for RLS performance.
   - Default functions to `SECURITY INVOKER`. Any required `SECURITY DEFINER` RPC must validate `auth.uid()` and workspace membership explicitly, keep a pinned `search_path`, and restrict `EXECUTE` to `authenticated`.
   - Any views must use `WITH (security_invoker = true)`.
2. **Storage Security:**
   - All buckets **private** (`public = false`) with `allowed_mime_types` and `file_size_limit`.
   - Path-prefix RLS ensuring `(storage.foldername(name))[1]` matches a `workspace_id` where `(select auth.uid())` is a member.
   - Upsert operations require `INSERT` + `SELECT` + `UPDATE` policies.
   - Use authenticated downloads or short-lived signed URLs; never persist signed URLs in database columns.
3. **Client Keys & Session Storage:**
   - Embed only the Supabase **publishable / anon key** (never `service_role` or secret keys), supplied via `--dart-define` / build config.
   - Persist Supabase tokens in Windows secure storage (`flutter_secure_storage` / Credential Manager / DPAPI), not plaintext files.
   - On sign-out, revoke the Supabase session before deleting local tokens. Warn the user clearly about whether cached local data stays on the device (and lock or offer "Sign out & remove local copy").
4. **Device-Specific Local PIN Protection:**
   - Hash PIN with Argon2id (preferred) or PBKDF2-HMAC-SHA256 (≥ 100k iterations) + unique random salt. Never store plaintext or unsalted SHA-256.
   - Store verifier & lockout metadata in secure local storage; never sync to Supabase.
   - Implement exponential backoff / attempt limit lockout after repeated failures.
   - Recovery: cloud accounts can reset local PIN after re-authenticating via Supabase email/password; offline-only accounts must be warned during setup that forgotten PINs cannot be recovered remotely.
5. **PHI & Compliance Hygiene:**
   - Never log PHI (patient names, notes, OCR text, tokens, signed URLs) to stdout or crash logs.
   - Verify data residency & compliance before uploading real patient PHI: this dev project is in **`ap-northeast-2` (Seoul)**.
   - Treat doctor credential PDFs (`doctor_profiles.document_path`) as sensitive PII inside private storage.
   - Keep `OllamaService` strictly local-only; never transmit prompts or medical images to cloud LLMs.
6. **Immutability Enforcement:**
   - Enforce `COMPLETED` examination immutability in **both** Drift repositories and Postgres `BEFORE UPDATE OR DELETE` triggers.
   - Pin all newly added package versions and commit `pubspec.lock`.

---

## 11. Recommended Phased Implementation Plan

| Phase | Scope | Exit Criteria / Verification |
|---|---|---|
| **Phase 2: Supabase Foundation** | Confirm project `xcyezpnlnrixqtqjqfvb`; create versioned migrations for `workspaces`, `workspace_members`, `workspace_devices`, mirrored clinical tables with `sync_seq` + `version` + `deleted_at`, partial unique index on `medical_documents`, immutability triggers, private storage buckets, and RLS policies. Remediate `rls_auto_enable()` linter warnings. | `get_advisors` security & performance clean; two-account RLS isolation tests pass; storage prefix isolation verified. |
| **Phase 3: Drift Schema v6 & Integrity Hardening** | Add sync metadata columns, relative/storage path columns, `sync_queue`, `sync_conflicts`, `sync_state`, `app_workspaces`, `local_id_migrations`. Fix `evidence.analysis_id` nullable + `examination_id` FK. Fix `DoctorRepository.saveProfile()` `WHERE` clause, `DoctorDocumentStorage` UUID filenames, `ExaminationContext.generate()` finalized guard, and `PatientRepository` soft-delete. Enable `PRAGMA foreign_keys = ON` after migration repair. | Migration unit tests (v1/v5 fixtures → v6) pass; existing `test/` suite green; zero FK orphans on upgraded sample DB. |
| **Phase 4: Auth, Welcome, Multi-Workspace & Device PIN** | Add `supabase_flutter`, `flutter_secure_storage`, KDF package. Build Welcome page (**Cloud Login** / **Start Offline**), email/password auth, workspace-scoped DB isolation (`wisteria_<workspace_id>.sqlite` while keeping legacy `wisteria_v2`), optional offline doctor onboarding, and device-specific PIN lock/unlock/reset. | Full offline launch works without network; sign up/in/out work cleanly; Account B cannot access Account A's local DB; PIN blocks unauthorized access with lockout; Ollama/ONNX unaffected. |
| **Phase 5: Local Sync Queue & Manual Two-Way Engine** | Wire repository writes to enqueue `sync_queue` entries and increment `sync_version`. Implement manual **Push (CAS) → Pull (`sync_seq`)** engine, conflict capture (`sync_conflicts`), immutability handling, and **Link Offline Workspace** flow (including UUID migration of `'local-doctor'` and `'patient-<μs>'`). | Two-device sync test passes; concurrent edits raise explicit conflicts without data loss; tombstones propagate; server rejects edits to `COMPLETED` exams. |
| **Phase 6: Media Sync & Cloud Workspace Restore** | Implement checksum-verified private Storage upload/download with retry/resume, lazy download for missing local files, and full **Restore Workspace** flow with staged progress UI (tables → rows → files). | Fresh-install restore reproduces all records and SHA-256 verified files; interrupted transfers resume cleanly. |
| **Phase 7: Sync Center UI, Hardening & QA** | Replace `PlaceholderPage` on Panel 1 **Sync** card with Sync Center (status summary, **Sync Now**, pending queue, conflict resolution, failed media retries, devices list, sign-out options). Full regression & security QA. | Zero regressions across ONNX models, OCR, WisChat, and examination finalization tests; security checklist signed off. |

---

## 12. Open Decisions Required Before Phase 2

| # | Decision Topic | Options / Question | Recommended Default |
|---|---|---|---|
| 1 | **Supabase project confirmation** | Is `voidfox08@gmail.com's Project` (`xcyezpnlnrixqtqjqfvb`, `ap-northeast-2`) the intended Wisteria dev project? | Confirm before creating migrations. |
| 2 | **Legacy non-UUID IDs** | Migrate `'local-doctor'` and `'patient-<microseconds>'` in-place to UUID v4 on upgrade, or add an external `cloud_id` column? | Migrate in-place to UUID v4 with `local_id_migrations` audit map. |
| 3 | **`medical_documents.pages_json`** | Sync raw OCR bounding boxes to Postgres, store compressed in Storage, or keep local-only (re-extractable from synced original file)? | Keep local-only initially (or compressed Storage blob in Phase 6). |
| 4 | **Patient deletion policy** | Block deleting a patient who has `COMPLETED` examinations, or allow workspace-level soft-delete/archive? | Block hard delete; allow archive/soft-delete only if regulatory retention allows, preserving `COMPLETED` exam records. |
| 5 | **WisChat scope** | Keep `wischat_*` files strictly local-only and excluded from cloud sync? | Yes — local-only. |
| 6 | **Workspace tenancy model** | Use `workspaces` + `workspace_members` (single owner MVP, clinic-ready later)? | Yes. |
| 7 | **Local encryption at rest** | Include SQLCipher / encrypted media cache now, or defer behind Windows disk encryption (BitLocker) + local PIN? | Defer SQLCipher to a dedicated hardening phase to avoid disrupting Windows native build / existing `drift_flutter` setup in MVP. |
