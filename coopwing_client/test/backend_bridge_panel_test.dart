import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coopwing_client/models/backend_api_models.dart';
import 'package:coopwing_client/models/doctor_report.dart';
import 'package:coopwing_client/models/room_connection_prefill.dart';
import 'package:coopwing_client/services/http_backend_client.dart';
import 'package:coopwing_client/services/mock_backend_client.dart';
import 'package:coopwing_client/services/localization.dart';
import 'package:coopwing_client/widgets/backend_bridge_panel.dart';

void main() {
  setUp(() {
    Localization().setLanguage(Language.en);
  });

  testWidgets('use_port_in_room_connection_prefills_port_test', (tester) async {
    final client = _CapturingMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(
      _bridgeTestApp(
        client,
        prefill: const RoomConnectionPrefill(
          gamePort: 27015,
          protocol: 'udp',
          source: 'running_game_direct_scan',
          requestId: 1,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final createPortField = tester.widget<TextField>(
      find.descendant(
        of: find.byKey(const Key('create-game-port-field')),
        matching: find.byType(TextField),
      ),
    );
    expect(createPortField.controller?.text, '27015');
    expect(client.createCalls, 0);
    expect(client.joinCalls, 0);
  });

  testWidgets('room_connection_still_requires_manual_create_or_join_test', (
    tester,
  ) async {
    final client = _CapturingMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(
      _bridgeTestApp(
        client,
        prefill: const RoomConnectionPrefill(
          gamePort: 27015,
          protocol: 'bundle',
          source: 'saved_game_scan',
          requestId: 2,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(client.createCalls, 0);
    expect(client.joinCalls, 0);
    expect(find.widgetWithText(FilledButton, 'Create Room'), findsOneWidget);
  });

  testWidgets('NIC Safety panel is visible only in Advanced tab', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('nic-safety-panel')), findsNothing);
    await _switchToAdvancedTab(tester);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('nic-safety-panel')), findsOneWidget);
    expect(
      find.text('Advanced manual operation (Advanced panel only)'),
      findsOneWidget,
    );

    await _switchToRoomTab(tester);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('nic-safety-panel')), findsNothing);
  });

  testWidgets('Reset local display asks for confirmation and clears display', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: BackendBridgePanel(
              client: client,
              onRunDiagnostics: _testReport,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');
    await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
    await tester.pump();
    expect(find.text('Creating room...'), findsOneWidget);
    await tester.pumpAndSettle();

    expect(find.text('Advanced Diagnostics'), findsOneWidget);
    expect(find.text('session_id'), findsNothing);

    await _expandAdvancedDiagnostics(tester);
    expect(find.text('session_id'), findsOneWidget);

    expect(find.text('Current Session'), findsOneWidget);
    expect(find.text('Current Session Summary'), findsNothing);

    final resetButton = find.text('Reset local display').first;
    await tester.ensureVisible(resetButton);
    await tester.tap(resetButton);
    await tester.pumpAndSettle();

    expect(find.text('Reset local display?'), findsOneWidget);
    expect(
      find.textContaining('This only clears the local UI display.'),
      findsOneWidget,
    );

    await tester.tap(find.text('Reset').last);
    await tester.pumpAndSettle();

    expect(find.text('Create Room'), findsWidgets);
    expect(find.text('Current Session'), findsNothing);
    expect(find.text('session_id'), findsNothing);
    expect(find.textContaining('room_created'), findsNothing);
  });

  testWidgets('Stopped session keeps reset available and create join usable', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: BackendBridgePanel(
              client: client,
              onRunDiagnostics: _testReport,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');
    await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Stop Session'));
    await tester.tap(find.text('Stop Session'));
    await tester.pump();
    expect(find.text('Stopping session...'), findsOneWidget);
    await tester.pumpAndSettle();

    expect(find.text('stopped'), findsNothing);
    expect(find.text('Current Session Summary'), findsOneWidget);
    await _expandAdvancedDiagnostics(tester);
    expect(find.text('stopped'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Create Room'), findsOneWidget);
    expect(find.text('Reset local display'), findsOneWidget);
    expect(find.text('Stop Session'), findsNothing);
  });

  testWidgets('Create join modes show only the selected primary form', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    final playerNameField = tester.widget<TextField>(
      find.widgetWithText(TextField, 'Player name'),
    );
    expect(playerNameField.controller?.text, isEmpty);
    expect(playerNameField.decoration?.hintText, 'PlayerA');
    final initialCreateButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Create Room'),
    );
    expect(initialCreateButton.onPressed, isNull);
    final createFields = find.byKey(const Key('create-basic-fields'));
    expect(createFields, findsOneWidget);
    expect(
      find.descendant(
        of: createFields,
        matching: find.widgetWithText(TextField, 'Player name'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: createFields,
        matching: find.widgetWithText(TextField, 'Game / Bundle port'),
      ),
      findsOneWidget,
    );

    await _enterPlayerName(tester);
    final partialCreateButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Create Room'),
    );
    expect(partialCreateButton.onPressed, isNull);
    expect(find.widgetWithText(TextField, 'Game server port'), findsNothing);
    expect(find.widgetWithText(TextField, 'Game bind port'), findsNothing);
    expect(
      find.widgetWithText(TextField, 'Game / Bundle port'),
      findsOneWidget,
    );

    await _enterGameServerPort(tester, '27015');
    final enabledCreateButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Create Room'),
    );
    expect(enabledCreateButton.onPressed, isNotNull);

    expect(find.widgetWithText(FilledButton, 'Create Room'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Join Room'), findsNothing);
    expect(find.text('Room ID'), findsNothing);

    await tester.tap(find.text('Join Room'));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(FilledButton, 'Create Room'), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Join Room'), findsOneWidget);
    expect(find.text('Room ID'), findsOneWidget);
    final partialJoinButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Join Room'),
    );
    expect(partialJoinButton.onPressed, isNull);
    expect(find.widgetWithText(TextField, 'Game server port'), findsNothing);
    expect(find.widgetWithText(TextField, 'Game bind port'), findsNothing);
    expect(find.widgetWithText(TextField, 'Game / Bundle port'), findsNothing);

    await tester.enterText(find.widgetWithText(TextField, 'Room ID'), 'MOCK42');
    await tester.pump();
    final enabledJoinButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Join Room'),
    );
    expect(enabledJoinButton.onPressed, isNotNull);
  });

  testWidgets('Join room id does not update game or Bundle port fields', (
    tester,
  ) async {
    final client = _CapturingMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');
    await tester.tap(find.text('Join Room'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Room ID'), 'RN4Y78');
    await tester.pump();

    await _switchToAdvancedTab(tester);
    await tester.ensureVisible(find.text('Advanced Backend Settings'));
    await tester.tap(find.text('Advanced Backend Settings'));
    await tester.pumpAndSettle();
    final advancedPortField = tester.widget<TextField>(
      find.widgetWithText(TextField, 'Game bind port'),
    );
    expect(advancedPortField.controller?.text, '27015');
    expect(advancedPortField.controller?.text, isNot('RN4Y78'));

    await _switchToRoomTab(tester);
    await tester.tap(find.text('Create Room'));
    await tester.pumpAndSettle();
    final createPortField = tester.widget<TextField>(
      find.widgetWithText(TextField, 'Game / Bundle port'),
    );
    expect(createPortField.controller?.text, '27015');
    expect(createPortField.controller?.text, isNot('RN4Y78'));
  });

  testWidgets('Numeric Create port does not update Join room id', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');
    await tester.tap(find.text('Join Room'));
    await tester.pumpAndSettle();

    final roomIdField = tester.widget<TextField>(
      find.widgetWithText(TextField, 'Room ID'),
    );
    expect(roomIdField.controller?.text, isEmpty);
    expect(roomIdField.controller?.text, isNot('27015'));
  });

  testWidgets('Join accepts alphanumeric room id without game port', (
    tester,
  ) async {
    final client = _CapturingMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await tester.tap(find.text('Join Room'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Room ID'), 'RN4Y78');
    await tester.pump();

    final joinButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Join Room'),
    );
    expect(joinButton.onPressed, isNotNull);
    await tester.tap(find.widgetWithText(FilledButton, 'Join Room'));
    await tester.pumpAndSettle();

    expect(client.lastJoinGameServerPort, isNull);
    expect(client.lastJoinAdapterConfig?.adapterType, 'bundle');
    expect(client.lastJoinAdapterConfig?.targetPort, 0);
    expect(client.lastJoinServerHost, BackendBridgePanel.localPreviewRelayHost);
  });

  testWidgets('Create still requires a numeric game or Bundle port', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    var createButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Create Room'),
    );
    expect(createButton.onPressed, isNull);

    await tester.enterText(
      find.widgetWithText(TextField, 'Game / Bundle port'),
      'RN4Y78',
    );
    await tester.pump();
    createButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Create Room'),
    );
    expect(createButton.onPressed, isNull);
  });

  testWidgets('PID candidate apply updates port without changing room id', (
    tester,
  ) async {
    final client = _CapturingMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await tester.tap(find.text('Join Room'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Room ID'), 'RN4Y78');
    await tester.pump();

    await _switchToAdvancedTab(tester);
    await tester.enterText(
      find.widgetWithText(TextField, 'Process PID'),
      '4321',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Scan ports'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(OutlinedButton, 'Apply selected port'),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Advanced Backend Settings'));
    await tester.tap(find.text('Advanced Backend Settings'));
    await tester.pumpAndSettle();
    final advancedPortField = tester.widget<TextField>(
      find.widgetWithText(TextField, 'Game bind port'),
    );
    expect(advancedPortField.controller?.text, '27015');

    await _switchToRoomTab(tester);
    final roomIdField = tester.widget<TextField>(
      find.widgetWithText(TextField, 'Room ID'),
    );
    expect(roomIdField.controller?.text, 'RN4Y78');
  });

  testWidgets('Active session hides create join controls', (tester) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');
    await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
    await tester.pumpAndSettle();

    expect(find.text('Current Session'), findsOneWidget);
    expect(find.text('Current Session Summary'), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Stop Session'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Create Room'), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Join Room'), findsNothing);
  });

  testWidgets(
    'Running v2 session keeps participants visible and details collapsed',
    (tester) async {
      final client = MockBackendClient();
      addTearDown(client.dispose);

      await tester.pumpWidget(_bridgeTestApp(client));
      await tester.pumpAndSettle();

      await _enterPlayerName(tester);
      await _enterGameServerPort(tester, '27015');
      await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
      await tester.pumpAndSettle();

      expect(find.text('Game address'), findsOneWidget);
      expect(find.text('Players'), findsOneWidget);
      expect(find.text('3 / 4'), findsOneWidget);
      expect(find.text('Participants'), findsOneWidget);
      expect(find.text('Alice'), findsOneWidget);
      expect(find.text('Bob'), findsOneWidget);
      expect(find.text('Carol'), findsOneWidget);
      expect(find.text('Host'), findsOneWidget);
      expect(find.text('You'), findsOneWidget);
      expect(find.text('Advanced Diagnostics'), findsOneWidget);
      expect(find.text('Protocol'), findsNothing);
      expect(find.text('v2 relay-only'), findsNothing);
      expect(find.text('Host player ID'), findsNothing);
      expect(find.text('p_mock_alice'), findsNothing);
      expect(find.text('Room ready'), findsNothing);
      expect(find.text('Relay ready'), findsNothing);
      expect(find.text('Last room event'), findsNothing);
      expect(find.text('Peer endpoint'), findsNothing);
      expect(find.text('Relay target'), findsNothing);

      await _expandAdvancedDiagnostics(tester);

      expect(find.text('Protocol'), findsOneWidget);
      expect(find.text('v2 relay-only'), findsOneWidget);
      expect(find.text('Max players'), findsOneWidget);
      expect(find.text('Participant count'), findsOneWidget);
      expect(find.text('Host player ID'), findsNothing);
      expect(find.text('p_mock_alice'), findsNothing);
      expect(find.text('Room ready'), findsOneWidget);
      expect(find.text('Relay ready'), findsOneWidget);
      expect(find.text('Last room event'), findsOneWidget);
      expect(find.text('room_ready'), findsOneWidget);
      expect(find.text('Peer endpoint'), findsOneWidget);
      expect(find.text('198.51.100.44:42001'), findsOneWidget);
      expect(find.text('Relay target'), findsOneWidget);
      expect(find.text('relay.example.invalid:9001'), findsOneWidget);
      expect(find.textContaining('relay_token'), findsNothing);

      expect(find.text('session_id'), findsOneWidget);
      expect(find.text('player_id'), findsNothing);
      expect(find.text('Host player ID'), findsNothing);
      expect(find.text('p_mock_alice'), findsNothing);
      expect(find.text('mock_tcp_relay (tcp_relay)'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    },
  );

  testWidgets('Stopped v2 session displays closed room state', (tester) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');
    await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Stop Session'));
    await tester.tap(find.text('Stop Session'));
    await tester.pumpAndSettle();

    expect(find.text('Current Session Summary'), findsOneWidget);
    expect(find.text('Advanced Diagnostics'), findsOneWidget);
    expect(find.text('Room closed'), findsNothing);

    await _expandAdvancedDiagnostics(tester);

    expect(find.text('Room closed'), findsOneWidget);
    expect(find.text('Yes'), findsAtLeastNWidgets(1));
    expect(find.textContaining('relay_token'), findsNothing);
  });

  testWidgets('v1 session without participants does not render empty noise', (
    tester,
  ) async {
    final client = _AdapterStatusMockClient(null);
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');
    await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
    await tester.pumpAndSettle();

    expect(find.text('Current Session'), findsOneWidget);
    expect(find.text('Participants'), findsNothing);
    expect(find.text('No participant list yet'), findsNothing);
    expect(find.textContaining('relay_token'), findsNothing);
  });

  testWidgets('Missing peer endpoint shows unavailable without using relay', (
    tester,
  ) async {
    final client = _AdapterStatusMockClient(null, v2RelayWithoutPeer: true);
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');
    await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
    await tester.pumpAndSettle();

    expect(find.text('Advanced Diagnostics'), findsOneWidget);
    expect(find.text('Peer endpoint'), findsNothing);

    await _expandAdvancedDiagnostics(tester);

    expect(find.text('Peer endpoint'), findsOneWidget);
    expect(find.text('Not available yet'), findsOneWidget);
    expect(find.text('Relay target'), findsOneWidget);
    expect(find.text('relay.example.invalid:9001'), findsOneWidget);
  });

  testWidgets('Room Connection shows relay inactivity note', (tester) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await _switchToAdvancedTab(tester);
    expect(
      find.textContaining(
        'Rooms disconnect automatically after 30 minutes without relay traffic.',
      ),
      findsOneWidget,
    );

    await _switchToRoomTab(tester);
    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');
    await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining(
        'Rooms disconnect automatically after 30 minutes without relay traffic.',
      ),
      findsWidgets,
    );
  });

  testWidgets('Room Connection hides manual python backend launch text', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    expect(find.textContaining('python -m backend.server'), findsNothing);
    expect(
      find.text('Local backend: managed automatically (127.0.0.1:21520)'),
      findsOneWidget,
    );
  });

  testWidgets('LAN Discovery section renders initial stopped state', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();
    await _showLanDiscoverySection(tester);

    expect(find.text('LAN Discovery / 局域网发现'), findsOneWidget);
    expect(find.text('Stopped'), findsAtLeastNWidgets(1));
    expect(find.text('No peers found'), findsOneWidget);
    expect(find.text('Service port'), findsOneWidget);
    expect(find.text('Broadcast port'), findsOneWidget);
    expect(find.text('Peer count'), findsOneWidget);
  });

  testWidgets('LAN Discovery Start updates status and local peer id', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();
    await _showLanDiscoverySection(tester);

    await tester.tap(find.widgetWithText(FilledButton, 'Start discovery'));
    await tester.pump();
    expect(find.text('Starting LAN Discovery...'), findsOneWidget);
    await tester.pumpAndSettle();

    expect(find.text('Running'), findsAtLeastNWidgets(1));
    expect(find.text('peer_mock_local'), findsOneWidget);
    expect(find.text('Mock Nearby Co-opWinG'), findsOneWidget);
  });

  testWidgets('LAN Discovery Stop returns to stopped and clears peers', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();
    await _showLanDiscoverySection(tester);

    await tester.tap(find.widgetWithText(FilledButton, 'Start discovery'));
    await tester.pumpAndSettle();
    expect(find.text('Mock Nearby Co-opWinG'), findsOneWidget);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Stop discovery'));
    await tester.pump();
    expect(find.text('Stopping LAN Discovery...'), findsOneWidget);
    await tester.pumpAndSettle();

    expect(find.text('Stopped'), findsAtLeastNWidgets(1));
    expect(find.text('No peers found'), findsOneWidget);
    expect(find.text('Mock Nearby Co-opWinG'), findsNothing);
  });

  testWidgets('LAN Discovery Refresh peers displays passive peer details', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();
    await _showLanDiscoverySection(tester);

    await tester.tap(find.widgetWithText(FilledButton, 'Start discovery'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, 'Refresh peers'));
    await tester.pumpAndSettle();

    expect(find.text('Mock Nearby Co-opWinG'), findsOneWidget);
    expect(find.text('192.168.1.23:21520'), findsOneWidget);
    expect(find.textContaining('Version: 0.6.0-preview'), findsOneWidget);
    expect(find.textContaining('Last seen: 1.1s ago'), findsOneWidget);
    expect(find.textContaining('raw last_seen'), findsNothing);
  });

  testWidgets('LAN Discovery UI does not imply room join or protocol actions', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();
    await _showLanDiscoverySection(tester);

    expect(find.textContaining('Join room from peer'), findsNothing);
    expect(find.textContaining('Auto join'), findsNothing);
    expect(find.textContaining('Connect peer'), findsNothing);
    expect(
      find.textContaining('Co-opWinG instances, not rooms'),
      findsOneWidget,
    );
    expect(find.textContaining('CREATE_ROOM'), findsNothing);
    expect(find.textContaining('JOIN_ROOM'), findsNothing);
    expect(find.textContaining('RELAY_ENABLED'), findsNothing);
  });

  testWidgets('LAN Discovery remains refreshable after session created', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();
    await _showLanDiscoverySection(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Start discovery'));
    await tester.pumpAndSettle();

    await _switchToRoomTab(tester);
    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');
    await tester.ensureVisible(
      find.widgetWithText(FilledButton, 'Create Room'),
    );
    tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, 'Create Room'))
        .onPressed
        ?.call();
    await tester.pumpAndSettle();

    await _showLanDiscoverySection(tester);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Refresh peers'));
    await tester.pumpAndSettle();

    expect(find.text('Mock Nearby Co-opWinG'), findsOneWidget);

    // Drain any pending mock-delay timers triggered by tab switching.
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
  });

  testWidgets('Room Connection renders key Chinese preview copy', (
    tester,
  ) async {
    Localization().setLanguage(Language.zh);
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    expect(find.text('创建房间'), findsWidgets);
    expect(find.text('加入房间'), findsWidgets);
    expect(find.text('玩家名称'), findsOneWidget);

    await _switchToAdvancedTab(tester);
    expect(find.text('高级后端设置'), findsOneWidget);
    expect(find.textContaining('30 分钟无 relay 流量会自动断开'), findsOneWidget);

    await _switchToRoomTab(tester);
    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');
    await tester.tap(find.widgetWithText(FilledButton, '创建房间'));
    await tester.pumpAndSettle();

    expect(find.text('当前会话'), findsOneWidget);
    expect(find.text('房间 ID'), findsOneWidget);
    expect(find.text('停止会话'), findsOneWidget);
    expect(find.text('重置本地显示'), findsOneWidget);
    expect(find.textContaining('敏感中继凭证不会显示'), findsNothing);

    await _expandAdvancedDiagnostics(tester);
    expect(find.textContaining('敏感中继凭证不会显示'), findsOneWidget);
  });

  testWidgets('Language switch updates Room Connection labels', (tester) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(FilledButton, 'Create Room'), findsOneWidget);

    Localization().setLanguage(Language.zh);
    await tester.pumpAndSettle();

    expect(find.widgetWithText(FilledButton, '创建房间'), findsOneWidget);
    expect(find.text('玩家名称'), findsOneWidget);
  });

  testWidgets('Create join are disabled while backend is offline', (
    tester,
  ) async {
    final client = _SwitchableHealthMockClient()..online = false;
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    final createButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Create Room'),
    );
    expect(createButton.onPressed, isNull);
    expect(find.textContaining('Backend offline'), findsOneWidget);
  });

  testWidgets('Refresh health updates reachable backend to online real_core', (
    tester,
  ) async {
    final client = _SwitchableHealthMockClient()..online = false;
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    expect(find.text('offline'), findsOneWidget);

    client.online = true;
    await tester.tap(find.byIcon(Icons.refresh));
    await tester.pumpAndSettle();

    expect(find.text('online real_core'), findsOneWidget);
    expect(find.textContaining('Backend offline'), findsNothing);
  });

  testWidgets('Reset clears room id and returns to create mode', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await tester.tap(find.text('Join Room'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Room ID'), 'MOCK42');
    await tester.pump();
    await _enterGameServerPort(tester, '27015');
    await tester.tap(find.widgetWithText(FilledButton, 'Join Room'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Reset local display').first);
    await tester.tap(find.text('Reset local display').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reset').last);
    await tester.pumpAndSettle();

    expect(find.widgetWithText(FilledButton, 'Create Room'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Join Room'), findsNothing);
    expect(find.text('Room ID'), findsNothing);
    expect(find.text('MOCK42'), findsNothing);
  });

  testWidgets(
    'Offline active session disables stop but keeps reset available',
    (tester) async {
      final client = _SwitchableHealthMockClient();
      addTearDown(client.dispose);

      await tester.pumpWidget(_bridgeTestApp(client));
      await tester.pumpAndSettle();

      await _enterPlayerName(tester);
      await _enterGameServerPort(tester, '27015');
      await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
      await tester.pumpAndSettle();

      client.online = false;
      await tester.tap(find.byTooltip('Refresh health'));
      await tester.pumpAndSettle();

      final stopButton = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Stop Session'),
      );
      expect(stopButton.onPressed, isNull);
      expect(find.text('Reset local display'), findsWidgets);
    },
  );

  testWidgets('Create display and join prefill use room_created log room id', (
    tester,
  ) async {
    final client = _StaleCreateRoomMockClient();
    addTearDown(client.dispose);
    String? clipboardText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          final args = call.arguments;
          if (args is Map) {
            clipboardText = args['text'] as String?;
          }
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');
    await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
    await tester.pumpAndSettle();

    expect(find.text('STALE1'), findsNothing);
    expect(find.text('REAL42'), findsNothing);

    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    expect(find.text('REAL42'), findsOneWidget);
    expect(find.text('STALE1'), findsNothing);

    await tester.tap(find.byTooltip('Copy Room ID'));
    await tester.pump();
    expect(clipboardText, 'REAL42');

    await tester.tap(find.text('Stop Session'));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await tester.tap(find.text('Join Room'));
    await tester.pumpAndSettle();

    expect(find.text('REAL42'), findsWidgets);
    expect(find.widgetWithText(TextField, 'Room ID'), findsOneWidget);
  });

  testWidgets('Advanced settings show release relay defaults', (tester) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await tester.tap(find.text('Join Room'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Room ID'), 'MOCK42');
    await tester.pump();

    await _switchToAdvancedTab(tester);

    await tester.ensureVisible(find.text('Advanced Backend Settings'));
    await tester.tap(find.text('Advanced Backend Settings'));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(TextField, 'Backend HTTP host'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Backend HTTP port'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Relay/root host'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Relay TCP port'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Relay UDP port'), findsOneWidget);
    expect(find.text('relay.example.invalid'), findsOneWidget);
    expect(find.text('Default relay.example.invalid'), findsOneWidget);
    expect(find.text('127.0.0.1'), findsWidgets);
    expect(find.text('9000'), findsOneWidget);
    expect(find.text('9001'), findsOneWidget);
    expect(find.text('21520'), findsAtLeastNWidgets(1));
    expect(find.text('UDP + TCP Bundle'), findsOneWidget);
    expect(
      find.widgetWithText(TextField, 'Secondary IP address'),
      findsNothing,
    );
    expect(find.widgetWithText(TextField, 'Target interface'), findsNothing);
  });

  testWidgets('Advanced tab scans PID ports and renders candidates', (
    tester,
  ) async {
    final client = _CapturingMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();
    await _switchToAdvancedTab(tester);

    expect(find.text('PID Port Detection'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Process PID'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, 'Process PID'),
      '4321',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Scan ports'));
    await tester.pumpAndSettle();

    expect(client.lastScannedPid, 4321);
    expect(find.text('TCP 0.0.0.0:27015'), findsOneWidget);
    expect(find.text('UDP 0.0.0.0:27016'), findsOneWidget);
    expect(find.text('Listen / high'), findsOneWidget);
    expect(find.text('TCP LISTEN on 0.0.0.0:27015'), findsOneWidget);
  });

  testWidgets('Applying PID candidate updates Bundle shared port', (
    tester,
  ) async {
    final client = _CapturingMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();
    await _switchToAdvancedTab(tester);
    await tester.enterText(
      find.widgetWithText(TextField, 'Process PID'),
      '4321',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Scan ports'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(OutlinedButton, 'Apply selected port'),
    );
    await tester.pumpAndSettle();

    expect(
      find.text('Applied the selected port as the shared Bundle TCP/UDP port.'),
      findsOneWidget,
    );
    await _switchToRoomTab(tester);
    final basicPortField = tester.widget<TextField>(
      find.widgetWithText(TextField, 'Game / Bundle port'),
    );
    expect(basicPortField.controller?.text, '27015');
    await _switchToAdvancedTab(tester);
    await tester.ensureVisible(find.text('Advanced Backend Settings'));
    await tester.tap(find.text('Advanced Backend Settings'));
    await tester.pumpAndSettle();
    final portField = tester.widget<TextField>(
      find.widgetWithText(TextField, 'Game bind port'),
    );
    expect(portField.controller?.text, '27015');
  });

  testWidgets('UDP Only applies UDP PID candidate to target port', (
    tester,
  ) async {
    final client = _CapturingMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();
    await _switchToAdvancedTab(tester);
    await tester.ensureVisible(find.text('Advanced Backend Settings'));
    await tester.tap(find.text('Advanced Backend Settings'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('UDP + TCP Bundle'));
    await tester.tap(find.text('UDP + TCP Bundle').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('UDP Only').last);
    await tester.tap(find.text('UDP Only').last);
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.widgetWithText(TextField, 'Process PID'));
    await tester.enterText(
      find.widgetWithText(TextField, 'Process PID'),
      '4321',
    );
    tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, 'Scan ports'))
        .onPressed
        ?.call();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('UDP 0.0.0.0:27016'));
    await tester.tap(find.text('UDP 0.0.0.0:27016'));
    await tester.pump();
    tester
        .widget<OutlinedButton>(
          find.widgetWithText(OutlinedButton, 'Apply selected port'),
        )
        .onPressed
        ?.call();
    await tester.pumpAndSettle();

    final portField = tester.widget<TextField>(
      find.widgetWithText(TextField, 'Game bind port'),
    );
    expect(portField.controller?.text, '27016');
    expect(
      find.text(
        'Applied the selected port as the UDP local bridge target port.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('TCP Only applies TCP PID candidate to target port', (
    tester,
  ) async {
    final client = _CapturingMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();
    await _switchToAdvancedTab(tester);
    await tester.ensureVisible(find.text('Advanced Backend Settings'));
    await tester.tap(find.text('Advanced Backend Settings'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('UDP + TCP Bundle'));
    await tester.tap(find.text('UDP + TCP Bundle').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('TCP Only').last);
    await tester.tap(find.text('TCP Only').last);
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.widgetWithText(TextField, 'Process PID'));
    await tester.enterText(
      find.widgetWithText(TextField, 'Process PID'),
      '4321',
    );
    tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, 'Scan ports'))
        .onPressed
        ?.call();
    await tester.pumpAndSettle();
    tester
        .widget<OutlinedButton>(
          find.widgetWithText(OutlinedButton, 'Apply selected port'),
        )
        .onPressed
        ?.call();
    await tester.pumpAndSettle();

    final portField = tester.widget<TextField>(
      find.widgetWithText(TextField, 'Game bind port'),
    );
    expect(portField.controller?.text, '27015');
    expect(
      find.text('Applied the selected port as the TCP forward target port.'),
      findsOneWidget,
    );
  });

  testWidgets('Create request uses relay and Bundle adapter defaults', (
    tester,
  ) async {
    final client = _CapturingMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');
    await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
    await tester.pumpAndSettle();

    expect(
      client.lastCreateServerHost,
      BackendBridgePanel.localPreviewRelayHost,
    );
    expect(client.lastCreateServerPort, BackendBridgePanel.defaultRelayTcpPort);
    expect(
      client.lastCreateServerUdpPort,
      BackendBridgePanel.defaultRelayUdpPort,
    );
    expect(client.lastCreateGameServerPort, 27015);
    expect(client.lastCreateForceRelay, isTrue);
    final config = client.lastCreateAdapterConfig!;
    expect(config.enabled, isTrue);
    expect(config.adapterType, 'bundle');
    expect(config.bindHost, '127.0.0.1');
    expect(config.bindPort, 0);
    expect(config.targetHost, '127.0.0.1');
    expect(config.targetPort, 27015);
    expect(config.secondaryIpRequest, isNull);
  });

  testWidgets('Create exposes no Secondary IP session selector', (
    tester,
  ) async {
    final client = _CapturingMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();
    await _switchToAdvancedTab(tester);

    expect(find.text('Enable Secondary IP'), findsNothing);
    expect(find.text('Auto-select interface'), findsNothing);
    expect(
      find.widgetWithText(TextField, 'Secondary IP address'),
      findsNothing,
    );

    await _switchToRoomTab(tester);
    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');
    await tester.ensureVisible(
      find.widgetWithText(FilledButton, 'Create Room'),
    );
    tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, 'Create Room'))
        .onPressed
        ?.call();
    await tester.pumpAndSettle();

    expect(client.lastCreateAdapterConfig!.secondaryIpRequest, isNull);
  });

  testWidgets(
    'Create request maps TCP Only to the existing TCP forward adapter',
    (tester) async {
      final client = _CapturingMockClient();
      addTearDown(client.dispose);

      await tester.pumpWidget(_bridgeTestApp(client));
      await tester.pumpAndSettle();
      await _switchToAdvancedTab(tester);

      await tester.ensureVisible(find.text('Advanced Backend Settings'));
      await tester.tap(find.text('Advanced Backend Settings'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('UDP + TCP Bundle'));
      await tester.tap(find.text('UDP + TCP Bundle').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('TCP Only').last);
      await tester.pumpAndSettle();

      await _switchToRoomTab(tester);
      await _enterPlayerName(tester);
      await _enterGameServerPort(tester, '25565');
      await tester.ensureVisible(
        find.widgetWithText(FilledButton, 'Create Room'),
      );
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Create Room'),
          )
          .onPressed
          ?.call();
      await tester.pumpAndSettle();

      final config = client.lastCreateAdapterConfig!;
      expect(config.enabled, isTrue);
      expect(config.adapterType, 'tcp_forward');
      expect(config.bindHost, '127.0.0.1');
      expect(config.bindPort, 0);
      expect(config.targetHost, '127.0.0.1');
      expect(config.targetPort, 25565);
      expect(config.targetPort, isNot(25566));
      await _switchToAdvancedTab(tester);
      await tester.ensureVisible(find.text('Advanced Backend Settings'));
      await tester.tap(find.text('Advanced Backend Settings'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('configured game server host and port'),
        findsOneWidget,
      );
    },
  );

  testWidgets('Adapter selector shows only simplified user-facing modes', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();
    await _switchToAdvancedTab(tester);

    await tester.ensureVisible(find.text('Advanced Backend Settings'));
    await tester.tap(find.text('Advanced Backend Settings'));
    await tester.pumpAndSettle();
    expect(find.text('UDP + TCP Bundle'), findsOneWidget);
    await tester.ensureVisible(find.text('UDP + TCP Bundle'));
    await tester.tap(find.text('UDP + TCP Bundle').last);
    await tester.pumpAndSettle();

    expect(find.text('UDP + TCP Bundle'), findsWidgets);
    expect(find.text('UDP Only'), findsWidgets);
    expect(find.text('TCP Only'), findsOneWidget);
    expect(find.text('Coming soon'), findsNothing);
    expect(find.text('UDP Experimental'), findsNothing);
    expect(find.text('TCP Relay Experimental'), findsNothing);
    expect(find.text('Local TCP Forward'), findsNothing);
    expect(find.text('Off'), findsNothing);
  });

  testWidgets('UDP Only remains selectable and maps to UDP forwarding', (
    tester,
  ) async {
    final client = _CapturingMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();
    await _switchToAdvancedTab(tester);
    await tester.ensureVisible(find.text('Advanced Backend Settings'));
    await tester.tap(find.text('Advanced Backend Settings'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('UDP + TCP Bundle'));
    await tester.tap(find.text('UDP + TCP Bundle').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('UDP Only').last);
    await tester.pumpAndSettle();

    await _switchToRoomTab(tester);
    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');
    await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
    await tester.pumpAndSettle();

    expect(client.lastCreateAdapterConfig?.adapterType, 'local_udp_bridge');
    expect(client.lastCreateAdapterConfig?.targetPort, 27015);
  });

  testWidgets('Join UDP Only sends local_udp_bridge without game port', (
    tester,
  ) async {
    final client = _CapturingMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client, initialMode: 'join'));
    await tester.pumpAndSettle();
    await _enterPlayerName(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Room ID'), 'MOCK42');
    await tester.pump();

    await _switchToAdvancedTab(tester);
    await tester.ensureVisible(find.text('Advanced Backend Settings'));
    await tester.tap(find.text('Advanced Backend Settings'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('UDP + TCP Bundle'));
    await tester.tap(find.text('UDP + TCP Bundle').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('UDP Only').last);
    await tester.pumpAndSettle();

    await _switchToRoomTab(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Join Room'));
    await tester.pumpAndSettle();

    expect(client.lastJoinGameServerPort, isNull);
    expect(client.lastJoinAdapterConfig?.adapterType, 'local_udp_bridge');
    expect(client.lastJoinAdapterConfig?.adapterType, isNot('bundle'));
    expect(client.lastJoinAdapterConfig?.targetPort, isNull);
    expect(client.lastJoinAdapterConfig?.bindHost, '127.0.0.1');
    expect(client.lastJoinAdapterConfig?.bindPort, 0);
  });

  testWidgets('Force Relay is visible and enabled by default', (tester) async {
    final client = _CapturingMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    expect(find.text('Force Relay'), findsOneWidget);
    final checkbox = tester.widget<Checkbox>(find.byType(Checkbox));
    expect(checkbox.value, isTrue);
  });

  testWidgets('Create request passes disabled Force Relay when unchecked', (
    tester,
  ) async {
    final client = _CapturingMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');
    await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
    await tester.pumpAndSettle();

    expect(client.lastCreateForceRelay, isFalse);
  });

  testWidgets('Join request uses explicit Bundle config without game port', (
    tester,
  ) async {
    final client = _CapturingMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await tester.ensureVisible(find.text('Join Room').first);
    await tester.tap(find.text('Join Room').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Room ID'), 'MOCK42');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Join Room'));
    await tester.pumpAndSettle();

    expect(client.lastJoinServerHost, BackendBridgePanel.localPreviewRelayHost);
    expect(client.lastJoinServerPort, BackendBridgePanel.defaultRelayTcpPort);
    expect(
      client.lastJoinServerUdpPort,
      BackendBridgePanel.defaultRelayUdpPort,
    );
    expect(client.lastJoinForceRelay, isTrue);
    expect(client.lastJoinGameServerPort, isNull);
    expect(client.lastJoinAdapterConfig?.adapterType, 'bundle');
    expect(client.lastJoinAdapterConfig?.targetPort, 0);
  });

  testWidgets('Join TCP Only sends explicit config without game_server_port', (
    tester,
  ) async {
    final client = _CapturingMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client, initialMode: 'join'));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Room ID'), 'MOCK42');
    await tester.pump();

    await _switchToAdvancedTab(tester);
    await tester.ensureVisible(find.text('Advanced Backend Settings'));
    await tester.tap(find.text('Advanced Backend Settings'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('UDP + TCP Bundle'));
    await tester.tap(find.text('UDP + TCP Bundle').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('TCP Only').last);
    await tester.pumpAndSettle();

    await _switchToRoomTab(tester);
    tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, 'Join Room'))
        .onPressed
        ?.call();
    await tester.pumpAndSettle();

    expect(client.lastJoinGameServerPort, isNull);
    expect(client.lastJoinAdapterConfig?.adapterType, 'tcp_forward');
    expect(client.lastJoinAdapterConfig?.targetPort, isNull);
    expect(client.lastJoinAdapterConfig?.bindHost, '127.0.0.1');
    expect(client.lastJoinAdapterConfig?.bindPort, 0);
  });

  testWidgets('Bundle choice creates a wired bundle adapter config', (
    tester,
  ) async {
    final client = _CapturingMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();
    await _switchToAdvancedTab(tester);

    await tester.ensureVisible(find.text('Advanced Backend Settings'));
    await tester.tap(find.text('Advanced Backend Settings'));
    await tester.pumpAndSettle();
    expect(find.text('UDP + TCP Bundle'), findsOneWidget);

    await _switchToRoomTab(tester);
    await tester.ensureVisible(
      find.widgetWithText(FilledButton, 'Create Room'),
    );
    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');
    await tester.ensureVisible(
      find.widgetWithText(FilledButton, 'Create Room'),
    );
    tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, 'Create Room'))
        .onPressed
        ?.call();
    await tester.pumpAndSettle();

    expect(client.lastCreateAdapterConfig?.adapterType, 'bundle');
    expect(client.lastCreateAdapterConfig?.targetPort, 27015);
  });

  testWidgets(
    'Join Bundle sends local adapter config without game_server_port',
    (tester) async {
      final client = _CapturingMockClient();
      addTearDown(client.dispose);

      await tester.pumpWidget(_bridgeTestApp(client, initialMode: 'join'));
      await tester.pumpAndSettle();
      await _enterPlayerName(tester);
      await tester.enterText(
        find.widgetWithText(TextField, 'Room ID'),
        'MOCK42',
      );

      await _switchToAdvancedTab(tester);
      await tester.ensureVisible(find.text('Advanced Backend Settings'));
      await tester.tap(find.text('Advanced Backend Settings'));
      await tester.pumpAndSettle();
      expect(find.text('UDP + TCP Bundle'), findsOneWidget);

      await _switchToRoomTab(tester);
      final joinButton = find.widgetWithText(FilledButton, 'Join Room');
      expect(tester.widget<FilledButton>(joinButton).onPressed, isNotNull);

      await tester.tap(joinButton);
      await tester.pumpAndSettle();

      expect(client.lastJoinGameServerPort, isNull);
      expect(client.lastJoinAdapterConfig?.adapterType, 'bundle');
      expect(client.lastJoinAdapterConfig?.targetPort, 0);
      expect(client.lastJoinAdapterConfig?.bindHost, '127.0.0.1');
      expect(client.lastJoinAdapterConfig?.bindPort, 0);
    },
  );

  testWidgets('Bundle helper includes broadcast without visibility guarantee', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();
    await _switchToAdvancedTab(tester);
    await tester.ensureVisible(find.text('Advanced Backend Settings'));
    await tester.tap(find.text('Advanced Backend Settings'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('UDP broadcast/LAN discovery forwarding'),
      findsOneWidget,
    );
    expect(find.textContaining('not guaranteed'), findsOneWidget);
  });

  testWidgets('Absent adapter_status does not show adapter error', (
    tester,
  ) async {
    final client = _AdapterStatusMockClient(null);
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');
    await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
    await tester.pumpAndSettle();

    expect(find.text('Current Session'), findsOneWidget);
    expect(find.text('adapter_error'), findsNothing);
    expect(find.text('Adapter'), findsNothing);
  });

  testWidgets('Adapter disabled stopped ready and error statuses display', (
    tester,
  ) async {
    await _expectAdapterDisplay(
      tester,
      const AdapterStatus(enabled: false, status: 'disabled'),
      ['Adapter', 'Disabled'],
    );

    await _expectAdapterDisplay(
      tester,
      const AdapterStatus(
        enabled: true,
        status: 'stopped',
        adapterType: 'local_udp_bridge',
        bindHost: '127.0.0.1',
        bindPort: 0,
      ),
      ['Adapter', 'Stopped / configured but not running'],
    );

    await _expectAdapterDisplay(
      tester,
      const AdapterStatus(
        enabled: true,
        status: 'ready',
        adapterType: 'tcp_relay',
        bindHost: '127.0.0.1',
        bindPort: 0,
        targetHost: '127.0.0.1',
        targetPort: 25565,
        counters: AdapterCounters(
          packetsFromGame: 0,
          packetsToTransport: 0,
          packetsFromTransport: 0,
          packetsToGame: 0,
        ),
      ),
      ['Adapter', 'Ready'],
    );

    await _expectAdapterDisplay(
      tester,
      const AdapterStatus(
        enabled: true,
        status: 'ready',
        adapterType: 'local_udp_bridge',
        bindHost: '127.0.0.1',
        bindPort: 40100,
        targetHost: '127.0.0.1',
        targetPort: 27015,
        counters: AdapterCounters(
          packetsFromGame: 6,
          packetsToTransport: 6,
          packetsFromTransport: 5,
          packetsToGame: 5,
        ),
        payloadDiagnostics: {
          'local_game_connection': {'host': '127.0.0.1', 'port': 40100},
        },
      ),
      [
        'Ready',
        'Game address',
        '127.0.0.1:40100',
        'The VPS/Relay address is for CoopWing only. Do not put it directly into the game connect command.',
        'Point the game connect command or server address to the local address shown above.',
        'Realtime Traffic',
        'Cumulative Packets',
        'Game -> Relay',
        'Relay -> Game',
        'game -> transport',
        '6/6',
        'transport -> game',
        '5/5',
      ],
    );

    await _expectAdapterDisplay(
      tester,
      const AdapterStatus(
        enabled: true,
        status: 'error',
        adapterType: 'local_udp_bridge',
        bindHost: '127.0.0.1',
        bindPort: 40100,
        targetHost: '127.0.0.1',
        targetPort: 27015,
        counters: AdapterCounters(
          packetsFromGame: 0,
          packetsToTransport: 0,
          packetsFromTransport: 0,
          packetsToGame: 0,
        ),
        payloadDiagnostics: {
          'local_game_connection': {'host': '127.0.0.1', 'port': 40100},
        },
        error: AdapterStatusError(
          code: 'ADAPTER_BIND_FAILED',
          message: 'Failed to bind UDP socket to 127.0.0.1:40100',
        ),
      ),
      [
        'Error',
        'ADAPTER_BIND_FAILED',
        'Failed to bind UDP socket to 127.0.0.1:40100',
      ],
    );
  });

  testWidgets('No managed marker displays Secondary IP as unmanaged', (
    tester,
  ) async {
    final client = _AdapterStatusMockClient(
      const AdapterStatus(
        enabled: true,
        status: 'ready',
        adapterType: 'local_udp_bridge',
        bindHost: '127.0.0.1',
        bindPort: 40100,
        targetHost: '127.0.0.1',
        targetPort: 27015,
        counters: AdapterCounters(
          packetsFromGame: 0,
          packetsToTransport: 0,
          packetsFromTransport: 0,
          packetsToGame: 0,
        ),
      ),
      secondaryIpEnabled: false,
      secondaryIpFallbackUsed: true,
      secondaryIpWarning: 'managed_secondary_ip_missing',
      backendAdmin: false,
      secondaryIpInterfaceIndex: 19,
      secondaryIpInterfaceAlias: 'Ethernet',
      secondaryIpCapabilityStatus: 'unavailable',
      secondaryIpCapabilityReason: 'no_managed_secondary_ip',
      secondaryIpAdvertiseStatus: 'localhost_fallback',
      secondaryIpAdvertiseReason: 'no_managed_secondary_ip',
      adapterBindMode: 'loopback',
      advertisedAddress: const AdvertisedAddress(
        host: '127.0.0.1',
        port: 27015,
        source: 'localhost',
        bindVerified: true,
        confidence: 'safe',
        reason: 'no_managed_secondary_ip',
      ),
    );
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();
    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');
    await tester.tap(
      find.widgetWithText(FilledButton, Localization().get('create_room')),
    );
    await tester.pumpAndSettle();

    expect(find.text('127.0.0.1:27015'), findsOneWidget);
    expect(find.text('localhost fallback'), findsOneWidget);
    expect(find.text('Backend admin/elevated'), findsNothing);
    expect(find.text('Adapter bind mode'), findsNothing);
    expect(find.text('Relay TCP port'), findsNothing);
    expect(find.text('Relay UDP port'), findsNothing);
    expect(find.text('managed_secondary_ip_missing'), findsNothing);
    expect(find.text('Failed'), findsNothing);

    await _expandAdvancedDiagnostics(tester);

    expect(find.text('Backend admin/elevated'), findsAtLeastNWidgets(1));
    expect(find.text('Secondary IP status'), findsAtLeastNWidgets(1));
    expect(find.text('Not enabled / unmanaged'), findsAtLeastNWidgets(1));
    expect(find.text('Target interface'), findsOneWidget);
    expect(find.text('Secondary IP address'), findsOneWidget);
    expect(find.text('Secondary bind address'), findsNothing);
    expect(find.text('Adapter bind mode'), findsOneWidget);
    expect(find.text('Relay TCP port'), findsOneWidget);
    expect(find.text('Relay UDP port'), findsOneWidget);
    expect(find.text('Game target address'), findsOneWidget);
    expect(find.text('Secondary IP warning'), findsAtLeastNWidgets(1));
    expect(find.text('No'), findsAtLeastNWidgets(1));
    expect(find.text('loopback'), findsOneWidget);
    expect(find.text('Ethernet (ifIndex 19)'), findsOneWidget);
    expect(find.text('127.0.0.1:27015'), findsAtLeastNWidgets(1));
    expect(find.text('managed_secondary_ip_missing'), findsAtLeastNWidgets(1));
    expect(find.textContaining('adapter_missing'), findsNothing);
    expect(find.textContaining('relay_token'), findsNothing);
  });

  testWidgets('Bundle Create alias failure keeps verified localhost fallback', (
    tester,
  ) async {
    final client = _AdapterStatusMockClient(
      const AdapterStatus(
        enabled: true,
        status: 'ready',
        adapterType: 'bundle',
        bindHost: '127.0.0.1',
        bindPort: 25565,
        targetHost: '127.0.0.1',
        targetPort: 25565,
        counters: AdapterCounters(
          packetsFromGame: 0,
          packetsToTransport: 0,
          packetsFromTransport: 0,
          packetsToGame: 0,
        ),
      ),
      secondaryIpEnabled: false,
      secondaryIpFallbackUsed: true,
      secondaryIpWarning:
          'bundle_create_secondary_bind_not_supported_fallback_localhost',
      secondaryIpInterfaceIndex: 19,
      secondaryIpInterfaceAlias: 'Ethernet',
      secondaryIpCapabilityStatus: 'verified',
      secondaryIpCapabilityAddress: '192.168.5.240',
      secondaryIpCapabilityInterfaceIndex: 19,
      secondaryIpCapabilityInterfaceAlias: 'Ethernet',
      secondaryIpCapabilityReason: 'managed_secondary_marker_observed_verified',
      secondaryIpAdvertiseStatus: 'localhost_fallback',
      secondaryIpAdvertiseReason: 'host_local_alias_port_in_use',
      adapterBindMode: 'loopback',
      advertisedAddress: const AdvertisedAddress(
        host: '127.0.0.1',
        port: 25565,
        source: 'localhost',
        bindVerified: true,
        confidence: 'safe',
        reason: 'bundle_create_secondary_bind_not_supported_fallback_localhost',
      ),
    );
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();
    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '25565');
    await tester.tap(
      find.widgetWithText(FilledButton, Localization().get('create_room')),
    );
    await tester.pumpAndSettle();

    expect(find.text('127.0.0.1:25565'), findsOneWidget);
    expect(
      find.textContaining(
        'Secondary IP verified, but the current Host address does not use it',
      ),
      findsOneWidget,
    );
    expect(find.text('192.168.5.240'), findsNothing);
    expect(find.text('host_local_alias_port_in_use'), findsNothing);
    expect(find.text('Backend admin/elevated'), findsNothing);
    expect(find.text('Adapter bind mode'), findsNothing);
    expect(find.text('Failed'), findsNothing);

    await _expandAdvancedDiagnostics(tester);

    expect(find.text('Verified / available'), findsAtLeastNWidgets(1));
    expect(find.text('192.168.5.240'), findsAtLeastNWidgets(1));
    expect(find.text('Ethernet (ifIndex 19)'), findsOneWidget);
    expect(find.text('host_local_alias_port_in_use'), findsOneWidget);
  });

  testWidgets('Bundle Create alias success shows Secondary IP game address', (
    tester,
  ) async {
    final client = _AdapterStatusMockClient(
      const AdapterStatus(
        enabled: true,
        status: 'ready',
        adapterType: 'bundle',
        bindHost: '127.0.0.1',
        bindPort: 25565,
        targetHost: '127.0.0.1',
        targetPort: 25565,
        counters: AdapterCounters(
          packetsFromGame: 0,
          packetsToTransport: 0,
          packetsFromTransport: 0,
          packetsToGame: 0,
        ),
      ),
      secondaryIpEnabled: true,
      secondaryIpFallbackUsed: false,
      secondaryIpBindAddress: '192.168.5.240',
      secondaryIpInterfaceIndex: 19,
      secondaryIpInterfaceAlias: 'Ethernet',
      secondaryIpCapabilityStatus: 'advertised',
      secondaryIpCapabilityAddress: '192.168.5.240',
      secondaryIpCapabilityInterfaceIndex: 19,
      secondaryIpCapabilityInterfaceAlias: 'Ethernet',
      secondaryIpCapabilityReason: 'host_local_alias_bind_verified',
      secondaryIpAdvertiseStatus: 'advertised',
      secondaryIpAdvertiseReason: 'host_local_alias_bind_verified',
      secondaryIpGameAddressUsed: true,
      adapterBindMode: 'host_local_alias',
      advertisedAddress: const AdvertisedAddress(
        host: '192.168.5.240',
        port: 25565,
        source: 'secondary_ip',
        bindVerified: true,
        confidence: 'experimental',
        reason: 'host_local_alias_bind_verified',
      ),
    );
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();
    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '25565');
    await tester.tap(
      find.widgetWithText(FilledButton, Localization().get('create_room')),
    );
    await tester.pumpAndSettle();

    expect(find.text('192.168.5.240:25565'), findsOneWidget);
    expect(
      find.text('Secondary IP enabled / Host address published'),
      findsOneWidget,
    );
    expect(find.text('192.168.5.240'), findsNothing);
    expect(find.text('host_local_alias'), findsNothing);
    expect(find.text('host_local_alias_bind_verified'), findsNothing);
    expect(find.text('Failed'), findsNothing);

    await _expandAdvancedDiagnostics(tester);

    expect(find.text('Secondary IP advertised'), findsOneWidget);
    expect(find.text('host_local_alias'), findsOneWidget);
    expect(find.text('host_local_alias_bind_verified'), findsWidgets);
  });

  testWidgets(
    'Join success still displays Secondary IP as assigned and advertised',
    (tester) async {
      final client = _AdapterStatusMockClient(
        const AdapterStatus(
          enabled: true,
          status: 'ready',
          adapterType: 'local_udp_bridge',
          bindHost: '192.168.5.233',
          bindPort: 40100,
          targetHost: '127.0.0.1',
          targetPort: 27015,
          counters: AdapterCounters(
            packetsFromGame: 0,
            packetsToTransport: 0,
            packetsFromTransport: 0,
            packetsToGame: 0,
          ),
        ),
        secondaryIpEnabled: true,
        secondaryIpFallbackUsed: false,
        backendAdmin: true,
        secondaryIpBindAddress: '192.168.5.233',
        secondaryIpInterfaceIndex: 18,
        secondaryIpInterfaceAlias: 'Ethernet',
        secondaryIpCapabilityStatus: 'advertised',
        secondaryIpCapabilityAddress: '192.168.5.233',
        secondaryIpCapabilityInterfaceIndex: 18,
        secondaryIpCapabilityInterfaceAlias: 'Ethernet',
        secondaryIpCapabilityReason: 'managed_secondary_ip_bind_verified',
        secondaryIpAdvertiseStatus: 'advertised',
        secondaryIpAdvertiseReason: 'managed_secondary_ip_bind_verified',
        secondaryIpGameAddressUsed: true,
        adapterBindMode: 'secondary_ip',
        role: 'join',
        advertisedAddress: const AdvertisedAddress(
          host: '192.168.5.233',
          port: 40100,
          source: 'secondary_ip',
          bindVerified: true,
          confidence: 'experimental',
          reason: 'managed_secondary_ip_bind_verified',
        ),
      );
      addTearDown(client.dispose);

      await tester.pumpWidget(_bridgeTestApp(client, initialMode: 'join'));
      await tester.pumpAndSettle();
      await _enterPlayerName(tester);
      await tester.enterText(
        find.widgetWithText(TextField, Localization().get('room_id')),
        'ADAPT1',
      );
      await tester.pump();
      await tester.tap(
        find.widgetWithText(FilledButton, Localization().get('join_room')),
      );
      await tester.pumpAndSettle();

      expect(find.text('192.168.5.233:40100'), findsOneWidget);
      expect(
        find.text('Secondary IP enabled / Join address published'),
        findsOneWidget,
      );
      expect(find.text('192.168.5.233'), findsNothing);
      expect(find.text('Backend admin/elevated'), findsNothing);
      expect(find.text('secondary_ip'), findsNothing);
      expect(find.textContaining('relay_token'), findsNothing);

      await _expandAdvancedDiagnostics(tester);

      expect(find.text('Backend admin/elevated'), findsAtLeastNWidgets(1));
      expect(find.text('Yes'), findsAtLeastNWidgets(1));
      expect(find.text('Assigned'), findsAtLeastNWidgets(1));
      expect(find.text('192.168.5.233'), findsAtLeastNWidgets(1));
      expect(find.text('Ethernet (ifIndex 18)'), findsOneWidget);
      expect(find.text('secondary_ip'), findsAtLeastNWidgets(1));
      expect(find.text('Secondary IP advertised'), findsOneWidget);
    },
  );

  testWidgets('Game address copy copies advertised address', (tester) async {
    final client = _AdapterStatusMockClient(
      const AdapterStatus(
        enabled: true,
        status: 'ready',
        adapterType: 'local_udp_bridge',
        bindHost: '127.0.0.1',
        bindPort: 50001,
        targetHost: '192.168.1.100',
        targetPort: 27015,
        counters: AdapterCounters(
          packetsFromGame: 1,
          packetsToTransport: 1,
          packetsFromTransport: 1,
          packetsToGame: 1,
        ),
      ),
      advertisedAddress: const AdvertisedAddress(
        host: '192.168.5.240',
        port: 50001,
        source: 'secondary_ip',
        bindVerified: true,
        confidence: 'experimental',
        reason: 'managed_secondary_ip_bind_verified',
      ),
    );
    addTearDown(client.dispose);
    String? clipboardText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          final args = call.arguments;
          if (args is Map) {
            clipboardText = args['text'] as String?;
          }
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();
    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');
    await tester.tap(
      find.widgetWithText(FilledButton, Localization().get('create_room')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Game address'), findsOneWidget);
    expect(find.text('192.168.5.240:50001'), findsOneWidget);
    expect(find.text('192.168.1.100:27015'), findsNothing);

    final copyButtons = find.byIcon(Icons.copy);
    await tester.tap(copyButtons.at(1));
    await tester.pump();
    expect(clipboardText, '192.168.5.240:50001');
  });

  testWidgets('Secondary advertised address uses one game address card', (
    tester,
  ) async {
    final client = _AdapterStatusMockClient(
      const AdapterStatus(
        enabled: true,
        status: 'ready',
        adapterType: 'local_udp_bridge',
        bindHost: '127.0.0.1',
        bindPort: 50001,
        targetHost: '127.0.0.1',
        targetPort: 27015,
        counters: AdapterCounters(
          packetsFromGame: 0,
          packetsToTransport: 0,
          packetsFromTransport: 0,
          packetsToGame: 0,
        ),
      ),
      advertisedAddress: const AdvertisedAddress(
        host: '192.168.5.240',
        port: 50001,
        source: 'secondary_ip',
        bindVerified: true,
        confidence: 'experimental',
        reason: 'managed_secondary_ip_bind_verified',
      ),
    );
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();
    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');
    await tester.tap(
      find.widgetWithText(FilledButton, Localization().get('create_room')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Game address'), findsOneWidget);
    expect(find.text('192.168.5.240:50001'), findsOneWidget);
    expect(find.text('Game server address'), findsNothing);
    expect(find.text('Enable Secondary IP'), findsNothing);

    await _expandAdvancedDiagnostics(tester);
    expect(find.text('Address source'), findsOneWidget);
    expect(find.text('secondary_ip'), findsWidgets);
    expect(find.text('Bind verified'), findsOneWidget);
    expect(find.text('Confidence'), findsOneWidget);
    expect(find.text('experimental'), findsOneWidget);
    expect(find.text('Reason'), findsOneWidget);
    expect(find.text('managed_secondary_ip_bind_verified'), findsOneWidget);
  });

  testWidgets('Room Connection shows Chinese relay warning helper', (
    tester,
  ) async {
    Localization().setLanguage(Language.zh);
    await _expectAdapterDisplay(
      tester,
      const AdapterStatus(
        enabled: true,
        status: 'ready',
        adapterType: 'local_udp_bridge',
        bindHost: '127.0.0.1',
        bindPort: 40100,
        targetHost: '127.0.0.1',
        targetPort: 27015,
        counters: AdapterCounters(
          packetsFromGame: 0,
          packetsToTransport: 0,
          packetsFromTransport: 0,
          packetsToGame: 0,
        ),
        payloadDiagnostics: {
          'local_game_connection': {'host': '127.0.0.1', 'port': 40100},
        },
      ),
      [
        'VPS/Relay 地址只供 CoopWing 使用，不应直接填进游戏 connect 命令。',
        '将游戏的 connect 命令或服务器地址指向上方显示的本地连接地址。',
        '未检测到游戏流量。请确认游戏连接的是本机连接地址。',
      ],
    );
  });

  testWidgets('Same lifecycle mode switching', (tester) async {
    final client = _CapturingMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');

    await _expandAdvancedSettings(tester);
    await tester.ensureVisible(
      find.byType(DropdownButtonFormField<AdapterMode>),
    );
    await tester.tap(find.byType(DropdownButtonFormField<AdapterMode>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('UDP Only').last);
    await tester.pumpAndSettle();

    await _switchToRoomTab(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
    await tester.pumpAndSettle();

    expect(client.lastCreateAdapterConfig?.adapterType, 'local_udp_bridge');

    await tester.ensureVisible(find.text('Stop Session'));
    await tester.tap(find.text('Stop Session'));
    await tester.pumpAndSettle();

    await _expandAdvancedSettings(tester);
    await tester.ensureVisible(
      find.byType(DropdownButtonFormField<AdapterMode>),
    );
    await tester.tap(find.byType(DropdownButtonFormField<AdapterMode>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('UDP + TCP Bundle').last);
    await tester.pumpAndSettle();

    await _switchToRoomTab(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
    await tester.pumpAndSettle();

    expect(client.lastCreateAdapterConfig?.adapterType, 'bundle');
  });

  testWidgets(
    'Bundle UI display maps TCP gameplay from tcp_relay diagnostics',
    (tester) async {
      final client = _AdapterStatusMockClient(
        const AdapterStatus(
          enabled: true,
          status: 'ready',
          adapterType: 'bundle',
          bindHost: '127.0.0.1',
          bindPort: 59000,
          counters: AdapterCounters(
            packetsFromGame: 0,
            packetsToTransport: 0,
            packetsFromTransport: 0,
            packetsToGame: 0,
          ),
          payloadDiagnostics: {
            'local_game_connection': {'host': '127.0.0.1', 'port': 59000},
            'discovery_helper_connection': {
              'host': '127.0.0.1',
              'port': 59001,
              'udp_available': true,
            },
            'rules': [
              {
                'id': 'mock_tcp_relay',
                'kind': 'tcp_relay',
                'running': true,
                'stats': {
                  'packets_from_game': 7,
                  'packets_to_transport': 7,
                  'packets_from_transport': 5,
                  'packets_to_game': 5,
                },
              },
              {
                'id': 'mock_udp_raw',
                'kind': 'udp_raw_bridge',
                'running': true,
                'stats': {
                  'packets_from_game': 2,
                  'packets_to_transport': 2,
                  'packets_from_transport': 1,
                  'packets_to_game': 1,
                },
              },
              {
                'id': 'mock_discovery',
                'kind': 'udp_broadcast_forward',
                'running': true,
                'stats': {
                  'packets_from_game': 11,
                  'packets_to_transport': 11,
                  'packets_from_transport': 13,
                  'packets_to_game': 13,
                },
              },
            ],
          },
        ),
      );
      addTearDown(client.dispose);

      await tester.pumpWidget(_bridgeTestApp(client));
      await tester.pumpAndSettle();

      await _enterPlayerName(tester);
      await _enterGameServerPort(tester, '27015');
      await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
      await tester.pumpAndSettle();

      expect(find.text('Game address'), findsOneWidget);
      expect(find.text('127.0.0.1:59000'), findsOneWidget);
      expect(find.text('Connection mode / status'), findsOneWidget);
      expect(find.textContaining('Host room'), findsOneWidget);

      final tcpSection = find.byKey(const Key('bundle-tcp-gameplay-section'));
      final udpSection = find.byKey(const Key('bundle-udp-gameplay-section'));
      final discoverySection = find.byKey(
        const Key('bundle-discovery-helper-section'),
      );
      expect(tcpSection, findsOneWidget);
      expect(udpSection, findsOneWidget);
      expect(discoverySection, findsOneWidget);
      expect(
        find.descendant(of: tcpSection, matching: find.text('TCP gameplay')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: tcpSection, matching: find.text('7')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: tcpSection, matching: find.text('5')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: udpSection, matching: find.text('UDP gameplay')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: udpSection,
          matching: find.text('Raw UDP gameplay'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: udpSection, matching: find.text('2')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: udpSection, matching: find.text('1')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: discoverySection,
          matching: find.text('Discovery helper traffic'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: discoverySection, matching: find.text('11')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: discoverySection, matching: find.text('13')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: discoverySection, matching: find.text('7')),
        findsNothing,
      );

      expect(
        find.text(Localization().get('lan_discovery_helper')),
        findsNothing,
      );
    },
  );

  testWidgets('UDP Only no-target behavior', (tester) async {
    final client = _CapturingMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await _expandAdvancedSettings(tester);
    await tester.ensureVisible(
      find.byType(DropdownButtonFormField<AdapterMode>),
    );
    await tester.tap(find.byType(DropdownButtonFormField<AdapterMode>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('UDP Only').last);
    await tester.pumpAndSettle();

    await _switchToRoomTab(tester);
    await tester.tap(find.text('Join Room'));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Room ID'), 'ABCDEF');
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FilledButton, 'Join Room'));
    await tester.pumpAndSettle();

    expect(client.lastJoinAdapterConfig?.adapterType, 'local_udp_bridge');

    await _expandAdvancedSettings(tester);
    await tester.ensureVisible(
      find.byType(DropdownButtonFormField<AdapterMode>),
    );
    final dropdown = tester.widget<DropdownButtonFormField<AdapterMode>>(
      find.byType(DropdownButtonFormField<AdapterMode>),
    );
    expect(dropdown.initialValue, AdapterMode.udpOnly);
  });

  testWidgets('Bundle Join no-target behavior', (tester) async {
    final client = _CapturingMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Join Room'));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Room ID'), 'ABCDEF');
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FilledButton, 'Join Room'));
    await tester.pumpAndSettle();

    expect(client.lastJoinAdapterConfig?.adapterType, 'bundle');
    expect(client.lastJoinAdapterConfig?.targetPort, 0);
  });

  testWidgets('Reset local display resets adapter mode to Bundle', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');

    await _expandAdvancedSettings(tester);
    await tester.ensureVisible(
      find.byType(DropdownButtonFormField<AdapterMode>),
    );
    await tester.tap(find.byType(DropdownButtonFormField<AdapterMode>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('TCP Only').last);
    await tester.pumpAndSettle();

    await _switchToRoomTab(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Reset local display').first);
    await tester.tap(find.text('Reset local display').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reset').last);
    await tester.pumpAndSettle();

    await _expandAdvancedSettings(tester);
    await tester.ensureVisible(
      find.byType(DropdownButtonFormField<AdapterMode>),
    );
    final dropdown = tester.widget<DropdownButtonFormField<AdapterMode>>(
      find.byType(DropdownButtonFormField<AdapterMode>),
    );
    expect(dropdown.initialValue, AdapterMode.bundle);
  });

  testWidgets(
    'backend offline displays neutral connecting copy and grace period success on create',
    (tester) async {
      final client = _SwitchableHealthMockClient()..online = false;
      addTearDown(client.dispose);

      await tester.pumpWidget(_bridgeTestApp(client));
      await tester.pumpAndSettle();

      await _enterPlayerName(tester);
      await _enterGameServerPort(tester, '27015');

      await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
      await tester.pump();

      expect(find.text('Connecting to local backend...'), findsOneWidget);
      expect(find.textContaining('Backend offline'), findsNothing);

      client.online = true;

      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();

      expect(find.text('Current Session'), findsOneWidget);
      expect(find.text('Connecting to local backend...'), findsNothing);
    },
  );

  testWidgets('backend offline grace period timeout on create', (tester) async {
    final client = _SwitchableHealthMockClient()..online = false;
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');

    await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
    await tester.pump();

    expect(find.text('Connecting to local backend...'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 3500));
    await tester.pumpAndSettle();

    expect(find.textContaining('Backend offline'), findsOneWidget);
    expect(find.text('Connecting to local backend...'), findsNothing);
  });

  testWidgets('create timeout preserves form state and reports timeout', (
    tester,
  ) async {
    final client = _CreateTimeoutMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester, 'PatientPlayer');
    await _enterGameServerPort(tester, '27015');
    await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
    await tester.pumpAndSettle();

    expect(find.textContaining('BACKEND_TIMEOUT'), findsOneWidget);
    expect(find.textContaining('refresh sessions/status'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(
            find.widgetWithText(TextField, Localization().get('player_name')),
          )
          .controller!
          .text,
      'PatientPlayer',
    );
    expect(find.text('Current Session'), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Create Room'), findsOneWidget);
  });

  testWidgets(
    'Secondary IP recommendation failure does not make backend offline',
    (tester) async {
      final client = _FailRecommendationMockClient();
      addTearDown(client.dispose);

      await tester.pumpWidget(_bridgeTestApp(client));
      await tester.pumpAndSettle();

      expect(find.text('online fake'), findsOneWidget);
      expect(find.textContaining('Backend offline'), findsNothing);
    },
  );

  testWidgets('LAN discovery status failure does not make backend offline', (
    tester,
  ) async {
    final client = _FailLanStatusMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_bridgeTestApp(client));
    await tester.pumpAndSettle();

    expect(find.text('online fake'), findsOneWidget);
    expect(find.textContaining('Backend offline'), findsNothing);
  });

  testWidgets(
    'SESSION_NOT_FOUND clears stale session but does not flag offline',
    (tester) async {
      final client = _NotFoundSessionMockClient();
      addTearDown(client.dispose);

      await tester.pumpWidget(_bridgeTestApp(client));
      await tester.pumpAndSettle();

      await _enterPlayerName(tester);
      await _enterGameServerPort(tester, '27015');
      await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
      await tester.pumpAndSettle();

      expect(find.text('Current Session'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 2500));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(FilledButton, 'Create Room'), findsOneWidget);
      expect(find.text('Current Session'), findsNothing);
      expect(find.text('online fake'), findsOneWidget);
    },
  );
}

Widget _bridgeTestApp(
  MockBackendClient client, {
  String? initialMode,
  RoomConnectionPrefill? prefill,
}) {
  return ListenableBuilder(
    listenable: Localization(),
    builder: (context, _) {
      return MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: BackendBridgePanel(
              client: client,
              onRunDiagnostics: _testReport,
              initialMode: initialMode,
              prefill: prefill,
            ),
          ),
        ),
      );
    },
  );
}

Future<void> _enterPlayerName(
  WidgetTester tester, [
  String name = 'PlayerA',
]) async {
  await tester.enterText(
    find.widgetWithText(TextField, Localization().get('player_name')),
    name,
  );
  await tester.pump();
}

Future<void> _enterGameServerPort(
  WidgetTester tester, [
  String port = '27015',
]) async {
  var returnToRoom = false;
  var field = find.widgetWithText(
    TextField,
    Localization().get('shared_game_port'),
  );
  if (field.evaluate().isEmpty) {
    field = find.widgetWithText(
      TextField,
      Localization().get('game_bind_port'),
    );
  }
  if (field.evaluate().isEmpty) {
    await _switchToAdvancedTab(tester);
    returnToRoom = true;
    field = find.widgetWithText(
      TextField,
      Localization().get('game_bind_port'),
    );
  }
  if (field.evaluate().isEmpty) {
    await tester.ensureVisible(
      find.text(Localization().get('advanced_backend_settings')),
    );
    await tester.tap(
      find.text(Localization().get('advanced_backend_settings')),
    );
    await tester.pumpAndSettle();
    field = find.widgetWithText(
      TextField,
      Localization().get('game_bind_port'),
    );
  }
  await tester.enterText(field, port);
  await tester.pump();
  if (returnToRoom) {
    await _switchToRoomTab(tester);
  }
}

Future<void> _switchToAdvancedTab(WidgetTester tester) async {
  // Tab label is localized — try en first, then zh.
  if (find.text('Advanced').evaluate().isNotEmpty) {
    await tester.ensureVisible(find.text('Advanced'));
    await tester.tap(find.text('Advanced'));
  } else {
    await tester.ensureVisible(find.text('高级'));
    await tester.tap(find.text('高级'));
  }
  await tester.pumpAndSettle();
}

Future<void> _switchToRoomTab(WidgetTester tester) async {
  if (find.text('Room').evaluate().isNotEmpty) {
    await tester.ensureVisible(find.text('Room'));
    await tester.tap(find.text('Room'));
  } else {
    await tester.ensureVisible(find.text('房间'));
    await tester.tap(find.text('房间'));
  }
  await tester.pumpAndSettle();
}

Future<void> _expandAdvancedDiagnostics(WidgetTester tester) async {
  final diagnostics = find.text(
    Localization().get('advanced_diagnostics_title'),
  );
  await tester.ensureVisible(diagnostics);
  await tester.tap(diagnostics);
  await tester.pumpAndSettle();
  final rawAdapter = find.text(Localization().get('adapterDiagnosticsTitle'));
  if (rawAdapter.evaluate().isNotEmpty) {
    await tester.ensureVisible(rawAdapter);
    await tester.tap(rawAdapter);
    await tester.pumpAndSettle();
  }
}

Future<void> _expandAdvancedSettings(WidgetTester tester) async {
  await _switchToAdvancedTab(tester);
  await tester.ensureVisible(find.text('Advanced Backend Settings'));
  await tester.tap(find.text('Advanced Backend Settings'));
  await tester.pumpAndSettle();
}

Future<void> _showLanDiscoverySection(WidgetTester tester) async {
  await _switchToAdvancedTab(tester);
  await tester.ensureVisible(find.text('LAN Discovery / 局域网发现'));
  await tester.pumpAndSettle();
}

class _CapturingMockClient extends MockBackendClient {
  int createCalls = 0;
  int joinCalls = 0;
  String? lastCreateServerHost;
  int? lastCreateServerPort;
  int? lastCreateServerUdpPort;
  int? lastCreateGameServerPort;
  bool? lastCreateForceRelay;
  AdapterConfig? lastCreateAdapterConfig;
  String? lastJoinServerHost;
  int? lastJoinServerPort;
  int? lastJoinServerUdpPort;
  int? lastJoinGameServerPort;
  bool? lastJoinForceRelay;
  AdapterConfig? lastJoinAdapterConfig;
  int? lastScannedPid;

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
  }) {
    createCalls += 1;
    lastCreateServerHost = serverHost;
    lastCreateServerPort = serverPort;
    lastCreateServerUdpPort = serverUdpPort;
    lastCreateGameServerPort = gameServerPort;
    lastCreateForceRelay = forceRelay;
    lastCreateAdapterConfig = adapterConfig;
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
  }) {
    joinCalls += 1;
    lastJoinServerHost = serverHost;
    lastJoinServerPort = serverPort;
    lastJoinServerUdpPort = serverUdpPort;
    lastJoinGameServerPort = gameServerPort;
    lastJoinForceRelay = forceRelay;
    lastJoinAdapterConfig = adapterConfig;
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

  @override
  Future<ProcessPortScanResult> scanProcessPorts(int pid) {
    lastScannedPid = pid;
    return super.scanProcessPorts(pid);
  }
}

