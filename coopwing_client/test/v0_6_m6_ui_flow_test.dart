import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coopwing_client/models/app_event.dart';
import 'package:coopwing_client/models/app_settings.dart';
import 'package:coopwing_client/models/backend_api_models.dart';
import 'package:coopwing_client/models/backend_health.dart';
import 'package:coopwing_client/models/doctor_report.dart';
import 'package:coopwing_client/models/game_profile.dart';
import 'package:coopwing_client/models/nic_api_models.dart';
import 'package:coopwing_client/models/server_preset.dart';
import 'package:coopwing_client/screens/my_games_screen.dart';
import 'package:coopwing_client/services/backend_client.dart';
import 'package:coopwing_client/services/localization.dart';

void main() {
  setUp(() {
    disableDesktopDropForTesting = true;
  });

  tearDown(() {
    disableDesktopDropForTesting = false;
  });

  Widget _buildTestableWidget(BackendClient client) {
    return ListenableBuilder(
      listenable: Localization(),
      builder: (context, _) {
        return MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: MyGamesScreen(client: client)),
          ),
        );
      },
    );
  }

  // Completes both two-step scans for the first expanded game card.
  Future<void> completeBothScans(
    WidgetTester tester, {
    String launchLabel = 'Game is running',
    String roomLabel = 'Room is open',
  }) async {
    await tester.tap(find.text(launchLabel));
    await tester.pumpAndSettle();
    await tester.tap(find.text(roomLabel));
    await tester.pumpAndSettle();
  }

  testWidgets('scan_stage_button_test', (WidgetTester tester) async {
    Localization().setLanguage(Language.en);
    final client = FakeBackendClient();
    client.games = [
      const GameProfileDto(
        gameId: 'g_test',
        displayName: 'Test Game',
        executablePath: 'C:\\Games\\TestGame\\game.exe',
        createdAt: 0.0,
        updatedAt: 0.0,
      ),
    ];

    await tester.pumpWidget(_buildTestableWidget(client));
    await tester.pumpAndSettle();

    // Expand the game card
    await tester.tap(find.byIcon(Icons.expand_more));
    await tester.pumpAndSettle();

    expect(find.text('Scan game network ports'), findsOneWidget);
    expect(find.textContaining('After starting the game'), findsOneWidget);

    // Click "Game is running"
    await tester.tap(find.text('Game is running'));
    await tester.pumpAndSettle();

    expect(client.scanCalls.length, 1);
    expect(client.scanCalls[0]['stage'], 'after_launch');
    expect(client.scanCalls[0]['targetExe'], 'C:\\Games\\TestGame\\game.exe');

    // Should show step-one progress and no raw snapshot debug text.
    expect(find.text('Step 1 complete: post-launch scan'), findsOneWidget);
    expect(find.textContaining('Snapshots:'), findsNothing);
  });

  testWidgets('profile_suggestion_card_test', (WidgetTester tester) async {
    Localization().setLanguage(Language.en);
    final client = FakeBackendClient();
    client.games = [
      const GameProfileDto(
        gameId: 'g_test',
        displayName: 'Test Game',
        executablePath: 'C:\\Games\\TestGame\\game.exe',
        createdAt: 0.0,
        updatedAt: 0.0,
      ),
    ];

    await tester.pumpWidget(_buildTestableWidget(client));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.expand_more));
    await tester.pumpAndSettle();

    // Scan once to allow suggestion generation
    await completeBothScans(tester);

    // Click Generate Suggestion
    await tester.ensureVisible(
      find.byKey(const Key('generate_suggestion_g_test')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('generate_suggestion_g_test')));
    await tester.pumpAndSettle();

    expect(client.suggestCalls.length, 1);
    expect(find.text('Profile recommendation'), findsWidgets);
    expect(find.text('STEAM'), findsOneWidget);
    expect(find.text('Steam Profile'), findsOneWidget);
    expect(find.text('High'), findsOneWidget);
  });

  testWidgets('apply_profile_confirmation_test', (WidgetTester tester) async {
    Localization().setLanguage(Language.en);
    final client = FakeBackendClient();
    client.games = [
      const GameProfileDto(
        gameId: 'g_test',
        displayName: 'Test Game',
        executablePath: 'C:\\Games\\TestGame\\game.exe',
        createdAt: 0.0,
        updatedAt: 0.0,
      ),
    ];

    await tester.pumpWidget(_buildTestableWidget(client));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.expand_more));
    await tester.pumpAndSettle();

    await completeBothScans(tester);

    await tester.ensureVisible(
      find.byKey(const Key('generate_suggestion_g_test')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('generate_suggestion_g_test')));
    await tester.pumpAndSettle();

    // Check that we can apply
    final applyBtn = find.byKey(const Key('apply_suggestion_btn_g_test'));
    expect(applyBtn, findsOneWidget);

    // Tap Apply
    await tester.ensureVisible(applyBtn);
    await tester.pumpAndSettle();
    await tester.tap(applyBtn);
    await tester.pumpAndSettle();

    // Verify confirmation dialog is visible
    expect(find.text('Confirm Application'), findsOneWidget);
    expect(
      find.textContaining('override your current confirmed ports'),
      findsOneWidget,
    );

    // Tap confirm in dialog
    final confirmBtn = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.widgetWithText(FilledButton, 'Apply recommended profile'),
    );
    await tester.tap(confirmBtn);
    await tester.pumpAndSettle();

    // Verify confirmGamePorts called with high/medium ports
    expect(client.confirmCalls.length, 1);
    expect(client.confirmCalls[0]['udpPorts'], [27015]);

    // Verify snapshots/suggestion cleared on success
    expect(find.text('Profile recommendation'), findsNothing);
    expect(find.textContaining('Snapshots:'), findsNothing);
  });

  testWidgets('advanced_diagnostics_steam_test', (WidgetTester tester) async {
    Localization().setLanguage(Language.en);
    final client = FakeBackendClient();
    client.games = [
      const GameProfileDto(
        gameId: 'g_test',
        displayName: 'Test Game',
        executablePath: 'C:\\Games\\TestGame\\game.exe',
        createdAt: 0.0,
        updatedAt: 0.0,
      ),
    ];

    await tester.pumpWidget(_buildTestableWidget(client));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.expand_more));
    await tester.pumpAndSettle();

    await completeBothScans(tester);

    await tester.ensureVisible(
      find.byKey(const Key('generate_suggestion_g_test')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('generate_suggestion_g_test')));
    await tester.pumpAndSettle();

    // Expand Advanced Diagnostics
    final advancedTile = find.byKey(
      const Key('advanced_diagnostics_tile_g_test'),
    );
    await tester.ensureVisible(advancedTile);
    await tester.pumpAndSettle();
    await tester.tap(advancedTile);
    await tester.pumpAndSettle();

    expect(find.text('steam_p2p_suspicion'), findsOneWidget);
    expect(find.text('sdr_suspicion'), findsOneWidget);
    expect(find.textContaining('Ignored unrelated items'), findsOneWidget);
    expect(find.textContaining('Process tree'), findsOneWidget);
  });

  testWidgets('primary_card_does_not_show_raw_pid_or_json_test', (
    WidgetTester tester,
  ) async {
    Localization().setLanguage(Language.en);
    final client = FakeBackendClient();
    client.games = [
      const GameProfileDto(
        gameId: 'g_test',
        displayName: 'Test Game',
        executablePath: 'C:\\Games\\TestGame\\game.exe',
        createdAt: 0.0,
        updatedAt: 0.0,
      ),
    ];

    await tester.pumpWidget(_buildTestableWidget(client));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.expand_more));
    await tester.pumpAndSettle();

    await completeBothScans(tester);

    await tester.ensureVisible(
      find.byKey(const Key('generate_suggestion_g_test')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('generate_suggestion_g_test')));
    await tester.pumpAndSettle();

    // Check raw trees, rule lists, and JSON are NOT visible on primary card
    expect(find.textContaining('99: BH6.exe'), findsNothing);
    expect(find.textContaining('UDP :27015 -> :27015'), findsNothing);
    expect(find.textContaining('"recommended_mode":'), findsNothing);
  });

  testWidgets('primary_steam_warning_is_localized_and_generic_test', (
    WidgetTester tester,
  ) async {
    Localization().setLanguage(Language.zh);
    final client = FakeBackendClient();
    client.games = [
      const GameProfileDto(
        gameId: 'g_test',
        displayName: '测试游戏',
        executablePath: 'C:\\Games\\TestGame\\game.exe',
        createdAt: 0.0,
        updatedAt: 0.0,
      ),
    ];
    client.suggestProfileStub = (snapshots, name) {
      return const ProfileSuggestionDto(
        platform: 'steam',
        recommendedMode: 'steam_profile',
        confidence: 'high',
        warnings: [
          'Steam platform detected with only medium/low candidates. '
              'Steamworks P2P / SDR games may not be convertible.',
        ],
        candidateRules: [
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
    };

    await tester.pumpWidget(_buildTestableWidget(client));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.expand_more));
    await tester.pumpAndSettle();

    await completeBothScans(tester, launchLabel: '已启动游戏', roomLabel: '已开启房间');

    await tester.ensureVisible(
      find.byKey(const Key('generate_suggestion_g_test')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('generate_suggestion_g_test')));
    await tester.pumpAndSettle();

    expect(
      find.text(
        '这些是 Steam 相关候选端口，不代表已验证可用。Steamworks/P2P/SDR 游戏不一定能转换成本地局域网式转发。',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('only medium/low candidates'), findsNothing);
    expect(find.textContaining('Steam platform detected'), findsNothing);
  });

  testWidgets('localization_m6_keys_test', (WidgetTester tester) async {
    final loc = Localization();

    // Test zh
    loc.resetForTesting(locale: const Locale('zh', 'CN'));
    expect(loc.get('scanGameNetworkPorts'), '扫描游戏网络端口');
    expect(loc.get('scanStageGameLaunched'), '游戏已启动');
    expect(loc.get('ignoredNoise'), '已忽略的无关项');
    expect(loc.get('matchedSteamPresets'), '匹配的 Steam 预设');
    expect(loc.get('candidateRules'), '候选规则');
    expect(loc.get('steamP2pSuspicion'), 'Steam P2P 疑似程度');
    expect(loc.get('sdrSuspicion'), 'SDR 疑似程度');
    expect(loc.get('scanStageStartHint'), '请先启动游戏，再按当前阶段扫描。');
    expect(
      loc.get('steamP2pMayNotConvertWarning'),
      '这些是 Steam 相关候选端口，不代表已验证可用。Steamworks/P2P/SDR 游戏不一定能转换成本地局域网式转发。',
    );

    // Test en
    loc.resetForTesting(locale: const Locale('en', 'US'));
    expect(loc.get('scanGameNetworkPorts'), 'Scan game network ports');
    expect(loc.get('scanStageGameLaunched'), 'Game launched');
    expect(loc.get('ignoredNoise'), 'Ignored unrelated items');
    expect(loc.get('matchedSteamPresets'), 'Matched Steam Presets');
    expect(loc.get('candidateRules'), 'Candidate Rules');
    expect(loc.get('steamP2pSuspicion'), 'steam_p2p_suspicion');
    expect(loc.get('sdrSuspicion'), 'sdr_suspicion');
    expect(
      loc.get('scanStageStartHint'),
      'Start the game first, then scan each stage.',
    );
    expect(
      loc.get('steamP2pMayNotConvertWarning'),
      'These are Steam-related candidate ports, not verified working ports. Steamworks/P2P/SDR games may not be convertible into LAN-style forwarding.',
    );
  });

  testWidgets('apply_button_disabled_for_not_recommended_test', (
    WidgetTester tester,
  ) async {
    Localization().setLanguage(Language.en);
    final client = FakeBackendClient();
    client.games = [
      const GameProfileDto(
        gameId: 'g_test',
        displayName: 'Test Game',
        executablePath: 'C:\\Games\\TestGame\\game.exe',
        createdAt: 0.0,
        updatedAt: 0.0,
      ),
    ];

    // Stub to return not_recommended
    client.suggestProfileStub = (snapshots, name) {
      return const ProfileSuggestionDto(
        platform: 'generic',
        recommendedMode: 'not_recommended',
        confidence: 'none',
        candidateRules: [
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
    };

    await tester.pumpWidget(_buildTestableWidget(client));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.expand_more));
    await tester.pumpAndSettle();

    await completeBothScans(tester);

    await tester.ensureVisible(
      find.byKey(const Key('generate_suggestion_g_test')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('generate_suggestion_g_test')));
    await tester.pumpAndSettle();

    // Verify Apply button is disabled
    final applyBtnFinder = find.byKey(const Key('apply_suggestion_btn_g_test'));
    expect(applyBtnFinder, findsOneWidget);
    final button = tester.widget<FilledButton>(applyBtnFinder);
    expect(button.onPressed, isNull);
  });

  testWidgets('apply_button_disabled_when_no_safe_concrete_ports_test', (
    WidgetTester tester,
  ) async {
    Localization().setLanguage(Language.en);
    final client = FakeBackendClient();
    client.games = [
      const GameProfileDto(
        gameId: 'g_test',
        displayName: 'Test Game',
        executablePath: 'C:\\Games\\TestGame\\game.exe',
        createdAt: 0.0,
        updatedAt: 0.0,
      ),
    ];

    // Stub to return only low confidence rules
    client.suggestProfileStub = (snapshots, name) {
      return const ProfileSuggestionDto(
        platform: 'generic',
        recommendedMode: 'udp_only',
        confidence: 'low',
        candidateRules: [
          CandidateRuleDto(
            type: 'udp_forward',
            protocol: 'udp',
            localPort: 27015,
            targetPort: 27015,
            confidence: 'low',
            source: 'observed',
          ),
        ],
      );
    };

    await tester.pumpWidget(_buildTestableWidget(client));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.expand_more));
    await tester.pumpAndSettle();

    await completeBothScans(tester);

    await tester.ensureVisible(
      find.byKey(const Key('generate_suggestion_g_test')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('generate_suggestion_g_test')));
    await tester.pumpAndSettle();

    // Verify Apply button is disabled because the only rule is low confidence (not safe)
    final applyBtnFinder = find.byKey(const Key('apply_suggestion_btn_g_test'));
    final button = tester.widget<FilledButton>(applyBtnFinder);
    expect(button.onPressed, isNull);
  });

  testWidgets('steam_profile_confirmation_warning_test', (
    WidgetTester tester,
  ) async {
    Localization().setLanguage(Language.en);
    final client = FakeBackendClient();
    client.games = [
      const GameProfileDto(
        gameId: 'g_test',
        displayName: 'Test Game',
        executablePath: 'C:\\Games\\TestGame\\game.exe',
        createdAt: 0.0,
        updatedAt: 0.0,
      ),
    ];

    client.suggestProfileStub = (snapshots, name) {
      return const ProfileSuggestionDto(
        platform: 'steam',
        recommendedMode: 'steam_profile',
        confidence: 'high',
        candidateRules: [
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
    };

    await tester.pumpWidget(_buildTestableWidget(client));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.expand_more));
    await tester.pumpAndSettle();

    await completeBothScans(tester);

    await tester.ensureVisible(
      find.byKey(const Key('generate_suggestion_g_test')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('generate_suggestion_g_test')));
    await tester.pumpAndSettle();

    final applyBtn = find.byKey(const Key('apply_suggestion_btn_g_test'));
    await tester.ensureVisible(applyBtn);
    await tester.pumpAndSettle();
    await tester.tap(applyBtn);
    await tester.pumpAndSettle();

    // Verify confirmation warning text is shown
    expect(
      find.text(
        'These are Steam-related candidate ports, not verified working ports. Steamworks/P2P/SDR games may not be convertible into LAN-style forwarding.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('apply_failure_keeps_snapshots_and_suggestion_test', (
    WidgetTester tester,
  ) async {
    Localization().setLanguage(Language.en);
    final client = FakeBackendClient();
    client.games = [
      const GameProfileDto(
        gameId: 'g_test',
        displayName: 'Test Game',
        executablePath: 'C:\\Games\\TestGame\\game.exe',
        createdAt: 0.0,
        updatedAt: 0.0,
      ),
    ];

    // Stub confirmGamePorts to fail
    client.confirmGamePortsStub = (gameId, tcpPorts, udpPorts) async {
      throw Exception('Apply failed backend error');
    };

    await tester.pumpWidget(_buildTestableWidget(client));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.expand_more));
    await tester.pumpAndSettle();

    await completeBothScans(tester);

    await tester.ensureVisible(
      find.byKey(const Key('generate_suggestion_g_test')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('generate_suggestion_g_test')));
    await tester.pumpAndSettle();

    final applyBtn = find.byKey(const Key('apply_suggestion_btn_g_test'));
    await tester.ensureVisible(applyBtn);
    await tester.pumpAndSettle();
    await tester.tap(applyBtn);
    await tester.pumpAndSettle();

    final confirmBtn = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.widgetWithText(FilledButton, 'Apply recommended profile'),
    );
    await tester.tap(confirmBtn);
    await tester.pumpAndSettle();

    // Verify snapshots and suggestions are NOT cleared on failure
    expect(find.text('Profile recommendation'), findsOneWidget);
    expect(find.text('Step 2 complete: post-room scan'), findsOneWidget);

    // Verify error feedback is displayed
    expect(
      find.textContaining('Could not apply the recommended profile'),
      findsOneWidget,
    );
    expect(find.textContaining('Apply failed backend error'), findsNothing);
  });

  testWidgets('advanced_diagnostics_collapsed_by_default_test', (
    WidgetTester tester,
  ) async {
    Localization().setLanguage(Language.en);
    final client = FakeBackendClient();
    client.games = [
      const GameProfileDto(
        gameId: 'g_test',
        displayName: 'Test Game',
        executablePath: 'C:\\Games\\TestGame\\game.exe',
        createdAt: 0.0,
        updatedAt: 0.0,
      ),
    ];

    await tester.pumpWidget(_buildTestableWidget(client));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.expand_more));
    await tester.pumpAndSettle();

    await completeBothScans(tester);

    await tester.ensureVisible(
      find.byKey(const Key('generate_suggestion_g_test')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('generate_suggestion_g_test')));
    await tester.pumpAndSettle();

    // Check that ExpansionTile starts as collapsed (checking its kids are not laid out/visible)
    expect(find.text('steam_p2p_suspicion'), findsNothing);
  });
}

