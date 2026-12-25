import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../database/database.dart';

enum WorkspaceMode { offline, cloud }

/// Persisted metadata for an isolated local Wisteria workspace.
class WorkspaceRecord {
  final String workspaceId;
  final String name;
  final WorkspaceMode mode;

  /// Drift database name (`'wisteria_v2'` for legacy installs;
  /// `'wisteria_<workspaceId>'` for newly isolated workspaces).
  final String dbName;

  /// Relative storage root under `<AppSupport>/Wisteria/` (`null` for legacy
  /// installs so existing files remain untouched).
  final String? storageSubdir;

  final String? cloudUserId;
  final String? cloudEmail;
  final bool onboardingCompleted;
  final bool needsRestore;
  final bool isLegacy;
  final DateTime createdAt;
  final DateTime updatedAt;

  const WorkspaceRecord({
    required this.workspaceId,
    required this.name,
    required this.mode,
    required this.dbName,
    this.storageSubdir,
    this.cloudUserId,
    this.cloudEmail,
    required this.onboardingCompleted,
    required this.needsRestore,
    this.isLegacy = false,
    required this.createdAt,
    required this.updatedAt,
  });

  bool get isCloudLinked =>
      mode == WorkspaceMode.cloud && cloudUserId != null && cloudUserId!.isNotEmpty;

  WorkspaceRecord copyWith({
    String? name,
    WorkspaceMode? mode,
    String? cloudUserId,
    bool clearCloudUser = false,
    String? cloudEmail,
    bool clearCloudEmail = false,
    bool? onboardingCompleted,
    bool? needsRestore,
    DateTime? updatedAt,
  }) {
    return WorkspaceRecord(
      workspaceId: workspaceId,
      name: name ?? this.name,
      mode: mode ?? this.mode,
      dbName: dbName,
      storageSubdir: storageSubdir,
      cloudUserId: clearCloudUser ? null : (cloudUserId ?? this.cloudUserId),
      cloudEmail: clearCloudEmail ? null : (cloudEmail ?? this.cloudEmail),
      onboardingCompleted: onboardingCompleted ?? this.onboardingCompleted,
      needsRestore: needsRestore ?? this.needsRestore,
      isLegacy: isLegacy,
      createdAt: createdAt,
      updatedAt: updatedAt ?? DateTime.now().toUtc(),
    );
  }

  Map<String, dynamic> toJson() => {
    'workspaceId': workspaceId,
    'name': name,
    'mode': mode.name,
    'dbName': dbName,
    'storageSubdir': storageSubdir,
    'cloudUserId': cloudUserId,
    'cloudEmail': cloudEmail,
    'onboardingCompleted': onboardingCompleted,
    'needsRestore': needsRestore,
    'isLegacy': isLegacy,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
  };

  factory WorkspaceRecord.fromJson(Map<String, dynamic> json) {
    final modeStr = (json['mode'] as String?) ?? 'offline';
    return WorkspaceRecord(
      workspaceId: json['workspaceId'] as String,
      name: (json['name'] as String?) ?? 'Local Workspace',
      mode: modeStr == 'cloud' ? WorkspaceMode.cloud : WorkspaceMode.offline,
      dbName:
          (json['dbName'] as String?) ?? WisteriaDatabase.defaultDatabaseName,
      storageSubdir: json['storageSubdir'] as String?,
      cloudUserId: json['cloudUserId'] as String?,
      cloudEmail: json['cloudEmail'] as String?,
      onboardingCompleted: (json['onboardingCompleted'] as bool?) ?? false,
      needsRestore: (json['needsRestore'] as bool?) ?? false,
      isLegacy: (json['isLegacy'] as bool?) ?? false,
      createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '') ??
          DateTime.now().toUtc(),
      updatedAt: DateTime.tryParse(json['updatedAt'] as String? ?? '') ??
          DateTime.now().toUtc(),
    );
  }
}

/// Manages local device workspace metadata, active workspace selection, device
/// UUID identity, and automatic recognition of legacy `wisteria_v2` installs.
class WorkspaceRegistry {
  static const String _registryFileName = 'workspaces_registry.json';
  static const _uuid = Uuid();

