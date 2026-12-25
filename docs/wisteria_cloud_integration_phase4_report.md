# Project Wisteria — Phase 4 Implementation Report

**Phase:** Cloud Authentication, Offline Onboarding, Local PIN, and Workspace Isolation  
**Supabase Dev Project:** `xcyezpnlnrixqtqjqfvb` (unchanged in Phase 4)  
**Local Schema:** Drift v6 (unchanged in Phase 4)  
**Date:** 2026-12-25  
**Status:** Complete — stopped before Phase 5 (manual two-way synchronization engine)

---

## 1. Files Added and Modified

### Added Files
- `config/supabase.example.json` — template for `--dart-define-from-file` build configuration (`SUPABASE_URL`, `SUPABASE_PUBLISHABLE_KEY`).
- `lib/core/cloud/supabase_config.dart` — build-time configuration parser/validator with HTTPS enforcement, placeholder rejection, optional legacy `SUPABASE_ANON_KEY` fallback, and defensive rejection of `sb_secret_` / `service_role` keys.
- `lib/core/cloud/secure_local_storage.dart` — `SecureSupabaseLocalStorage` (`LocalStorage`) and `SecureGotrueAsyncStorage` (`GotrueAsyncStorage`) storing auth session tokens and PKCE verifiers in platform secure storage instead of plaintext `SharedPreferences`.
- `lib/core/cloud/supabase_auth_service.dart` — `CloudAuthService` abstraction and `SupabaseCloudAuthService` implementation wrapping email/password auth, registration (including unconfirmed-email handling), password reset, re-authentication, local sign-out, and authorized workspace RPCs (`list_my_workspaces`, `create_workspace`, `register_workspace_device`).
- `lib/core/security/secure_kv_store.dart` — `SecureKvStore` interface, `FlutterSecureKvStore` (backed by `flutter_secure_storage_windows`), and `InMemorySecureKvStore` (test-only).
- `lib/core/security/pin_security_service.dart` — device-specific, workspace-bound PIN hashing (`PBKDF2-HMAC-SHA256`, 120,000 iterations, 16-byte CSPRNG salt, constant-time compare), persistent failed-attempt throttling/lockout, auto-lock setting, and guarded `resetPinAfterCloudReauth`.
- `lib/core/workspace/workspace_registry.dart` — `WorkspaceMode`, `WorkspaceRecord`, and `WorkspaceRegistry` managing `<AppSupport>/Wisteria/workspaces_registry.json`, device UUID identity, isolated DB names, storage subdirectories, and legacy `wisteria_v2` detection.
- `lib/core/workspace/workspace_scope.dart` — `InheritedWidget` exposing active `WorkspaceRecord`, isolated `storageRoot`, `AppStartupController`, `PinSecurityService`, and `CloudAuthService`.
- `lib/core/app/app_startup_controller.dart` — centralized `ChangeNotifier` startup, onboarding, authentication, workspace isolation, cloud onboarding retry/recovery, auto-lock timer, and PIN lock state machine.
- `lib/features/onboarding/welcome_page.dart` — first-launch Welcome page (`Sign in to Cloud`, `Start Offline`, `Create a Cloud Account`).
- `lib/features/onboarding/doctor_onboarding_page.dart` — shared offline/cloud doctor profile onboarding screen preserving entered drafts across cloud auth navigation.
- `lib/features/auth/cloud_auth_page.dart` — Sign In, Create Account, and Forgot Password screen supporting unconfirmed email accounts, missing cloud config, and modal linking mode.
- `lib/features/auth/workspace_restore_page.dart` — honest restoration middleware route listing the 7 planned restoration stages with no fake progress bars.
- `lib/features/security/pin_lock_page.dart` — root-level PIN lock screen with masked 4–8 digit input, persistent lockout countdown, and cloud-only forgotten-PIN recovery.
- `lib/features/security/pin_setup_page.dart` — enable/change/disable PIN screen (onboarding offer with skip + Settings security modal).
- `lib/features/sync/sync_account_page.dart` — Cloud Account & Sync status page replacing the Panel 1 placeholder, including non-destructive conflict choices when a cloud account owns another workspace.
- `test/phase4_auth_pin_workspace_test.dart` — 13 focused unit and widget tests for Phase 4.