class _SwitchableHealthMockClient extends MockBackendClient {
  bool online = true;

  @override
  Future<HealthStatus> health() async {
    if (!online) {
      return HealthStatus.offline();
    }
    return const HealthStatus(
      status: 'ok',
      version: '0.1.0',
      uptimeSeconds: 1,
      backend: 's2pass',
      mode: 'real_core',
    );
  }
}

class _CreateTimeoutMockClient extends MockBackendClient {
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
  }) {
    throw const BackendError(
      code: 'BACKEND_TIMEOUT',
      message: HttpBackendClient.timeoutMessage,
    );
  }
}

class _StaleCreateRoomMockClient extends MockBackendClient {
  int _logsCalls = 0;
  final num _now = DateTime.now().millisecondsSinceEpoch / 1000;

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
    return _session(
      status: 'starting',
      roomId: 'STALE1',
      serverHost: serverHost,
      serverPort: serverPort,
      serverUdpPort: serverUdpPort,
      playerName: playerName,
    );
  }

  @override
  Future<SessionInfo> getSessionStatus(String sessionId) async {
    return _session(
      status: 'room_created',
      roomId: 'STALE1',
      playerName: 'PlayerA',
    );
  }

  @override
  Future<List<SessionEvent>> getSessionLogs(String sessionId) async {
    _logsCalls += 1;
    final events = <SessionEvent>[
      SessionEvent(
        type: 'session_created',
        message: 'Session created.',
        timestamp: _now,
        data: {'session_id': sessionId},
      ),
    ];
    if (_logsCalls > 1) {
      events.addAll([
        SessionEvent(
          type: 'room_created',
          message: 'Room REAL42 created.',
          timestamp: _now + 1,
          data: {'room_id': 'REAL42'},
        ),
        SessionEvent(
          type: 'relay_ready',
          message: 'Relay path ready.',
          timestamp: _now + 2,
          data: {'room_id': 'REAL42'},
        ),
        SessionEvent(
          type: 'session_running',
          message: 'Session running.',
          timestamp: _now + 3,
          data: {'session_id': sessionId},
        ),
      ]);
    }
    return events;
  }

  @override
  Future<SessionInfo> stopSession(String sessionId) async {
    return _session(status: 'stopped', roomId: 'STALE1', playerName: 'PlayerA');
  }

  SessionInfo _session({
    required String status,
    required String? roomId,
    required String playerName,
    String serverHost = MockBackendClient.defaultRelayHost,
    int serverPort = 9000,
    int serverUdpPort = 9001,
  }) {
    return SessionInfo(
      sessionId: 's_stale_create',
      role: 'create',
      status: status,
      roomId: roomId,
      playerName: playerName,
      serverHost: serverHost,
      serverPort: serverPort,
      serverUdpPort: serverUdpPort,
      adapterHost: '127.0.0.1',
      adapterPort: 40000,
      gameServerHost: '127.0.0.1',
      gameServerPort: 0,
      forceRelay: true,
      createdAt: _now,
      updatedAt: _now,
      stats: SessionStats.empty(),
    );
  }
}

