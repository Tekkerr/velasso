import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:velasso/data/repositories/velasso_repository.dart';
import 'package:velasso/data/services/supabase_service.dart';
import 'package:velasso/domain/models/dodofo_models.dart';
import 'package:velasso/domain/models/loop_capture_result.dart';
import 'package:velasso/domain/models/parsed_ride.dart';
import 'package:velasso/domain/models/territory_models.dart';

class _FakeDodofoSupabaseService extends SupabaseService {
  _FakeDodofoSupabaseService({
    required this.pendingResult,
    required this.tracksById,
    this.pendingException,
    this.submitHandler,
  });

  final DodofoPendingResult pendingResult;
  final Map<String, DodofoDownloadedTrack> tracksById;
  final Object? pendingException;
  final RideSubmissionResult Function(ParsedRide ride)? submitHandler;

  final List<String> markedIds = <String>[];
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
  Future<DodofoPendingResult> fetchDodofoPendingActivities({
    int days = 14,
    bool includeSynced = false,
  }) async {
    if (pendingException != null) {
      throw pendingException!;
    }
    return pendingResult;
  }

  @override
  Future<DodofoDownloadedTrack> downloadDodofoTrack({
    required String activityId,
    String? fallbackFileName,
  }) async {
    return tracksById[activityId] ??
        DodofoDownloadedTrack(
          bytes: Uint8List(0),
          fileName: fallbackFileName ?? 'dodofo_$activityId.gpx',
        );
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
  Future<DodofoConnectionStatus> markDodofoSynced({
    required List<String> activityIds,
    required int importedCount,
    String status = 'ok',
    String? errorMessage,
  }) async {
    markSyncedCalls++;
    markedIds.addAll(activityIds);
    lastMarkedImportedCount = importedCount;
    lastMarkedStatus = status;
    lastMarkedError = errorMessage;
    return DodofoConnectionStatus(
      connected: true,
      accountLabel: 'rider@dodofo.ru',
      autoSyncEnabled: true,
      lastSyncAt: DateTime.utc(2026, 12, 17, 16, 0),
      lastSyncStatus: status,
      lastSyncError: errorMessage,
      lastImportedCount: importedCount,
      syncedCount: markedIds.length,
    );
  }
}

Uint8List _sampleGpxBytes(String name) {
  final xml = '''
<?xml version="1.0" encoding="UTF-8"?>
<gpx version="1.1" creator="DodofoTest">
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
  test('DodofoConnectionStatus.fromJson parses disconnected, active and expired states', () {
    final disconnected = DodofoConnectionStatus.fromJson(<String, dynamic>{
      'connected': false,
    });
    expect(disconnected.connected, isFalse);
    expect(disconnected.needsReauth, isFalse);

    final active = DodofoConnectionStatus.fromJson(<String, dynamic>{
      'connected': true,
      'account_label': 'velo@dodofo.ru',
      'auto_sync_enabled': true,
      'last_sync_at': '2026-12-17T12:30:00Z',
      'last_sync_status': 'ok',
      'last_imported_count': 3,
      'synced_count': 9,
    });
    expect(active.connected, isTrue);
    expect(active.accountLabel, 'velo@dodofo.ru');
    expect(active.needsReauth, isFalse);
    expect(active.syncedCount, 9);

    final expired = DodofoConnectionStatus.fromJson(<String, dynamic>{
      'connected': true,
      'last_sync_status': 'token_expired',
      'last_sync_error': 'Session expired',
    });
    expect(expired.needsReauth, isTrue);
    expect(expired.lastSyncError, 'Session expired');
  });

  test('syncDodofoRides handles empty pending list cleanly', () async {
    final service = _FakeDodofoSupabaseService(
      pendingResult: const DodofoPendingResult(
        totalInWindow: 2,
        pending: <DodofoPendingActivity>[],
        syncedCount: 2,
      ),
      tracksById: const <String, DodofoDownloadedTrack>{},
    );
    final repo = VelassoRepository(supabaseService: service);

    final summary = await repo.syncDodofoRides(days: 14);
    expect(summary.totalFound, 0);
    expect(summary.importedCount, 0);
    expect(summary.needsReauth, isFalse);
    expect(service.markSyncedCalls, 1);
    expect(service.markedIds, isEmpty);
    expect(service.lastMarkedStatus, 'ok');
  });

  test('syncDodofoRides skips invalid/no-GPS track and marks it synced', () async {
    final service = _FakeDodofoSupabaseService(
      pendingResult: const DodofoPendingResult(
        totalInWindow: 1,
        pending: <DodofoPendingActivity>[
          DodofoPendingActivity(
            activityId: '101',
            name: 'Indoor Zwift',
            startedAt: '2026-12-17T08:00:00Z',
            fileName: 'dodofo_101.fit',
          ),
        ],
        syncedCount: 0,
      ),
      tracksById: <String, DodofoDownloadedTrack>{
        '101': DodofoDownloadedTrack(
          bytes: Uint8List.fromList(<int>[1, 2, 3]),
          fileName: 'dodofo_101.fit',
        ),
      },
    );
    final repo = VelassoRepository(supabaseService: service);

    final summary = await repo.syncDodofoRides(days: 14);
    expect(summary.totalFound, 1);
    expect(summary.skippedNoGpsCount, 1);
    expect(summary.importedCount, 0);
    expect(summary.failedCount, 0);
    expect(service.markedIds, <String>['101']);
    expect(service.lastMarkedStatus, 'ok');
  });

  test('syncDodofoRides stops on daily rate limit and keeps remaining IDs pending', () async {
    var calls = 0;
    final service = _FakeDodofoSupabaseService(
      pendingResult: const DodofoPendingResult(
        totalInWindow: 2,
        pending: <DodofoPendingActivity>[
          DodofoPendingActivity(
            activityId: '201',
            name: 'Morning Loop',
            startedAt: '2026-12-17T08:00:00Z',
            fileName: 'dodofo_201.gpx',
          ),
          DodofoPendingActivity(
            activityId: '202',
            name: 'Evening Loop',
            startedAt: '2026-12-16T18:00:00Z',
            fileName: 'dodofo_202.gpx',
          ),
        ],
        syncedCount: 0,
      ),
      tracksById: <String, DodofoDownloadedTrack>{
        '201': DodofoDownloadedTrack(
          bytes: _sampleGpxBytes('Morning Loop'),
          fileName: 'dodofo_201.gpx',
        ),
        '202': DodofoDownloadedTrack(
          bytes: _sampleGpxBytes('Evening Loop'),
          fileName: 'dodofo_202.gpx',
        ),
      },
      submitHandler: (ride) {
        calls++;
        if (calls == 2) {
          throw Exception('Daily ride upload limit reached (max 30 rides per 24 hours)');
        }
        return const RideClaimed(
          rideId: 'r201',
          capturedAreaM2: 14000,
          pendingAreaM2: 0,
          stolenAreaM2: 0,
          totalAreaM2: 14000,
          effectiveGainM2: 14000,
        );
      },
    );
    final repo = VelassoRepository(supabaseService: service);

    final summary = await repo.syncDodofoRides(days: 14);
    expect(summary.importedCount, 1);
    expect(summary.rateLimitedRemaining, 1);
    expect(summary.claimedAreaM2, 14000);
    expect(service.markedIds, <String>['201']);
    expect(service.lastMarkedStatus, 'ok');
  });

  test('syncDodofoRides reports needsReauth on DodofoTokenExpiredException', () async {
    final service = _FakeDodofoSupabaseService(
      pendingResult: const DodofoPendingResult(
        totalInWindow: 0,
        pending: <DodofoPendingActivity>[],
        syncedCount: 0,
      ),
      tracksById: const <String, DodofoDownloadedTrack>{},
      pendingException: const DodofoTokenExpiredException('Cookie expired'),
    );
    final repo = VelassoRepository(supabaseService: service);

    final summary = await repo.syncDodofoRides(days: 14);
    expect(summary.needsReauth, isTrue);
    expect(summary.errorMessage, 'Cookie expired');
  });
}
