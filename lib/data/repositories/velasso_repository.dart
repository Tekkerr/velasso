import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:velasso/data/services/supabase_service.dart';
import 'package:velasso/domain/models/loop_capture_result.dart';
import 'package:velasso/domain/models/parsed_ride.dart';
import 'package:velasso/domain/models/territory_models.dart';
import 'package:velasso/domain/models/track_point.dart';
import 'package:velasso/domain/use_cases/loop_detector.dart';
import 'package:velasso/domain/use_cases/ride_file_parser.dart';

class ParsedRideWithLoop {
  const ParsedRideWithLoop({
    required this.ride,
    required this.loopResult,
    required this.rawBytes,
    required this.fileExtension,
  });

  final ParsedRide ride;
  final LoopCaptureResult loopResult;
  final Uint8List? rawBytes;
  final String? fileExtension;
}

class VelassoRepository {
  VelassoRepository({required SupabaseService supabaseService})
      : _supabase = supabaseService;

  final SupabaseService _supabase;

  bool get isCloudConfigured => _supabase.isReady;
  bool get isAuthenticated => _supabase.currentUser != null;
  String? get currentUserId => _supabase.currentUser?.id;
  String? get currentUserEmail => _supabase.currentUser?.email;

  Stream<dynamic> get authChanges => _supabase.authStateChanges;

  ParsedRideWithLoop parseRideFile({
    required Uint8List bytes,
    required String fileName,
  }) {
    return _parseRideFileOnWorker(_ParseArgs(bytes: bytes, fileName: fileName));
  }

  /// Offloads heavy FIT/GPX decoding and loop detection to a background Isolate
  /// on mobile/desktop so the UI stays at 60-120 FPS.
  Future<ParsedRideWithLoop> parseRideFileAsync({
    required Uint8List bytes,
    required String fileName,
  }) {
    final args = _ParseArgs(bytes: bytes, fileName: fileName);
    if (kIsWeb) {
      return Future<ParsedRideWithLoop>.microtask(() => _parseRideFileOnWorker(args));
    }
    return compute(_parseRideFileOnWorker, args);
  }

  ParsedRideWithLoop prepareRecordedRide({
    required List<TrackPoint> points,
    required String title,
  }) {
    final ride = buildRideFromRecordedPoints(points, title: title);
    final loop = detectStreetLoop(
      ride.points.map((p) => p.point).toList(growable: false),
    );

    return ParsedRideWithLoop(
      ride: ride,
      loopResult: loop,
      rawBytes: null,
      fileExtension: null,
    );
  }

  Future<RideSubmissionResult> submitParsedRide(ParsedRideWithLoop prepared) async {
    if (!isAuthenticated) {
      throw StateError('Войдите в аккаунт на вкладке «Профиль», чтобы захватить кварталы.');
    }

    String? storagePath;
    if (prepared.rawBytes != null && prepared.fileExtension != null) {
      storagePath = await _supabase.uploadRawRideFile(
        bytes: prepared.rawBytes!,
        fileHash: prepared.ride.fileHash,
        extension: prepared.fileExtension!,
      );
    }

    return _supabase.submitRideAndClaimTerritory(
      ride: prepared.ride,
      loopResult: prepared.loopResult,
      storagePath: storagePath,
    );
  }

  Future<List<TerritoryFeature>> fetchMapTerritories({
    required double minLng,
    required double minLat,
    required double maxLng,
    required double maxLat,
    required MapLayerMode mode,
  }) {
    return _supabase.fetchMapTerritories(
      minLng: minLng,
      minLat: minLat,
      maxLng: maxLng,
      maxLat: maxLat,
      mode: mode,
    );
  }

  Future<List<RideRecord>> fetchMyRides() => _supabase.fetchMyRides();
  Future<RiderProfile?> fetchCurrentProfile() => _supabase.fetchCurrentProfile();
  Future<List<RiderProfile>> fetchLeaderboard() => _supabase.fetchLeaderboard();
  Future<List<ClubSummary>> fetchClubs() => _supabase.fetchClubs();

  Future<void> signIn({required String email, required String password}) =>
      _supabase.signInWithPassword(email: email, password: password);

  Future<void> signUp({
    required String email,
    required String password,
    required String displayName,
  }) =>
      _supabase.signUp(
        email: email,
        password: password,
        displayName: displayName,
      );

  Future<void> signOut() => _supabase.signOut();

  Future<SocialAuthStatus> fetchSocialAuthStatus() =>
      _supabase.fetchSocialAuthStatus();

  Future<TelegramAuthInit> startTelegramAuth() => _supabase.startTelegramAuth();

  Future<String> pollTelegramAuth(String state) =>
      _supabase.pollTelegramAuth(state);

