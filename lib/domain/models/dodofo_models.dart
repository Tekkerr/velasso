import 'package:flutter/foundation.dart';

@immutable
class DodofoConnectionStatus {
  const DodofoConnectionStatus({
    this.connected = false,
    this.accountLabel,
    this.autoSyncEnabled = true,
    this.lastSyncAt,
    this.lastSyncStatus,
    this.lastSyncError,
    this.lastImportedCount = 0,
    this.syncedCount = 0,
  });

  final bool connected;
  final String? accountLabel;
  final bool autoSyncEnabled;
  final DateTime? lastSyncAt;
  final String? lastSyncStatus;
  final String? lastSyncError;
  final int lastImportedCount;
  final int syncedCount;

  bool get needsReauth => lastSyncStatus == 'token_expired';

  DodofoConnectionStatus copyWith({
    bool? connected,
    String? accountLabel,
    bool? autoSyncEnabled,
    DateTime? lastSyncAt,
    String? lastSyncStatus,
    String? lastSyncError,
    int? lastImportedCount,
    int? syncedCount,
  }) {
    return DodofoConnectionStatus(
      connected: connected ?? this.connected,
      accountLabel: accountLabel ?? this.accountLabel,
      autoSyncEnabled: autoSyncEnabled ?? this.autoSyncEnabled,
      lastSyncAt: lastSyncAt ?? this.lastSyncAt,
      lastSyncStatus: lastSyncStatus ?? this.lastSyncStatus,
      lastSyncError: lastSyncError ?? this.lastSyncError,
      lastImportedCount: lastImportedCount ?? this.lastImportedCount,
      syncedCount: syncedCount ?? this.syncedCount,
    );
  }

  factory DodofoConnectionStatus.fromJson(Map<String, dynamic> json) {
    final rawLastSync = json['last_sync_at'] as String?;
    return DodofoConnectionStatus(
      connected: json['connected'] == true,
      accountLabel: json['account_label'] as String?,
      autoSyncEnabled: json['auto_sync_enabled'] != false,
      lastSyncAt:
          rawLastSync != null ? DateTime.tryParse(rawLastSync)?.toLocal() : null,
      lastSyncStatus: json['last_sync_status'] as String?,
      lastSyncError: json['last_sync_error'] as String?,
      lastImportedCount: (json['last_imported_count'] as num?)?.toInt() ?? 0,
      syncedCount: (json['synced_count'] as num?)?.toInt() ?? 0,
    );
  }
}

@immutable
class DodofoPendingActivity {
  const DodofoPendingActivity({
    required this.activityId,
    required this.name,
    required this.startedAt,
    required this.fileName,
  });

  final String activityId;
  final String name;
  final String startedAt;
  final String fileName;

  factory DodofoPendingActivity.fromJson(Map<String, dynamic> json) {
    final id = '${json['activity_id'] ?? ''}';
    final rawFileName = (json['file_name'] as String?)?.trim();
    return DodofoPendingActivity(
      activityId: id,
      name: (json['name'] as String?)?.trim() ?? '',
      startedAt: (json['started_at'] as String?)?.trim() ?? '',
      fileName:
          (rawFileName != null && rawFileName.isNotEmpty) ? rawFileName : 'dodofo_$id.gpx',
    );
  }
}

@immutable
class DodofoPendingResult {
  const DodofoPendingResult({
    required this.totalInWindow,
    required this.pending,
    required this.syncedCount,
  });

  final int totalInWindow;
  final List<DodofoPendingActivity> pending;
  final int syncedCount;
}

@immutable
class DodofoDownloadedTrack {
  const DodofoDownloadedTrack({
    required this.bytes,
    required this.fileName,
  });

  final Uint8List bytes;
  final String fileName;
}

@immutable
class DodofoSyncSummary {
  const DodofoSyncSummary({
    required this.totalFound,
    required this.importedCount,
    required this.duplicateCount,
    required this.skippedNoGpsCount,
    required this.failedCount,
    required this.rateLimitedRemaining,
    required this.claimedAreaM2,
    this.needsReauth = false,
    this.errorMessage,
    this.updatedStatus,
  });

  final int totalFound;
  final int importedCount;
  final int duplicateCount;
  final int skippedNoGpsCount;
  final int failedCount;
  final int rateLimitedRemaining;
  final double claimedAreaM2;
  final bool needsReauth;
  final String? errorMessage;
  final DodofoConnectionStatus? updatedStatus;
}

class DodofoTokenExpiredException implements Exception {
  const DodofoTokenExpiredException([
    this.message = 'Сессия Dodofo истекла. Подключите аккаунт повторно.',
  ]);

  final String message;

  @override
  String toString() => message;
}

class DodofoCaptchaRequiredException implements Exception {
  const DodofoCaptchaRequiredException({
    required this.captchaToken,
    required this.captchaQuestion,
    this.message = 'Dodofo требует подтверждение защиты от роботов.',
  });

  final String captchaToken;
  final String captchaQuestion;
  final String message;

  @override
  String toString() => message;
}
