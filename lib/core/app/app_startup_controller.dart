import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../cloud/supabase_auth_service.dart';
import '../database/database.dart';
import '../database/repositories/doctor_repository.dart';
import '../security/pin_security_service.dart';
import '../security/secure_kv_store.dart';
import '../services/model_registry_service.dart';
import '../workspace/workspace_registry.dart';

enum AppStartupState {
  loading,
  welcome,
  offlineOnboarding,
  cloudAuth,
  cloudOnboarding,
  pinSetup,
  restoreRequired,
  pinLocked,
  ready,
}

enum CloudAuthInitialTab { signIn, register }

/// In-progress doctor profile draft preserved across navigation between
/// onboarding and cloud authentication, and persisted for interrupted cloud
/// onboarding recovery.
class DoctorOnboardingDraft {
  final String? pendingWorkspaceId;
  final String doctorName;
  final String specialization;
  final String clinicName;
  final String clinicAddress;
  final String clinicPhoneNumber;
  final String email;
  final String signature;
  final String? documentPath;
  final String? documentFileName;
  final String? documentRelativePath;
  final String? documentChecksum;
  final int? documentByteCount;

  const DoctorOnboardingDraft({
    this.pendingWorkspaceId,
    this.doctorName = '',
    this.specialization = '',
    this.clinicName = '',
    this.clinicAddress = '',
    this.clinicPhoneNumber = '',
    this.email = '',
    this.signature = '',
    this.documentPath,
    this.documentFileName,
    this.documentRelativePath,
    this.documentChecksum,
    this.documentByteCount,
  });

  DoctorOnboardingDraft copyWith({
    String? pendingWorkspaceId,
    String? doctorName,
    String? specialization,
    String? clinicName,
    String? clinicAddress,
    String? clinicPhoneNumber,
    String? email,
    String? signature,
    String? documentPath,
    String? documentFileName,
    String? documentRelativePath,
    String? documentChecksum,
    int? documentByteCount,
  }) {
    return DoctorOnboardingDraft(
      pendingWorkspaceId: pendingWorkspaceId ?? this.pendingWorkspaceId,
      doctorName: doctorName ?? this.doctorName,
      specialization: specialization ?? this.specialization,
      clinicName: clinicName ?? this.clinicName,
      clinicAddress: clinicAddress ?? this.clinicAddress,
      clinicPhoneNumber: clinicPhoneNumber ?? this.clinicPhoneNumber,
      email: email ?? this.email,
      signature: signature ?? this.signature,
      documentPath: documentPath ?? this.documentPath,
      documentFileName: documentFileName ?? this.documentFileName,
      documentRelativePath: documentRelativePath ?? this.documentRelativePath,
      documentChecksum: documentChecksum ?? this.documentChecksum,
      documentByteCount: documentByteCount ?? this.documentByteCount,
    );
  }

  Map<String, dynamic> toJson() => {
    'pendingWorkspaceId': pendingWorkspaceId,
    'doctorName': doctorName,
    'specialization': specialization,
    'clinicName': clinicName,
    'clinicAddress': clinicAddress,
    'clinicPhoneNumber': clinicPhoneNumber,
    'email': email,
    'signature': signature,
    'documentPath': documentPath,
    'documentFileName': documentFileName,
    'documentRelativePath': documentRelativePath,
    'documentChecksum': documentChecksum,
    'documentByteCount': documentByteCount,
  };

  factory DoctorOnboardingDraft.fromJson(Map<String, dynamic> json) {
    return DoctorOnboardingDraft(
      pendingWorkspaceId: json['pendingWorkspaceId'] as String?,
      doctorName: (json['doctorName'] as String?) ?? '',
      specialization: (json['specialization'] as String?) ?? '',
      clinicName: (json['clinicName'] as String?) ?? '',
      clinicAddress: (json['clinicAddress'] as String?) ?? '',
      clinicPhoneNumber: (json['clinicPhoneNumber'] as String?) ?? '',
      email: (json['email'] as String?) ?? '',
      signature: (json['signature'] as String?) ?? '',
      documentPath: json['documentPath'] as String?,
      documentFileName: json['documentFileName'] as String?,
      documentRelativePath: json['documentRelativePath'] as String?,
      documentChecksum: json['documentChecksum'] as String?,
      documentByteCount: (json['documentByteCount'] as num?)?.toInt(),
    );
  }
}