### Modified Files
- `pubspec.yaml` / `pubspec.lock` — added `supabase_flutter: ^2.18.6`, `flutter_secure_storage: ^11.2.0` (`flutter_secure_storage_windows: 4.2.2`), `cryptography: ^2.9.0`.
- `.gitignore` — excluded `/config/supabase.local.json`, `.env`, `.env.local`, and `*.env.json`.
- `lib/main.dart` — boots `AppStartupController` instead of unconditionally opening `wisteria_v2` and mounting `WorkspaceShell`; keeps optional `database` constructor compatibility.
- `lib/app_shell.dart` — routes `MaterialApp.home` exclusively via `AppStartupController.state` wrapped in `WorkspaceScope` and a translucent pointer-activity `Listener` for auto-lock.
- `lib/features/offline_model/wischat_storage.dart` — added optional `Directory? root` parameter so WisChat memories, conversations, and drafts are isolated per workspace.
- `lib/features/offline_model/offline_model_page.dart` — added optional `Directory? storageRoot` parameter on `WisChatPage`.
- `lib/features/workspace/workspace_shell.dart` — passes `WorkspaceScope.maybeOf(context)?.storageRoot` to `WisChatPage`.
- `lib/features/workspace/system_workspace_panel.dart` — replaced `PlaceholderPage` on the **Sync** card with `SyncAccountPage`.
- `lib/features/workspace/settings_page.dart` — added **Security & Account** section (Enable/Change/Disable PIN, Lock App Now, Auto-lock timeout selector, encryption-at-rest disclosure, Workspace & Cloud Account link).
- `lib/features/doctor/doctor_profile_page.dart` — scopes `DoctorDocumentStorage` to `WorkspaceScope.maybeOf(context)?.storageRoot`.
- `lib/features/examinations/create_examination_page.dart` — scopes `MedicalImageStorage` to `WorkspaceScope.maybeOf(context)?.storageRoot`.
- `lib/features/examinations/examination_details_page.dart` — scopes `MedicalImageStorage` to `WorkspaceScope.maybeOf(context)?.storageRoot`.
- `lib/features/patients/patient_medical_history_page.dart` — scopes `MedicalDocumentRepository` to `WorkspaceScope.maybeOf(context)?.storageRoot`.
- Generated plugin registrants updated by Flutter tooling (`windows/flutter/generated_plugin_registrant.cc`, `windows/flutter/generated_plugins.cmake`, `linux/...`, `macos/...`).

---

## 2. Updated Startup and Routing Architecture

`main()` now initializes `WisteriaThemeController` and `AppStartupController.initialize()`. `WisteriaAppShell` renders strictly according to `AppStartupState`:

1. `loading` — Wisteria logo and startup spinner.
2. `welcome` — shown **only** when no configured workspace exists and no populated legacy `wisteria_v2.sqlite` database is detected.
3. `offlineOnboarding` — doctor profile setup for a new isolated offline workspace.
4. `cloudAuth` — email/password sign-in, account creation, and password reset.
5. `cloudOnboarding` — doctor profile setup for a newly authenticated cloud account without an existing cloud workspace.
6. `pinSetup` — optional device PIN offer immediately after onboarding (with **Skip for now**).
7. `restoreRequired` — restoration middleware gate for an existing cloud workspace that has not yet been restored locally.
8. `pinLocked` — mandatory root-level PIN gate whenever local PIN protection is enabled.
9. `ready` — mounts `WorkspaceShell(key: ValueKey(activeWorkspace.workspaceId), database: controller.database!)`.

Because `WorkspaceShell` is **not mounted** during `welcome`, `cloudAuth`, `restoreRequired`, or `pinLocked`, navigation calls or deep links cannot bypass authentication or PIN locking.

---

## 3. Supabase Authentication Configuration

- Configured via `--dart-define-from-file=config/supabase.local.json`:
  - `SUPABASE_URL`
  - `SUPABASE_PUBLISHABLE_KEY` (with optional backward-compatible `SUPABASE_ANON_KEY` fallback)
- Local credential files are ignored in `.gitignore`; only `config/supabase.example.json` is tracked.
- `SupabaseConfig` validates HTTPS (allowing `http://localhost` / `127.0.0.1` for local dev), rejects placeholder strings, and explicitly refuses keys starting with `sb_secret_` or containing `service_role`.
- If configuration is missing, invalid, or offline, `cloudAuth.initialize()` records `unavailableReason` and never throws or blocks offline startup.
- Zero Realtime subscriptions, zero automatic clinical sync, and zero background data transfers are initialized.
- Development email confirmation is currently disabled in Supabase, and the auth flow explicitly handles both immediate sessions and `emailConfirmationRequired` / `emailNotConfirmed` responses so enabling confirmation in production requires no code change.