Future<DoctorReport> _testReport() async {
  return DoctorReport(
    filename: 'test',
    createdAt: DateTime.now(),
    sizeBytes: null,
    reportType: ReportType.directory,
    summaryPath: 'summary.json',
    zipPath: null,
    summary: 'test',
    systemInfo: const [],
    networkInterfaces: const [],
    serverConnectivity: const [],
    natReachability: const [],
    recommendations: const [],
  );
}

Future<void> _expectAdapterDisplay(
  WidgetTester tester,
  AdapterStatus? adapterStatus,
  List<String> expectedTexts,
) async {
  final client = _AdapterStatusMockClient(adapterStatus);
  addTearDown(client.dispose);

  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
  await tester.pumpWidget(_bridgeTestApp(client));
  await tester.pumpAndSettle();
  await _enterPlayerName(tester);
  await _enterGameServerPort(tester, '27015');
  await tester.tap(
    find.widgetWithText(FilledButton, Localization().get('create_room')),
  );
  await tester.pumpAndSettle();
  await _expandAdvancedDiagnostics(tester);

  for (final text in expectedTexts) {
    expect(find.text(text), findsAtLeastNWidgets(1));
  }
}

class _AdapterStatusMockClient extends MockBackendClient {
  _AdapterStatusMockClient(
    this.adapterStatus, {
    this.v2RelayWithoutPeer = false,
    this.secondaryIpEnabled = false,
    this.secondaryIpFallbackUsed = false,
    this.secondaryIpWarning,
    this.backendAdmin = false,
    this.secondaryIpBindAddress,
    this.secondaryIpInterfaceIndex,
    this.secondaryIpInterfaceAlias,
    this.secondaryIpCapabilityStatus = '',
    this.secondaryIpCapabilityAddress,
    this.secondaryIpCapabilityInterfaceIndex,
    this.secondaryIpCapabilityInterfaceAlias,
    this.secondaryIpCapabilityReason,
    this.secondaryIpAdvertiseStatus = '',
    this.secondaryIpAdvertiseReason,
    this.secondaryIpGameAddressUsed = false,
    this.adapterBindMode = 'loopback',
    this.role = 'create',
    this.advertisedAddress,
  });