typedef DatabaseOpener = Future<WisteriaDatabase> Function(String dbName);

/// Centralized startup, workspace isolation, authentication, and PIN lock
/// controller. Guarantees offline-first startup and prevents navigation bypass
/// when a workspace is locked or uninitialized.
class AppStartupController extends ChangeNotifier {
  static const _uuid = Uuid();
  static const String _cloudDraftPrefix = 'wisteria.onboarding.cloud_draft.';

  final WorkspaceRegistry registry;
  final PinSecurityService pinService;
  final CloudAuthService cloudAuth;
  final SecureKvStore _secureStore;
  final DatabaseOpener _openDatabase;
  final Future<void> Function(WisteriaDatabase db) _syncCatalog;
  final String Function() _deviceNameProvider;

  AppStartupState _state = AppStartupState.loading;
  WorkspaceRecord? _activeWorkspace;
  WisteriaDatabase? _database;
  Directory? _storageRoot;
  CloudAuthInitialTab _cloudAuthInitialTab = CloudAuthInitialTab.signIn;
  CloudWorkspaceSummary? _pendingRestoreWorkspace;
  DoctorOnboardingDraft _onboardingDraft = const DoctorOnboardingDraft();
  String? _statusMessage;
  bool _pinEnabledForActive = false;
  int _autoLockMinutes = 0;
  DateTime _lastActivity = DateTime.now();
  Timer? _autoLockTimer;
  bool _isDisposed = false;

  AppStartupController({
    WorkspaceRegistry? registry,
    PinSecurityService? pinService,
    CloudAuthService? cloudAuth,
    SecureKvStore? secureStore,
    DatabaseOpener? openDatabase,
    Future<void> Function(WisteriaDatabase db)? syncCatalog,
    String Function()? deviceNameProvider,
  }) : registry = registry ?? WorkspaceRegistry(),
       _secureStore = secureStore ?? const FlutterSecureKvStore(),
       pinService =
           pinService ??
           PinSecurityService(
             store: secureStore ?? const FlutterSecureKvStore(),
           ),
       cloudAuth =
           cloudAuth ??
           SupabaseCloudAuthService(
             secureStore: secureStore ?? const FlutterSecureKvStore(),
           ),
       _openDatabase =
           openDatabase ?? ((name) => WisteriaDatabase.openWithBackup(name: name)),
       _syncCatalog =
           syncCatalog ??
           ((db) => ModelRegistryService(db).synchronizeCatalog()),
       _deviceNameProvider =
           deviceNameProvider ??
           (() => Platform.localHostname.trim().isEmpty
               ? 'Windows Workstation'
               : Platform.localHostname.trim());

  AppStartupState get state => _state;
  WorkspaceRecord? get activeWorkspace => _activeWorkspace;
  WisteriaDatabase? get database => _database;
  Directory? get storageRoot => _storageRoot;
  CloudAuthInitialTab get cloudAuthInitialTab => _cloudAuthInitialTab;
  CloudWorkspaceSummary? get pendingRestoreWorkspace => _pendingRestoreWorkspace;
  DoctorOnboardingDraft get onboardingDraft => _onboardingDraft;
  String? get statusMessage => _statusMessage;
  bool get isPinEnabled => _pinEnabledForActive;
  int get autoLockMinutes => _autoLockMinutes;
  bool get isCloudConfigured => cloudAuth.isConfigured && cloudAuth.isInitialized;
  bool get isCloudSessionExpired =>
      cloudAuth.currentUser?.isSessionExpired ?? true;
  CloudSessionUser? get currentCloudUser => cloudAuth.currentUser;

