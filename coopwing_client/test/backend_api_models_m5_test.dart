import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:coopwing_client/models/backend_api_models.dart';
import 'package:coopwing_client/services/http_backend_client.dart';
import 'package:coopwing_client/services/mock_backend_client.dart';

void main() {
  group('Backend API models (v0.6-M5)', () {
    test('backend_api_models_scan_snapshot_from_json_test', () {
      final json = {
        'stage': 'room_created',
        'timestamp_ms': 1716192000000,
        'target_pid': 12345,
        'target_exe': 'C:\\Games\\Resident Evil 6\\BH6.exe',
        'detected_platform': 'steam',
        'steam_appid': '221040',
        'process_tree': [
          {
            'pid': 1234,
            'ppid': 1000,
            'name': 'steam.exe',
            'exe': 'C:\\Program Files (x86)\\Steam\\steam.exe',
            'command_line': 'steam.exe',
          },
          {
            'pid': 12345,
            'ppid': 1234,
            'name': 'BH6.exe',
            'exe': 'C:\\Games\\Resident Evil 6\\BH6.exe',
            'command_line': 'BH6.exe',
          },
        ],
        'observations': [
          {
            'protocol': 'udp',
            'local_address': '0.0.0.0',
            'local_port': 27015,
            'remote_address': null,
            'remote_port': null,
            'state': null,
            'pid': 12345,
            'process_name': 'BH6.exe',
            'process_role': 'target_game',
            'confidence': 'high',
            'reasons': ['target_game owns UDP bound endpoint 27015'],
          },
        ],
        'summary': {
          'total_observations': 1,
          'counts_by_protocol': {'udp': 1},
        },
      };

      final snapshot = ScanSnapshotDto.fromJson(json);

      expect(snapshot.stage, 'room_created');
      expect(snapshot.timestampMs, 1716192000000);
      expect(snapshot.targetPid, 12345);
      expect(snapshot.targetExe, 'C:\\Games\\Resident Evil 6\\BH6.exe');
      expect(snapshot.detectedPlatform, 'steam');
      expect(snapshot.steamAppid, '221040');

      expect(snapshot.processTree, hasLength(2));
      final proc = snapshot.processTree[1];
      expect(proc.pid, 12345);
      expect(proc.ppid, 1234);
      expect(proc.name, 'BH6.exe');
      expect(proc.exe, 'C:\\Games\\Resident Evil 6\\BH6.exe');
      expect(proc.commandLine, 'BH6.exe');

      expect(snapshot.observations, hasLength(1));
      final obs = snapshot.observations.single;
      expect(obs.protocol, 'udp');
      expect(obs.localAddress, '0.0.0.0');
      expect(obs.localPort, 27015);
      expect(obs.processRole, 'target_game');
      expect(obs.confidence, 'high');
      expect(
        obs.reasons,
        contains('target_game owns UDP bound endpoint 27015'),
      );

      expect(snapshot.summary['total_observations'], 1);
    });

    test('backend_api_models_profile_suggestion_from_json_test', () {
      final json = {
        'game_name': 'Resident Evil 6',
        'platform': 'steam',
        'recommended_mode': 'steam_profile',
        'confidence': 'high',
        'warnings': ['Steam warning'],
        'candidate_rules': [
          {
            'type': 'udp_forward',
            'protocol': 'udp',
            'local_port': 27015,
            'target_port': 27015,
            'confidence': 'high',
            'reasons': ['reason'],
            'source': 'observed',
          },
        ],
        'diagnostics': {'steam_p2p_suspicion': 'high'},
        'apply_requires_confirmation': true,
      };

      final suggestion = ProfileSuggestionDto.fromJson(json);

      expect(suggestion.gameName, 'Resident Evil 6');
      expect(suggestion.platform, 'steam');
      expect(suggestion.recommendedMode, 'steam_profile');
      expect(suggestion.confidence, 'high');
      expect(suggestion.warnings, contains('Steam warning'));
      expect(suggestion.candidateRules, hasLength(1));
      final rule = suggestion.candidateRules.single;
      expect(rule.type, 'udp_forward');
      expect(rule.localPort, 27015);
      expect(rule.source, 'observed');
      expect(suggestion.diagnostics['steam_p2p_suspicion'], 'high');
      expect(suggestion.applyRequiresConfirmation, isTrue);
    });

    test('backend_api_models_snapshot_to_json_test', () {
      final snapshot = ScanSnapshotDto(
        stage: 'manual',
        timestampMs: 1234567,
        targetPid: 99,
        targetExe: 'game.exe',
        detectedPlatform: 'unknown',
        processTree: const [ProcessInfoDto(pid: 99, name: 'game.exe')],
        observations: const [
          PortObservationDto(
            protocol: 'tcp',
            localAddress: '127.0.0.1',
            localPort: 80,
            processRole: 'unknown',
            confidence: 'ignored',
          ),
        ],
        summary: const {'count': 1},
      );

      final json = snapshot.toJson();

      expect(json['stage'], 'manual');
      expect(json['timestamp_ms'], 1234567);
      expect(json['target_pid'], 99);
      expect(json['target_exe'], 'game.exe');
      expect(json['detected_platform'], 'unknown');
      expect(json['process_tree'], isList);
      expect(json['observations'], isList);
      expect(json['summary'], isMap);
    });

    test('running_game_candidate_dto_from_json_test', () {
      final candidate = RunningGameCandidateDto.fromJson({
        'pid': 12345,
        'ppid': 1000,
        'process_name': 'BH6.exe',
        'exe': r'D:\SteamLibrary\steamapps\common\Resident Evil 6\BH6.exe',
        'platform': 'steam',
        'steam_appid': '221040',
        'display_name': 'Resident Evil 6',
        'install_dir': 'Resident Evil 6',
        'confidence': 'high',
        'reasons': [
          'process executable is under Steam library',
          'matched appmanifest installdir',
        ],
      });

      expect(candidate.pid, 12345);
      expect(candidate.ppid, 1000);
      expect(candidate.processName, 'BH6.exe');
      expect(candidate.platform, 'steam');
      expect(candidate.steamAppid, '221040');
      expect(candidate.displayName, 'Resident Evil 6');
      expect(candidate.installDir, 'Resident Evil 6');
      expect(candidate.confidence, 'high');
      expect(candidate.reasons, contains('matched appmanifest installdir'));
      expect(candidate.toJson()['steam_appid'], '221040');
    });
  });

  group('MockBackendClient M5 support', () {
    test('mock_backend_client_scan_snapshot_test', () async {
      final client = MockBackendClient();
      addTearDown(client.dispose);

      final snapshot = await client.scanProcessPortSnapshot(
        targetPid: 12345,
        targetExe: 'game.exe',
        stage: 'in_game',
        platformHint: 'steam',
      );

      expect(snapshot.stage, 'in_game');
      expect(snapshot.detectedPlatform, 'steam');
      expect(snapshot.targetPid, 12345);
      expect(snapshot.targetExe, 'game.exe');

      expect(snapshot.observations, hasLength(2));
      final gameObs = snapshot.observations.firstWhere(
        (o) => o.processRole == 'target_game',
      );
      expect(gameObs.protocol, 'udp');
      expect(gameObs.localPort, 27015);
      expect(gameObs.confidence, 'high');

      final helperObs = snapshot.observations.firstWhere(
        (o) => o.processRole == 'steam_helper',
      );
      expect(helperObs.protocol, 'tcp');
      expect(helperObs.localPort, 443);
      expect(helperObs.confidence, 'ignored');

      expect(snapshot.summary['total_observations'], 2);
    });

    test('mock_backend_client_suggest_profile_test', () async {
      final client = MockBackendClient();
      addTearDown(client.dispose);

      final snapshot = await client.scanProcessPortSnapshot();
      final suggestion = await client.suggestProcessPortProfile(
        snapshots: [snapshot],
        platformHint: 'steam',
      );

      expect(suggestion.recommendedMode, 'steam_profile');
      expect(suggestion.applyRequiresConfirmation, isTrue);
      expect(suggestion.candidateRules, isNotEmpty);
      expect(suggestion.warnings, anyElement(contains('Steam')));
      expect(suggestion.diagnostics['steam_p2p_suspicion'], 'high');
    });

    test('mock_backend_default_running_games_empty_test', () async {
      final client = MockBackendClient();
      addTearDown(client.dispose);

      final games = await client.detectRunningGames();

      expect(games, isEmpty);
    });

    test('mock_backend_demo_running_game_enabled_for_tests_test', () async {
      final client = MockBackendClient(includeDemoRunningGame: true);
      addTearDown(client.dispose);

      final games = await client.detectRunningGames();

      expect(games, isNotEmpty);
      expect(games.single.platform, 'steam');
      expect(games.single.steamAppid, isNotNull);
      expect(games.single.displayName, isNotEmpty);
      expect(games.single.confidence, 'high');
      expect(games.single.exe, contains(r'SteamLibrary\steamapps\common'));
    });
  });

  group('HttpBackendClient M5 request shapes', () {
    test('http_backend_client_scan_snapshot_request_shape_test', () async {
      final responsePayload = {
        'stage': 'room_created',
        'timestamp_ms': 12345,
        'target_pid': 99,
        'target_exe': 'app.exe',
        'process_tree': <Object?>[],
        'observations': <Object?>[],
        'summary': <String, Object?>{},
      };

      final captured = await _captureRequest(
        response: responsePayload,
        action: (client) => client.scanProcessPortSnapshot(
          targetPid: 99,
          targetExe: 'app.exe',
          stage: 'room_created',
          platformHint: 'steam',
        ),
      );

      expect(captured.method, 'POST');
      expect(captured.path, '/process-ports/scan-snapshot');
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['target_pid'], 99);
      expect(body['target_exe'], 'app.exe');
      expect(body['stage'], 'room_created');
      expect(body['platform_hint'], 'steam');
    });

    test('scan_snapshot_uses_extended_timeout_test', () async {
      final captured = await _captureRequest(
        response: {
          'stage': 'manual',
          'timestamp_ms': 12345,
          'process_tree': <Object?>[],
          'observations': <Object?>[],
          'summary': <String, Object?>{},
        },
        delay: const Duration(milliseconds: 100),
        clientTimeout: const Duration(milliseconds: 20),
        action: (client) => client.scanProcessPortSnapshot(
          targetPid: 12345,
          targetExe: r'D:\Steam\steamapps\common\Half-Life\hl.exe',
          platformHint: 'steam',
        ),
      );

      expect(captured.path, '/process-ports/scan-snapshot');
    });

    test('http_backend_client_suggest_profile_request_shape_test', () async {
      final responsePayload = {
        'game_name': 'Game',
        'platform': 'unknown',
        'recommended_mode': 'udp_only',
        'confidence': 'low',
        'warnings': <Object?>[],
        'candidate_rules': <Object?>[],
        'diagnostics': <String, Object?>{},
        'apply_requires_confirmation': true,
      };

      final snapshot = ScanSnapshotDto(stage: 'manual', timestampMs: 111);

      final captured = await _captureRequest(
        response: responsePayload,
        action: (client) => client.suggestProcessPortProfile(
          snapshots: [snapshot],
          platformHint: 'steam',
          steamAppid: '123',
          gameName: 'Game',
        ),
      );

      expect(captured.method, 'POST');
      expect(captured.path, '/process-ports/suggest-profile');
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['snapshots'], isList);
      expect(body['platform_hint'], 'steam');
      expect(body['steam_appid'], '123');
      expect(body['game_name'], 'Game');
    });

    test('http_backend_client_detect_running_games_request_test', () async {
      final captured = await _captureRequest(
        response: {
          'games': [
            {
              'pid': 12345,
              'ppid': 1000,
              'process_name': 'BH6.exe',
              'exe':
                  r'D:\SteamLibrary\steamapps\common\Resident Evil 6\BH6.exe',
              'platform': 'steam',
              'steam_appid': '221040',
              'display_name': 'Resident Evil 6',
              'install_dir': 'Resident Evil 6',
              'confidence': 'high',
              'reasons': ['process is currently running'],
            },
          ],
        },
        action: (client) => client.detectRunningGames(),
      );

      expect(captured.method, 'GET');
      expect(captured.path, '/process-ports/running-games');
      expect(captured.body, isEmpty);
    });

    test('running_games_uses_extended_timeout_test', () async {
      final captured = await _captureRequest(
        response: {'games': <Object?>[]},
        delay: const Duration(milliseconds: 100),
        clientTimeout: const Duration(milliseconds: 20),
        action: (client) => client.detectRunningGames(),
      );

      expect(captured.path, '/process-ports/running-games');
    });
  });
}

class _CapturedRequest {
  const _CapturedRequest({
    required this.method,
    required this.path,
    required this.body,
  });

  final String method;
  final String path;
  final String body;
}

Future<_CapturedRequest> _captureRequest({
  required Map<String, Object?> response,
  required Future<Object?> Function(HttpBackendClient client) action,
  Duration delay = Duration.zero,
  Duration clientTimeout = const Duration(seconds: 2),
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final completer = Completer<_CapturedRequest>();
  final subscription = server.listen((request) async {
    final body = await utf8.decoder.bind(request).join();
    completer.complete(
      _CapturedRequest(
        method: request.method,
        path: request.uri.path,
        body: body,
      ),
    );
    if (delay > Duration.zero) {
      await Future<void>.delayed(delay);
    }
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(response));
    await request.response.close();
  });
  final client = HttpBackendClient(
    baseUrl: 'http://127.0.0.1:${server.port}',
    timeout: clientTimeout,
  );
  try {
    await action(client);
    return await completer.future;
  } finally {
    client.dispose();
    await subscription.cancel();
    await server.close(force: true);
  }
}
