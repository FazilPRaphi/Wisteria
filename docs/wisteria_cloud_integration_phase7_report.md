# Project Wisteria — Phase 7 Report: Security Hardening, Live Integration Verification & Final QA

**Phase:** Security Hardening, Live Integration Verification, and Final QA  
**Supabase Dev Project:** `xcyezpnlnrixqtqjqfvb` (no migrations applied in Phase 7)  
**Local Schema:** Drift v6 (offline-first, foreign keys enforced, immutable finalized examinations)  
**Date:** 2026-12-25  
**Status:** Hardening & QA complete — **NOT yet declared production-ready** (see Sections 3, 4, 9 & 10)

---

## 1. Final Architecture Overview

Wisteria remains a **100% offline-first Flutter Windows clinical AI workstation** with optional, manual-only cloud backup and multi-device access:

- **Local Authority:** Drift v6 / SQLite with `PRAGMA foreign_keys = ON`, persistent `cloud_id_mappings`, durable `sync_items` outbox, `sync_conflicts`, `sync_metadata`, `integrity_issues`, and append-only `examination_amendments`. Local ONNX Runtime, Ollama/WisChat, OCR (`pp_ocr`), and PDF processing have zero cloud dependency.
- **Identity & Isolation:** Isolated per-workspace SQLite database and file storage root managed by `WorkspaceRegistry` + `AppStartupController`, with `WorkspaceScope` hoisted above `MaterialApp` so every pushed route and modal dialog receives live workspace/auth/PIN services.
- **Cloud Backend (`xcyezpnlnrixqtqjqfvb`):** PostgreSQL 17 with RLS enabled on all **24/24** `public` tables, zero direct client writes, 7 typed non-dynamic-SQL RPCs (plus `list_my_workspaces`), 4 strictly private versioned Storage buckets (`wisteria-medical-media`, `wisteria-medical-docs`, `wisteria-reports`, `wisteria-doctor-assets`), and manual-only synchronization.
- **Security Controls Added/Hardened in Phase 7:**
  - Proposed append-only authoritative cloud file manifest (`public.cloud_file_manifest`, Migration `0008`).
  - Proposed server-verified JWT `session_id` device-bound Storage RLS (`public.device_session_bindings`, Migration `0009`).
  - Windows free-disk-space pre-check (`WindowsDiskSpaceChecker`) before binary restorations.
  - Strict restoration completion gating (refuses `needsRestore = false` while any enabled/required file is missing, corrupt, or failed; separates intentionally excluded optional categories).
  - Stage 7 post-reconciliation binary download pass to capture files committed *during* restoration.
  - Global pointer + `HardwareKeyboard` activity tracking across pushed routes/dialogs and immediate focus/route/dialog teardown on lock.

---

## 2. Security Improvements Implemented (Client Code)