  /// Bootstraps workspace registry, legacy `wisteria_v2` detection, optional
  /// cloud client initialization, and local PIN gating. Never requires internet.
  Future<void> initialize() async {
    _setState(AppStartupState.loading);
    _statusMessage = null;

    await registry.load();
    // Initialize optional cloud client safely (never throws when offline/missing).
    await cloudAuth.initialize();

    // 1. Check for existing registered active workspace.
    final active = registry.activeWorkspace;
    if (active != null) {
      if (active.needsRestore) {
        _activeWorkspace = active;
        _pendingRestoreWorkspace = CloudWorkspaceSummary(
          workspaceId: active.workspaceId,
          name: active.name,
          mode: 'SINGLE_DOCTOR',
          syncRevision: 0,
        );
        _setState(AppStartupState.restoreRequired);
        return;
      }

      if (!active.onboardingCompleted) {
        _activeWorkspace = active;
        if (active.isCloudLinked && active.cloudUserId != null) {
          _onboardingDraft = await _loadCloudDraft(active.cloudUserId!) ??
              DoctorOnboardingDraft(
                pendingWorkspaceId: active.workspaceId,
                email: active.cloudEmail ?? '',
              );
          _setState(AppStartupState.cloudOnboarding);
        } else {
          _setState(AppStartupState.offlineOnboarding);
        }
        return;
      }

      await _activateAndGateWorkspace(active);
      return;
    }

    // 2. If no workspace is registered yet, check for a legacy `wisteria_v2` DB.
    if (registry.workspaces.isEmpty && await registry.legacyDatabaseFileExists()) {
      final legacyDb = await _openDatabase(WisteriaDatabase.defaultDatabaseName);
      final hasData = await _databaseHasClinicalData(legacyDb);
      if (hasData) {
        final wsId = await _readOrCreateLocalWorkspaceId(
          legacyDb,
          defaultName: 'Local Workspace',
          mode: 'OFFLINE',
        );
        await _syncCatalog(legacyDb);
        final legacyRecord = await registry.registerLegacyOfflineWorkspace(
          workspaceId: wsId,
          name: await _readLegacyDoctorClinicLabel(legacyDb),
        );
        await _setActiveDatabase(legacyRecord, legacyDb);
        await _refreshPinState(legacyRecord.workspaceId);
        _setState(
          _pinEnabledForActive ? AppStartupState.pinLocked : AppStartupState.ready,
        );
        return;
      } else {
        await legacyDb.close();
      }
    }

    // 3. Fresh install: present Welcome page.
    _setState(AppStartupState.welcome);
  }

  /// Opens the offline doctor onboarding form without touching cloud services.
  void startOfflineOnboarding() {
    _statusMessage = null;
    _setState(AppStartupState.offlineOnboarding);
  }

  /// Opens the cloud authentication screen while preserving any entered
  /// onboarding draft.
  void openCloudAuth({
    CloudAuthInitialTab tab = CloudAuthInitialTab.signIn,
    DoctorOnboardingDraft? preserveDraft,
  }) {
    if (preserveDraft != null) {
      _onboardingDraft = preserveDraft;
    }
    _cloudAuthInitialTab = tab;
    _statusMessage = null;
    _setState(AppStartupState.cloudAuth);
  }

  void saveDraftInMemory(DoctorOnboardingDraft draft) {
    _onboardingDraft = draft;
  }

  /// Returns safely from auth/onboarding/restore back to the appropriate prior
  /// state without discarding local workspaces.
  Future<void> backFromSubflow() async {
    _statusMessage = null;
    final active = registry.activeWorkspace;
    if (active != null && active.onboardingCompleted && !active.needsRestore) {
      await _activateAndGateWorkspace(active);
      return;
    }
    _setState(AppStartupState.welcome);
  }