---

## 4. Offline Onboarding Implementation

- Selecting **Start Offline** opens `DoctorOnboardingPage(isCloudMode: false)` reusing the existing `DoctorRepository` profile fields and validation.
- Submitting creates an isolated local workspace (`mode: offline`, `dbName: wisteria_<idWithoutDashes>`, `storageSubdir: workspaces/<id>`), saves the doctor profile using `id: 'local-doctor'`, synchronizes the local model catalog, marks `onboardingCompleted: true`, and proceeds to the optional PIN setup offer.
- Includes **Already have a cloud account? Sign in**, preserving the in-memory `DoctorOnboardingDraft` when switching to Cloud Auth and back.
- Never contacts Supabase or creates a cloud account automatically.

---

## 5. PIN Protection Architecture

- Implemented in `PinSecurityService` backed by `SecureKvStore` (`flutter_secure_storage_windows`).
- **Format:** 4 to 8 digits, masked input (`obscureText: true`), digit-only formatters.
- **KDF:** `PBKDF2-HMAC-SHA256`, 120,000 iterations, 256-bit derived key, unique 16-byte `Random.secure()` salt per workspace/change.
- **Comparison:** constant-time byte comparison (`_constantTimeEquals`).
- **Storage:** JSON verifier stored per workspace key `wisteria.pin.<workspaceId>.verifier`; plaintext PIN is never stored and never synchronized to Supabase.
- **Persistent Lockout Throttling:** stored under `wisteria.pin.<workspaceId>.lockout` so restarting the app cannot bypass cooldowns:
  - Attempts 1–4: invalid with remaining-attempt warning.
  - Attempt 5: 30s lockout.
  - Attempt 6: 2m lockout.
  - Attempt 7: 10m lockout.
  - Attempts 8+: 30m lockout.
- **Controls (Settings → Security & Account):** Enable PIN, Change PIN (requires current PIN), Disable PIN (requires current PIN), Lock App Now, and Auto-Lock Inactivity Timeout (`Manual only`, `5`, `15`, `30`, `60` minutes).
- **Forgotten-PIN Recovery:**
  - Cloud-linked workspaces: requires fresh email/password re-authentication matching the exact owning `workspace.cloudUserId`.
  - Offline-only workspaces: no hidden default PIN and no unconditional reset bypass; directs the user to a workstation administrator to inspect local backups.
- **Honest Encryption Disclosure:** Both `PinSetupPage` and `SettingsPage` explicitly state that local PIN restricts UI access only and does **not** encrypt the SQLite database or medical files at rest.

---

## 6. Secure Session Storage Implementation

- `SecureSupabaseLocalStorage` implements `supabase_flutter`'s `LocalStorage` contract over `FlutterSecureKvStore`.
- `SecureGotrueAsyncStorage` implements `GotrueAsyncStorage` over `FlutterSecureKvStore` for PKCE verifier persistence.
- On Windows, `flutter_secure_storage_windows` (`4.2.2`) encrypts stored secrets using Windows Credential Manager + AES-GCM local storage (verified compiling cleanly in the native Windows debug build).
- No auth tokens or PKCE secrets are written to plaintext `SharedPreferences`.

---

## 7. Workspace Isolation Strategy

- Each workspace has its own entry in `<AppSupport>/Wisteria/workspaces_registry.json`, its own SQLite database file (`wisteria_<workspaceIdNoDashes>.sqlite` for new workspaces; `wisteria_v2.sqlite` for legacy installs), and its own storage root (`<AppSupport>/Wisteria/workspaces/<workspaceId>` for new workspaces; `<AppSupport>` for legacy installs).
- Switching workspaces closes the previous `WisteriaDatabase` before opening the target database.
- Signing into a different cloud account never exposes another doctor's local database or `WisChatStorage` drafts/history.
- Cloud sign-out calls `signOut(scope: SignOutScope.local)` and **never** deletes local databases, patient records, examinations, images, PDFs, or WisChat files.
- Interrupted cloud onboarding persists a `DoctorOnboardingDraft` including `pendingWorkspaceId` in `SecureKvStore` so retries reuse the same UUID and avoid creating duplicate cloud workspaces. `completeCloudOnboarding` also reuses the active cloud-linked workspace ID if called again for the same user.
- `WorkspaceScope` automatically passes the active `storageRoot` into `WisChatStorage`, `DoctorDocumentStorage`, `MedicalImageStorage`, and `MedicalDocumentRepository` while remaining optional (`maybeOf(context)`) so standalone widget tests continue working unchanged.