  final Directory? appSupportRoot;
  final Directory? documentsRoot;

  String? _deviceId;
  String? _activeWorkspaceId;
  final List<WorkspaceRecord> _workspaces = [];

  WorkspaceRegistry({
    this.appSupportRoot,
    this.documentsRoot,
  });

  String get deviceId => _deviceId ??= _uuid.v4();
  String? get activeWorkspaceId => _activeWorkspaceId;
  List<WorkspaceRecord> get workspaces => List.unmodifiable(_workspaces);

  WorkspaceRecord? get activeWorkspace {
    final id = _activeWorkspaceId;
    if (id == null) return null;
    for (final w in _workspaces) {
      if (w.workspaceId == id) return w;
    }
    return null;
  }

  WorkspaceRecord? findById(String workspaceId) {
    for (final w in _workspaces) {
      if (w.workspaceId == workspaceId) return w;
    }
    return null;
  }

  WorkspaceRecord? findByCloudWorkspace({
    required String cloudUserId,
    required String workspaceId,
  }) {
    for (final w in _workspaces) {
      if (w.workspaceId == workspaceId && w.cloudUserId == cloudUserId) {
        return w;
      }
    }
    return null;
  }

  List<WorkspaceRecord> workspacesForCloudUser(String cloudUserId) =>
      _workspaces.where((w) => w.cloudUserId == cloudUserId).toList();

  Future<File> _registryFile() async {
    final base = appSupportRoot ?? await getApplicationSupportDirectory();
    final dir = Directory(p.join(base.path, 'Wisteria'));
    await dir.create(recursive: true);
    return File(p.join(dir.path, _registryFileName));
  }

  /// Resolves the root folder for a workspace's files & WisChat persistence.
  /// Legacy installs keep their exact existing root (`<AppSupport>`).
  /// New isolated workspaces store under `<AppSupport>/Wisteria/workspaces/<id>`.
  Future<Directory> resolveStorageBaseDirectory(WorkspaceRecord record) async {
    final base = appSupportRoot ?? await getApplicationSupportDirectory();
    if (record.storageSubdir == null || record.storageSubdir!.isEmpty) {
      return base;
    }
    final dir = Directory(p.join(base.path, 'Wisteria', record.storageSubdir!));
    await dir.create(recursive: true);
    return dir;
  }

  Future<void> load() async {
    final file = await _registryFile();
    if (!await file.exists()) {
      _deviceId = _uuid.v4();
      _activeWorkspaceId = null;
      _workspaces.clear();
      return;
    }
    try {
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return;
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      _deviceId = (decoded['deviceId'] as String?) ?? _uuid.v4();
      _activeWorkspaceId = decoded['activeWorkspaceId'] as String?;
      _workspaces
        ..clear()
        ..addAll(
          ((decoded['workspaces'] as List?) ?? const [])
              .cast<Map<String, dynamic>>()
              .map(WorkspaceRecord.fromJson),
        );
    } catch (_) {
      // Do not overwrite a potentially recoverable registry file silently.
      _deviceId ??= _uuid.v4();
    }
  }

  Future<void> save() async {
    final file = await _registryFile();
    final payload = jsonEncode({
      'deviceId': deviceId,
      'activeWorkspaceId': _activeWorkspaceId,
      'workspaces': _workspaces.map((w) => w.toJson()).toList(),
    });
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(payload, flush: true);
    await tmp.rename(file.path);
  }

  /// Checks whether a legacy `wisteria_v2.sqlite` database file exists on disk.
  Future<bool> legacyDatabaseFileExists() async {
    final docs = documentsRoot ?? await getApplicationDocumentsDirectory();
    final legacyFile = File(
      p.join(docs.path, '${WisteriaDatabase.defaultDatabaseName}.sqlite'),
    );
    return await legacyFile.exists() && await legacyFile.length() >= 100;
  }