  /// Completes offline onboarding, creating an isolated local workspace and
  /// storing the doctor profile inside its SQLite database.
  Future<void> completeOfflineOnboarding(DoctorOnboardingDraft draft) async {
    _onboardingDraft = draft;
    _statusMessage = null;

    var ws = registry.activeWorkspace;
    if (ws == null || ws.isCloudLinked) {
      ws = await registry.createOfflineWorkspace(
        name: _workspaceNameFromDraft(draft),
        onboardingCompleted: false,
      );
    }

    final storageDir = await registry.resolveStorageBaseDirectory(ws);
    final db = await _openDatabase(ws.dbName);
    try {
      await _ensureLocalWorkspaceRow(
        db,
        workspaceId: ws.workspaceId,
        name: _workspaceNameFromDraft(draft),
        mode: 'OFFLINE',
      );
      await _syncCatalog(db);
      await DoctorRepository(db).saveProfile(
        id: 'local-doctor',
        doctorName: draft.doctorName.trim(),
        specialization: _emptyToNull(draft.specialization),
        clinicName: _emptyToNull(draft.clinicName),
        clinicAddress: _emptyToNull(draft.clinicAddress),
        clinicPhoneNumber: _emptyToNull(draft.clinicPhoneNumber),
        email: _emptyToNull(draft.email),
        signature: _emptyToNull(draft.signature),
        documentPath: draft.documentPath,
        documentFileName: draft.documentFileName,
        documentRelativePath: draft.documentRelativePath,
        documentChecksum: draft.documentChecksum,
        documentByteCount: draft.documentByteCount,
      );
      await registry.markOnboardingCompleted(
        ws.workspaceId,
        name: _workspaceNameFromDraft(draft),
      );
      final updated = registry.findById(ws.workspaceId) ?? ws;
      await _closeCurrentDatabase();
      _activeWorkspace = updated;
      _database = db;
      _storageRoot = storageDir;
      _onboardingDraft = const DoctorOnboardingDraft();
      await _refreshPinState(updated.workspaceId);
      _setState(AppStartupState.pinSetup);
    } catch (e) {
      await db.close();
      rethrow;
    }
  }

  /// Resolves the destination after a successful cloud sign-in or registration.
  /// Never silently merges or replaces a different local workspace.
  Future<void> handleCloudAuthenticated(CloudSessionUser user) async {
    _statusMessage = null;
    try {
      final cloudWorkspaces = await cloudAuth.listMyWorkspaces();

      if (cloudWorkspaces.isNotEmpty) {
        final primary = cloudWorkspaces.first;
        final localMatch = registry.findByCloudWorkspace(
          cloudUserId: user.id,
          workspaceId: primary.workspaceId,
        );

        if (localMatch != null &&
            localMatch.onboardingCompleted &&
            !localMatch.needsRestore) {
          // Matching initialized local workspace exists for THIS user.
          await registry.setActiveWorkspace(localMatch.workspaceId);
          await _activateAndGateWorkspace(localMatch);
          return;
        }

        // Cloud workspace exists on server but is not restored locally yet.
        // Never silently expose another doctor's local database.
        await _closeCurrentDatabase();
        final stub = await registry.upsertCloudWorkspace(
          workspaceId: primary.workspaceId,
          cloudUserId: user.id,
          cloudEmail: user.email,
          name: primary.name,
          onboardingCompleted: true,
          needsRestore: true,
        );
        _activeWorkspace = stub;
        _pendingRestoreWorkspace = primary;
        _setState(AppStartupState.restoreRequired);
        return;
      }

      // New cloud account without a cloud workspace yet.
      // Recover any interrupted cloud onboarding draft (same pending workspace UUID).
      final existingDraft = await _loadCloudDraft(user.id);
      final pendingId = existingDraft?.pendingWorkspaceId ?? _uuid.v4();
      final mergedDraft = (existingDraft ?? _onboardingDraft).copyWith(
        pendingWorkspaceId: pendingId,
        email: (existingDraft?.email.isNotEmpty == true)
            ? existingDraft!.email
            : (_onboardingDraft.email.isNotEmpty
                ? _onboardingDraft.email
                : user.email),
      );
      _onboardingDraft = mergedDraft;
      await _persistCloudDraft(user.id, mergedDraft);

      // Ensure we do not leave another user's local database mounted.
      await _closeCurrentDatabase();
      _activeWorkspace = null;
      _setState(AppStartupState.cloudOnboarding);
    } catch (e) {
      _statusMessage =
          'Signed in, but could not verify cloud workspaces: $e. '
          'Check your connection and retry.';
      _setState(AppStartupState.cloudAuth);
    }
  }

