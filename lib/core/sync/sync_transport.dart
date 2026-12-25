import 'dart:io';

import 'package:supabase_flutter/supabase_flutter.dart';

enum SyncRpcErrorKind {
  authExpired,
  unauthorized,
  deviceRevoked,
  networkError,
  validationError,
  serverError,
}

/// Classified error raised by [CloudSyncTransport] so the sync engine can
/// distinguish retryable network blips from terminal auth/device/validation
/// failures without ever leaking credentials or raw tokens.
class SyncRpcException implements Exception {
  final SyncRpcErrorKind kind;
  final String message;
  final String? code;

  const SyncRpcException({
    required this.kind,
    required this.message,
    this.code,
  });

  bool get isTransient =>
      kind == SyncRpcErrorKind.networkError ||
      kind == SyncRpcErrorKind.serverError;

  @override
  String toString() => 'SyncRpcException(${kind.name}): $message';
}

/// Single change entry returned by `public.fetch_workspace_changes`.
class RemoteSyncChange {
  final int revision;
  final int seqInRevision;
  final String entityType;
  final String entityId;
  final String operation;
  final int serverVersion;
  final Map<String, dynamic> payload;
  final String? actorUserId;
  final String? actorDeviceId;
  final DateTime? occurredAt;

  const RemoteSyncChange({
    required this.revision,
    required this.seqInRevision,
    required this.entityType,
    required this.entityId,
    required this.operation,
    required this.serverVersion,
    required this.payload,
    this.actorUserId,
    this.actorDeviceId,
    this.occurredAt,
  });

  factory RemoteSyncChange.fromMap(Map<String, dynamic> map) {
    final rawPayload = map['payload'];
    return RemoteSyncChange(
      revision: (map['revision'] as num).toInt(),
      seqInRevision: (map['seq_in_revision'] as num).toInt(),
      entityType: map['entity_type'] as String,
      entityId: map['entity_id'] as String,
      operation: (map['operation'] as String).toUpperCase(),
      serverVersion: (map['server_version'] as num).toInt(),
      payload: rawPayload is Map
          ? Map<String, dynamic>.from(rawPayload)
          : const <String, dynamic>{},
      actorUserId: map['actor_user_id'] as String?,
      actorDeviceId: map['actor_device_id'] as String?,
      occurredAt: DateTime.tryParse(map['occurred_at'] as String? ?? ''),
    );
  }
}

class FetchChangesPage {
  final String workspaceId;
  final int workspaceRevision;
  final List<RemoteSyncChange> changes;
  final bool hasMore;
  final int nextRevision;
  final int nextSeq;

  const FetchChangesPage({
    required this.workspaceId,
    required this.workspaceRevision,
    required this.changes,
    required this.hasMore,
    required this.nextRevision,
    required this.nextSeq,
  });

