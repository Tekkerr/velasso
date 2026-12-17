import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:velasso/data/repositories/velasso_repository.dart';
import 'package:velasso/data/services/supabase_service.dart';
import 'package:velasso/domain/models/loop_capture_result.dart';
import 'package:velasso/domain/models/onelap_models.dart';
import 'package:velasso/domain/models/parsed_ride.dart';
import 'package:velasso/domain/models/territory_models.dart';

class _FakeSupabaseService extends SupabaseService {
  _FakeSupabaseService({
    required this.pendingResult,
    required this.bytesByFileKey,
    this.pendingException,
    this.submitHandler,
  });

  final OnelapPendingResult pendingResult;
  final Map<String, Uint8List> bytesByFileKey;
  final Object? pendingException;
  final RideSubmissionResult Function(ParsedRide ride)? submitHandler;

  final List<String> markedKeys = <String>[];
  int? lastMarkedImportedCount;
  String? lastMarkedStatus;
  String? lastMarkedError;
  int markSyncedCalls = 0;

  @override
  bool get isReady => true;

  @override
  User? get currentUser => const User(
        id: 'user-1',
        appMetadata: <String, dynamic>{},
        userMetadata: <String, dynamic>{},
        aud: 'authenticated',
        createdAt: '2026-12-17T00:00:00Z',
      );

  @override
  Future<OnelapPendingResult> fetchOnelapPendingActivities({
    int days = 14,
    bool includeSynced = false,
  }) async {
    if (pendingException != null) {
      throw pendingException!;
    }
    return pendingResult;
  }

  @override
  Future<Uint8List> downloadOnelapFitBytes({
    required String fileKey,
    int days = 14,
  }) async {
    return bytesByFileKey[fileKey] ?? Uint8List(0);
  }

  @override
  Future<String?> uploadRawRideFile({
    required Uint8List bytes,
    required String fileHash,
    required String extension,
  }) async {
    return 'user-1/$fileHash.$extension';
  }

  @override
  Future<RideSubmissionResult> submitRideAndClaimTerritory({
    required ParsedRide ride,
    required LoopCaptureResult loopResult,
    String? storagePath,
  }) async {
    if (submitHandler != null) {
      return submitHandler!(ride);
    }
    return RideClaimed(
      rideId: 'ride-${ride.fileHash.substring(0, 6)}',
      capturedAreaM2: 12000,
      pendingAreaM2: 0,
      stolenAreaM2: 0,
      totalAreaM2: 12000,
      effectiveGainM2: 12000,
    );
  }

  @override
  Future<OnelapConnectionStatus> markOnelapSynced({
    required List<String> fileKeys,
    required int importedCount,
    String status = 'ok',
    String? errorMessage,
  }) async {
    markSyncedCalls++;
    markedKeys.addAll(fileKeys);
    lastMarkedImportedCount = importedCount;
    lastMarkedStatus = status;
    lastMarkedError = errorMessage;
    return OnelapConnectionStatus(
      connected: true,
      accountLabel: 'rider@example.com',
      autoSyncEnabled: true,
      lastSyncAt: DateTime.utc(2026, 12, 17, 15, 0),
      lastSyncStatus: status,
      lastSyncError: errorMessage,
      lastImportedCount: importedCount,
      syncedCount: markedKeys.length,
    );
  }
}

Uint8List _sampleGpxBytes(String name) {
  final xml = '''
<?xml version="1.0" encoding="UTF-8"?>
<gpx version="1.1" creator="VelassoTest">
  <trk>
    <name>$name</name>
    <trkseg>
      <trkpt lat="54.7350" lon="55.9580"><time>2026-12-17T08:00:00Z</time></trkpt>
      <trkpt lat="54.7390" lon="55.9580"><time>2026-12-17T08:02:00Z</time></trkpt>
      <trkpt lat="54.7390" lon="55.9640"><time>2026-12-17T08:04:00Z</time></trkpt>
      <trkpt lat="54.7350" lon="55.9640"><time>2026-12-17T08:06:00Z</time></trkpt>
      <trkpt lat="54.7352" lon="55.9582"><time>2026-12-17T08:08:00Z</time></trkpt>
    </trkseg>
  </trk>
</gpx>
''';
  return Uint8List.fromList(utf8.encode(xml));
}