  /// Completes cloud onboarding for a newly authenticated cloud user.
  /// Idempotently creates the workspace and registers this device via RPCs so
  /// retries never produce duplicate workspaces.
  Future<void> completeCloudOnboarding(DoctorOnboardingDraft draft) async {
    final user = cloudAuth.currentUser;
    if (user == null || user.isSessionExpired) {
      throw StateError('Please sign in to your cloud account to continue.');
    }

    final active = _activeWorkspace;
    final workspaceId =
        draft.pendingWorkspaceId ??
        ((active != null &&
                active.isCloudLinked &&
                active.cloudUserId == user.id)
            ? active.workspaceId
            : _uuid.v4());
    final persistedDraft = draft.copyWith(pendingWorkspaceId: workspaceId);
    _onboardingDraft = persistedDraft;
    await _persistCloudDraft(user.id, persistedDraft);

    final wsName = _workspaceNameFromDraft(persistedDraft);
    final deviceName = _deviceNameProvider();

    final createRes = await cloudAuth.createCloudWorkspace(
      workspaceId: workspaceId,
      name: wsName,
      deviceId: registry.deviceId,
      deviceName: deviceName,
      platform: Platform.operatingSystem,
      appVersion: '1.0.0',
    );
    if (!createRes.ok) {
      throw StateError(
        createRes.message ?? 'Could not create cloud workspace.',
      );
    }

    // Ensure device registration succeeds even if workspace already existed
    // from an earlier interrupted attempt.
    await cloudAuth.registerDevice(
      workspaceId: workspaceId,
      deviceId: registry.deviceId,
      deviceName: deviceName,
      platform: Platform.operatingSystem,
      appVersion: '1.0.0',
    );

    final ws = await registry.upsertCloudWorkspace(
      workspaceId: workspaceId,
      cloudUserId: user.id,
      cloudEmail: user.email,
      name: wsName,
      onboardingCompleted: false,
      needsRestore: false,
    );

    final storageDir = await registry.resolveStorageBaseDirectory(ws);
    final db = await _openDatabase(ws.dbName);
    try {
      await _ensureLocalWorkspaceRow(
        db,
        workspaceId: workspaceId,
        name: wsName,
        mode: 'CLOUD',
        cloudWorkspaceId: workspaceId,
        cloudUserId: user.id,
      );
      await _syncCatalog(db);
      await DoctorRepository(db).saveProfile(
        id: 'local-doctor',
        doctorName: persistedDraft.doctorName.trim(),
        specialization: _emptyToNull(persistedDraft.specialization),
        clinicName: _emptyToNull(persistedDraft.clinicName),
        clinicAddress: _emptyToNull(persistedDraft.clinicAddress),
        clinicPhoneNumber: _emptyToNull(persistedDraft.clinicPhoneNumber),
        email: _emptyToNull(persistedDraft.email),
        signature: _emptyToNull(persistedDraft.signature),
        documentPath: persistedDraft.documentPath,
        documentFileName: persistedDraft.documentFileName,
        documentRelativePath: persistedDraft.documentRelativePath,
        documentChecksum: persistedDraft.documentChecksum,
        documentByteCount: persistedDraft.documentByteCount,
      );
      await registry.markOnboardingCompleted(workspaceId, name: wsName);
      await _clearCloudDraft(user.id);

      final updated = registry.findById(workspaceId) ?? ws;
      await _closeCurrentDatabase();
      _activeWorkspace = updated;
      _database = db;
      _storageRoot = storageDir;
      _onboardingDraft = const DoctorOnboardingDraft();
      await _refreshPinState(workspaceId);
      _setState(AppStartupState.pinSetup);
    } catch (e) {
      await db.close();
      rethrow;
    }
  }

  /// Finishes the optional PIN setup step offered right after onboarding.
  Future<void> completePinSetup({String? pin}) async {
    final ws = _activeWorkspace;
    if (ws == null) {
      _setState(AppStartupState.welcome);
      return;
    }
    if (pin != null && pin.isNotEmpty) {
      await pinService.enablePin(ws.workspaceId, pin);
    }
    await _refreshPinState(ws.workspaceId);
    _recordActivityAndRestartTimer();
    _setState(AppStartupState.ready);
  }

