import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coopwing_client/models/backend_api_models.dart';
import 'package:coopwing_client/models/game_profile.dart';
import 'package:coopwing_client/models/room_connection_prefill.dart';
import 'package:coopwing_client/screens/my_games_screen.dart';
import 'package:coopwing_client/services/localization.dart';
import 'package:coopwing_client/services/mock_backend_client.dart';

// ── Fixtures ────────────────────────────────────────────────────────────

PortObservationDto _obs(
  String protocol,
  int port,
  String confidence, {
  String role = 'target_game',
}) {
  return PortObservationDto(
    protocol: protocol,
    localAddress: '0.0.0.0',
    localPort: port,
    processRole: role,
    confidence: confidence,
  );
}

ScanSnapshotDto _snap(String stage, List<PortObservationDto> observations) {
  return ScanSnapshotDto(
    stage: stage,
    timestampMs: 1,
    observations: observations,
  );
}

const _game = GameProfileDto(
  gameId: 'g_two_step',
  displayName: 'Two Step Game',
  executablePath: r'C:\Games\TwoStep\game.exe',
  createdAt: 0,
  updatedAt: 0,
);

const _runningCandidate = RunningGameCandidateDto(
  pid: 12345,
  ppid: 1000,
  processName: 'game.exe',
  exe: r'D:\SteamLibrary\steamapps\common\Two Step\game.exe',
  platform: 'steam',
  steamAppid: '221040',
  displayName: 'Two Step Game',
  installDir: 'Two Step',
  confidence: 'high',
);