class FakeBackendClient implements BackendClient {
  List<GameProfileDto> games = [];

  final List<Map<String, dynamic>> scanCalls = [];
  final List<Map<String, dynamic>> suggestCalls = [];
  final List<Map<String, dynamic>> confirmCalls = [];

  ScanSnapshotDto? Function(String stage, String? targetExe)? scanSnapshotStub;
  ProfileSuggestionDto? Function(
    List<ScanSnapshotDto> snapshots,
    String? gameName,
  )?
  suggestProfileStub;
  Future<GameProfileDto> Function(
    String gameId,
    List<int> tcpPorts,
    List<int> udpPorts,
  )?
  confirmGamePortsStub;

  @override
  Future<List<GameProfileDto>> listGames() async => games;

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
    if (scanSnapshotStub != null) {
      final res = scanSnapshotStub!(stage, targetExe);
      if (res != null) return res;
    }
    return ScanSnapshotDto(
      stage: stage,
      timestampMs: 123456,
      targetPid: 99,
      targetExe: targetExe,
      detectedPlatform: 'steam',
      processTree: const [
        ProcessInfoDto(pid: 99, name: 'BH6.exe', exe: 'BH6.exe'),
      ],
      observations: const [
        PortObservationDto(
          protocol: 'udp',
          localAddress: '0.0.0.0',
          localPort: 27015,
          processRole: 'target_game',
          confidence: 'high',
        ),
      ],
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
    suggestCalls.add({
      'snapshots': snapshots,
      'platformHint': platformHint,
      'steamAppid': steamAppid,
      'gameName': gameName,
    });
    if (suggestProfileStub != null) {
      final res = suggestProfileStub!(snapshots, gameName);
      if (res != null) return res;
    }
    return ProfileSuggestionDto(
      gameName: gameName,
      platform: 'steam',
      recommendedMode: 'steam_profile',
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
      diagnostics: const {
        'steam_p2p_suspicion': 'high',
        'sdr_suspicion': 'none',
        'ignored_noise_count': 0,
      },
    );
  }