  /// Locks the active workspace immediately if PIN protection is enabled.
  void lockNow() {
    if (_activeWorkspace == null || !_pinEnabledForActive) return;
    _autoLockTimer?.cancel();
    _setState(AppStartupState.pinLocked);
  }

  Future<PinVerificationResult> unlockWithPin(String pin) async {
    final ws = _activeWorkspace;
    if (ws == null) {
      return const PinVerificationResult(
        status: PinVerifyStatus.notConfigured,
        failedAttempts: 0,
        message: 'No active workspace.',
      );
    }
    final result = await pinService.verifyPin(ws.workspaceId, pin);
    if (result.isSuccess) {
      _recordActivityAndRestartTimer();
      _setState(AppStartupState.ready);
    }
    return result;
  }

  /// Safe forgotten-PIN recovery for **cloud-linked** workspaces only:
  /// requires fresh email/password verification against the owning cloud
  /// account (`user.id == workspace.cloudUserId`).
  Future<CloudAuthResult> recoverForgottenPinViaCloud({
    required String email,
    required String password,
    String? newPin,
  }) async {
    final ws = _activeWorkspace;
    if (ws == null || !ws.isCloudLinked) {
      return const CloudAuthResult(
        status: CloudAuthStatus.error,
        message:
            'Cloud recovery is available only for workspaces linked to a Wisteria Cloud account.',
      );
    }
    final authRes = await cloudAuth.reauthenticate(
      email: email,
      password: password,
    );
    if (!authRes.isAuthenticated || authRes.user == null) {
      return authRes;
    }
    if (authRes.user!.id != ws.cloudUserId) {
      return const CloudAuthResult(
        status: CloudAuthStatus.invalidCredentials,
        message:
            'That account does not own this workspace. Sign in with the owning doctor account.',
      );
    }
    await pinService.resetPinAfterCloudReauth(
      workspaceId: ws.workspaceId,
      cloudReauthVerified: true,
      newPin: newPin,
    );
    await _refreshPinState(ws.workspaceId);
    _recordActivityAndRestartTimer();
    _setState(AppStartupState.ready);
    return authRes;
  }

  Future<void> refreshPinSettings() async {
    final ws = _activeWorkspace;
    if (ws == null) return;
    await _refreshPinState(ws.workspaceId);
    _recordActivityAndRestartTimer();
    notifyListeners();
  }

  /// Switches to another locally initialized workspace. Closes the previous
  /// database before opening the next so records never mix.
  Future<void> switchWorkspace(String workspaceId) async {
    final target = registry.findById(workspaceId);
    if (target == null) {
      throw StateError('Workspace $workspaceId not found locally.');
    }
    await registry.setActiveWorkspace(target.workspaceId);
    if (target.needsRestore) {
      await _closeCurrentDatabase();
      _activeWorkspace = target;
      _pendingRestoreWorkspace = CloudWorkspaceSummary(
        workspaceId: target.workspaceId,
        name: target.name,
        mode: 'SINGLE_DOCTOR',
        syncRevision: 0,
      );
      _setState(AppStartupState.restoreRequired);
      return;
    }
    await _activateAndGateWorkspace(target);
  }

  /// Signs out from Supabase Auth while preserving ALL local workspace data.
  Future<void> signOutCloud() async {
    await cloudAuth.signOut();
    _statusMessage = null;
    if (_state == AppStartupState.restoreRequired) {
      // Do not leave a half-stubbed restore workspace active.
      await registry.clearActiveWorkspace();
      _activeWorkspace = null;
      _pendingRestoreWorkspace = null;
      _setState(AppStartupState.welcome);
      return;
    }
    notifyListeners();
  }

  DatabaseOpener get databaseOpener => _openDatabase;
  Future<void> Function(WisteriaDatabase db) get catalogSyncer => _syncCatalog;

  /// Refreshes the cached active workspace record from [registry] after linking
  /// an offline workspace to a cloud account.
  void reloadActiveWorkspaceRecord() {
    final active = registry.activeWorkspace;
    if (active != null) {
      _activeWorkspace = active;
    }
    if (!_isDisposed) notifyListeners();
  }

