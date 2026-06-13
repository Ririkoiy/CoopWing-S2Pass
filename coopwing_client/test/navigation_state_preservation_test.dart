import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s2pass_flutter_mock/models/backend_api_models.dart';
import 'package:s2pass_flutter_mock/models/doctor_report.dart';
import 'package:s2pass_flutter_mock/services/localization.dart';
import 'package:s2pass_flutter_mock/services/mock_backend_client.dart';
import 'package:s2pass_flutter_mock/widgets/backend_bridge_panel.dart';

/// Tests for the sidebar-navigation state-preservation fix.
///
/// The blocker was: switching sidebar tabs (or lobby/room tabs) disposed and
/// recreated the Room Connection screen, wiping room / lobby / current-session
/// / NIC candidate state. The shell now keeps top-level pages alive
/// (IndexedStack) and the panel rehydrates the active session from the backend
/// when it (re)mounts. These tests pin that behaviour so it cannot regress.
void main() {
  setUp(() {
    Localization().setLanguage(Language.en);
  });

  testWidgets(
    'Candidate Secondary IP and NIC state survive sidebar navigation',
    (tester) async {
      final client = MockBackendClient();
      addTearDown(client.dispose);

      await tester.pumpWidget(
        _navShellApp(_panel(client)),
      );
      await tester.pumpAndSettle();

      await _switchToAdvancedTab(tester);
      await tester.pumpAndSettle();

      // NIC state should be loaded (adapter dropdown present) and the candidate
      // field editable.
      expect(find.byKey(const Key('nic-candidate-ip-field')), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('nic-candidate-ip-field')),
        '192.168.5.240',
      );
      await tester.pump();

      // Navigate away to another sidebar tab, then back.
      await _gotoTab(tester, 1);
      expect(find.byKey(const Key('other-tab')), findsOneWidget);
      await _gotoTab(tester, 0);

      // The advanced sub-tab and the candidate IP must still be there: the
      // panel State was preserved, not rebuilt.
      final field = tester.widget<TextField>(
        find.byKey(const Key('nic-candidate-ip-field')),
      );
      expect(field.controller?.text, '192.168.5.240');

      await _disposeTree(tester);
    },
  );

  testWidgets('Current session survives sidebar navigation away and back', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_navShellApp(_panel(client)));
    await tester.pumpAndSettle();

    await _enterPlayerName(tester);
    await _enterGameServerPort(tester, '27015');
    await tester.tap(find.widgetWithText(FilledButton, 'Create Room'));
    await tester.pumpAndSettle();

    expect(find.text('Current Session'), findsOneWidget);
    expect(find.text('MOCK42'), findsWidgets);

    await _gotoTab(tester, 1);
    expect(find.byKey(const Key('other-tab')), findsOneWidget);
    await _gotoTab(tester, 0);

    // Same session/room still on the card after returning.
    expect(find.text('Current Session'), findsOneWidget);
    expect(find.text('MOCK42'), findsWidgets);
    // No create/join form re-appears while the session is active.
    expect(find.widgetWithText(FilledButton, 'Create Room'), findsNothing);

    await _disposeTree(tester);
  });

  testWidgets('Existing backend session is rehydrated on a fresh mount', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    // Backend already has a live session (e.g. created in a previous mount of
    // the screen). The freshly mounted panel must recover it from the backend.
    final future = client.createSession(
      serverHost: 'relay.example',
      serverPort: 9000,
      serverUdpPort: 9001,
      playerName: 'PlayerA',
      gameServerPort: 27015,
      bindHost: '127.0.0.1',
      bindPort: 0,
    );
    // Pump to allow the mock client's async delay to resolve.
    await tester.pump(const Duration(milliseconds: 200));
    await future;

    await tester.pumpWidget(_navShellApp(_panel(client)));
    // Drive the post-frame health check + backend rehydration + first poll
    // with bounded pumps (the rehydrated running session arms a 1s periodic
    // poll timer, so pumpAndSettle would not quiesce).
    await tester.pump();
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    // Rehydrated from backend without any UI create/join action.
    expect(find.text('Current Session'), findsOneWidget);
    expect(find.text('MOCK42'), findsWidgets);
    expect(find.widgetWithText(FilledButton, 'Create Room'), findsNothing);

    await _disposeTree(tester);
  });

  testWidgets('C4b advertised Secondary IP address survives navigation', (
    tester,
  ) async {
    final client = _SecondaryIpSessionMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_navShellApp(_panel(client)));
    // Let the health check and rehydration complete
    await tester.pump();
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    // Advertised address from the backend (secondary_ip), not local form state.
    expect(find.text('Game address'), findsOneWidget);
    expect(find.text('192.168.5.240:50001'), findsWidgets);

    await _gotoTab(tester, 1);
    await _gotoTab(tester, 0);

    // The backend-decided Secondary IP advertised address is still displayed
    // after navigating away and back.
    expect(find.text('Game address'), findsOneWidget);
    expect(find.text('192.168.5.240:50001'), findsWidgets);

    await _disposeTree(tester);
  });

  testWidgets('Rehydrated session does not expose internal ids on main card', (
    tester,
  ) async {
    final client = _SecondaryIpSessionMockClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_navShellApp(_panel(client)));
    // Let the health check and rehydration complete
    await tester.pump();
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    await _gotoTab(tester, 1);
    await _gotoTab(tester, 0);

    // Internal identities must not leak onto the main session card, and there
    // must be no extra main-flow Secondary IP control.
    expect(find.text('p_secondary_host'), findsNothing);
    expect(find.text('s_secondary'), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Enable Secondary IP'), findsNothing);
    expect(find.widgetWithText(ElevatedButton, 'Enable Secondary IP'), findsNothing);

    await _disposeTree(tester);
  });
}