---

## 8. Legacy Installation Handling

- On startup, if `workspaces_registry.json` has no registered workspaces and `wisteria_v2.sqlite` exists (`>= 100` bytes), `AppStartupController` opens it via `WisteriaDatabase.openWithBackup()` and checks whether `doctor_profiles`, `patients`, or `examinations` contain records.
- Populated legacy databases bypass the Welcome page, reuse their existing `local_workspaces.id` (creating one if missing), register as `WorkspaceMode.offline` with `isLegacy: true`, `dbName: 'wisteria_v2'`, and `storageSubdir: null` (leaving all existing files in place), synchronize the local model catalog, and open directly to `pinLocked` (if PIN enabled) or `ready`.
- Empty abandoned `wisteria_v2.sqlite` files are closed untouched and the user sees `WelcomePage`.

---

## 9. Restoration Route Limitations

- `WorkspaceRestorePage` displays the 7 intended restoration stages (`Connecting to Wisteria Cloud`, `Downloading doctor information`, `Restoring patient records`, `Restoring medical history`, `Restoring examinations and findings`, `Downloading available medical files`, `Verifying the local database`).
- It explicitly states that restoration is **not yet available in this build**, shows **Pending** for every stage with **no** fake progress bars or simulated completion, and offers safe **Sign Out & Back to Welcome** (plus **Open Existing Local Workspace** when another ready local workspace exists).
- Incomplete stub workspaces with `needsRestore: true` cannot enter `WorkspaceShell`.

---

## 10. Newly Implemented Pages Overview

- **WelcomePage** — Two-column desktop layout matching Wisteria's 0px-radius dark/light design system: brand hero panel on the left (`Wisteria`, feature highlights) and action cards on the right (`Sign in to Cloud`, `Start Offline`, `Create a Cloud Account`) plus a theme toggle and honest notice when Supabase config is absent.
- **DoctorOnboardingPage** — Clean centered form grouped into `DOCTOR INFORMATION` and `CLINIC & PROFESSIONAL DETAILS` with a mode badge (`Offline Workspace Setup` / `Cloud Workspace Setup`), responsive `Wrap` footer preventing overflow, and `Already have a cloud account? Sign in` link in offline mode.
- **CloudAuthPage** — Compact centered card supporting Sign In, Create Account, and Forgot Password modes, password visibility toggle, inline validation, keyboard submission, unconfirmed-email info banners, and `Start Offline Instead`.
- **WorkspaceRestorePage** — Centered checklist card showing the 7 planned restoration stages, warning banner explaining Phase 5/6 dependency, and safe exit controls.
- **PinLockPage** — Minimal centered unlock screen with active workspace label, masked numeric input, live lockout countdown banner, and conditional `Forgot PIN?` flow (cloud re-auth form for cloud-linked workspaces; honest admin notice for offline workspaces).
- **PinSetupPage** — Enable/Change/Disable PIN screen with current-PIN verification where required, encryption-at-rest disclosure, and onboarding `Skip for now`.
- **SyncAccountPage** — Workspace & cloud connection dashboard displaying Connected / Re-auth Required / Disconnected status, workspace metadata, Connect / Re-authenticate / Sign Out actions, non-destructive workspace-conflict dialog when a cloud account owns a different workspace, and explicit Phase 5/6 manual-sync notice.

*(Screenshots were not captured in this headless run; widget rendering was verified through automated widget tests across dark/light themes.)*

---

## 11. Verification Results

### Static Analysis
- `flutter analyze`: **0 errors, 0 warnings, 0 new infos** in all Phase 4 files.
- 1 pre-existing untouched info remains: `lib/features/patients/patient_analytics_page.dart:189` (`use_null_aware_elements`).

