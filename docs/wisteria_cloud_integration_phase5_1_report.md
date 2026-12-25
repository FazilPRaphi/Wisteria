# Project Wisteria — Phase 5.1 Investigation & Remediation Report

**Scope:** Live manual synchronization failure investigation on legacy workspace `ec43468e-e706-4531-86e0-6948f33b887b`  
**Supabase Dev Project:** `xcyezpnlnrixqtqjqfvb` (read-only inspection only; zero schema or data edits)  
**Local Database:** `wisteria_v2.sqlite` (read-only inspection only; zero clinical data deleted or fabricated)  
**Date:** 2026-12-25  
**Status:** Fixes implemented and verified — stopped before Phase 6

---

## 1. Executive Summary

- **100% of valid clinical records synchronized cleanly to Supabase:** 112 `sync_change_log` entries / 110 `sync_mutations` committed with zero duplicates.
- **All 9 failed outbox operations trace strictly to the deleted legacy patient `patient-1790442133210446`** — 4 `DRAFT` orphaned examinations directly + 5 dependent records belonging to those orphaned examinations (including the 5th `COMPLETED` orphaned examination `6afce3ec-1d4d-4a5a-9665-81b9781c0631`). Zero unrelated failures exist.
- **Four root bugs were discovered and fixed:**
  1. **Plural vs. singular mismatch** between `integrity_issues.entity_type` (`'examinations'`) and `sync_items.entity_type` (`'examination'`) caused `blockedIntegrityCount` to always report `0`.
  2. **Missing transitive descendant blocking** allowed child/grandchild records of orphaned examinations (`medical_image`, `model_run`, `model_run_result`, `model_finding`) to attempt upload and fail with FK errors.
  3. **False `SYNCED` acknowledgement on `NOT_FOUND` in `_finalizeExamBundle()`** caused orphaned `COMPLETED` examination `6afce3ec-1d4d-4a5a-9665-81b9781c0631` to be marked `sync_status = 'SYNCED'` / `last_synced_version = 4` locally despite not existing on Supabase.
  4. **Status conflation & blind retry:** Integrity-blocked records were marked `FAILED` and repeatedly retried by `Retry Failed`.

---

## 2. Diagnosis of All 9 Failed Outbox Operations

Every single item had `operation = 'UPSERT'`, `local_version = 1`, `base_cloud_version = null`, `retry_count = 4`:

| # | Entity Type | Entity ID | Parent / Root Cause | PostgreSQL FK Constraint |
|---|---|---|---|---|
| 1 | `examination` | `d5d8c2f1-7561-4c2c-b8a1-4d6fc93b2c9e` | Direct orphan (`DRAFT`), missing `patient-1790442133210446` | `examinations_workspace_id_patient_id_fkey` |
| 2 | `examination` | `ac08a0bf-91c3-4b4f-9a7c-9c0fe6790a39` | Direct orphan (`DRAFT`), missing `patient-1790442133210446` | `examinations_workspace_id_patient_id_fkey` |
| 3 | `examination` | `f0aa1630-b004-4fb3-8cb2-9c7dd232e460` | Direct orphan (`DRAFT`), missing `patient-1790442133210446` | `examinations_workspace_id_patient_id_fkey` |
| 4 | `examination` | `842bd5eb-b368-4e1b-b649-fb1d82b65ca1` | Direct orphan (`DRAFT`), missing `patient-1790442133210446` | `examinations_workspace_id_patient_id_fkey` |
| 5 | `medical_image` | `c6ee970d-a5cd-4277-a61f-db05759b577b` | Child of orphaned exam `842bd5eb-…` | `medical_images_workspace_id_examination_id_fkey` |
| 6 | `medical_image` | `d93141ab-381c-48c8-b1a4-2c9f59626879` | Child of orphaned exam `6afce3ec-…` | `medical_images_workspace_id_examination_id_fkey` |
| 7 | `model_run` | `47dbfbfb-a3c2-4802-9d42-34de2532b575` | Child of orphaned exam `6afce3ec-…` (and `d93141ab-…`) | `model_runs_workspace_id_examination_id_fkey` |
| 8 | `model_run_result` | `18462c2c-9dd5-452f-b3f7-371a70b93763` | Child of `model_run` `47dbfbfb-…` | `model_run_results_workspace_id_model_run_id_fkey` |
| 9 | `model_finding` | `97d922be-526c-400b-a02b-dcf8cc473757` | Child of `model_run_result` `18462c2c-…` | `model_findings_workspace_id_model_run_result_id_fkey` |