  final AdapterStatus? adapterStatus;
  final bool v2RelayWithoutPeer;
  final bool secondaryIpEnabled;
  final bool secondaryIpFallbackUsed;
  final String? secondaryIpWarning;
  final bool backendAdmin;
  final String? secondaryIpBindAddress;
  final int? secondaryIpInterfaceIndex;
  final String? secondaryIpInterfaceAlias;
  final String secondaryIpCapabilityStatus;
  final String? secondaryIpCapabilityAddress;
  final int? secondaryIpCapabilityInterfaceIndex;
  final String? secondaryIpCapabilityInterfaceAlias;
  final String? secondaryIpCapabilityReason;
  final String secondaryIpAdvertiseStatus;
  final String? secondaryIpAdvertiseReason;
  final bool secondaryIpGameAddressUsed;
  final String adapterBindMode;
  final String role;
  final AdvertisedAddress? advertisedAddress;
  final num _now = DateTime.now().millisecondsSinceEpoch / 1000;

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
    return _session(
      serverHost: serverHost,
      serverPort: serverPort,
      serverUdpPort: serverUdpPort,
      playerName: playerName,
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
    return _session(
      serverHost: serverHost,
      serverPort: serverPort,
      serverUdpPort: serverUdpPort,
      playerName: playerName,
    );
  }