void main() {
  setUp(() {
    disableDesktopDropForTesting = true;
    Localization().setLanguage(Language.en);
  });
  tearDown(() {
    disableDesktopDropForTesting = false;
  });

  Widget app(_TwoStepClient client) {
    return MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: MyGamesScreen(
            client: client,
            onUsePortInRoomConnection: client.prefills.add,
          ),
        ),
      ),
    );
  }

  Future<void> expandSavedGame(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.expand_more));
    await tester.pumpAndSettle();
  }

  Future<void> tapLaunch(WidgetTester tester) async {
    final btn = find.widgetWithText(OutlinedButton, 'Game is running');
    await tester.ensureVisible(btn);
    await tester.tap(btn);
    await tester.pumpAndSettle();
  }

  Future<void> tapRoom(WidgetTester tester) async {
    final btn = find.widgetWithText(OutlinedButton, 'Room is open');
    await tester.ensureVisible(btn);
    await tester.tap(btn);
    await tester.pumpAndSettle();
  }

  // ── Part A: two-button primary workflow ───────────────────────────────

  testWidgets('primary_scan_ui_shows_only_two_stages_test', (tester) async {
    final client = _TwoStepClient(games: const [_game]);
    await tester.pumpWidget(app(client));
    await tester.pumpAndSettle();
    await expandSavedGame(tester);

    expect(
      find.byKey(const Key('scan_g_two_step_scan_launch')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('scan_g_two_step_scan_room')), findsOneWidget);
    // Exactly two stage buttons in the scan controls.
    expect(
      find.widgetWithText(OutlinedButton, 'Game is running'),
      findsOneWidget,
    );
    expect(find.widgetWithText(OutlinedButton, 'Room is open'), findsOneWidget);
  });

  testWidgets(
    'primary_scan_buttons_use_game_is_running_and_room_is_open_labels_test',
    (tester) async {
      final client = _TwoStepClient(games: const [_game]);
      await tester.pumpWidget(app(client));
      await tester.pumpAndSettle();
      await expandSavedGame(tester);

      expect(find.text('Game is running'), findsOneWidget);
      expect(find.text('Room is open'), findsOneWidget);
      expect(find.textContaining('After starting the game'), findsOneWidget);
    },
  );

  test('two_step_localization_keys_test', () {
    final loc = Localization();
    loc.resetForTesting(locale: const Locale('zh', 'CN'));
    expect(loc.get('gameIsRunning'), '已启动游戏');
    expect(loc.get('roomIsOpen'), '已开启房间');
    expect(loc.get('completeLaunchScanFirst'), '请先完成“已启动游戏”扫描。');
    expect(loc.get('launchScanComplete'), '已完成第 1 步：启动后扫描');
    expect(loc.get('roomScanComplete'), '已完成第 2 步：建房后扫描');
    expect(loc.get('completeBothScansFirst'), '请先完成启动后扫描和建房后扫描。');
    expect(loc.get('portsAfterLaunch'), '启动后检测到的端口');
    expect(loc.get('portsAfterRoomOpen'), '房间开启后检测到的端口');
    expect(loc.get('noHighConfidencePorts'), '未发现高可信候选端口。');
    expect(loc.get('multipleHighConfidencePorts'), '多个高可信候选端口，请优先实测。');
    expect(loc.get('recommendedPort'), '推荐端口');

    loc.resetForTesting(locale: const Locale('en', 'US'));
    expect(loc.get('gameIsRunning'), 'Game is running');
    expect(loc.get('roomIsOpen'), 'Room is open');
    expect(
      loc.get('completeBothScansFirst'),
      'Complete both scans before generating a profile suggestion.',
    );
    expect(loc.get('portsAfterLaunch'), 'Ports detected after game launch');
    expect(loc.get('portsAfterRoomOpen'), 'Ports detected after room opening');
    expect(
      loc.get('noHighConfidencePorts'),
      'No high-confidence candidate ports found.',
    );
    expect(loc.get('recommendedPort'), 'Recommended port');
  });

  testWidgets('primary_ui_does_not_show_multiplayer_menu_in_game_manual_'
      'buttons_test', (tester) async {
    final client = _TwoStepClient(games: const [_game]);
    await tester.pumpWidget(app(client));
    await tester.pumpAndSettle();
    await expandSavedGame(tester);

    expect(
      find.widgetWithText(OutlinedButton, 'Multiplayer menu'),
      findsNothing,
    );
    expect(find.widgetWithText(OutlinedButton, 'In game'), findsNothing);
    expect(find.widgetWithText(OutlinedButton, 'Manual'), findsNothing);
    // No raw snapshot debug list.
    expect(find.textContaining('Snapshots:'), findsNothing);
    expect(find.textContaining('captured)'), findsNothing);
  });

  testWidgets('room_scan_disabled_until_launch_scan_test', (tester) async {
    final client = _TwoStepClient(games: const [_game]);
    client.obsByStage['after_launch'] = [_obs('udp', 27015, 'high')];
    await tester.pumpWidget(app(client));
    await tester.pumpAndSettle();
    await expandSavedGame(tester);

    OutlinedButton roomButton() => tester.widget<OutlinedButton>(
      find.byKey(const Key('scan_g_two_step_scan_room')),
    );

    expect(roomButton().onPressed, isNull);
    expect(
      find.text('Complete the “Game is running” scan first.'),
      findsOneWidget,
    );

    await tapLaunch(tester);
    expect(roomButton().onPressed, isNotNull);
    expect(find.text('Step 1 complete: post-launch scan'), findsOneWidget);
  });

  // ── Part B: snapshot replacement / invalidation ───────────────────────

  test('after_launch_scan_replaces_previous_snapshot_test', () {
    final current = [
      _snap('after_launch', [_obs('udp', 1, 'high')]),
      _snap('room_created', [_obs('udp', 2, 'high')]),
    ];
    final next = _snap('after_launch', [_obs('udp', 3, 'high')]);
    final result = applyLaunchSnapshot(current, next);
    expect(result.length, 1);
    expect(result.single.stage, 'after_launch');
    expect(result.single.observations.single.localPort, 3);
    expect(hasRoomSnapshot(result), isFalse);
  });

  test('room_created_scan_replaces_previous_snapshot_test', () {
    final current = [
      _snap('after_launch', [_obs('udp', 1, 'high')]),
      _snap('room_created', [_obs('udp', 2, 'high')]),
    ];
    final next = _snap('room_created', [_obs('udp', 9, 'high')]);
    final result = applyRoomSnapshot(current, next);
    expect(result.length, 2);
    expect(result.where((s) => s.stage == 'room_created').length, 1);
    expect(
      result
          .firstWhere((s) => s.stage == 'room_created')
          .observations
          .single
          .localPort,
      9,
    );
    // No duplicate stages.
    expect(result.where((s) => s.stage == 'after_launch').length, 1);
  });

  testWidgets(
    'after_launch_rescan_invalidates_room_snapshot_and_suggestion_test',
    (tester) async {
      final client = _TwoStepClient(games: const [_game]);
      client.obsByStage['after_launch'] = [_obs('udp', 27015, 'high')];
      client.obsByStage['room_created'] = [_obs('udp', 27015, 'high')];
      await tester.pumpWidget(app(client));
      await tester.pumpAndSettle();
      await expandSavedGame(tester);

      await tapLaunch(tester);
      await tapRoom(tester);
      await tester.tap(find.byKey(const Key('generate_suggestion_g_two_step')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('suggestion_card_g_two_step')),
        findsOneWidget,
      );
      expect(find.text('Step 2 complete: post-room scan'), findsOneWidget);

      // Re-scan step one.
      await tapLaunch(tester);
      expect(find.text('Step 2 complete: post-room scan'), findsNothing);
      expect(find.byKey(const Key('suggestion_card_g_two_step')), findsNothing);
      // Generate becomes disabled again.
      final gen = tester.widget<FilledButton>(
        find.byKey(const Key('generate_suggestion_g_two_step')),
      );
      expect(gen.onPressed, isNull);
    },
  );

  // ── Part C: suggestion requires both scans ────────────────────────────

  testWidgets('suggestion_requires_both_two_step_snapshots_test', (
    tester,
  ) async {
    final client = _TwoStepClient(games: const [_game]);
    client.obsByStage['after_launch'] = [_obs('udp', 27015, 'high')];
    client.obsByStage['room_created'] = [_obs('udp', 27016, 'high')];
    await tester.pumpWidget(app(client));
    await tester.pumpAndSettle();
    await expandSavedGame(tester);

    FilledButton genButton() => tester.widget<FilledButton>(
      find.byKey(const Key('generate_suggestion_g_two_step')),
    );

    expect(genButton().onPressed, isNull);
    expect(
      find.text('Complete both scans before generating a profile suggestion.'),
      findsOneWidget,
    );

    await tapLaunch(tester);
    expect(genButton().onPressed, isNull);

    await tapRoom(tester);
    expect(genButton().onPressed, isNotNull);
  });

  // ── Part D/E: port display ────────────────────────────────────────────

  testWidgets('primary_scan_ui_shows_high_medium_ports_after_scan_test', (
    tester,
  ) async {
    final client = _TwoStepClient(games: const [_game]);
    client.obsByStage['after_launch'] = [
      _obs('udp', 27015, 'high'),
      _obs('tcp', 8080, 'medium'),
    ];
    await tester.pumpWidget(app(client));
    await tester.pumpAndSettle();
    await expandSavedGame(tester);
    await tapLaunch(tester);

    expect(find.text('Ports detected after game launch'), findsOneWidget);
    expect(find.text('UDP 27015'), findsOneWidget);
    expect(find.text('TCP 8080'), findsOneWidget);
  });

  testWidgets('primary_scan_ui_hides_low_confidence_ports_test', (
    tester,
  ) async {
    final client = _TwoStepClient(games: const [_game]);
    client.obsByStage['after_launch'] = [
      _obs('udp', 27015, 'high'),
      _obs('udp', 39999, 'low'),
    ];
    await tester.pumpWidget(app(client));
    await tester.pumpAndSettle();
    await expandSavedGame(tester);
    await tapLaunch(tester);

    expect(find.text('UDP 27015'), findsOneWidget);
    // Low-confidence port is not shown in the primary chips (collapsed under
    // the advanced expander).
    expect(find.text('UDP 39999'), findsNothing);
    expect(
      find.text('Low-confidence ports (advanced, reference only)'),
      findsOneWidget,
    );
  });

  testWidgets('continuous_udp_ports_render_as_collapsed_range_test', (
    tester,
  ) async {
    final client = _TwoStepClient(games: const [_game]);
    client.obsByStage['after_launch'] = [
      for (var p = 57397; p <= 57426; p++) _obs('udp', p, 'high'),
    ];
    await tester.pumpWidget(app(client));
    await tester.pumpAndSettle();
    await expandSavedGame(tester);
    await tapLaunch(tester);

    expect(find.text('UDP 57397\u201357426'), findsOneWidget);
    expect(find.text('UDP 57400'), findsNothing);
  });

  test('continuous_udp_ports_collapse_unit_test', () {
    final ranges = collapseUsefulPorts([
      for (var p = 23253; p <= 23262; p++) _obs('udp', p, 'high'),
    ]);
    expect(ranges.length, 1);
    expect(ranges.single.startPort, 23253);
    expect(ranges.single.endPort, 23262);
    expect(ranges.single.protocol, 'udp');
    expect(ranges.single.isSingle, isFalse);
  });

  testWidgets(
    'room_created_ports_are_shown_separately_from_launch_ports_test',
    (tester) async {
      final client = _TwoStepClient(games: const [_game]);
      client.obsByStage['after_launch'] = [_obs('udp', 27015, 'high')];
      client.obsByStage['room_created'] = [
        _obs('udp', 27015, 'high'),
        _obs('udp', 23253, 'high'),
      ];
      await tester.pumpWidget(app(client));
      await tester.pumpAndSettle();
      await expandSavedGame(tester);
      await tapLaunch(tester);
      await tapRoom(tester);

      expect(find.text('Ports detected after game launch'), findsOneWidget);
      expect(find.text('Ports detected after room opening'), findsOneWidget);
      // The newly appearing port is flagged "New" in the room section.
      expect(find.text('New'), findsWidgets);
    },
  );

  test('room_created_new_ports_are_prioritized_unit_test', () {
    final launchKeys = {'udp:27015'};
    final ranges = collapseUsefulPorts([
      _obs('udp', 27015, 'high'),
      _obs('udp', 23253, 'high'),
    ], priorKeys: launchKeys);
    // New port (23253) sorts ahead of persistent port (27015).
    expect(ranges.first.startPort, 23253);
    expect(ranges.first.isNew, isTrue);
    expect(ranges.last.startPort, 27015);
    expect(ranges.last.isNew, isFalse);
  });

  // ── Part F: recommendation / tie handling ─────────────────────────────

  test('multiple_high_confidence_ports_do_not_pick_arbitrary_best_test', () {
    const suggestion = ProfileSuggestionDto(
      platform: 'generic',
      recommendedMode: 'udp_only',
      confidence: 'high',
      candidateRules: [
        CandidateRuleDto(
          type: 'udp_forward',
          protocol: 'udp',
          localPort: 23253,
          targetPort: 23253,
          confidence: 'high',
          source: 'observed',
        ),
        CandidateRuleDto(
          type: 'udp_forward',
          protocol: 'udp',
          localPort: 30000,
          targetPort: 30000,
          confidence: 'high',
          source: 'observed',
        ),
      ],
    );
    expect(hasTiedTopCandidates(suggestion), isTrue);
  });

  testWidgets('multiple_high_confidence_ports_show_tie_message_widget_test', (
    tester,
  ) async {
    final client = _TwoStepClient(games: const [_game]);
    client.obsByStage['after_launch'] = [_obs('udp', 23253, 'high')];
    client.obsByStage['room_created'] = [_obs('udp', 30000, 'high')];
    client.suggestStub = (_) => const ProfileSuggestionDto(
      platform: 'generic',
      recommendedMode: 'udp_only',
      confidence: 'high',
      candidateRules: [
        CandidateRuleDto(
          type: 'udp_forward',
          protocol: 'udp',
          localPort: 23253,
          targetPort: 23253,
          confidence: 'high',
          source: 'observed',
        ),
        CandidateRuleDto(
          type: 'udp_forward',
          protocol: 'udp',
          localPort: 30000,
          targetPort: 30000,
          confidence: 'high',
          source: 'observed',
        ),
      ],
    );
    await tester.pumpWidget(app(client));
    await tester.pumpAndSettle();
    await expandSavedGame(tester);
    await tapLaunch(tester);
    await tapRoom(tester);
    await tester.tap(find.byKey(const Key('generate_suggestion_g_two_step')));
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Multiple high-confidence candidate ports found; test before relying on one.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Recommended port:'), findsNothing);
  });

  testWidgets('single_clear_candidate_shows_recommended_port_test', (
    tester,
  ) async {
    final client = _TwoStepClient(games: const [_game]);
    client.obsByStage['after_launch'] = [_obs('udp', 23253, 'high')];
    client.obsByStage['room_created'] = [_obs('udp', 23253, 'high')];
    client.suggestStub = (_) => const ProfileSuggestionDto(
      platform: 'generic',
      recommendedMode: 'udp_only',
      confidence: 'high',
      candidateRules: [
        CandidateRuleDto(
          type: 'udp_forward',
          protocol: 'udp',
          localPort: 23253,
          targetPort: 23253,
          confidence: 'high',
          source: 'observed',
        ),
      ],
    );
    await tester.pumpWidget(app(client));
    await tester.pumpAndSettle();
    await expandSavedGame(tester);
    await tapLaunch(tester);
    await tapRoom(tester);
    await tester.tap(find.byKey(const Key('generate_suggestion_g_two_step')));
    await tester.pumpAndSettle();

    expect(find.text('Recommended port: UDP 23253'), findsOneWidget);
  });

  // ── Part G: direct running-game scan uses same flow ───────────────────

  testWidgets('direct_running_game_scan_uses_same_two_step_flow_test', (
    tester,
  ) async {
    final client = _TwoStepClient(candidates: const [_runningCandidate]);
    client.obsByStage['after_launch'] = [_obs('udp', 27015, 'high')];
    client.obsByStage['room_created'] = [_obs('udp', 23253, 'high')];
    await tester.pumpWidget(app(client));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(OutlinedButton, 'Detect running Steam games/apps'),
    );
    await tester.pumpAndSettle();
    final directScan = find.widgetWithText(
      OutlinedButton,
      'Scan ports directly',
    );
    await tester.ensureVisible(directScan);
    await tester.tap(directScan);
    await tester.pumpAndSettle();

    // Same two-step controls appear; no auto-scan.
    expect(client.scanCalls, isEmpty);
    expect(
      find.widgetWithText(OutlinedButton, 'Game is running'),
      findsOneWidget,
    );
    final roomBtn = tester.widget<OutlinedButton>(
      find.byKey(const Key('direct_12345_scan_room')),
    );
    expect(roomBtn.onPressed, isNull);

    await tapLaunch(tester);
    expect(client.scanCalls.last['stage'], 'after_launch');
    expect(client.scanCalls.last['targetPid'], 12345);
    final roomBtnAfter = tester.widget<OutlinedButton>(
      find.byKey(const Key('direct_12345_scan_room')),
    );
    expect(roomBtnAfter.onPressed, isNotNull);
  });

  testWidgets('direct_running_game_scan_does_not_save_profile_test', (
    tester,
  ) async {
    final client = _TwoStepClient(candidates: const [_runningCandidate]);
    client.obsByStage['after_launch'] = [_obs('udp', 27015, 'high')];
    await tester.pumpWidget(app(client));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(OutlinedButton, 'Detect running Steam games/apps'),
    );
    await tester.pumpAndSettle();
    final directScan = find.widgetWithText(
      OutlinedButton,
      'Scan ports directly',
    );
    await tester.ensureVisible(directScan);
    await tester.tap(directScan);
    await tester.pumpAndSettle();
    await tapLaunch(tester);

    expect(client.createGameCalls, 0);
    expect(client.games, isEmpty);
  });

  // ── Part F: prefill remains a manual session action ───────────────────

  testWidgets('best_port_prefill_remains_manual_session_action_test', (
    tester,
  ) async {
    final client = _TwoStepClient(games: const [_game]);
    client.obsByStage['after_launch'] = [_obs('udp', 27015, 'high')];
    client.obsByStage['room_created'] = [_obs('udp', 27015, 'high')];
    await tester.pumpWidget(app(client));
    await tester.pumpAndSettle();
    await expandSavedGame(tester);
    await tapLaunch(tester);
    await tapRoom(tester);
    await tester.tap(find.byKey(const Key('generate_suggestion_g_two_step')));
    await tester.pumpAndSettle();

    final usePort = find.byKey(const Key('use_port_in_room_connection'));
    await tester.ensureVisible(usePort);
    await tester.tap(usePort);
    await tester.pumpAndSettle();

    // The action only prefills Room Connection; it must not create/join a
    // session or save a game.
    expect(client.prefills, hasLength(1));
    expect(client.prefills.single.gamePort, 27015);
    expect(client.prefills.single.source, 'saved_game_scan');
    expect(client.createSessionCalls, 0);
    expect(client.joinSessionCalls, 0);
    expect(client.createGameCalls, 0);
  });
}

