import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coopwing_client/app.dart';
import 'package:coopwing_client/models/backend_api_models.dart';
import 'package:coopwing_client/models/game_profile.dart';
import 'package:coopwing_client/models/room_connection_prefill.dart';
import 'package:coopwing_client/screens/my_games_screen.dart';
import 'package:coopwing_client/services/http_backend_client.dart';
import 'package:coopwing_client/services/localization.dart';
import 'package:coopwing_client/services/mock_backend_client.dart';

void main() {
  setUp(() {
    disableDesktopDropForTesting = true;
  });

  tearDown(() {
    disableDesktopDropForTesting = false;
  });

  test('Executable path draft parses exe paths only', () {
    final draft = executablePathDraftFromPath(
      r'"C:\Games\Example Game\ExampleGame.exe"',
    );

    expect(draft, isNotNull);
    expect(draft!.executablePath, r'C:\Games\Example Game\ExampleGame.exe');
    expect(draft.displayName, 'ExampleGame');
    expect(draft.workingDirectory, r'C:\Games\Example Game');
    expect(
      executablePathDraftFromPath(r'C:\Games\Example Game\readme.txt'),
      isNull,
    );
  });

  test('Dropped executable paths normalize Windows paths and file URIs', () {
    expect(
      normalizeDroppedExecutablePath(r'C:\Games\Example Game\ExampleGame.EXE'),
      r'C:\Games\Example Game\ExampleGame.EXE',
    );
    expect(
      normalizeDroppedExecutablePath(
        'file:///C:/Games/Example%20Game/%E6%B8%B8%E6%88%8F.EXE',
      ),
      r'C:\Games\Example Game\游戏.EXE',
    );
    expect(
      normalizeDroppedExecutablePath(r'C:\Games\Example Game\readme.txt'),
      isNull,
    );
    expect(
      normalizeDroppedExecutablePath('https://example.com/game.exe'),
      isNull,
    );
    expect(normalizeDroppedExecutablePath(''), isNull);
  });

  test('Dropped executable paths reject existing directories', () {
    final tempDir = Directory.systemTemp.createTempSync('coopwing_drop_test_');
    final exeDirectory = Directory(
      '${tempDir.path}${Platform.pathSeparator}Folder.exe',
    );
    try {
      exeDirectory.createSync();
      expect(normalizeDroppedExecutablePath(exeDirectory.path), isNull);
    } finally {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('packaged_or_release_default_backend_is_not_mock_test', () {
    final httpClient = HttpBackendClient();
    addTearDown(httpClient.dispose);

    final selected = defaultPreviewBackendClient(httpClient: httpClient);

    expect(selected, same(httpClient));
    expect(selected, isNot(isA<MockBackendClient>()));
  });

  test('mock_backend_still_available_for_tests_test', () {
    final httpClient = HttpBackendClient();
    final mockClient = MockBackendClient();
    addTearDown(httpClient.dispose);
    addTearDown(mockClient.dispose);

    final selected = defaultPreviewBackendClient(
      httpClient: httpClient,
      injectedClient: mockClient,
    );

    expect(selected, same(mockClient));
  });

  testWidgets(
    'Home prioritizes room shortcuts and keeps technical notes in About',
    (tester) async {
      Localization().setLanguage(Language.en);
      await tester.pumpWidget(const S2PassPreviewApp());
      await tester.pumpAndSettle();
      expect(find.text('Co-opWinG'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
      expect(find.text('合翼卫？卫什么啊？何意味啊。'), findsOneWidget);
      expect(find.text('Create Room'), findsOneWidget);
      expect(find.text('Join Room'), findsOneWidget);
      expect(find.text('My Games'), findsWidgets);
      expect(find.text('View all'), findsOneWidget);
      expect(find.text('Open'), findsNothing);
      expect(find.textContaining('Generic TCP+UDP Bundle'), findsNothing);
      expect(
        find.textContaining('LAN room visibility is not guaranteed'),
        findsNothing,
      );
      expect(
        find.byTooltip(Localization().get('home_short_warning')),
        findsOneWidget,
      );
      expect(find.textContaining('v0.4 Preview'), findsNothing);
      await tester.tap(find.byKey(const Key('nav-5')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Generic TCP+UDP Bundle'), findsWidgets);
    },
  );

  testWidgets(
    'Home shortcuts open the requested localized form, including repeated visits',
    (tester) async {
      Localization().setLanguage(Language.zh);
      await tester.pumpWidget(const S2PassPreviewApp());
      await tester.pumpAndSettle();
      expect(find.text('今天想和谁一起玩？'), findsOneWidget);
      expect(find.textContaining('通过本地后端创建或加入 v0.6.1 Preview 房间'), findsNothing);
      Future<void> press(Finder target) async {
        await tester.ensureVisible(target);
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await press(find.byKey(const Key('home-join')));
      expect(find.byKey(const Key('join-room-id-field')), findsOneWidget);
      expect(
        find.textContaining('通过本地后端创建或加入 v0.6.1 Preview 房间'),
        findsOneWidget,
      );
      await press(find.text('创建房间').first);
      await press(find.text('高级'));
      await press(find.byKey(const Key('nav-0')));
      await press(find.byKey(const Key('home-join')));
      expect(find.byKey(const Key('join-room-id-field')), findsOneWidget);
      await press(find.byKey(const Key('nav-0')));
      await press(find.byKey(const Key('home-create')));
      expect(find.byKey(const Key('create-game-port-field')), findsOneWidget);
    },
  );

  testWidgets('My Games add form fills defaults from exe path', (tester) async {
    Localization().setLanguage(Language.en);
    await tester.pumpWidget(const S2PassPreviewApp());
    await tester.pumpAndSettle();

    await tester.tap(find.text('My Games').first);
    await tester.pumpAndSettle();

    expect(
      find.textContaining('process port detection preview'),
      findsOneWidget,
    );
    expect(find.textContaining('TCP/UDP candidates'), findsOneWidget);
    expect(find.text('Drag your game .exe here'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Add Game').first);
    await tester.pumpAndSettle();

    expect(find.textContaining('Paste or drag a .exe path'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, 'Executable Path'),
      r'C:\Games\Example Game\ExampleGame.exe',
    );
    await tester.pumpAndSettle();

    final nameField = tester.widget<TextField>(
      find.widgetWithText(TextField, 'Game Name'),
    );
    final workDirField = tester.widget<TextField>(
      find.widgetWithText(TextField, 'Working Directory (optional)'),
    );
    expect(nameField.controller?.text, 'ExampleGame');
    expect(workDirField.controller?.text, r'C:\Games\Example Game');
  });

  testWidgets('My Games add form rejects non exe path without saving', (
    tester,
  ) async {
    Localization().setLanguage(Language.en);
    await tester.pumpWidget(const S2PassPreviewApp());
    await tester.pumpAndSettle();

    await tester.tap(find.text('My Games').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Add Game').first);
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextField, 'Executable Path'),
      r'C:\Games\Example Game\readme.txt',
    );
    await tester.tap(find.text('Apply path'));
    await tester.pumpAndSettle();

    expect(find.text('Provide a .exe executable path.'), findsOneWidget);
  });

  testWidgets('add_game_button_opens_dialog_test', (tester) async {
    Localization().setLanguage(Language.en);
    final client = _RunningGamesClient(candidates: const []);
    addTearDown(client.dispose);

    await tester.pumpWidget(_myGamesTestApp(client));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FilledButton, 'Add Game').first);
    await tester.pumpAndSettle();

    expect(find.textContaining('Paste or drag a .exe path'), findsOneWidget);
  });

  testWidgets('empty_state_add_game_button_opens_dialog_test', (tester) async {
    Localization().setLanguage(Language.en);
    final client = _RunningGamesClient(candidates: const []);
    addTearDown(client.dispose);

    await tester.pumpWidget(_myGamesTestApp(client));
    await tester.pumpAndSettle();

    final emptyStateButton = find.widgetWithText(OutlinedButton, 'Add Game');
    await tester.ensureVisible(emptyStateButton);
    await tester.tap(emptyStateButton);
    await tester.pumpAndSettle();

    expect(find.textContaining('Paste or drag a .exe path'), findsOneWidget);
  });

  testWidgets('running_games_button_calls_client_test', (tester) async {
    Localization().setLanguage(Language.en);
    final client = _RunningGamesClient(candidates: _runningGameCandidates);
    addTearDown(client.dispose);

    await tester.pumpWidget(_myGamesTestApp(client));
    await tester.pumpAndSettle();

    await tester.tap(
      find.widgetWithText(OutlinedButton, 'Detect running Steam games/apps'),
    );
    await tester.pumpAndSettle();

    expect(client.detectCalls, 1);
  });

  testWidgets('running_games_list_renders_candidate_test', (tester) async {
    Localization().setLanguage(Language.en);
    final client = _RunningGamesClient(candidates: _runningGameCandidates);
    addTearDown(client.dispose);

    await tester.pumpWidget(_myGamesTestApp(client));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(OutlinedButton, 'Detect running Steam games/apps'),
    );
    await tester.pumpAndSettle();

    expect(find.text('Running Steam games/apps detected'), findsOneWidget);
    expect(find.text('Resident Evil 6'), findsOneWidget);
    expect(find.textContaining('Steam AppID: 221040'), findsOneWidget);
    expect(find.textContaining('PID: 12345'), findsOneWidget);
    expect(find.textContaining(r'D:\SteamLibrary'), findsOneWidget);
  });

  testWidgets('use_running_game_opens_add_game_flow_test', (tester) async {
    Localization().setLanguage(Language.en);
    final tempDir = Directory.systemTemp.createTempSync(
      'coopwing_running_game_',
    );
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final exe = File('${tempDir.path}${Platform.pathSeparator}BH6.exe');
    exe.writeAsBytesSync(const []);
    final client = _RunningGamesClient(
      candidates: _runningGameCandidatesWithExe(exe.path),
    );
    addTearDown(client.dispose);

    await tester.pumpWidget(_myGamesTestApp(client));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(OutlinedButton, 'Detect running Steam games/apps'),
    );
    await tester.pumpAndSettle();
    final useThisGame = find.widgetWithText(FilledButton, 'Use this game');
    await tester.ensureVisible(useThisGame);
    await tester.tap(useThisGame);
    await tester.pumpAndSettle();

    expect(find.textContaining('Paste or drag a .exe path'), findsOneWidget);
    final pathField = tester.widget<TextField>(
      find.widgetWithText(TextField, 'Executable Path'),
    );
    final nameField = tester.widget<TextField>(
      find.widgetWithText(TextField, 'Game Name'),
    );
    expect(pathField.controller?.text, exe.path);
    expect(nameField.controller?.text, 'BH6');
  });

  testWidgets('use_running_game_rejects_nonexistent_exe_test', (tester) async {
    Localization().setLanguage(Language.en);
    final client = _RunningGamesClient(candidates: _runningGameCandidates);
    addTearDown(client.dispose);

    await tester.pumpWidget(_myGamesTestApp(client));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(OutlinedButton, 'Detect running Steam games/apps'),
    );
    await tester.pumpAndSettle();
    final useThisGame = find.widgetWithText(FilledButton, 'Use this game');
    await tester.ensureVisible(useThisGame);
    await tester.tap(useThisGame);
    await tester.pumpAndSettle();

    expect(
      find.text(
        'The detected executable does not exist. Make sure the game is still running or add it manually.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Paste or drag a .exe path'), findsNothing);
  });

  testWidgets('no_running_games_message_test', (tester) async {
    Localization().setLanguage(Language.en);
    final client = _RunningGamesClient(candidates: const []);
    addTearDown(client.dispose);

    await tester.pumpWidget(_myGamesTestApp(client));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(OutlinedButton, 'Detect running Steam games/apps'),
    );
    await tester.pumpAndSettle();

    expect(
      find.textContaining('No running Steam games/apps detected'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Mock mode does not show fake running games.'),
      findsOneWidget,
    );
  });

  testWidgets('delete_game_removes_saved_game_from_ui_test', (tester) async {
    Localization().setLanguage(Language.en);
    final client = _RunningGamesClient(
      candidates: const [],
      games: const [
        GameProfileDto(
          gameId: 'g_delete',
          displayName: 'Delete Me',
          executablePath: r'C:\Games\DeleteMe\DeleteMe.exe',
          createdAt: 0,
          updatedAt: 0,
        ),
      ],
    );
    addTearDown(client.dispose);

    await tester.pumpWidget(_myGamesTestApp(client));
    await tester.pumpAndSettle();
    expect(find.text('Delete Me'), findsOneWidget);

    await tester.ensureVisible(find.byIcon(Icons.expand_more));
    await tester.tap(find.byIcon(Icons.expand_more));
    await tester.pumpAndSettle();
    final deleteButton = find.widgetWithText(TextButton, 'Delete Game');
    await tester.ensureVisible(deleteButton);
    await tester.tap(deleteButton);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete Game'));
    await tester.pumpAndSettle();

    expect(client.deleteCalls, 1);
    expect(find.text('Delete Me'), findsNothing);
  });

  testWidgets('delete_game_clears_local_scan_and_suggestion_state_test', (
    tester,
  ) async {
    Localization().setLanguage(Language.en);
    final client = _RunningGamesClient(
      candidates: const [],
      games: const [
        GameProfileDto(
          gameId: 'g_scan_delete',
          displayName: 'Scan Delete',
          executablePath: r'C:\Games\ScanDelete\ScanDelete.exe',
          createdAt: 0,
          updatedAt: 0,
        ),
      ],
    );
    addTearDown(client.dispose);

    await tester.pumpWidget(_myGamesTestApp(client));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byIcon(Icons.expand_more));
    await tester.tap(find.byIcon(Icons.expand_more));
    await tester.pumpAndSettle();
    await _completeSavedTwoStepScans(tester);
    final generateSaved = find.byKey(
      const Key('generate_suggestion_g_scan_delete'),
    );
    await tester.ensureVisible(generateSaved);
    await tester.tap(generateSaved);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('suggestion_card_g_scan_delete')),
      findsOneWidget,
    );

    final deleteButton = find.widgetWithText(TextButton, 'Delete Game');
    await tester.ensureVisible(deleteButton);
    await tester.tap(deleteButton);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete Game'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('suggestion_card_g_scan_delete')),
      findsNothing,
    );
    expect(find.text('Scan Delete'), findsNothing);
  });

  testWidgets(
    'delete_game_not_found_removes_stale_ui_entry_or_refreshes_test',
    (tester) async {
      Localization().setLanguage(Language.en);
      final client = _RunningGamesClient(
        candidates: const [],
        throwDeleteNotFound: true,
        games: const [
          GameProfileDto(
            gameId: 'stale_wallpaper64',
            displayName: 'wallpaper64',
            executablePath:
                r'D:\Steam\steamapps\common\wallpaper_engine\wallpaper64.exe',
            createdAt: 0,
            updatedAt: 0,
          ),
        ],
      );
      addTearDown(client.dispose);

      await tester.pumpWidget(_myGamesTestApp(client));
      await tester.pumpAndSettle();
      expect(find.text('wallpaper64'), findsOneWidget);

      await tester.ensureVisible(find.byIcon(Icons.expand_more));
      await tester.tap(find.byIcon(Icons.expand_more));
      await tester.pumpAndSettle();
      final deleteButton = find.widgetWithText(TextButton, 'Delete Game');
      await tester.ensureVisible(deleteButton);
      await tester.tap(deleteButton);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete Game'));
      await tester.pumpAndSettle();

      expect(client.deleteCalls, 1);
      expect(find.text('wallpaper64'), findsNothing);
    },
  );

  testWidgets('delete_game_backend_failure_keeps_entry_and_shows_error_test', (
    tester,
  ) async {
    Localization().setLanguage(Language.en);
    final client = _RunningGamesClient(
      candidates: const [],
      throwDeleteFailure: true,
      games: const [
        GameProfileDto(
          gameId: 'delete_failure',
          displayName: 'Keep Me',
          executablePath: r'C:\Games\KeepMe\KeepMe.exe',
          createdAt: 0,
          updatedAt: 0,
        ),
      ],
    );
    addTearDown(client.dispose);

    await tester.pumpWidget(_myGamesTestApp(client));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byIcon(Icons.expand_more));
    await tester.tap(find.byIcon(Icons.expand_more));
    await tester.pumpAndSettle();
    final deleteButton = find.widgetWithText(TextButton, 'Delete Game');
    await tester.ensureVisible(deleteButton);
    await tester.tap(deleteButton);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete Game'));
    await tester.pumpAndSettle();

    expect(find.text('Keep Me'), findsOneWidget);
    expect(find.textContaining('DELETE_FAILED'), findsOneWidget);
  });

  testWidgets('running_game_scan_directly_button_test', (tester) async {
    Localization().setLanguage(Language.en);
    final client = _RunningGamesClient(candidates: _runningGameCandidates);
    addTearDown(client.dispose);

    await tester.pumpWidget(_myGamesTestApp(client));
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

    // Expanding the panel does not auto-scan; the two-step buttons appear.
    expect(client.scanSnapshotCalls, 0);
    expect(find.text('Temporary scan, not saved as a game.'), findsOneWidget);
    expect(find.text('Game is running'), findsOneWidget);
    expect(find.text('Room is open'), findsOneWidget);

    final launchBtn = find.widgetWithText(OutlinedButton, 'Game is running');
    await tester.ensureVisible(launchBtn);
    await tester.tap(launchBtn);
    await tester.pumpAndSettle();
    expect(client.scanSnapshotCalls, 1);
  });

  testWidgets('direct_scan_uses_candidate_pid_and_exe_test', (tester) async {
    Localization().setLanguage(Language.en);
    final client = _RunningGamesClient(candidates: _runningGameCandidates);
    addTearDown(client.dispose);

    await tester.pumpWidget(_myGamesTestApp(client));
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
    final launchBtn = find.widgetWithText(OutlinedButton, 'Game is running');
    await tester.ensureVisible(launchBtn);
    await tester.tap(launchBtn);
    await tester.pumpAndSettle();

    expect(client.lastSnapshotPid, 12345);
    expect(
      client.lastSnapshotExe,
      r'D:\SteamLibrary\steamapps\common\Resident Evil 6\BH6.exe',
    );
    expect(client.lastSnapshotStage, 'after_launch');
    expect(client.lastSnapshotPlatformHint, 'steam');
  });

  testWidgets('direct_scan_does_not_create_game_profile_test', (tester) async {
    Localization().setLanguage(Language.en);
    final client = _RunningGamesClient(candidates: _runningGameCandidates);
    addTearDown(client.dispose);

    await tester.pumpWidget(_myGamesTestApp(client));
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
    final launchBtn = find.widgetWithText(OutlinedButton, 'Game is running');
    await tester.ensureVisible(launchBtn);
    await tester.tap(launchBtn);
    await tester.pumpAndSettle();

    expect(client.createGameCalls, 0);
    expect(client.games, isEmpty);
  });

  testWidgets('direct_scan_can_generate_suggestion_test', (tester) async {
    Localization().setLanguage(Language.en);
    final client = _RunningGamesClient(candidates: _runningGameCandidates);
    addTearDown(client.dispose);

    await tester.pumpWidget(_myGamesTestApp(client));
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
    await _completeDirectTwoStepScans(tester);
    final generateDirect = find.byKey(
      const Key('generate_direct_suggestion_12345'),
    );
    await tester.ensureVisible(generateDirect);
    await tester.tap(generateDirect);
    await tester.pumpAndSettle();

    expect(client.suggestCalls, 1);
    expect(find.text('Profile recommendation'), findsOneWidget);
    expect(
      find.textContaining('Best candidate port: UDP 27015'),
      findsOneWidget,
    );
  });

  testWidgets('use_port_in_room_connection_prefill_request_test', (
    tester,
  ) async {
    Localization().setLanguage(Language.en);
    final client = _RunningGamesClient(candidates: _runningGameCandidates);
    addTearDown(client.dispose);

    await tester.pumpWidget(_myGamesTestApp(client));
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
    await _completeDirectTwoStepScans(tester);
    final generateDirect = find.byKey(
      const Key('generate_direct_suggestion_12345'),
    );
    await tester.ensureVisible(generateDirect);
    await tester.tap(generateDirect);
    await tester.pumpAndSettle();
    final usePort = find.widgetWithText(
      OutlinedButton,
      'Use this port in Room Connection',
    );
    await tester.ensureVisible(usePort);
    await tester.tap(usePort);
    await tester.pumpAndSettle();

    expect(client.prefills, hasLength(1));
    expect(client.prefills.single.gamePort, 27015);
    expect(client.prefills.single.protocol, 'udp');
    expect(client.prefills.single.source, 'running_game_direct_scan');
    expect(client.createGameCalls, 0);
  });

  testWidgets('direct_scan_timeout_resets_loading_state_test', (tester) async {
    Localization().setLanguage(Language.en);
    final client = _RunningGamesClient(
      candidates: _runningGameCandidates,
      throwScanTimeout: true,
    );
    addTearDown(client.dispose);

    await tester.pumpWidget(_myGamesTestApp(client));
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
    final launchBtn = find.widgetWithText(OutlinedButton, 'Game is running');
    await tester.ensureVisible(launchBtn);
    await tester.tap(launchBtn);
    await tester.pumpAndSettle();

    expect(
      find.textContaining(
        'Port scan timed out. The game may still be starting',
      ),
      findsOneWidget,
    );
    // Loading state reset: the launch scan button is interactive again.
    expect(
      tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'Game is running').last,
          )
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('direct_scan_timeout_keeps_existing_state_test', (tester) async {
    Localization().setLanguage(Language.en);
    final client = _RunningGamesClient(candidates: _runningGameCandidates);
    addTearDown(client.dispose);

    await tester.pumpWidget(_myGamesTestApp(client));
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
    expect(find.text('Temporary scan, not saved as a game.'), findsOneWidget);

    // First step succeeds.
    final launchBtn = find.widgetWithText(OutlinedButton, 'Game is running');
    await tester.ensureVisible(launchBtn);
    await tester.tap(launchBtn);
    await tester.pumpAndSettle();
    expect(find.text('Step 1 complete: post-launch scan'), findsOneWidget);

    // Second step times out: previous successful launch state is preserved.
    client.throwScanTimeoutNow = true;
    final roomBtn = find.widgetWithText(OutlinedButton, 'Room is open');
    await tester.ensureVisible(roomBtn);
    await tester.tap(roomBtn);
    await tester.pumpAndSettle();

    expect(find.text('Temporary scan, not saved as a game.'), findsOneWidget);
    expect(find.text('Step 1 complete: post-launch scan'), findsOneWidget);
    expect(find.textContaining('Port scan timed out.'), findsOneWidget);
  });

  test('best_candidate_port_selects_high_confidence_observed_rule_test', () {
    final best = selectBestCandidatePort(
      const ProfileSuggestionDto(
        platform: 'generic',
        recommendedMode: 'bundle',
        confidence: 'high',
        candidateRules: [
          CandidateRuleDto(
            type: 'udp_forward',
            protocol: 'udp',
            localPort: 40000,
            targetPort: 40000,
            confidence: 'medium',
            source: 'observed',
          ),
          CandidateRuleDto(
            type: 'tcp_forward',
            protocol: 'tcp',
            localPort: 27015,
            targetPort: 27015,
            confidence: 'high',
            reasons: ['target_game observed listening socket'],
            source: 'observed',
          ),
        ],
      ),
    );

    expect(best?.port, 27015);
    expect(best?.protocol, 'tcp');
  });

  test('no_use_port_button_when_no_safe_candidate_test', () {
    final best = selectBestCandidatePort(
      const ProfileSuggestionDto(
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
      ),
    );

    expect(best, isNull);
  });

  testWidgets('Doctor Settings and About copy reflects v0.6.1 Bundle scope', (
    tester,
  ) async {
    Localization().setLanguage(Language.en);
    await tester.pumpWidget(const S2PassPreviewApp());
    await tester.pumpAndSettle();

    await tester.tap(find.text('Doctor').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('does not support TCP'), findsNothing);
    expect(
      find.textContaining('LAN Discovery only finds Co-opWinG instances'),
      findsOneWidget,
    );
    expect(
      find.textContaining('This tool does not modify system network settings.'),
      findsOneWidget,
    );

    await tester.tap(find.text('Settings').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('experimental UDP bridge mode'), findsNothing);
    expect(
      find.textContaining('experimental forwarding/diagnostics options'),
      findsOneWidget,
    );

    await tester.tap(find.text('About').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('Generic UDP relay validation'), findsNothing);
    expect(find.textContaining('does not support TCP'), findsNothing);
    expect(find.textContaining('Co-opWinG v0.6.1 Preview'), findsWidgets);
    expect(find.textContaining('Generic TCP+UDP Bundle'), findsWidgets);
    expect(
      find.textContaining(
        'Default Bundle mode starts TCP forwarding, UDP forwarding',
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining('LAN room visibility is not guaranteed'),
      findsOneWidget,
    );
    expect(find.textContaining('relay-only multi-peer room'), findsOneWidget);
    expect(find.textContaining('LAN Discovery'), findsWidgets);
    expect(find.textContaining('v0.3'), findsNothing);
  });

  testWidgets('Settings default Relay/root host drives Room Connection', (
    tester,
  ) async {
    Localization().setLanguage(Language.en);
    await tester.pumpWidget(const S2PassPreviewApp());
    await tester.pumpAndSettle();

    await tester.tap(find.text('Settings').first);
    await tester.pumpAndSettle();

    expect(
      find.widgetWithText(TextField, 'Default Relay/root host (default_relay)'),
      findsOneWidget,
    );
    expect(
      find.text(
        'Used as the default VPS/relay server address for create/join room.',
      ),
      findsOneWidget,
    );
    expect(find.text('relay.example.invalid'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextField, 'Default Relay/root host (default_relay)'),
      '203.0.113.7',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Save').first);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Room Connection').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('python -m backend.server'), findsNothing);
    expect(
      find.text('Local backend: managed automatically (127.0.0.1:21520)'),
      findsOneWidget,
    );

    await tester.ensureVisible(find.text('Advanced'));
    await tester.tap(find.text('Advanced'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Advanced Backend Settings'));
    await tester.tap(find.text('Advanced Backend Settings'));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(TextField, 'Relay/root host'), findsOneWidget);
    expect(find.text('203.0.113.7'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Backend HTTP host'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Backend HTTP port'), findsOneWidget);
    expect(find.text('127.0.0.1'), findsWidgets);
    expect(find.text('21520'), findsOneWidget);
  });

  testWidgets('Settings shows Chinese Relay/root host wording', (tester) async {
    Localization().setLanguage(Language.zh);
    await tester.pumpWidget(const S2PassPreviewApp());
    await tester.pumpAndSettle();

    await tester.tap(find.text('设置').first);
    await tester.pumpAndSettle();

    expect(
      find.widgetWithText(TextField, '默认 Relay/root 主机 (default_relay)'),
      findsOneWidget,
    );
    expect(find.text('用于创建 / 加入房间时的默认 VPS/中继服务器地址。'), findsOneWidget);
  });
}

const _runningGameCandidates = [
  RunningGameCandidateDto(
    pid: 12345,
    ppid: 1000,
    processName: 'BH6.exe',
    exe: r'D:\SteamLibrary\steamapps\common\Resident Evil 6\BH6.exe',
    platform: 'steam',
    steamAppid: '221040',
    displayName: 'Resident Evil 6',
    installDir: 'Resident Evil 6',
    confidence: 'high',
    reasons: [
      'process executable is under Steam library',
      'matched appmanifest installdir',
      'process is currently running',
    ],
  ),
];

List<RunningGameCandidateDto> _runningGameCandidatesWithExe(String exe) => [
  RunningGameCandidateDto(
    pid: 12345,
    ppid: 1000,
    processName: 'BH6.exe',
    exe: exe,
    platform: 'steam',
    steamAppid: '221040',
    displayName: 'Resident Evil 6',
    installDir: 'Resident Evil 6',
    confidence: 'high',
    reasons: const [
      'process executable is under Steam library',
      'matched appmanifest installdir',
      'process is currently running',
    ],
  ),
];

Widget _myGamesTestApp(_RunningGamesClient client) {
  return MaterialApp(
    home: Scaffold(
      body: MyGamesScreen(
        client: client,
        onUsePortInRoomConnection: (prefill) {
          client.prefills.add(prefill);
        },
      ),
    ),
  );
}

// Completes both two-step scans for an expanded saved-game card.
Future<void> _completeSavedTwoStepScans(WidgetTester tester) async {
  final launchBtn = find.widgetWithText(OutlinedButton, 'Game is running');
  await tester.ensureVisible(launchBtn);
  await tester.tap(launchBtn);
  await tester.pumpAndSettle();
  final roomBtn = find.widgetWithText(OutlinedButton, 'Room is open');
  await tester.ensureVisible(roomBtn);
  await tester.tap(roomBtn);
  await tester.pumpAndSettle();
}

// Completes both two-step scans for an expanded direct running-game panel.
Future<void> _completeDirectTwoStepScans(WidgetTester tester) async {
  final launchBtn = find.widgetWithText(OutlinedButton, 'Game is running');
  await tester.ensureVisible(launchBtn);
  await tester.tap(launchBtn);
  await tester.pumpAndSettle();
  final roomBtn = find.widgetWithText(OutlinedButton, 'Room is open');
  await tester.ensureVisible(roomBtn);
  await tester.tap(roomBtn);
  await tester.pumpAndSettle();
}

class _RunningGamesClient extends MockBackendClient {
  _RunningGamesClient({
    required this.candidates,
    List<GameProfileDto> games = const [],
    this.throwScanTimeout = false,
    this.throwDeleteNotFound = false,
    this.throwDeleteFailure = false,
  }) : games = List<GameProfileDto>.from(games);

  final List<RunningGameCandidateDto> candidates;
  final List<GameProfileDto> games;
  final bool throwScanTimeout;
  bool throwScanTimeoutNow = false;
  final bool throwDeleteNotFound;
  final bool throwDeleteFailure;
  final prefills = <RoomConnectionPrefill>[];
  int detectCalls = 0;
  int deleteCalls = 0;
  int createGameCalls = 0;
  int scanSnapshotCalls = 0;
  int suggestCalls = 0;
  int? lastSnapshotPid;
  String? lastSnapshotExe;
  String? lastSnapshotStage;
  String? lastSnapshotPlatformHint;

  @override
  Future<List<GameProfileDto>> listGames() async =>
      List<GameProfileDto>.from(games);

  @override
  Future<List<RunningGameCandidateDto>> detectRunningGames() async {
    detectCalls += 1;
    return candidates;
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
  Future<void> deleteGame(String gameId) async {
    deleteCalls += 1;
    if (throwDeleteFailure) {
      throw const BackendError(
        code: 'DELETE_FAILED',
        message: 'Delete failed.',
      );
    }
    if (throwDeleteNotFound) {
      games.removeWhere((game) => game.gameId == gameId);
      throw const BackendError(
        code: 'GAME_NOT_FOUND',
        message: 'Game profile not found.',
      );
    }
    final before = games.length;
    games.removeWhere((game) => game.gameId == gameId);
    if (games.length == before) {
      throw const BackendError(
        code: 'GAME_NOT_FOUND',
        message: 'Game profile not found.',
      );
    }
  }

  @override
  Future<ScanSnapshotDto> scanProcessPortSnapshot({
    int? targetPid,
    String? targetExe,
    String stage = 'manual',
    String? platformHint,
  }) async {
    scanSnapshotCalls += 1;
    lastSnapshotPid = targetPid;
    lastSnapshotExe = targetExe;
    lastSnapshotStage = stage;
    lastSnapshotPlatformHint = platformHint;
    if (throwScanTimeout || throwScanTimeoutNow) {
      throw const BackendError(code: 'BACKEND_TIMEOUT', message: 'Timed out.');
    }
    return ScanSnapshotDto(
      stage: stage,
      timestampMs: 1000,
      targetPid: targetPid,
      targetExe: targetExe,
      detectedPlatform: platformHint,
      steamAppid: '221040',
      observations: [
        PortObservationDto(
          protocol: 'udp',
          localAddress: '0.0.0.0',
          localPort: 27015,
          pid: targetPid,
          processName: 'BH6.exe',
          processRole: 'target_game',
          confidence: 'high',
          reasons: const ['target_game owns observed UDP endpoint'],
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
    suggestCalls += 1;
    return ProfileSuggestionDto(
      gameName: gameName,
      platform: platformHint ?? 'steam',
      recommendedMode: 'bundle',
      confidence: 'high',
      candidateRules: const [
        CandidateRuleDto(
          type: 'udp_forward',
          protocol: 'udp',
          localPort: 27015,
          targetPort: 27015,
          confidence: 'high',
          reasons: ['target_game owns observed UDP endpoint'],
          source: 'observed',
        ),
      ],
    );
  }
}