void main() {
  test('OnelapConnectionStatus.fromJson parses disconnected, active and expired states', () {
    final disconnected = OnelapConnectionStatus.fromJson(<String, dynamic>{
      'connected': false,
    });
    expect(disconnected.connected, isFalse);
    expect(disconnected.needsReauth, isFalse);

    final active = OnelapConnectionStatus.fromJson(<String, dynamic>{
      'connected': true,
      'account_label': 'velo@onelap.com',
      'region': '2',
      'auto_sync_enabled': true,
      'last_sync_at': '2026-12-17T12:30:00Z',
      'last_sync_status': 'ok',
      'last_imported_count': 2,
      'synced_count': 14,
    });
    expect(active.connected, isTrue);
    expect(active.accountLabel, 'velo@onelap.com');
    expect(active.region, '2');
    expect(active.needsReauth, isFalse);
    expect(active.syncedCount, 14);

    final expired = OnelapConnectionStatus.fromJson(<String, dynamic>{
      'connected': true,
      'last_sync_status': 'token_expired',
      'last_sync_error': 'Expired',
    });
    expect(expired.needsReauth, isTrue);
    expect(expired.lastSyncError, 'Expired');
  });

  test('syncOnelapRides handles empty pending list cleanly', () async {
    final service = _FakeSupabaseService(
      pendingResult: const OnelapPendingResult(
        totalInWindow: 3,
        pending: <OnelapPendingActivity>[],
        syncedCount: 3,
      ),
      bytesByFileKey: const <String, Uint8List>{},
    );
    final repo = VelassoRepository(supabaseService: service);

    final summary = await repo.syncOnelapRides(days: 14);
    expect(summary.totalFound, 0);
    expect(summary.importedCount, 0);
    expect(summary.needsReauth, isFalse);
    expect(service.markSyncedCalls, 1);
    expect(service.markedKeys, isEmpty);
    expect(service.lastMarkedStatus, 'ok');
  });

  test('syncOnelapRides skips invalid/no-GPS FIT files and marks them synced', () async {
    final service = _FakeSupabaseService(
      pendingResult: const OnelapPendingResult(
        totalInWindow: 1,
        pending: <OnelapPendingActivity>[
          OnelapPendingActivity(
            fileKey: 'indoor_trainer_01',
            fileName: 'indoor_trainer_01.fit',
            startedAtSec: 1797500000,
          ),
        ],
        syncedCount: 0,
      ),
      bytesByFileKey: <String, Uint8List>{
        'indoor_trainer_01': Uint8List.fromList(<int>[1, 2, 3]),
      },
    );
    final repo = VelassoRepository(supabaseService: service);

    final summary = await repo.syncOnelapRides(days: 14);
    expect(summary.totalFound, 1);
    expect(summary.skippedNoGpsCount, 1);
    expect(summary.importedCount, 0);
    expect(summary.failedCount, 0);
    expect(service.markedKeys, <String>['indoor_trainer_01']);
    expect(service.lastMarkedStatus, 'ok');
  });

  test('syncOnelapRides stops on daily rate limit and keeps remaining keys pending', () async {
    var calls = 0;
    final service = _FakeSupabaseService(
      pendingResult: const OnelapPendingResult(
        totalInWindow: 2,
        pending: <OnelapPendingActivity>[
          OnelapPendingActivity(
            fileKey: 'ride_1',
            fileName: 'ride_1.gpx',
            startedAtSec: 1797500000,
          ),
          OnelapPendingActivity(
            fileKey: 'ride_2',
            fileName: 'ride_2.gpx',
            startedAtSec: 1797400000,
          ),
        ],
        syncedCount: 0,
      ),
      bytesByFileKey: <String, Uint8List>{
        'ride_1': _sampleGpxBytes('Ride 1'),
        'ride_2': _sampleGpxBytes('Ride 2'),
      },
      submitHandler: (ride) {
        calls++;
        if (calls == 2) {
          throw Exception('Daily ride upload limit reached (max 30 rides per 24 hours)');
        }
        return const RideClaimed(
          rideId: 'r1',
          capturedAreaM2: 15000,
          pendingAreaM2: 0,
          stolenAreaM2: 0,
          totalAreaM2: 15000,
          effectiveGainM2: 15000,
        );
      },
    );
    final repo = VelassoRepository(supabaseService: service);

    final summary = await repo.syncOnelapRides(days: 14);
    expect(summary.importedCount, 1);
    expect(summary.rateLimitedRemaining, 1);
    expect(summary.claimedAreaM2, 15000);
    expect(service.markedKeys, <String>['ride_1']);
    expect(service.lastMarkedStatus, 'ok');
  });

  test('syncOnelapRides reports needsReauth on OnelapTokenExpiredException', () async {
    final service = _FakeSupabaseService(
      pendingResult: const OnelapPendingResult(
        totalInWindow: 0,
        pending: <OnelapPendingActivity>[],
        syncedCount: 0,
      ),
      bytesByFileKey: const <String, Uint8List>{},
      pendingException: const OnelapTokenExpiredException('Token expired'),
    );
    final repo = VelassoRepository(supabaseService: service);

    final summary = await repo.syncOnelapRides(days: 14);
    expect(summary.needsReauth, isTrue);
    expect(summary.errorMessage, 'Token expired');
  });
}