// ── Configurable fake client ──────────────────────────────────────────────

class _TwoStepClient extends MockBackendClient {
  _TwoStepClient({
    List<GameProfileDto> games = const [],
    this.candidates = const [],
  }) : games = List<GameProfileDto>.from(games);

  final List<GameProfileDto> games;
  final List<RunningGameCandidateDto> candidates;
  final Map<String, List<PortObservationDto>> obsByStage = {};
  ProfileSuggestionDto Function(List<ScanSnapshotDto> snapshots)? suggestStub;

  final prefills = <RoomConnectionPrefill>[];
  final scanCalls = <Map<String, Object?>>[];
  int createGameCalls = 0;
  int createSessionCalls = 0;
  int joinSessionCalls = 0;

  @override
  Future<List<GameProfileDto>> listGames() async =>
      List<GameProfileDto>.from(games);

  @override
  Future<List<RunningGameCandidateDto>> detectRunningGames() async =>
      candidates;

  @override
  Future<ScanSnapshotDto> scanProcessPortSnapshot({
    int? targetPid,
    String? targetExe,
    String stage = 'manual',
    String? platformHint,
  }) async {
    scanCalls.add({
      'targetPid': targetPid,
      'targetExe': targetExe,
      'stage': stage,
      'platformHint': platformHint,
    });
    return ScanSnapshotDto(
      stage: stage,
      timestampMs: 1,
      targetPid: targetPid,
      targetExe: targetExe,
      detectedPlatform: platformHint,
      observations: obsByStage[stage] ?? const [],
    );
  }