  @override
  Future<List<SessionEvent>> getSessionLogs(String sessionId) async {
    return [
      SessionEvent(
        type: 'room_created',
        message: 'Room ADAPT1 created.',
        timestamp: _now,
        data: {'room_id': 'ADAPT1'},
      ),
      SessionEvent(
        type: 'session_running',
        message: 'Session running.',
        timestamp: _now + 1,
        data: {'session_id': sessionId},
      ),
    ];
  }

  @override
  Future<SessionInfo> getSessionStatus(String sessionId) async {
    return _session(playerName: 'PlayerA');
  }

  SessionInfo _session({
    required String playerName,
    String serverHost = MockBackendClient.defaultRelayHost,
    int serverPort = 9000,
    int serverUdpPort = 9001,
  }) {
    return SessionInfo(
      sessionId: 's_adapter_status',
      role: role,
      status: 'running',
      roomId: 'ADAPT1',
      playerName: playerName,
      serverHost: serverHost,
      serverPort: serverPort,
      serverUdpPort: serverUdpPort,
      adapterHost: '127.0.0.1',
      adapterPort: 0,
      gameServerHost: '127.0.0.1',
      gameServerPort: 0,
      forceRelay: true,
      createdAt: _now,
      updatedAt: _now,
      stats: SessionStats.empty(),
      adapterStatus: adapterStatus,
      protocolVersion: v2RelayWithoutPeer ? 2 : null,
      maxPlayers: v2RelayWithoutPeer ? 4 : null,
      participantCount: v2RelayWithoutPeer ? 1 : null,
      relayReady: v2RelayWithoutPeer,
      relayTargetHost: v2RelayWithoutPeer ? serverHost : null,
      relayTargetPort: v2RelayWithoutPeer ? serverUdpPort : null,
      secondaryIpEnabled: secondaryIpEnabled,
      secondaryIpFallbackUsed: secondaryIpFallbackUsed,
      secondaryIpWarning: secondaryIpWarning,
      backendAdmin: backendAdmin,
      secondaryIpBindAddress: secondaryIpBindAddress,
      secondaryIpInterfaceIndex: secondaryIpInterfaceIndex,
      secondaryIpInterfaceAlias: secondaryIpInterfaceAlias,
      secondaryIpCapabilityStatus: secondaryIpCapabilityStatus,
      secondaryIpCapabilityAddress: secondaryIpCapabilityAddress,
      secondaryIpCapabilityInterfaceIndex: secondaryIpCapabilityInterfaceIndex,
      secondaryIpCapabilityInterfaceAlias: secondaryIpCapabilityInterfaceAlias,
      secondaryIpCapabilityReason: secondaryIpCapabilityReason,
      secondaryIpAdvertiseStatus: secondaryIpAdvertiseStatus,
      secondaryIpAdvertiseReason: secondaryIpAdvertiseReason,
      secondaryIpGameAddressUsed: secondaryIpGameAddressUsed,
      adapterBindMode: adapterBindMode,
      advertisedAddress: advertisedAddress,
    );
  }
}

class _FailRecommendationMockClient extends MockBackendClient {
  @override
  Future<SecondaryIpRecommendation> getSecondaryIpRecommendation() async {
    throw const BackendError(
      code: 'API_ERROR',
      message: 'recommendation failed',
    );
  }
}

class _FailLanStatusMockClient extends MockBackendClient {
  @override
  Future<LanDiscoveryStatus> getLanDiscoveryStatus() async {
    throw const BackendError(code: 'API_ERROR', message: 'lan status failed');
  }
}

class _NotFoundSessionMockClient extends MockBackendClient {
  int getStatusCalls = 0;

  @override
  Future<SessionInfo> getSessionStatus(String sessionId) async {
    getStatusCalls++;
    if (getStatusCalls > 1) {
      throw const BackendError(
        code: 'SESSION_NOT_FOUND',
        message: 'session not found',
      );
    }
    return super.getSessionStatus(sessionId);
  }

  @override
  Future<List<SessionEvent>> getSessionLogs(String sessionId) async {
    if (getStatusCalls > 1) {
      throw const BackendError(
        code: 'SESSION_NOT_FOUND',
        message: 'session not found',
      );
    }
    return super.getSessionLogs(sessionId);
  }
}