  /// Opens a freshly restored workspace after `WorkspaceRestorationEngine`
  /// verified DB integrity and offers device-specific PIN setup before opening
  /// the dashboard. Never copies another device's PIN.
  Future<void> completeRestorationAndOfferPin(String workspaceId) async {
    final ws = registry.findById(workspaceId);
    if (ws == null || ws.needsRestore) {
      throw StateError('Workspace restoration has not been verified complete.');
    }
    final storageDir = await registry.resolveStorageBaseDirectory(ws);
    await _closeCurrentDatabase();
    final db = await _openDatabase(ws.dbName);
    await _syncCatalog(db);
    _activeWorkspace = ws;
    _database = db;
    _storageRoot = storageDir;
    _pendingRestoreWorkspace = null;
    await _refreshPinState(ws.workspaceId);
    _setState(AppStartupState.pinSetup);
  }

  /// Updates inactivity timestamp for automatic PIN locking.
  void recordUserActivity() {
    _lastActivity = DateTime.now();
  }

  Future<void> _activateAndGateWorkspace(WorkspaceRecord ws) async {
    final storageDir = await registry.resolveStorageBaseDirectory(ws);
    final shouldReopen =
        _activeWorkspace?.workspaceId != ws.workspaceId || _database == null;
    if (shouldReopen) {
      await _closeCurrentDatabase();
      final db = await _openDatabase(ws.dbName);
      await _ensureLocalWorkspaceRow(
        db,
        workspaceId: ws.workspaceId,
        name: ws.name,
        mode: ws.isCloudLinked ? 'CLOUD' : 'OFFLINE',
        cloudWorkspaceId: ws.isCloudLinked ? ws.workspaceId : null,
        cloudUserId: ws.cloudUserId,
      );
      await _syncCatalog(db);
      _database = db;
    }
    _activeWorkspace = ws;
    _storageRoot = storageDir;
    _pendingRestoreWorkspace = null;
    await _refreshPinState(ws.workspaceId);
    if (_pinEnabledForActive) {
      _autoLockTimer?.cancel();
      _setState(AppStartupState.pinLocked);
    } else {
      _setState(AppStartupState.ready);
    }
  }

  Future<void> _setActiveDatabase(
    WorkspaceRecord ws,
    WisteriaDatabase db,
  ) async {
    if (_database != db) {
      await _closeCurrentDatabase();
    }
    _activeWorkspace = ws;
    _database = db;
    _storageRoot = await registry.resolveStorageBaseDirectory(ws);
  }

  Future<void> _closeCurrentDatabase() async {
    final prev = _database;
    _database = null;
    _storageRoot = null;
    if (prev != null) {
      await prev.close();
    }
  }

  Future<void> _refreshPinState(String workspaceId) async {
    _pinEnabledForActive = await pinService.isPinEnabled(workspaceId);
    _autoLockMinutes = await pinService.getAutoLockMinutes(workspaceId);
  }