  Uri buildYandexAuthUri() => _supabase.buildYandexAuthUri();

  Future<bool> signInWithGoogle() => _supabase.signInWithGoogle();

  Future<void> updateProfile({
    required String displayName,
    required String colorHex,
  }) =>
      _supabase.updateProfile(displayName: displayName, colorHex: colorHex);

  Future<void> createClub({required String name, required String colorHex}) =>
      _supabase.createClub(name: name, colorHex: colorHex);

  Future<bool> joinClubByInviteCode(String inviteCode) =>
      _supabase.joinClubByInviteCode(inviteCode);
}

class _ParseArgs {
  const _ParseArgs({required this.bytes, required this.fileName});
  final Uint8List bytes;
  final String fileName;
}

ParsedRideWithLoop _parseRideFileOnWorker(_ParseArgs args) {
  final lower = args.fileName.toLowerCase();
  final fallbackTitle =
      args.fileName.replaceAll(RegExp(r'\.(fit|gpx)$', caseSensitive: false), '');
  final ParsedRide ride;
  final String ext;

  if (lower.endsWith('.fit')) {
    ride = parseFitBytes(args.bytes, fallbackTitle: fallbackTitle);
    ext = 'fit';
  } else if (lower.endsWith('.gpx')) {
    ride = parseGpxBytes(args.bytes, fallbackTitle: fallbackTitle);
    ext = 'gpx';
  } else {
    throw const RideParseException('Поддерживаются только файлы .FIT и .GPX.');
  }

  final loop = detectStreetLoop(
    ride.points.map((p) => p.point).toList(growable: false),
  );

  return ParsedRideWithLoop(
    ride: ride,
    loopResult: loop,
    rawBytes: args.bytes,
    fileExtension: ext,
  );
}

class SampleRideFactory {
  const SampleRideFactory._();

  /// Generates a realistic closed loop in central Yekaterinburg for instant MVP testing.
  static Uint8List createCityLoopGpxBytes() {
    const gpx = '''<?xml version="1.0" encoding="UTF-8"?>
<gpx version="1.1" creator="VelassoSample"
  xmlns="http://www.topografix.com/GPX/1/1"
  xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1">
  <trk>
    <name>Центральное кольцо (демо)</name>
    <trkseg>
      <trkpt lat="56.8358" lon="60.5975"><ele>242</ele><time>2026-12-03T08:00:00Z</time><extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>138</gpxtpx:hr><gpxtpx:cad>82</gpxtpx:cad></gpxtpx:TrackPointExtension></extensions></trkpt>
      <trkpt lat="56.8384" lon="60.5978"><ele>247</ele><time>2026-12-03T08:00:50Z</time><extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>149</gpxtpx:hr><gpxtpx:cad>86</gpxtpx:cad></gpxtpx:TrackPointExtension></extensions></trkpt>
      <trkpt lat="56.8412" lon="60.5982"><ele>253</ele><time>2026-12-03T08:01:45Z</time><extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>160</gpxtpx:hr><gpxtpx:cad>90</gpxtpx:cad></gpxtpx:TrackPointExtension></extensions></trkpt>
      <trkpt lat="56.8410" lon="60.6054"><ele>256</ele><time>2026-12-03T08:02:40Z</time><extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>166</gpxtpx:hr><gpxtpx:cad>91</gpxtpx:cad></gpxtpx:TrackPointExtension></extensions></trkpt>
      <trkpt lat="56.8407" lon="60.6132"><ele>251</ele><time>2026-12-03T08:03:40Z</time><extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>162</gpxtpx:hr><gpxtpx:cad>89</gpxtpx:cad></gpxtpx:TrackPointExtension></extensions></trkpt>
      <trkpt lat="56.8364" lon="60.6135"><ele>246</ele><time>2026-12-03T08:04:45Z</time><extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>158</gpxtpx:hr><gpxtpx:cad>88</gpxtpx:cad></gpxtpx:TrackPointExtension></extensions></trkpt>
      <trkpt lat="56.8355" lon="60.6061"><ele>243</ele><time>2026-12-03T08:05:45Z</time><extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>154</gpxtpx:hr><gpxtpx:cad>87</gpxtpx:cad></gpxtpx:TrackPointExtension></extensions></trkpt>
      <trkpt lat="56.8359" lon="60.5985"><ele>242</ele><time>2026-12-03T08:06:40Z</time><extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>148</gpxtpx:hr><gpxtpx:cad>85</gpxtpx:cad></gpxtpx:TrackPointExtension></extensions></trkpt>
    </trkseg>
  </trk>
</gpx>''';
    return Uint8List.fromList(utf8.encode(gpx));
  }
}