  @override
  Future<ProfileSuggestionDto> suggestProcessPortProfile({
    required List<ScanSnapshotDto> snapshots,
    String? platformHint,
    String? steamAppid,
    String? gameName,
    Map<String, Object?>? curatedProfile,
  }) async {
    if (suggestStub != null) return suggestStub!(snapshots);
    return ProfileSuggestionDto(
      gameName: gameName,
      platform: 'generic',
      recommendedMode: 'udp_only',
      confidence: 'high',
      candidateRules: const [
        CandidateRuleDto(
          type: 'udp_forward',
          protocol: 'udp',
          localPort: 27015,
          targetPort: 27015,
          confidence: 'high',
          source: 'observed',
        ),
      ],
    );
  }

  @override
  Future<GameProfileDto> createGame({
    required String displayName,
    required String executablePath,
    String? workingDirectory,
    List<String>? launchArgs,
    String? notes,
  }) async {
    createGameCalls += 1;
    return super.createGame(
      displayName: displayName,
      executablePath: executablePath,
      workingDirectory: workingDirectory,
      launchArgs: launchArgs,
      notes: notes,
    );
  }

  @override
  Future<SessionInfo> createSession({
    required String serverHost,
    required int serverPort,
    required int serverUdpPort,
    required String playerName,
    required int gameServerPort,
    required String bindHost,
    required int bindPort,
    bool forceRelay = true,
    AdapterConfig? adapterConfig,
  }) async {
    createSessionCalls += 1;
    return super.createSession(
      serverHost: serverHost,
      serverPort: serverPort,
      serverUdpPort: serverUdpPort,
      playerName: playerName,
      gameServerPort: gameServerPort,
      bindHost: bindHost,
      bindPort: bindPort,
      forceRelay: forceRelay,
      adapterConfig: adapterConfig,
    );
  }

  @override
  Future<SessionInfo> joinSession({
    required String serverHost,
    required int serverPort,
    required int serverUdpPort,
    required String roomId,
    required String playerName,
    required String gameServerHost,
    int? gameServerPort,
    bool forceRelay = true,
    AdapterConfig? adapterConfig,
  }) async {
    joinSessionCalls += 1;
    return super.joinSession(
      serverHost: serverHost,
      serverPort: serverPort,
      serverUdpPort: serverUdpPort,
      roomId: roomId,
      playerName: playerName,
      gameServerHost: gameServerHost,
      gameServerPort: gameServerPort,
      forceRelay: forceRelay,
      adapterConfig: adapterConfig,
    );
  }
}