  factory FetchChangesPage.fromMap(Map<String, dynamic> map) {
    final rawList = (map['changes'] as List<dynamic>? ?? const []);
    return FetchChangesPage(
      workspaceId: map['workspace_id'] as String,
      workspaceRevision: (map['workspace_revision'] as num?)?.toInt() ?? 0,
      changes: rawList
          .map(
            (e) => RemoteSyncChange.fromMap(Map<String, dynamic>.from(e as Map)),
          )
          .toList(),
      hasMore: (map['has_more'] as bool?) ?? false,
      nextRevision: (map['next_revision'] as num?)?.toInt() ?? 0,
      nextSeq: (map['next_seq'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Typed transport over the deployed Wisteria Phase 3 Supabase RPCs.
/// Zero direct table writes; zero dynamic SQL; zero Realtime subscriptions.
abstract class CloudSyncTransport {
  Future<FetchChangesPage> fetchWorkspaceChanges({
    required String workspaceId,
    required int afterRevision,
    required int afterSeq,
    int limit = 200,
  });

  Future<Map<String, dynamic>> createRecord({
    required String workspaceId,
    required String deviceId,
    required String mutationId,
    required String entityType,
    required Map<String, dynamic> record,
  });

  Future<Map<String, dynamic>> updateRecord({
    required String workspaceId,
    required String deviceId,
    required String mutationId,
    required String entityType,
    required String entityId,
    required int expectedVersion,
    required Map<String, dynamic> patch,
  });

  Future<Map<String, dynamic>> archiveOrDeleteRecord({
    required String workspaceId,
    required String deviceId,
    required String mutationId,
    required String entityType,
    required String entityId,
    required int expectedVersion,
    required String action,
  });

  Future<Map<String, dynamic>> finalizeExaminationBundle({
    required String workspaceId,
    required String deviceId,
    required String mutationId,
    required String examinationId,
    required int expectedExamVersion,
    String? finalNotes,
    Map<String, dynamic>? doctorReview,
    Map<String, dynamic>? finalReport,
  });
}

/// Production [CloudSyncTransport] calling deployed PostgreSQL RPC functions
/// through the authenticated `Supabase.instance.client`.
class SupabaseCloudSyncTransport implements CloudSyncTransport {
  const SupabaseCloudSyncTransport();

  SupabaseClient get _client => Supabase.instance.client;

  @override
  Future<FetchChangesPage> fetchWorkspaceChanges({
    required String workspaceId,
    required int afterRevision,
    required int afterSeq,
    int limit = 200,
  }) async {
    final map = await _callRpc('fetch_workspace_changes', {
      'p_workspace_id': workspaceId,
      'p_after_revision': afterRevision,
      'p_after_seq': afterSeq,
      'p_limit': limit,
    });
    return FetchChangesPage.fromMap(map);
  }

  @override
  Future<Map<String, dynamic>> createRecord({
    required String workspaceId,
    required String deviceId,
    required String mutationId,
    required String entityType,
    required Map<String, dynamic> record,
  }) => _callRpc('sync_create_record', {
    'p_workspace_id': workspaceId,
    'p_device_id': deviceId,
    'p_mutation_id': mutationId,
    'p_entity_type': entityType,
    'p_record': record,
  });

  @override
  Future<Map<String, dynamic>> updateRecord({
    required String workspaceId,
    required String deviceId,
    required String mutationId,
    required String entityType,
    required String entityId,
    required int expectedVersion,
    required Map<String, dynamic> patch,
  }) => _callRpc('sync_update_record', {
    'p_workspace_id': workspaceId,
    'p_device_id': deviceId,
    'p_mutation_id': mutationId,
    'p_entity_type': entityType,
    'p_entity_id': entityId,
    'p_expected_version': expectedVersion,
    'p_patch': patch,
  });

  @override
  Future<Map<String, dynamic>> archiveOrDeleteRecord({
    required String workspaceId,
    required String deviceId,
    required String mutationId,
    required String entityType,
    required String entityId,
    required int expectedVersion,
    required String action,
  }) => _callRpc('sync_archive_or_delete_record', {
    'p_workspace_id': workspaceId,
    'p_device_id': deviceId,
    'p_mutation_id': mutationId,
    'p_entity_type': entityType,
    'p_entity_id': entityId,
    'p_expected_version': expectedVersion,
    'p_action': action,
  });

  @override
  Future<Map<String, dynamic>> finalizeExaminationBundle({
    required String workspaceId,
    required String deviceId,
    required String mutationId,
    required String examinationId,
    required int expectedExamVersion,
    String? finalNotes,
    Map<String, dynamic>? doctorReview,
    Map<String, dynamic>? finalReport,
  }) => _callRpc('finalize_examination_bundle', {
    'p_workspace_id': workspaceId,
    'p_device_id': deviceId,
    'p_mutation_id': mutationId,
    'p_examination_id': examinationId,
    'p_expected_exam_version': expectedExamVersion,
    'p_final_notes': finalNotes,
    'p_doctor_review': doctorReview,
    'p_final_report': finalReport,
  });

  Future<Map<String, dynamic>> _callRpc(
    String name,
    Map<String, dynamic> params,
  ) async {
    try {
      final res = await _client.rpc(name, params: params);
      if (res is Map) {
        return Map<String, dynamic>.from(res);
      }
      throw SyncRpcException(
        kind: SyncRpcErrorKind.serverError,
        message: 'Unexpected response format from $name.',
      );
    } on SyncRpcException {
      rethrow;
    } on AuthException catch (e) {
      throw SyncRpcException(
        kind: SyncRpcErrorKind.authExpired,
        code: e.code,
        message: 'Your cloud session expired or is invalid. Please sign in again.',
      );
    } on PostgrestException catch (e) {
      throw _classifyPostgrest(e);
    } on SocketException {
      throw const SyncRpcException(
        kind: SyncRpcErrorKind.networkError,
        message: 'Network unavailable. Pending changes were kept safely on this device.',
      );
    } catch (e) {
      final msg = e.toString().toLowerCase();
      if (msg.contains('socket') ||
          msg.contains('failed host lookup') ||
          msg.contains('connection') ||
          msg.contains('timed out')) {
        throw const SyncRpcException(
          kind: SyncRpcErrorKind.networkError,
          message: 'Connection interrupted. Pending changes remain queued.',
        );
      }
      if (msg.contains('jwt') || msg.contains('401')) {
        throw const SyncRpcException(
          kind: SyncRpcErrorKind.authExpired,
          message: 'Your cloud session expired. Please re-authenticate.',
        );
      }
      throw SyncRpcException(
        kind: SyncRpcErrorKind.serverError,
        message: 'Cloud operation failed (${e.runtimeType}).',
      );
    }
  }

  SyncRpcException _classifyPostgrest(PostgrestException e) {
    final lower = e.message.toLowerCase();
    final code = e.code ?? '';
    if (code == '42501') {
      if (lower.contains('device')) {
        return SyncRpcException(
          kind: SyncRpcErrorKind.deviceRevoked,
          code: code,
          message:
              'This workstation is no longer an active registered device for the workspace.',
        );
      }
      return SyncRpcException(
        kind: SyncRpcErrorKind.unauthorized,
        code: code,
        message: 'Not authorized for this workspace. Verify your cloud account.',
      );
    }
    if (lower.contains('jwt') || code == 'PGRST301') {
      return SyncRpcException(
        kind: SyncRpcErrorKind.authExpired,
        code: code,
        message: 'Your cloud session expired. Please re-authenticate.',
      );
    }
    if (code.startsWith('22') || code.startsWith('23')) {
      return SyncRpcException(
        kind: SyncRpcErrorKind.validationError,
        code: code,
        message: e.message,
      );
    }
    if (code.startsWith('5')) {
      return SyncRpcException(
        kind: SyncRpcErrorKind.serverError,
        code: code,
        message: e.message,
      );
    }
    return SyncRpcException(
      kind: SyncRpcErrorKind.serverError,
      code: code,
      message: e.message,
    );
  }
}
