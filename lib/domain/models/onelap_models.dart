import 'package:flutter/foundation.dart';

@immutable
class OnelapConnectionStatus {
  const OnelapConnectionStatus({
    this.connected = false,
    this.accountLabel,
    this.region,
    this.autoSyncEnabled = true,
    this.lastSyncAt,
    this.lastSyncStatus,
    this.lastSyncError,
    this.lastImportedCount = 0,
    this.syncedCount = 0,
  });

  final bool connected;
  final String? accountLabel;
  final String? region;
  final bool autoSyncEnabled;
  final DateTime? lastSyncAt;
  final String? lastSyncStatus;
  final String? lastSyncError;
  final int lastImportedCount;
  final int syncedCount;

  bool get needsReauth => lastSyncStatus == 'token_expired';

  OnelapConnectionStatus copyWith({
    bool? connected,
    String? accountLabel,
    String? region,
    bool? autoSyncEnabled,
    DateTime? lastSyncAt,
    String? lastSyncStatus,
    String? lastSyncError,
    int? lastImportedCount,
    int? syncedCount,
  }) {
    return OnelapConnectionStatus(
      connected: connected ?? this.connected,
      accountLabel: accountLabel ?? this.accountLabel,
      region: region ?? this.region,
      autoSyncEnabled: autoSyncEnabled ?? this.autoSyncEnabled,
      lastSyncAt: lastSyncAt ?? this.lastSyncAt,
      lastSyncStatus: lastSyncStatus ?? this.lastSyncStatus,
      lastSyncError: lastSyncError ?? this.lastSyncError,
      lastImportedCount: lastImportedCount ?? this.lastImportedCount,
      syncedCount: syncedCount ?? this.syncedCount,
    );
  }

  factory OnelapConnectionStatus.fromJson(Map<String, dynamic> json) {
    final rawLastSync = json['last_sync_at'] as String?;
    return OnelapConnectionStatus(
      connected: json['connected'] == true,
      accountLabel: json['account_label'] as String?,
      region: json['region'] as String?,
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
class OnelapPendingActivity {
  const OnelapPendingActivity({
    required this.fileKey,
    required this.fileName,
    required this.startedAtSec,
  });

  final String fileKey;
  final String fileName;
  final int startedAtSec;

  factory OnelapPendingActivity.fromJson(Map<String, dynamic> json) {
    final key = json['file_key'] as String? ?? '';
    final name = (json['file_name'] as String?)?.trim();
    return OnelapPendingActivity(
      fileKey: key,
      fileName: (name != null && name.isNotEmpty) ? name : '$key.fit',
      startedAtSec: (json['started_at_sec'] as num?)?.toInt() ?? 0,
    );
  }
}

@immutable
class OnelapPendingResult {
  const OnelapPendingResult({
    required this.totalInWindow,
    required this.pending,
    required this.syncedCount,
  });

  final int totalInWindow;
  final List<OnelapPendingActivity> pending;
  final int syncedCount;
}

@immutable
class OnelapSyncSummary {
  const OnelapSyncSummary({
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
  final OnelapConnectionStatus? updatedStatus;
}

class OnelapTokenExpiredException implements Exception {
  const OnelapTokenExpiredException([
    this.message = 'Сессия OnelapFit истекла. Подключите аккаунт повторно.',
  ]);

  final String message;

  @override
  String toString() => message;
}