### Files Added
- [disk_space_checker.dart](file:///d:/Wisteria/wisteria/lib/core/storage/disk_space_checker.dart) — `DiskSpaceChecker` abstraction + `WindowsDiskSpaceChecker` (strictly validates single ASCII drive letter `^[A-Z]$` before querying `Get-PSDrive`, preventing command injection; 100 MiB default safety buffer; actionable error messages).
- [20261225110001_wisteria_file_manifest_and_versioning.sql](file:///d:/Wisteria/wisteria/supabase/migrations/20261225110001_wisteria_file_manifest_and_versioning.sql) — **PROPOSED (not applied)**.
- [20261225110002_wisteria_device_bound_storage_auth.sql](file:///d:/Wisteria/wisteria/supabase/migrations/20261225110002_wisteria_device_bound_storage_auth.sql) — **PROPOSED (not applied)**.
- [phase7_security_hardening_test.dart](file:///d:/Wisteria/wisteria/test/phase7_security_hardening_test.dart) — 5 focused tests verifying strict restoration failure gating, disk-space abort, Stage 7 concurrent file reconciliation, excluded optional category handling, and immediate auto-lock dialog dismissal.

### Files Modified
- [main.dart](file:///d:/Wisteria/wisteria/lib/main.dart) — moved activity `Listener` into `MaterialApp.builder` (`onPointerDown`, `onPointerMove`, `onPointerHover`, `onPointerSignal`), registered global `HardwareKeyboard.instance` handler so typing in pushed screens/dialogs resets auto-lock timers, and added immediate `_dismissRoutesAndFocus()` (unfocus + `popUntil((route) => route.isFirst)`) when leaving `AppStartupState.ready`.
- [workspace_restoration_engine.dart](file:///d:/Wisteria/wisteria/lib/core/sync/workspace_restoration_engine.dart) — integrated `diskSpaceChecker` before Stage 6, added Stage 7 post-reconcile binary download pass when concurrent records arrive, tracked `excludedFiles` separately from `unavailableFiles`/`failedFiles`, and blocked `needsRestore = false` whenever any enabled/required file remains `FAILED`, `MISSING`, `DOWNLOADING`, or `UPLOADING`.
- [workspace_restore_page.dart](file:///d:/Wisteria/wisteria/lib/features/auth/workspace_restore_page.dart) — displays `Excluded (optional)` separately from `Unavailable` and `Failed` counts.
- [doctor_onboarding_page.dart](file:///d:/Wisteria/wisteria/lib/features/onboarding/doctor_onboarding_page.dart) — fixed unawaited `signOutCloud()` race when navigating back from cloud onboarding.
- [diabetic_retinopathy_model_test.dart](file:///d:/Wisteria/wisteria/test/diabetic_retinopathy_model_test.dart), [skin_lesion_model_test.dart](file:///d:/Wisteria/wisteria/test/skin_lesion_model_test.dart), [mura_model_test.dart](file:///d:/Wisteria/wisteria/test/mura_model_test.dart) — repaired legacy fixtures to insert `DRAFT`, save inference results, and finalize to `COMPLETED` afterwards (preserving completed-examination immutability). Split MURA's widget test to verify both finalized read-only display and draft model-selection controls without deleting a single assertion.
- [privacy_policy_test.dart](file:///d:/Wisteria/wisteria/test/privacy_policy_test.dart) — scoped the `Icons.chevron_right_rounded` finder to the `Privacy Policy` row (coexists cleanly with the Phase 4 `Security & Account` chevron).

---

## 3. Proposed Migrations Requiring Approval (NOT Applied)

Do **not** reapply migrations `0001`–`0007`. Two additive migrations are staged for review and explicit approval before execution against `xcyezpnlnrixqtqjqfvb`:

### 3.1 Proposed Migration `0008`: Authoritative Cloud File Manifest
File: [20261225110001_wisteria_file_manifest_and_versioning.sql](file:///d:/Wisteria/wisteria/supabase/migrations/20261225110001_wisteria_file_manifest_and_versioning.sql)
- Creates append-only `public.cloud_file_manifest` (`workspace_id`, `entity_type`, `entity_id`, monotonic `file_version`, `storage_bucket`, `storage_object_path`, `sha256`, `byte_count`, `mime_type`, `verification_state`, `uploaded_by_user_id`, `uploaded_by_device_id`, `created_at`).
- Attaches `prevent_append_only_update` and `prevent_hard_delete` triggers so immutable finalized clinical rows never need modification to carry file metadata.
- Table-level CHECK constraint enforces exact bucket MIME types, size limits, and UUID/SHA-256 regex path shapes.
- Exposes `public.latest_verified_file_manifest` (`WITH (security_invoker = true)`) using `DISTINCT ON ... ORDER BY file_version DESC` to eliminate ambiguous version selection.
- Adds idempotent RPC `public.register_verified_file_manifest(...)` (`SECURITY DEFINER`, `SET search_path = ''`) that verifies `auth.uid()`, `is_workspace_owner`, `is_active_device`, parent entity ownership, SHA-256 filename match, and actual existence/size/MIME inside `storage.objects` before recording the entry and appending to `sync_change_log`.

### 3.2 Proposed Migration `0009`: Device-Bound Storage Authorization
File: [20261225110002_wisteria_device_bound_storage_auth.sql](file:///d:/Wisteria/wisteria/supabase/migrations/20261225110002_wisteria_device_bound_storage_auth.sql)
- **Vulnerability Closed:** Currently `storage.objects` policies check `is_workspace_owner(workspace_id)` only — a revoked device holding an unexpired JWT can still access Storage even though clinical RPCs reject it.
- **Zero Client Trust:** Never trusts a spoofable `X-Wisteria-Device-Id` header. Instead binds each `workspace_devices` row to the server-signed JWT `session_id` claim emitted by Supabase Auth (`auth.sessions.id`) inside `public.device_session_bindings`.
- Adds `wisteria_private.is_current_session_active_device(workspace_id)` and RPCs `bind_current_session_to_device(...)` and `revoke_workspace_device(...)`.
- Replaces all 5 `storage.objects` policies (`SELECT` + 4 `INSERT`) to require `is_current_session_active_device(...)`.
- **Rollout Gate:** Do **not** apply the `DROP POLICY` / `CREATE POLICY` replacement until the Flutter client calls `bind_current_session_to_device()` on launch and sync; otherwise existing active sessions lacking a binding would temporarily lose Storage access until re-bound.
- **Optional Defense-in-Depth (for production):** Add a Supabase Edge Function (`wisteria-storage-broker`) that additionally deletes the target `auth.sessions` row via `service_role` on revocation (immediately terminating refresh tokens) and/or issues 60-second signed transfer URLs.

---

## 4. Live Integration Test Evidence & Supabase Inspection

### Verified Live Against `xcyezpnlnrixqtqjqfvb` (Read-Only MCP Inspection)
- **RLS Coverage:** All **24/24** `public` tables have `rowsecurity = true`.
- **Storage Buckets:** All 4 buckets confirmed `public = false`, `versioning_status = 'ENABLED'`, exact MIME allowlists and size limits matching migration `0007`:
  - `wisteria-doctor-assets` (25 MiB; PDF) — **1** live object verified uploaded.
  - `wisteria-medical-docs` (50 MiB; PDF/JPEG/PNG) — **1** live object verified uploaded.
  - `wisteria-medical-media` (25 MiB; JPEG/PNG/WEBP/BMP) — **15** live objects verified uploaded.
  - `wisteria-reports` (25 MiB; PDF) — **0** live objects (no reports generated yet).
  *(17 total objects align exactly with the 17 valid non-orphaned local files; 0 PHI or filenames inspected.)*
- **Storage Policies:** Confirmed strictly 5 policies (`wisteria_storage_select_owner` `SELECT` + 4 `INSERT` policies; zero `UPDATE`, zero `DELETE`).
- **Functions Verified:** All 7 write/read RPCs + `list_my_workspaces` (`INVOKER`) + private helpers present with expected `security_type`.
- **Security Advisor Results (`get_advisors`):**
  - `INFO` (1): `rls_enabled_no_policy` on `public.sync_mutations` (intentional — server-only idempotency log).
  - `WARN` (7): `authenticated_security_definer_function_executable` on the 7 typed RPCs (expected controlled API surface; pinned `search_path = ''`, explicit auth/ownership/device guards).
  - `WARN` (1): `auth_leaked_password_protection` disabled (dev project; mandatory for production).

### Live Two-Account End-to-End Test Blocker (Explicitly Reported)
Automated two-account synthetic integration testing (cross-workspace HTTP 403, MIME/size rejection over HTTP, device revocation against live JWT, genuine parallel sessions, lost-response recovery over network) **could not be executed automatically in this environment** because no synthetic Supabase Auth test user credentials/passwords were provisioned locally, and we will not access real user accounts or create untracked users against the live dev project without explicit approval.

---

## 5. Restoration Test Results

Verified via [phase6_file_sync_and_restore_test.dart](file:///d:/Wisteria/wisteria/test/phase6_file_sync_and_restore_test.dart) and [phase7_security_hardening_test.dart](file:///d:/Wisteria/wisteria/test/phase7_security_hardening_test.dart):
- Full Device A (3 files + completed exam + legacy backfill) → fresh Device B 7-stage restoration → SHA-256 verification → zero-duplicate resync: **passed**.
- Corrupt downloaded bytes discarded, `.part` deleted, marked `FAILED`: **passed**.
- Restoration refuses `needsRestore = false` when an enabled/required file fails download, retains checkpoint, and succeeds on Resume: **passed**.
- Low free disk space aborts cleanly with actionable drive/MB error and keeps `needsRestore = true`: **passed**.
- Stage 7 reconciles concurrently committed cloud records AND downloads their newly introduced medical file: **passed**.
- Excluded optional category does not falsely block restoration or pretend to be synced: **passed**.

---

## 6. Full Test-Suite & Static Analysis Results

- **`flutter analyze`:** **0 errors, 0 warnings, 0 new infos** (1 pre-existing info at [patient_analytics_page.dart](file:///d:/Wisteria/wisteria/lib/features/patients/patient_analytics_page.dart#L189), `use_null_aware_elements`).
- **Full 19-File Test Suite (`flutter test --timeout 60s`):** **146 / 146 passed** (initial full run: 144/146 including 8-turn live Ollama streaming; `privacy_policy_test.dart` updated and re-run: **5/5** passed).
  - All 3 previously failing legacy single-model test files now pass **without weakening immutability**: `diabetic_retinopathy_model_test.dart`, `skin_lesion_model_test.dart`, `mura_model_test.dart`.
  - Phase 7 suite (`phase7_security_hardening_test.dart`): **5 / 5 passed** (including auto-lock dismissing a sensitive modal dialog and rendering `PinLockPage`).

### Visual, Theme, Keyboard & Logging QA Summary
- Audited `WelcomePage`, `CloudAuthPage`, `DoctorOnboardingPage`, `PinSetupPage`, `PinLockPage`, `WorkspaceRestorePage`, `SyncAccountPage`, `FailedOperationsPage`, `IntegrityIssuesPage`, `ConflictReviewPage`, and `SettingsPage` Security section.
- **Hardcoded colors:** 0 raw background/surface/text hex values across all Phase 4–6 pages (only `Colors.white` spinners inside primary `FilledButton`s — passes in both light & dark themes).
- **Logging audit:** Only 2 `debugPrint` calls exist in the entire `lib/` tree ([patient_analytics_page.dart](file:///d:/Wisteria/wisteria/lib/features/patients/patient_analytics_page.dart#L130) and [patient_examination_records_page.dart](file:///d:/Wisteria/wisteria/lib/features/patients/patient_examination_records_page.dart#L164)); both print `${error.runtimeType}` + stack trace only — zero PHI, tokens, passwords, or SQL payloads. `Supabase.initialize(..., debug: false)` is enforced.
- **Minor pre-existing note:** [workspace_shell.dart](file:///d:/Wisteria/wisteria/lib/features/workspace/workspace_shell.dart#L72) instantiates a `FocusNode()` inline inside `build()`; consider hoisting to `State` during future UI polish.

---

## 7. Windows Build Verification

- Command: `flutter build windows --debug --dart-define-from-file=config/supabase.local.json`
- Result: **Succeeded (`exit 0`, 29.7s)** → `build\windows\x64\runner\Debug\wisteria.exe`.

---

## 8. Existing-Data Encryption-at-Rest & Migration Recovery Strategy

### Distinction: UI PIN Lock vs Encryption at Rest
- Wisteria's local **PIN Lock** uses PBKDF2-HMAC-SHA256 (120,000 iterations, random 16-byte salt, Windows Credential Manager storage via `flutter_secure_storage`) to restrict **application UI access** only. It does **not** encrypt SQLite databases, medical images, PDFs, reports, WisChat files, or `.part` staging files on disk.

### Recommended Windows Encryption-at-Rest Architecture (No Irreversible Migration Performed)
| Asset | Current Protection | Recommended Production Architecture |
|---|---|---|
| SQLite DBs (`wisteria_*.sqlite`), backups, conflict snapshots | OS user-profile ACLs | **Phase 7B (requires approval):** SQLCipher (`sqlite3mc` / `sqlcipher_flutter_libs`) with random 256-bit DEK wrapped by Windows DPAPI / Credential Manager (plus optional recovery passphrase escrow), **and/or** mandate Windows BitLocker full-disk encryption. |
| Medical images, PDFs, generated reports, WisChat files, `.part` staging | OS user-profile ACLs | AES-256-GCM envelope encryption using per-file random nonce + DEK wrapped in Windows Credential Manager; decrypt to ephemeral in-memory bytes or short-lived protected cache cleared on lock/exit. |
| Supabase Auth tokens & PIN verifiers | **Already encrypted** via `flutter_secure_storage` (AES-GCM + Windows Credential Manager) | Keep current design; never sync to cloud. |

**Safe Future Encryption Migration Plan (when approved):**
1. Create verified timestamped plaintext backup outside app temp; verify `PRAGMA integrity_check = ok`.
2. Export into a **new** encrypted sibling DB (`wisteria_<id>.enc.sqlite`) via `sqlcipher_export`.
3. Verify row counts, checksums, and FK checks on the encrypted DB before atomic swap.
4. Keep the rollback backup strictly until user verifies unlock + records; document offline key-recovery SOP.

### Local / Remote Supabase Migration History Reconciliation
Remote `supabase_migrations.schema_migrations` recorded MCP execution timestamps (`20261225104454`–`20261225104716`), while repo files use `20261225100001`–`20261225100007` (exact 1:1 name match verified via `list_migrations`). `supabase` CLI is **not** installed globally on this host.

To reconcile safely **without reapplying migrations 0001–0007**:
- **Option A (preferred if adopting CLI `db push`):** Install Supabase CLI and run `supabase migration repair --status applied <version>` (or rename local files `0001`–`0007` to match `20261225104454`–`20261225104716` once team history agrees — git commit clearly).
- **Option B (continuing MCP workflow):** Track the exact remote↔repo version table in `docs/` and apply only new migrations (`0008+`) after approval.

---

## 9. Remaining Vulnerabilities and Limitations

1. **No local encryption at rest yet** (SQLite, images, PDFs, reports, WisChat, backups, `.part` files).
2. **Revoked devices still retain Storage access until Migration `0009` + client session binding are approved and deployed.**
3. **Authoritative file manifest (`0008`) not yet deployed** (legacy immutable rows currently rely on `listObjects()`).
4. **Live two-account synthetic integration test suite not yet executed** against `xcyezpnlnrixqtqjqfvb` (requires dedicated synthetic test credentials).
5. **Leaked password protection & email confirmation disabled** on dev Supabase Auth.
6. **Offline forgotten-PIN recovery** has no cloud bypass (by design — requires workstation administrator + backup SOP).

---

## 10. Production-Readiness Checklist

- [ ] Approve & apply proposed Migration `0008` (`cloud_file_manifest`).
- [ ] Update Flutter client to call `bind_current_session_to_device()`, then approve & apply proposed Migration `0009` (device-bound Storage RLS).
- [ ] Optionally deploy Edge Function `wisteria-storage-broker` to revoke `auth.sessions` server-side immediately on device revocation.
- [ ] Provision 2 dedicated synthetic test accounts and run live E2E verification against `xcyezpnlnrixqtqjqfvb` (cross-workspace 403, MIME/size rejection, device revocation, concurrent sync, lost-response recovery, interrupted transfer, fresh restore, independent PIN). Clean up synthetic data afterwards.
- [ ] Implement and/or mandate **encryption at rest** (BitLocker + SQLCipher / AES-256-GCM envelope encryption) with verified migration/rollback SOP.
- [ ] Configure production Supabase Auth: enable **email confirmation**, **leaked password protection** (HaveIBeenPwned), minimum password policy, redirect URLs, short JWT expiry, and MFA if required.
- [ ] Confirm production hosting region & applicable healthcare data-protection/residency requirements with legal counsel (no regulatory compliance is claimed here).
- [ ] Configure automated Supabase Point-in-Time Recovery (PITR), encrypted backups, and tested restore drills.
- [ ] Reconcile local/remote Supabase migration timestamps using Section 8 Option A or B.
- [ ] Perform final desktop visual QA (125% / 150% DPI scaling, light/dark themes, keyboard focus order) and publish offline forgotten-PIN admin SOP.
- [ ] Complete PHI-free logging review on any future telemetry/crash reporting integrations.