### Automated Tests
- `test/phase4_auth_pin_workspace_test.dart`: **13 / 13 passed** (`exit 0`), covering:
  1. `SupabaseConfig` URL, placeholder, and secret-key blocking.
  2. `SecureSupabaseLocalStorage` persistence/removal inside `SecureKvStore`.
  3. PBKDF2 random salt, no plaintext PIN, persistent lockout across restarted instances, change/disable verification.
  4. Fresh offline install without Supabase config.
  5. Legacy `wisteria_v2` detection preserving existing doctor and patient records.
  6. Expired cloud session unlocking local workspace offline.
  7. Cloud auth unconfirmed email, failed login, password recovery, interrupted onboarding UUID reuse, and retry idempotency.
  8. Existing cloud workspace without local copy routing to `WorkspaceRestorePage`.
  9. Doctor A vs Doctor B DB and `WisChatStorage` isolation + sign-out preserving local records.
  10. Forgotten-PIN recovery verifying owning cloud user and rejecting wrong user.
  11. `WisteriaAppShell` preventing `WorkspaceShell` mount while PIN locked + preserving draft across offline→cloud→offline navigation.
  12. `WorkspaceRestorePage` displaying all 7 stages honestly without fake progress indicators.
  13. `SyncAccountPage` disconnected state and non-destructive messaging.
- Existing regression suites (`cloud_foundation_phase2_test.dart`, `examination_finalization_test.dart`, `multi_model_examination_test.dart`, `medical_history_test.dart`, `examination_archive_test.dart`, `patient_analytics_test.dart`, `widget_test.dart`): **67 / 67 passed** alongside Phase 4 during the combined test run (total **80 / 80** passing after fixing the `DoctorOnboardingPage` `Wrap` overflow and retry-idempotency test call).

### Native Windows Build
- `flutter build windows --debug`: **Succeeded (`BUILD_EXIT=0`, 177.9s)** → `build\windows\x64\runner\Debug\wisteria.exe`.
- Confirmed `flutter_secure_storage_windows` (including ATL), `supabase_flutter`, `cryptography`, OpenCV, ONNX Runtime, and `pp_ocr` compile and link together cleanly on Windows.

---

## 12. Remaining Security Concerns

1. **No encryption at rest yet:** Local SQLite databases (`wisteria_*.sqlite`), medical images, PDFs, reports, and WisChat files are protected by OS user-profile permissions and Wisteria's UI PIN gate — **not** SQLCipher or file-level encryption. Production deployments handling real PHI must address encryption at rest (BitLocker + SQLCipher or equivalent key management).
2. **Offline forgotten-PIN recovery:** Offline-only workspaces intentionally have no bypass PIN; clinics need an documented admin/support backup-recovery SOP.
3. **Production email confirmation & password policies:** Dev Supabase project currently has email confirmation disabled; enable confirmation, redirect URLs, and leaked-password protection before production release.
4. **Device revocation & token expiry:** When a user disconnects or revokes a device remotely, full enforcement waits for the Phase 5 sync client handling `401`/`42501` RPC responses.
5. **Visual QA:** Live interactive walkthrough against a real `config/supabase.local.json` file and desktop screenshots (dark/light themes, keyboard focus order) should be performed before merging to production.
6. **Pre-existing non-Phase-4 test fixtures:** As documented in Phase 2, 3 legacy single-model test files (`diabetic_retinopathy_model_test.dart`, `skin_lesion_model_test.dart`, `mura_model_test.dart`) insert `COMPLETED` before calling `saveSuccessful*Run` and were intentionally not weakened or deleted.

---

## 13. Requirements for Phase 5 (Manual Two-Way Synchronization Engine)

1. Implement manual **Push / Pull / Sync Now** orchestration using Phase 3 RPCs (`fetch_workspace_changes`, `sync_create_record`, `sync_update_record`, `sync_archive_or_delete_record`, `finalize_examination_bundle`).
2. Consume local `sync_items` outbox transactionally with persistent idempotency keys (`mutation_id`) and exponential retry for transient network failures.
3. Advance per-workspace pull cursors strictly from `sync_change_log` (never client timestamps or raw sequences).
4. Block upload of any local record referenced by unresolved `integrity_issues`.
5. Implement conflict review UI backed by local `sync_conflicts` and cloud `examination_finalization_conflicts` — never silently overwrite competing clinical edits.
6. Implement the full 7-stage `WorkspaceRestorePage` engine so cloud-first multi-device login restores DB rows and checksum-verified private Storage files safely.
7. Implement explicit, user-confirmed offline→cloud workspace linking (preserving existing cloud workspace separation) and safe Storage object upload/download with SHA-256 verification.