  @override
  Future<GameProfileDto> confirmGamePorts(
    String gameId, {
    required List<int> tcpPorts,
    required List<int> udpPorts,
  }) async {
    confirmCalls.add({
      'gameId': gameId,
      'tcpPorts': tcpPorts,
      'udpPorts': udpPorts,
    });
    if (confirmGamePortsStub != null) {
      return confirmGamePortsStub!(gameId, tcpPorts, udpPorts);
    }
    return const GameProfileDto(
      gameId: 'g_id',
      displayName: 'BH6',
      executablePath: 'BH6.exe',
      createdAt: 0.0,
      updatedAt: 0.0,
    );
  }

  @override
  Future<HealthStatus> health() async => const HealthStatus(
    status: 'ok',
    version: '1.0.0',
    uptimeSeconds: 100,
    backend: 's2pass',
    mode: 'fake',
  );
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
  }) async => throw UnimplementedError();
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
  }) async => throw UnimplementedError();
  @override
  Future<SessionInfo> getSessionStatus(String sessionId) async =>
      throw UnimplementedError();
  @override
  Future<List<SessionInfo>> listSessions() async => [];
  @override
  Future<List<SessionEvent>> getSessionLogs(String sessionId) async => [];
  @override
  Future<SessionInfo> stopSession(String sessionId) async =>
      throw UnimplementedError();
  @override
  Future<LanDiscoveryStatus> getLanDiscoveryStatus() async =>
      LanDiscoveryStatus.stopped();
  @override
  Future<LanDiscoveryStatus> startLanDiscovery() async =>
      LanDiscoveryStatus.stopped();
  @override
  Future<LanDiscoveryStatus> stopLanDiscovery() async =>
      LanDiscoveryStatus.stopped();
  @override
  Future<LanDiscoveryPeersResponse> getLanDiscoveryPeers() async =>
      const LanDiscoveryPeersResponse(running: false, peers: []);
  @override
  Future<SecondaryIpRecommendation> getSecondaryIpRecommendation() async =>
      throw UnimplementedError();
  @override
  Future<Map<String, dynamic>> releaseSecondaryIp() async => {};
  @override
  Future<Map<String, dynamic>> getSecondaryIpStatus() async => {};
  @override
  Future<ProcessPortScanResult> scanProcessPorts(int pid) async =>
      throw UnimplementedError();
  @override
  Future<NicObservedState> getNicObservedState() async =>
      throw UnimplementedError();
  @override
  Future<NicManagedState> getNicManagedState() async =>
      throw UnimplementedError();
  @override
  Future<NicDryRunResult> previewNicChanges({
    required String selectedAdapterGuid,
    required String candidateSecondaryIpv4,
    int? candidatePrefixLength,
    bool crossSubnetOverrideEnabled = false,
  }) async => throw UnimplementedError();
  @override
  Future<NicAddSecondaryIpResult> addNicSecondaryIp({
    required String selectedAdapterGuid,
    required String candidateSecondaryIpv4,
    int? candidatePrefixLength,
    required bool explicitConfirmation,
    String? confirmationText,
  }) async => throw UnimplementedError();
  @override
  Future<NicEnableCoexistenceResult> enableNicCoexistence({
    required String selectedAdapterGuid,
    required bool explicitConfirmation,
    int? expectedInterfaceIndex,
    String? expectedCurrentState,
    String? confirmationText,
  }) async => throw UnimplementedError();
  @override
  Future<NicRestoreManagedResult> restoreNicManaged({
    required String selectedAdapterGuid,
    required bool explicitConfirmation,
    bool restoreCoexistenceIfManaged = true,
    int? expectedInterfaceIndex,
    String? expectedManagedIp,
    String? confirmationText,
  }) async => throw UnimplementedError();
  @override
  Future<BackendHealth> getHealth() async => const BackendHealth(
    status: BackendConnectionStatus.connected,
    version: '1.0.0',
    uptimeSeconds: 100,
  );
  @override
  Future<AppSettings> getSettings() async => const AppSettings(
    defaultServerId: 'server',
    backendApiPort: 21520,
    logLevel: 'INFO',
    developerMode: true,
    theme: 'dark',
  );
  @override
  Future<AppSettings> saveSettings(AppSettings settings) async => settings;
  @override
  Future<List<ServerPreset>> getServers() async => [];
  @override
  Future<ServerPreset> updateServerHost(String serverId, String host) async =>
      throw UnimplementedError();
  @override
  Future<List<GameProfile>> getProfiles() async => [];
  @override
  Future<GameProfile> createProfileDraftFromExe(String path) async =>
      throw UnimplementedError();
  @override
  Future<GameProfile> saveProfile(GameProfile profile) async => profile;
  @override
  Future<void> deleteProfile(String profileId) async {}
  @override
  Future<void> launchGame(String profileId) async {}
  @override
  Future<void> stopGame(String profileId) async {}
  @override
  Future<DoctorReport> runDoctor() async => throw UnimplementedError();
  @override
  Future<String> getDoctorStatus() async => '';
  @override
  Future<List<DoctorReport>> getDoctorReports() async => [];
  @override
  Future<DoctorReport?> getLastReport() async => null;
  @override
  Future<List<LogEvent>> getLogs() async => [];
  @override
  Stream<AppEvent> streamEvents() => const Stream.empty();
  @override
  Future<GameProfileDto> createGame({
    required String displayName,
    required String executablePath,
    String? workingDirectory,
    List<String>? launchArgs,
    String? notes,
  }) async => throw UnimplementedError();
  @override
  Future<GameProfileDto> getGame(String gameId) async =>
      throw UnimplementedError();
  @override
  Future<void> deleteGame(String gameId) async {}
  @override
  Future<ScanResultDto> scanGamePorts(
    String gameId, {
    String stage = 'manual',
    int? processId,
    bool includeLowConfidence = false,
  }) async => throw UnimplementedError();

  @override
  Future<List<RunningGameCandidateDto>> detectRunningGames() async => const [];
}