// ── Test harness ───────────────────────────────────────────────────────────

Future<DoctorReport> _testReport() async {
  return DoctorReport(
    filename: 'nav_test',
    createdAt: DateTime.now(),
    sizeBytes: null,
    reportType: ReportType.directory,
    summaryPath: 'summary.json',
    zipPath: null,
    summary: 'nav',
    systemInfo: const [],
    networkInterfaces: const [],
    serverConnectivity: const [],
    natReachability: const [],
    recommendations: const [],
  );
}

Widget _panel(MockBackendClient client) {
  return BackendBridgePanel(client: client, onRunDiagnostics: _testReport);
}

/// Minimal app shell that mirrors the production keep-alive behaviour: two
/// sidebar destinations whose pages are kept alive across switches via
/// [IndexedStack].
Widget _navShellApp(Widget panel) {
  return ListenableBuilder(
    listenable: Localization(),
    builder: (context, _) {
      return MaterialApp(home: _NavShell(panel: panel));
    },
  );
}

class _NavShell extends StatefulWidget {
  const _NavShell({required this.panel});

  final Widget panel;

  @override
  State<_NavShell> createState() => _NavShellState();
}

class _NavShellState extends State<_NavShell> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          Row(
            children: [
              TextButton(
                key: const Key('nav-tab-0'),
                onPressed: () => setState(() => _index = 0),
                child: const Text('Tab0'),
              ),
              TextButton(
                key: const Key('nav-tab-1'),
                onPressed: () => setState(() => _index = 1),
                child: const Text('Tab1'),
              ),
            ],
          ),
          Expanded(
            child: IndexedStack(
              index: _index,
              sizing: StackFit.expand,
              children: [
                SingleChildScrollView(child: widget.panel),
                const Center(
                  child: Text('OTHER TAB', key: Key('other-tab')),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

Future<void> _gotoTab(WidgetTester tester, int index) async {
  await tester.tap(find.byKey(Key('nav-tab-$index')));
  await tester.pumpAndSettle();
}

Future<void> _disposeTree(WidgetTester tester) async {
  // Replace the tree so the panel's State.dispose cancels its poll/health
  // timers.
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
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
  var field = find.widgetWithText(
    TextField,
    Localization().get('shared_game_port'),
  );
  if (field.evaluate().isEmpty) {
    field = find.widgetWithText(TextField, 'Game / Bundle port');
  }
  await tester.enterText(field, port);
  await tester.pump();
}

Future<void> _switchToAdvancedTab(WidgetTester tester) async {
  await tester.ensureVisible(find.text('Advanced'));
  await tester.tap(find.text('Advanced'));
  await tester.pumpAndSettle();
}

// ── Focused mock: backend that reports a Secondary IP advertised address ─────

class _SecondaryIpSessionMockClient extends MockBackendClient {
  final num _now = DateTime.now().millisecondsSinceEpoch / 1000;

  SessionInfo _secondarySession({required String playerName}) {
    return SessionInfo(
      sessionId: 's_secondary',
      role: 'create',
      status: 'running',
      roomId: 'SEC123',
      playerName: playerName,
      serverHost: 'relay.example',
      serverPort: 9000,
      serverUdpPort: 9001,
      adapterHost: '127.0.0.1',
      adapterPort: 50001,
      gameServerHost: '127.0.0.1',
      gameServerPort: 27015,
      forceRelay: true,
      createdAt: _now,
      updatedAt: _now,
      stats: SessionStats.empty(),
      playerId: 'p_secondary_host',
      secondaryIpEnabled: true,
      secondaryIpFallbackUsed: false,
      backendAdmin: true,
      secondaryIpBindAddress: '192.168.5.240',
      secondaryIpInterfaceIndex: 18,
      secondaryIpInterfaceAlias: 'Ethernet',
      adapterBindMode: 'secondary_ip',
      adapterStatus: const AdapterStatus(
        enabled: true,
        status: 'ready',
        adapterType: 'local_udp_bridge',
        bindHost: '192.168.5.240',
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
  }

  List<SessionEvent> _logs() => [
    SessionEvent(
      type: 'room_created',
      message: 'Room SEC123 created.',
      timestamp: _now,
      data: const {'room_id': 'SEC123'},
    ),
    SessionEvent(
      type: 'session_running',
      message: 'Session running.',
      timestamp: _now + 1,
      data: const {'session_id': 's_secondary'},
    ),
  ];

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
    return _secondarySession(playerName: playerName);
  }

  @override
  Future<SessionInfo> getSessionStatus(String sessionId) async {
    return _secondarySession(playerName: 'PlayerA');
  }

  @override
  Future<List<SessionEvent>> getSessionLogs(String sessionId) async {
    return _logs();
  }

  @override
  Future<List<SessionInfo>> listSessions() async {
    return [_secondarySession(playerName: 'PlayerA')];
  }
}