  Future<WorkspaceRecord> registerLegacyOfflineWorkspace({
    required String workspaceId,
    String name = 'Legacy Local Workspace',
  }) async {
    final existing = findById(workspaceId);
    if (existing != null) {
      _activeWorkspaceId = existing.workspaceId;
      await save();
      return existing;
    }
    final now = DateTime.now().toUtc();
    final record = WorkspaceRecord(
      workspaceId: workspaceId,
      name: name,
      mode: WorkspaceMode.offline,
      dbName: WisteriaDatabase.defaultDatabaseName,
      storageSubdir: null,
      onboardingCompleted: true,
      needsRestore: false,
      isLegacy: true,
      createdAt: now,
      updatedAt: now,
    );
    _workspaces.add(record);
    _activeWorkspaceId = record.workspaceId;
    await save();
    return record;
  }

  Future<WorkspaceRecord> createOfflineWorkspace({
    required String name,
    String? workspaceId,
    bool onboardingCompleted = false,
  }) async {
    final id = workspaceId ?? _uuid.v4();
    final existing = findById(id);
    if (existing != null) {
      _activeWorkspaceId = existing.workspaceId;
      await save();
      return existing;
    }
    final now = DateTime.now().toUtc();
    final record = WorkspaceRecord(
      workspaceId: id,
      name: name.trim().isEmpty ? 'Local Workspace' : name.trim(),
      mode: WorkspaceMode.offline,
      dbName: 'wisteria_${id.replaceAll('-', '')}',
      storageSubdir: p.posix.join('workspaces', id),
      onboardingCompleted: onboardingCompleted,
      needsRestore: false,
      isLegacy: false,
      createdAt: now,
      updatedAt: now,
    );
    _workspaces.add(record);
    _activeWorkspaceId = record.workspaceId;
    await save();
    return record;
  }

  Future<WorkspaceRecord> upsertCloudWorkspace({
    required String workspaceId,
    required String cloudUserId,
    required String cloudEmail,
    required String name,
    required bool onboardingCompleted,
    required bool needsRestore,
  }) async {
    final now = DateTime.now().toUtc();
    final idx = _workspaces.indexWhere((w) => w.workspaceId == workspaceId);
    if (idx >= 0) {
      final updated = _workspaces[idx].copyWith(
        name: name,
        mode: WorkspaceMode.cloud,
        cloudUserId: cloudUserId,
        cloudEmail: cloudEmail,
        onboardingCompleted: onboardingCompleted,
        needsRestore: needsRestore,
        updatedAt: now,
      );
      _workspaces[idx] = updated;
      _activeWorkspaceId = updated.workspaceId;
      await save();
      return updated;
    }

    final record = WorkspaceRecord(
      workspaceId: workspaceId,
      name: name.trim().isEmpty ? 'Cloud Workspace' : name.trim(),
      mode: WorkspaceMode.cloud,
      dbName: 'wisteria_${workspaceId.replaceAll('-', '')}',
      storageSubdir: p.posix.join('workspaces', workspaceId),
      cloudUserId: cloudUserId,
      cloudEmail: cloudEmail,
      onboardingCompleted: onboardingCompleted,
      needsRestore: needsRestore,
      isLegacy: false,
      createdAt: now,
      updatedAt: now,
    );
    _workspaces.add(record);
    _activeWorkspaceId = record.workspaceId;
    await save();
    return record;
  }

  Future<void> markOnboardingCompleted(
    String workspaceId, {
    String? name,
  }) async {
    final idx = _workspaces.indexWhere((w) => w.workspaceId == workspaceId);
    if (idx < 0) return;
    _workspaces[idx] = _workspaces[idx].copyWith(
      name: name,
      onboardingCompleted: true,
      updatedAt: DateTime.now().toUtc(),
    );
    await save();
  }

  Future<void> setActiveWorkspace(String workspaceId) async {
    if (findById(workspaceId) == null) {
      throw StateError('Workspace $workspaceId is not registered locally.');
    }
    _activeWorkspaceId = workspaceId;
    await save();
  }

  Future<void> clearActiveWorkspace() async {
    _activeWorkspaceId = null;
    await save();
  }
}