  void _recordActivityAndRestartTimer() {
    _lastActivity = DateTime.now();
    _autoLockTimer?.cancel();
    if (!_pinEnabledForActive || _autoLockMinutes <= 0) return;
    _autoLockTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (_isDisposed || _state != AppStartupState.ready || !_pinEnabledForActive) {
        return;
      }
      final elapsed = DateTime.now().difference(_lastActivity);
      if (elapsed >= Duration(minutes: _autoLockMinutes)) {
        lockNow();
      }
    });
  }

  Future<bool> _databaseHasClinicalData(WisteriaDatabase db) async {
    for (final table in ['doctor_profiles', 'patients', 'examinations']) {
      try {
        final row = await db
            .customSelect('SELECT COUNT(*) AS c FROM $table')
            .getSingle();
        if (row.read<int>('c') > 0) return true;
      } catch (_) {}
    }
    return false;
  }

  Future<String> _readOrCreateLocalWorkspaceId(
    WisteriaDatabase db, {
    required String defaultName,
    required String mode,
  }) async {
    final active = await db
        .customSelect(
          'SELECT id FROM local_workspaces WHERE is_active = 1 LIMIT 1',
        )
        .getSingleOrNull();
    if (active != null) return active.read<String>('id');
    final anyRow = await db
        .customSelect('SELECT id FROM local_workspaces LIMIT 1')
        .getSingleOrNull();
    if (anyRow != null) {
      final id = anyRow.read<String>('id');
      await db.customStatement(
        'UPDATE local_workspaces SET is_active = 1 WHERE id = ?',
        [id],
      );
      return id;
    }
    final id = _uuid.v4();
    await _ensureLocalWorkspaceRow(
      db,
      workspaceId: id,
      name: defaultName,
      mode: mode,
    );
    return id;
  }

  Future<String> _readLegacyDoctorClinicLabel(WisteriaDatabase db) async {
    try {
      final row = await db
          .customSelect(
            'SELECT doctor_name, clinic_name FROM doctor_profiles LIMIT 1',
          )
          .getSingleOrNull();
      if (row != null) {
        final clinic = row.readNullable<String>('clinic_name')?.trim();
        if (clinic != null && clinic.isNotEmpty) return clinic;
        final doc = row.read<String>('doctor_name').trim();
        if (doc.isNotEmpty) return doc;
      }
    } catch (_) {}
    return 'Legacy Local Workspace';
  }

  Future<void> _ensureLocalWorkspaceRow(
    WisteriaDatabase db, {
    required String workspaceId,
    required String name,
    required String mode,
    String? cloudWorkspaceId,
    String? cloudUserId,
  }) async {
    final nowSeconds = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    await db.customStatement('UPDATE local_workspaces SET is_active = 0');
    final existing = await db
        .customSelect(
          'SELECT id FROM local_workspaces WHERE id = ? LIMIT 1',
          variables: [Variable.withString(workspaceId)],
        )
        .getSingleOrNull();
    if (existing == null) {
      await db.customStatement(
        '''
        INSERT INTO local_workspaces (
          id, name, mode, cloud_workspace_id, cloud_user_id, is_active, created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, 1, ?, ?)
        ''',
        [workspaceId, name, mode, cloudWorkspaceId, cloudUserId, nowSeconds, nowSeconds],
      );
    } else {
      await db.customStatement(
        '''
        UPDATE local_workspaces
        SET name = ?, mode = ?, cloud_workspace_id = ?, cloud_user_id = ?, is_active = 1, updated_at = ?
        WHERE id = ?
        ''',
        [name, mode, cloudWorkspaceId, cloudUserId, nowSeconds, workspaceId],
      );
    }
    await db.customStatement(
      '''
      INSERT OR REPLACE INTO sync_metadata (key, workspace_id, value, updated_at)
      VALUES ('active_workspace_id', ?, ?, ?)
      ''',
      [workspaceId, workspaceId, nowSeconds],
    );
  }

  Future<void> _persistCloudDraft(
    String userId,
    DoctorOnboardingDraft draft,
  ) => _secureStore.write(
    '$_cloudDraftPrefix$userId',
    jsonEncode(draft.toJson()),
  );

  Future<DoctorOnboardingDraft?> _loadCloudDraft(String userId) async {
    final raw = await _secureStore.read('$_cloudDraftPrefix$userId');
    if (raw == null || raw.isEmpty) return null;
    try {
      return DoctorOnboardingDraft.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _clearCloudDraft(String userId) =>
      _secureStore.delete('$_cloudDraftPrefix$userId');

  String _workspaceNameFromDraft(DoctorOnboardingDraft draft) {
    final clinic = draft.clinicName.trim();
    if (clinic.isNotEmpty) return clinic;
    final doc = draft.doctorName.trim();
    if (doc.isNotEmpty) return '$doc Workspace';
    return 'Wisteria Workspace';
  }

  String? _emptyToNull(String raw) {
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  void _setState(AppStartupState next) {
    _state = next;
    if (!_isDisposed) notifyListeners();
  }

  @override
  void dispose() {
    _isDisposed = true;
    _autoLockTimer?.cancel();
    unawaited(_closeCurrentDatabase());
    super.dispose();
  }
}