### Note on the 5th Orphaned Examination (`6afce3ec-1d4d-4a5a-9665-81b9781c0631`)
- Present in `integrity_issues` (`FK_VIOLATION`, `entity_type = 'examinations'`, `resolution_status = 'UNRESOLVED'`, missing `patient-1790442133210446`).
- Verified **absent** in Supabase (`SELECT ... FROM public.examinations WHERE id = '6afce3ec-1d4d-4a5a-9665-81b9781c0631'` returned `[]`).
- Marked `sync_status = 'SYNCED'` / `last_synced_version = 4` locally strictly because `_finalizeExamBundle()` did not check `status != 'FINALIZED'` on `NOT_FOUND` after the initial `sync_create_record` failed (explaining why run #1 reported `10` errors and runs #2–#4 reported `9` errors).
- **No live DB edits were performed during diagnosis.** With our fix, `6afce3ec-…` and all its children are transitively blocked from upload. If you want `6afce3ec-…`'s local metadata cleaned up to accurately reflect local-only status (`sync_status = 'BLOCKED'`, `last_synced_version = NULL`), approve that targeted update separately.

---

## 3. Verified Valid Records Uploaded to Supabase

| Table | Local Valid Total | Synced Locally (`last_synced_version IS NOT NULL`) | Live Supabase Count |
|---|---:|---:|---:|
| `doctor_profiles` | 1 | 1 | 1 |
| `patients` | 9 | 9 | 9 |
| `medical_documents` | 1 | 1 | 1 |
| `examinations` | 15 valid (+5 orphan) | 15 valid (+1 stale local flag on `6afce3ec`) | 15 |
| `medical_images` | 15 valid (+2 orphan) | 15 | 15 |
| `model_runs` | 15 valid (+1 orphan) | 15 | 15 |
| `model_run_results` | 15 valid (+1 orphan) | 15 | 15 |
| `model_findings` | 15 valid (+1 orphan) | 15 | 15 |
| `evidence` | 10 | 10 | 10 |
| `doctor_reviews` | 3 | 3 | 3 |
| `sync_change_log` | — | cursor `112.1` | 112 |
| `sync_mutations` | — | — | 110 |

All valid records have `sync_status = 'SYNCED'` and populated `last_synced_version` values, so subsequent manual syncs skip them cleanly with zero duplicates.

---

## 4. Fixes Implemented

1. **Canonical entity-type normalization** ([sync_entity_mapper.dart](file:///d:/Wisteria/wisteria/lib/core/sync/sync_entity_mapper.dart)): `SyncEntityMapper.normalizeEntityType()` maps plural SQLite table names (`examinations`, `patients`, etc.) to canonical singular `SyncEntityType` identifiers.
2. **Transitive BFS blocking** ([sync_engine.dart](file:///d:/Wisteria/wisteria/lib/core/sync/sync_engine.dart)): `loadBlockedEntityReasons()` collects all `UNRESOLVED`/`QUARANTINED` integrity issues plus any local examination missing its parent patient, and traverses the full FK tree (`patient` → `previous_*`, `medical_document`, `examination` → `medical_image`, `model_run`, `model_run_result`, `model_finding`, `ai_analysis`, `evidence`, `doctor_review`, `final_report`, `examination_amendment`).
3. **Dedicated `BLOCKED` outbox status & safe retry filtering** ([sync_outbox_service.dart](file:///d:/Wisteria/wisteria/lib/core/database/sync/sync_outbox_service.dart), [sync_engine.dart](file:///d:/Wisteria/wisteria/lib/core/sync/sync_engine.dart)):
   - Added `SyncState.blocked = 'BLOCKED'`.
   - Added `classifyFailure()`, `isRetryEligible()`, `sanitizeErrorMessage()`, and `reclassifyBlockedOutboxItems()`.
   - `syncNow(includeFailed: true)` retries **transient network failures only** — never `BLOCKED`/quarantined or permanent validation failures.
   - When all eligible records succeed (`failedCount == 0 && conflictCount == 0`), `outcome` is `success` and `last_sync_at` updates while clearly noting excluded quarantined/blocked records.
4. **Bundle finalization safety** ([sync_engine.dart](file:///d:/Wisteria/wisteria/lib/core/sync/sync_engine.dart)): `_finalizeExamBundle()` skips blocked exams and exams whose `sync_create_record` failed in the current run, and rejects any non-`FINALIZED` response (`NOT_FOUND`, etc.) instead of falsely marking `SYNCED`.
5. **Failed & Blocked Operations UI** ([failed_operations_page.dart](file:///d:/Wisteria/wisteria/lib/features/sync/failed_operations_page.dart), [sync_account_page.dart](file:///d:/Wisteria/wisteria/lib/features/sync/sync_account_page.dart), [sync_controller.dart](file:///d:/Wisteria/wisteria/lib/core/sync/sync_controller.dart)):
   - Separates `Failed Ops` vs `Blocked Ops` tiles on **Cloud & Sync**.
   - **Retry Eligible (N)** appears only when transient retryable failures exist.
   - **Review Failed / Blocked (N)** opens `FailedOperationsPage` showing sanitized error reasons, root dependency causes, category badges (`BLOCKED (LOCAL-ONLY)`, `PERMANENT VALIDATION`, `RETRYABLE TRANSIENT`), retry eligibility, and a link to `IntegrityIssuesPage`.

---

## 5. Verification

- **Phase 5.1 regression tests** ([phase5_1_orphan_blocking_test.dart](file:///d:/Wisteria/wisteria/test/phase5_1_orphan_blocking_test.dart)): **3 / 3 passed**, covering:
  - Plural `integrity_issues.entity_type = 'examinations'` transitively blocking the orphan exam and all 4 descendants while valid records sync cleanly (`last_sync_at` populated, zero duplicates on subsequent sync).
  - `NOT_FOUND` from `finalize_examination_bundle` never falsely marking an exam `SYNCED`.
  - `FailedOperationsPage` separating `BLOCKED`, `PERMANENT VALIDATION`, and `RETRYABLE TRANSIENT` with **Retry Eligible Only (1)**.
- **Combined Phase 4 + 5 + 5.1 suite:** **26 / 26 passed** (`TEST_EXIT=0`).
- **`flutter analyze`:** **0 errors, 0 warnings** (1 pre-existing info at `patient_analytics_page.dart:189` after removing brace info in `sync_engine.dart`).
- **Windows debug build:** verified after final cleanup.
