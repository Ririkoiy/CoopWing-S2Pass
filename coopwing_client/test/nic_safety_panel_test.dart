import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s2pass_flutter_mock/models/backend_api_models.dart';
import 'package:s2pass_flutter_mock/models/nic_api_models.dart';
import 'package:s2pass_flutter_mock/services/localization.dart';
import 'package:s2pass_flutter_mock/services/mock_backend_client.dart';
import 'package:s2pass_flutter_mock/widgets/nic_safety_panel.dart';

const _guid = '{AAAA1111-0000-0000-0000-000000000001}';

void main() {
  setUp(() {
    Localization().setLanguage(Language.en);
  });

  testWidgets('Advanced NIC panel displays detected NIC safety fields', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('nic-safety-panel')), findsOneWidget);
    expect(find.text('NIC Safety (Advanced, read-only)'), findsOneWidget);
    expect(
      find.text('Advanced manual operation (Advanced panel only)'),
      findsOneWidget,
    );
    expect(
      find.text(
        'Restore managed applies only to current-session managed changes',
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining('Remove and Restore are not implemented yet'),
      findsNothing,
    );
    expect(find.textContaining('locked by default'), findsWidgets);
    expect(find.textContaining('Ethernet (ifIndex 18)'), findsOneWidget);
    expect(find.text('192.168.5.42/24'), findsOneWidget);
    expect(find.textContaining('SkipAsSource=true'), findsOneWidget);
    expect(find.text('Candidate Secondary IP'), findsOneWidget);
    expect(find.text('Dry-run / Preview'), findsOneWidget);
    expect(find.text('Cross-subnet override (experimental)'), findsOneWidget);
    for (final chineseOnly in <String>[
      '网卡安全',
      '高级手动操作',
      '尚未加载网卡状态',
      '候选 Secondary IP',
      '预演',
      '跨网段覆盖',
    ]) {
      expect(find.textContaining(chineseOnly), findsNothing);
    }
  });

  testWidgets('NIC Safety displays Chinese strings in Chinese mode', (
    tester,
  ) async {
    Localization().setLanguage(Language.zh);
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    expect(find.text('网卡安全（高级，只读）'), findsOneWidget);
    expect(find.text('高级手动操作（仅高级面板）'), findsOneWidget);
    expect(find.text('候选 Secondary IP'), findsOneWidget);
    expect(find.text('预演 / 预览'), findsOneWidget);
    expect(find.text('跨网段覆盖（实验性）'), findsOneWidget);
    expect(find.text('NIC Safety (Advanced, read-only)'), findsNothing);
  });

  testWidgets('observed-state timeout does not say backend offline', (
    tester,
  ) async {
    final client = _TimeoutPanelClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    expect(
      find.text(
        'BACKEND_TIMEOUT: NIC state request timed out. Backend may still be '
        'running; retry or wait.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Backend offline'), findsNothing);
    expect(find.text('NIC state has not been loaded.'), findsOneWidget);
    final dryRunButton = tester.widget<FilledButton>(
      find.byKey(const Key('nic-dry-run-button')),
    );
    expect(dryRunButton.onPressed, isNull);
  });

  testWidgets('observed secondary without marker is not shown as managed', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    expect(find.textContaining('192.168.5.99/24'), findsOneWidget);
    expect(
      find.text('No current-session managed changes to restore.'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('nic-restore-button')), findsNothing);
  });

  testWidgets('unmanaged candidate warning explains manual-only cleanup', (
    tester,
  ) async {
    final client = _ObservedCandidatesPanelClient(
      candidates: const <Object?>[
        <String, Object?>{
          'adapter_guid': _guid,
          'interface_index': 18,
          'interface_alias': 'Ethernet',
          'ip_address': '192.168.5.99',
          'prefix_length': 24,
          'skip_as_source': true,
          'reason': 'secondary_ip_present_without_current_session_marker',
        },
      ],
    );
    addTearDown(client.dispose);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('nic-unmanaged-secondary-warning')),
      findsOneWidget,
    );
    expect(find.text('Unmanaged Secondary IP detected'), findsOneWidget);
    expect(
      find.textContaining(
        '192.168.5.99/24 on Ethernet (ifIndex 18), SkipAsSource=true',
      ),
      findsOneWidget,
    );
    expect(
      find.text('Restore managed changes will not remove it.'),
      findsOneWidget,
    );
    expect(find.text('Managed Secondary IP: 192.168.5.99'), findsNothing);
    expect(find.textContaining('owned Secondary IP'), findsNothing);
    expect(find.textContaining('restorable Secondary IP'), findsNothing);
  });

  testWidgets('unmanaged candidate warning is hidden for an empty list', (
    tester,
  ) async {
    final client = _ObservedCandidatesPanelClient(
      candidates: const <Object?>[],
    );
    addTearDown(client.dispose);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('nic-unmanaged-secondary-warning')),
      findsNothing,
    );
  });

  testWidgets('matching managed secondary displays normally without warning', (
    tester,
  ) async {
    final client = _ObservedCandidatesPanelClient(
      candidates: const <Object?>[],
      managedSecondary: const NicManagedSecondaryMarker(
        ipAddress: '192.168.5.99',
        prefixLength: 24,
        skipAsSource: true,
        interfaceIndex: 18,
        adapterGuid: _guid,
        policyStore: 'ActiveStore',
      ),
    );
    addTearDown(client.dispose);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('nic-unmanaged-secondary-warning')),
      findsNothing,
    );
    expect(find.text('Managed Secondary IP: 192.168.5.99'), findsOneWidget);
  });

  testWidgets('unmanaged coexistence warning is read-only and explicit', (
    tester,
  ) async {
    final client = _ObservedCandidatesPanelClient(
      candidates: const <Object?>[],
      coexistenceCandidates: const <Object?>[
        <String, Object?>{
          'adapter_guid': _guid,
          'interface_index': 18,
          'interface_alias': 'Ethernet',
          'state': 'enabled',
          'reason':
              'dhcpstaticipcoexistence_enabled_without_current_session_marker',
        },
      ],
    );
    addTearDown(client.dispose);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('nic-unmanaged-coexistence-warning')),
      findsOneWidget,
    );
    expect(
      find.text('Unmanaged DHCP/static IP coexistence enabled'),
      findsOneWidget,
    );
    expect(find.text('Ethernet (ifIndex 18)'), findsWidgets);
    expect(find.text('Current state: enabled'), findsOneWidget);
    expect(
      find.text('Restore managed changes will not modify it.'),
      findsOneWidget,
    );
    expect(find.textContaining('owned coexistence'), findsNothing);
    expect(find.textContaining('restorable coexistence'), findsNothing);
  });

  testWidgets('unmanaged coexistence warning is hidden for an empty list', (
    tester,
  ) async {
    final client = _ObservedCandidatesPanelClient(
      candidates: const <Object?>[],
      coexistenceCandidates: const <Object?>[],
    );
    addTearDown(client.dispose);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('nic-unmanaged-coexistence-warning')),
      findsNothing,
    );
  });

  testWidgets('managed coexistence displays normally without warning', (
    tester,
  ) async {
    final client = _ObservedCandidatesPanelClient(
      candidates: const <Object?>[],
      coexistenceCandidates: const <Object?>[],
      managedCoexistence: const NicManagedCoexistenceMarker(
        adapterGuid: _guid,
        interfaceIndex: 18,
        changedByUs: true,
        revertTo: 'disabled',
        commandScope: 'per_interface',
      ),
    );
    addTearDown(client.dispose);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('nic-unmanaged-coexistence-warning')),
      findsNothing,
    );
    expect(
      find.text('Managed coexistence: Enabled by this session'),
      findsOneWidget,
    );
  });

  testWidgets('both unmanaged warnings can appear together', (tester) async {
    final client = _ObservedCandidatesPanelClient(
      candidates: const <Object?>[
        <String, Object?>{
          'adapter_guid': _guid,
          'interface_index': 18,
          'interface_alias': 'Ethernet',
          'ip_address': '192.168.5.99',
          'prefix_length': 24,
          'skip_as_source': true,
          'reason': 'secondary_ip_present_without_current_session_marker',
        },
      ],
      coexistenceCandidates: const <Object?>[
        <String, Object?>{
          'adapter_guid': _guid,
          'interface_index': 18,
          'interface_alias': 'Ethernet',
          'state': 'enabled',
          'reason':
              'dhcpstaticipcoexistence_enabled_without_current_session_marker',
        },
      ],
    );
    addTearDown(client.dispose);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('nic-unmanaged-secondary-warning')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('nic-unmanaged-coexistence-warning')),
      findsOneWidget,
    );
  });

  testWidgets('refresh timeout keeps loaded state and actions usable', (
    tester,
  ) async {
    final client = _RefreshTimeoutPanelClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('nic-candidate-ip-field')),
      '192.168.5.240',
    );
    await tester.tap(find.byTooltip('Refresh detected NIC state'));
    await tester.pumpAndSettle();

    expect(
      find.text('Last NIC refresh timed out; showing last loaded state.'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('nic-stale-warning')), findsOneWidget);
    expect(find.textContaining('BACKEND_TIMEOUT:'), findsNothing);
    expect(find.text('NIC state has not been loaded.'), findsNothing);
    expect(find.textContaining('Ethernet (ifIndex 18)'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('nic-candidate-ip-field')))
          .controller
          ?.text,
      '192.168.5.240',
    );

    final dryRunButton = tester.widget<FilledButton>(
      find.byKey(const Key('nic-dry-run-button')),
    );
    final enableButton = tester.widget<FilledButton>(
      find.byKey(const Key('nic-coex-enable-button')),
    );
    expect(dryRunButton.onPressed, isNotNull);
    expect(enableButton.onPressed, isNotNull);

    await tester.tap(find.byKey(const Key('nic-dry-run-button')));
    await tester.pumpAndSettle();
    expect(client.previewCalls, 1);
  });

  testWidgets('Add button is hidden until a dry-run preview exists', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('nic-add-button')), findsNothing);
  });

  testWidgets('Add button is disabled when coexistence change is required', (
    tester,
  ) async {
    // The default mock preview reports
    // coexistence_state_unknown_modification_blocked for a valid same-subnet
    // candidate, which must disable Add in C2.
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('nic-candidate-ip-field')),
      '192.168.5.233',
    );
    await tester.ensureVisible(find.byKey(const Key('nic-dry-run-button')));
    await tester.tap(find.byKey(const Key('nic-dry-run-button')));
    await tester.pumpAndSettle();

    final addButton = tester.widget<FilledButton>(
      find.byKey(const Key('nic-add-button')),
    );
    expect(addButton.onPressed, isNull);
    expect(find.textContaining('dhcpstaticipcoexistence'), findsWidgets);
  });

  testWidgets('Add button is disabled for a cross-subnet locked candidate', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('nic-candidate-ip-field')),
      '10.20.30.40',
    );
    await tester.ensureVisible(find.byKey(const Key('nic-dry-run-button')));
    await tester.tap(find.byKey(const Key('nic-dry-run-button')));
    await tester.pumpAndSettle();

    expect(find.text('blocked'), findsOneWidget);
    expect(find.text('- cross_subnet_locked'), findsOneWidget);
    final addButton = tester.widget<FilledButton>(
      find.byKey(const Key('nic-add-button')),
    );
    expect(addButton.onPressed, isNull);
  });

  testWidgets(
    'confirmation dialog shows adapter / candidate / SkipAsSource / no-change warnings',
    (tester) async {
      final client = _AddPanelClient();
      addTearDown(client.dispose);
      _useTallView(tester);

      await tester.pumpWidget(_testApp(client));
      await tester.pumpAndSettle();

      await _previewCandidate(tester, '192.168.5.240');

      await tester.ensureVisible(find.byKey(const Key('nic-add-button')));
      await tester.tap(find.byKey(const Key('nic-add-button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('nic-add-confirm-dialog')), findsOneWidget);
      expect(find.textContaining(_guid), findsWidgets);
      expect(find.textContaining('192.168.5.240'), findsWidgets);
      expect(find.text('SkipAsSource: True'), findsOneWidget);
      expect(find.text('- Default route will not be modified'), findsOneWidget);
      expect(find.text('- Primary IPv4 will not be modified'), findsOneWidget);
      expect(
        find.text('- DHCP enabled state will not be modified'),
        findsOneWidget,
      );
      expect(
        find.text(
          '- dhcpstaticipcoexistence will not be modified during this Add',
        ),
        findsOneWidget,
      );

      // Backend Add must NOT be called before explicit confirmation.
      expect(client.addCalls, 0);
    },
  );

  testWidgets(
    'UI calls Add API only after explicit confirmation and shows success',
    (tester) async {
      final client = _AddPanelClient();
      addTearDown(client.dispose);
      _useTallView(tester);

      await tester.pumpWidget(_testApp(client));
      await tester.pumpAndSettle();

      await _previewCandidate(tester, '192.168.5.240');

      await tester.ensureVisible(find.byKey(const Key('nic-add-button')));
      await tester.tap(find.byKey(const Key('nic-add-button')));
      await tester.pumpAndSettle();

      // cancel first — must not call backend
      await tester.tap(find.byKey(const Key('nic-add-cancel-button')));
      await tester.pumpAndSettle();
      expect(client.addCalls, 0);

      // confirm
      await tester.tap(find.byKey(const Key('nic-add-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('nic-add-confirm-button')));
      await tester.pumpAndSettle();

      expect(client.addCalls, 1);
      expect(client.lastExplicitConfirmation, isTrue);
      expect(find.byKey(const Key('nic-add-result')), findsOneWidget);
      expect(find.text('Add succeeded'), findsOneWidget);
      expect(find.text('SkipAsSource verified'), findsOneWidget);
      expect(
        find.textContaining(
          'Use Restore managed changes to remove current-session managed changes',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('managed marker remains visible after observed-state refresh', (
    tester,
  ) async {
    final client = _AddPanelClient();
    addTearDown(client.dispose);
    _useTallView(tester);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();
    await _previewCandidate(tester, '192.168.5.240');
    await tester.ensureVisible(find.byKey(const Key('nic-add-button')));
    await tester.tap(find.byKey(const Key('nic-add-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('nic-add-confirm-button')));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Managed Secondary IP: 192.168.5.240'),
      findsOneWidget,
    );

    await tester.tap(find.byTooltip('Refresh detected NIC state'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Managed Secondary IP: 192.168.5.240'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('nic-restore-button')), findsOneWidget);
    expect(
      find.byKey(const Key('nic-managed-ip-missing-warning')),
      findsOneWidget,
    );
  });

  testWidgets('Add failure displays rollback status', (tester) async {
    final client = _AddPanelClient(
      addResultJson: <String, Object?>{
        'status': 'add_failed',
        'ok': false,
        'added': false,
        'selected_adapter_guid': _guid,
        'candidate_secondary_ipv4': '192.168.5.240',
        'candidate_prefix_length': 24,
        'requires_admin': true,
        'needs_admin': false,
        'mutation_attempted': true,
        'rollback_attempted': true,
        'rollback_succeeded': true,
        'last_error': 'post_check_failed: primary_ipv4_changed',
        'blocked_reasons': <String>[],
        'warnings': <String>[],
        'errors': <String>[],
        'commands_executed': [
          'add_secondary_ip',
          'rollback_remove_secondary_ip',
        ],
        'will_not_do': <String>[],
        'restore_not_implemented_note': 'not implemented',
      },
    );
    addTearDown(client.dispose);
    _useTallView(tester);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    await _previewCandidate(tester, '192.168.5.240');

    await tester.ensureVisible(find.byKey(const Key('nic-add-button')));
    await tester.tap(find.byKey(const Key('nic-add-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('nic-add-confirm-button')));
    await tester.pumpAndSettle();

    expect(find.text('Add failed'), findsOneWidget);
    expect(find.text('Rollback attempted'), findsOneWidget);
    expect(find.text('Rollback succeeded'), findsOneWidget);
  });

  testWidgets('Add timeout does not assume success and asks for refresh', (
    tester,
  ) async {
    final client = _AddTimeoutPanelClient();
    addTearDown(client.dispose);
    _useTallView(tester);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();
    await _previewCandidate(tester, '192.168.5.240');

    await tester.ensureVisible(find.byKey(const Key('nic-add-button')));
    await tester.tap(find.byKey(const Key('nic-add-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('nic-add-confirm-button')));
    await tester.pumpAndSettle();

    expect(
      find.text(
        'BACKEND_TIMEOUT: Add Secondary IP timed out. Do not assume success; '
        'refresh NIC state before retrying.',
      ),
      findsOneWidget,
    );
    expect(find.text('Add succeeded'), findsNothing);
    expect(find.byKey(const Key('nic-add-result')), findsNothing);
    expect(find.byKey(const Key('nic-add-button')), findsOneWidget);
  });

  testWidgets('Remove and Restore actions remain absent', (tester) async {
    final client = _AddPanelClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    await _previewCandidate(tester, '192.168.5.240');

    expect(find.widgetWithText(FilledButton, 'Remove'), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Restore'), findsNothing);
    expect(find.widgetWithText(OutlinedButton, 'Remove'), findsNothing);
    expect(find.widgetWithText(OutlinedButton, 'Restore'), findsNothing);
    expect(find.byKey(const Key('nic-add-button')), findsOneWidget);
  });

  // ── C2.6: enable dhcpstaticipcoexistence ────────────────────────────────

  testWidgets('coexistence unknown shows disabled enable action', (
    tester,
  ) async {
    // Default mock observed-state has coexistence = unknown.
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('nic-coexistence-action')), findsOneWidget);
    expect(find.text('Current state: unknown'), findsOneWidget);
    final button = tester.widget<FilledButton>(
      find.byKey(const Key('nic-coex-enable-button')),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('coexistence enabled shows already-enabled no-op', (
    tester,
  ) async {
    final client = _CoexPanelClient(coexState: 'enabled');
    addTearDown(client.dispose);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    expect(find.text('Current state: enabled'), findsOneWidget);
    expect(find.text('Already enabled. No change needed.'), findsOneWidget);
    expect(find.byKey(const Key('nic-coex-enable-button')), findsNothing);
  });

  testWidgets('coexistence disabled enables the action button', (tester) async {
    final client = _CoexPanelClient(coexState: 'disabled');
    addTearDown(client.dispose);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    expect(find.text('Current state: disabled'), findsOneWidget);
    final button = tester.widget<FilledButton>(
      find.byKey(const Key('nic-coex-enable-button')),
    );
    expect(button.onPressed, isNotNull);
  });

  testWidgets('enable coexistence dialog shows adapter/scope/warnings', (
    tester,
  ) async {
    final client = _CoexPanelClient(coexState: 'disabled');
    addTearDown(client.dispose);
    _useTallView(tester);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.byKey(const Key('nic-coex-enable-button')));
    await tester.tap(find.byKey(const Key('nic-coex-enable-button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('nic-coex-confirm-dialog')), findsOneWidget);
    expect(find.textContaining(_guid), findsWidgets);
    expect(
      find.text(
        'Command scope: Per-interface Windows IPv4 setting (store=active)',
      ),
      findsOneWidget,
    );
    expect(find.text('- Default route will not be modified'), findsOneWidget);
    expect(find.text('- Primary IPv4 will not be modified'), findsOneWidget);
    expect(
      find.text('- DHCP enabled state will not be modified'),
      findsOneWidget,
    );
    expect(
      find.text('- No Secondary IP will be added in this step'),
      findsOneWidget,
    );
    expect(client.enableCalls, 0);
  });

  testWidgets('enable coexistence calls API only after confirmation', (
    tester,
  ) async {
    final client = _CoexPanelClient(coexState: 'disabled');
    addTearDown(client.dispose);
    _useTallView(tester);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.byKey(const Key('nic-coex-enable-button')));
    await tester.tap(find.byKey(const Key('nic-coex-enable-button')));
    await tester.pumpAndSettle();
    // cancel -> no call
    await tester.tap(find.byKey(const Key('nic-coex-cancel-button')));
    await tester.pumpAndSettle();
    expect(client.enableCalls, 0);

    // confirm -> call + success
    await tester.tap(find.byKey(const Key('nic-coex-enable-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('nic-coex-confirm-button')));
    await tester.pumpAndSettle();

    expect(client.enableCalls, 1);
    expect(client.lastConfirmation, isTrue);
    expect(find.byKey(const Key('nic-coex-result')), findsOneWidget);
    expect(find.text('Coexistence setting enabled'), findsWidgets);
  });

  testWidgets('enable coexistence failure shows rollback status', (
    tester,
  ) async {
    final client = _CoexPanelClient(
      coexState: 'disabled',
      enableResultJson: <String, Object?>{
        'status': 'enable_failed',
        'ok': false,
        'changed': false,
        'selected_adapter_guid': _guid,
        'interface_index': 18,
        'command_scope': 'per_interface',
        'command_scope_note': 'per-interface',
        'requires_admin': true,
        'needs_admin': false,
        'original_coexistence_state': 'disabled',
        'coexistence_state': 'disabled',
        'mutation_attempted': true,
        'rollback_attempted': true,
        'rollback_succeeded': true,
        'last_error': 'post_check_failed: primary_ipv4_changed',
        'manual_warning': null,
        'blocked_reasons': <String>[],
        'warnings': <String>[],
        'errors': <String>[],
        'commands_executed': [
          'enable_coexistence',
          'rollback_disable_coexistence',
        ],
        'will_not_do': <String>[],
        'restore_not_implemented_note': 'not implemented',
      },
    );
    addTearDown(client.dispose);
    _useTallView(tester);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.byKey(const Key('nic-coex-enable-button')));
    await tester.tap(find.byKey(const Key('nic-coex-enable-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('nic-coex-confirm-button')));
    await tester.pumpAndSettle();

    expect(find.text('Enable failed'), findsOneWidget);
    expect(find.text('Rollback attempted'), findsOneWidget);
    expect(find.text('Rollback succeeded'), findsOneWidget);
  });

  testWidgets('coexistence enable is separate; Remove/Restore absent', (
    tester,
  ) async {
    final client = _CoexPanelClient(coexState: 'disabled');
    addTearDown(client.dispose);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('nic-coexistence-action')), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Remove'), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Restore'), findsNothing);
  });

  // ── C3: managed remove / current-session restore ────────────────────────

  testWidgets('managed restore shows not-managed message without a marker', (
    tester,
  ) async {
    final client = MockBackendClient();
    addTearDown(client.dispose);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('nic-managed-restore-action')), findsOneWidget);
    expect(find.byKey(const Key('nic-restore-not-managed')), findsOneWidget);
    expect(find.byKey(const Key('nic-restore-button')), findsNothing);
  });

  testWidgets('restore button appears after a managed Add and confirms', (
    tester,
  ) async {
    final client = _AddPanelClient();
    addTearDown(client.dispose);
    _useTallView(tester);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    // perform a managed Add first
    await _previewCandidate(tester, '192.168.5.240');
    await tester.ensureVisible(find.byKey(const Key('nic-add-button')));
    await tester.tap(find.byKey(const Key('nic-add-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('nic-add-confirm-button')));
    await tester.pumpAndSettle();

    // restore action now offers a button
    expect(find.byKey(const Key('nic-restore-button')), findsOneWidget);
    expect(
      find.textContaining('Managed Secondary IP: 192.168.5.240'),
      findsWidgets,
    );

    await tester.ensureVisible(find.byKey(const Key('nic-restore-button')));
    await tester.tap(find.byKey(const Key('nic-restore-button')));
    await tester.pumpAndSettle();

    // confirmation dialog content
    expect(find.byKey(const Key('nic-restore-confirm-dialog')), findsOneWidget);
    expect(find.textContaining(_guid), findsWidgets);
    expect(
      find.text('- User-existing Secondary IPs will not be removed'),
      findsOneWidget,
    );
    expect(find.text('- No full snapshot rollback'), findsOneWidget);

    // cancel -> no backend call
    await tester.tap(find.byKey(const Key('nic-restore-cancel-button')));
    await tester.pumpAndSettle();
    expect(client.restoreCalls, 0);

    // confirm -> backend call + result
    await tester.ensureVisible(find.byKey(const Key('nic-restore-button')));
    await tester.tap(find.byKey(const Key('nic-restore-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('nic-restore-confirm-button')));
    await tester.pumpAndSettle();

    expect(client.restoreCalls, 1);
    expect(client.lastRestoreConfirmation, isTrue);
    expect(find.byKey(const Key('nic-restore-result')), findsOneWidget);
    expect(find.text('Managed changes restored'), findsOneWidget);
  });

  testWidgets('restore partial/failure result is displayed', (tester) async {
    final client = _AddPanelClient(
      restoreResultJson: <String, Object?>{
        'status': 'partial',
        'ok': false,
        'selected_adapter_guid': _guid,
        'interface_index': 18,
        'mutation_attempted': true,
        'secondary_remove_attempted': true,
        'secondary_removed': true,
        'coexistence_revert_attempted': true,
        'coexistence_reverted': false,
        'managed_marker_found': true,
        'coexistence_marker_found': true,
        'last_error': 'coexistence_revert_failed: fail',
        'blocked_reasons': <String>[],
        'warnings': <String>[],
        'commands_executed': [
          'remove_managed_secondary_ip',
          'revert_managed_coexistence',
        ],
        'will_not_do': <String>[],
      },
    );
    addTearDown(client.dispose);
    _useTallView(tester);

    await tester.pumpWidget(_testApp(client));
    await tester.pumpAndSettle();

    await _previewCandidate(tester, '192.168.5.240');
    await tester.ensureVisible(find.byKey(const Key('nic-add-button')));
    await tester.tap(find.byKey(const Key('nic-add-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('nic-add-confirm-button')));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.byKey(const Key('nic-restore-button')));
    await tester.tap(find.byKey(const Key('nic-restore-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('nic-restore-confirm-button')));
    await tester.pumpAndSettle();

    expect(find.text('Partially restored'), findsOneWidget);
  });
}

Future<void> _previewCandidate(WidgetTester tester, String candidate) async {
  await tester.enterText(
    find.byKey(const Key('nic-candidate-ip-field')),
    candidate,
  );
  await tester.ensureVisible(find.byKey(const Key('nic-dry-run-button')));
  await tester.tap(find.byKey(const Key('nic-dry-run-button')));
  await tester.pumpAndSettle();
}

void _useTallView(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _testApp(MockBackendClient client) {
  return MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: NicSafetyPanel(client: client, enabled: true),
      ),
    ),
  );
}

/// Mock client whose dry-run preview is hard-valid and same-subnet with NO
/// coexistence block, so the Add button becomes enabled. Records Add calls.
class _AddPanelClient extends MockBackendClient {
  _AddPanelClient({this.addResultJson, this.restoreResultJson});

  final Map<String, Object?>? addResultJson;
  final Map<String, Object?>? restoreResultJson;
  int addCalls = 0;
  bool? lastExplicitConfirmation;
  int restoreCalls = 0;
  bool? lastRestoreConfirmation;

  @override
  Future<NicDryRunResult> previewNicChanges({
    required String selectedAdapterGuid,
    required String candidateSecondaryIpv4,
    int? candidatePrefixLength,
    bool crossSubnetOverrideEnabled = false,
  }) async {
    final prefix = candidatePrefixLength ?? 24;
    final managed = <String, Object?>{
      'ip_address': candidateSecondaryIpv4,
      'prefix_length': prefix,
      'skip_as_source': true,
      'interface_index': 18,
      'adapter_guid': selectedAdapterGuid,
    };
    final plan = <String, Object?>{
      'selected_adapter_guid': selectedAdapterGuid,
      'candidate_secondary_ipv4': candidateSecondaryIpv4,
      'candidate_prefix_length': prefix,
      'is_valid_candidate': true,
      'is_same_subnet': true,
      'cross_subnet_locked': false,
      'cross_subnet_override_enabled': false,
      'requires_admin': true,
      'will_modify_nic': true,
      'planned_changes': [
        {
          'kind': 'add_secondary_ip',
          'description':
              'Add Secondary IPv4 $candidateSecondaryIpv4/$prefix '
              'with SkipAsSource=True',
          'managed': true,
          'params': managed,
        },
      ],
      'managed_state_preview': {
        'adapter_guid': selectedAdapterGuid,
        'managed_secondary_ipv4': managed,
      },
      'restore_preview': {'would_remove_secondary_ipv4': managed},
      'warnings': <String>[],
      'errors': <String>[],
      'blocked_reasons': <String>[],
      'blocked_optional_changes': <String>[],
      'will_not_do': ['will_not_modify_default_route'],
      'risk_level': 'medium',
      'requires_explicit_confirmation': true,
    };
    return NicDryRunResult.fromJson(<String, Object?>{
      'snapshot': {'adapter_guid': selectedAdapterGuid},
      'dry_run_plan': plan,
      'managed_state_preview': plan['managed_state_preview'],
      'restore_preview': plan['restore_preview'],
      'warnings': <String>[],
      'errors': <String>[],
      'blocked_reasons': <String>[],
      'blocked_optional_changes': <String>[],
      'will_not_do': plan['will_not_do'],
      'risk_level': 'medium',
      'requires_admin': true,
      'requires_explicit_confirmation': true,
      'diagnostics': <String>[],
      'last_error': null,
    });
  }

  @override
  Future<NicAddSecondaryIpResult> addNicSecondaryIp({
    required String selectedAdapterGuid,
    required String candidateSecondaryIpv4,
    int? candidatePrefixLength,
    required bool explicitConfirmation,
    String? confirmationText,
  }) async {
    addCalls++;
    lastExplicitConfirmation = explicitConfirmation;
    if (addResultJson != null) {
      return NicAddSecondaryIpResult.fromJson(addResultJson!);
    }
    return super.addNicSecondaryIp(
      selectedAdapterGuid: selectedAdapterGuid,
      candidateSecondaryIpv4: candidateSecondaryIpv4,
      candidatePrefixLength: candidatePrefixLength,
      explicitConfirmation: explicitConfirmation,
      confirmationText: confirmationText,
    );
  }

  @override
  Future<NicRestoreManagedResult> restoreNicManaged({
    required String selectedAdapterGuid,
    required bool explicitConfirmation,
    bool restoreCoexistenceIfManaged = true,
    int? expectedInterfaceIndex,
    String? expectedManagedIp,
    String? confirmationText,
  }) async {
    restoreCalls++;
    lastRestoreConfirmation = explicitConfirmation;
    if (restoreResultJson != null) {
      return NicRestoreManagedResult.fromJson(restoreResultJson!);
    }
    return super.restoreNicManaged(
      selectedAdapterGuid: selectedAdapterGuid,
      explicitConfirmation: explicitConfirmation,
      restoreCoexistenceIfManaged: restoreCoexistenceIfManaged,
      expectedInterfaceIndex: expectedInterfaceIndex,
      expectedManagedIp: expectedManagedIp,
      confirmationText: confirmationText,
    );
  }
}

/// Mock client with a configurable observed coexistence state and a recorded
/// enable-coexistence call.
class _CoexPanelClient extends MockBackendClient {
  _CoexPanelClient({this.coexState = 'disabled', this.enableResultJson});

  final String coexState;
  final Map<String, Object?>? enableResultJson;
  int enableCalls = 0;
  bool? lastConfirmation;

  @override
  Future<NicObservedState> getNicObservedState() async {
    return NicObservedState.fromJson(<String, Object?>{
      'selected_adapter_guid': _guid,
      'observed_at': 1.0,
      'diagnostics': <String>[],
      'last_error': null,
      'adapters': [
        {
          'adapter_guid': _guid,
          'adapter_alias': 'Ethernet',
          'interface_index': 18,
          'status': 'Up',
          'dhcp_enabled': true,
          'primary_ipv4': '192.168.5.42',
          'primary_prefix_length': 24,
          'existing_secondary_ipv4': <Object?>[],
          'default_route': {
            'route_digest': '0.0.0.0/0|if=18|gw=192.168.5.1|metric=25',
          },
          'dhcpstaticipcoexistence_state': coexState,
          'broadcast_candidates': {'limited_broadcast': '255.255.255.255'},
          'field_errors': <String, Object?>{},
        },
      ],
    });
  }

  @override
  Future<NicEnableCoexistenceResult> enableNicCoexistence({
    required String selectedAdapterGuid,
    required bool explicitConfirmation,
    int? expectedInterfaceIndex,
    String? expectedCurrentState,
    String? confirmationText,
  }) async {
    enableCalls++;
    lastConfirmation = explicitConfirmation;
    if (enableResultJson != null) {
      return NicEnableCoexistenceResult.fromJson(enableResultJson!);
    }
    return super.enableNicCoexistence(
      selectedAdapterGuid: selectedAdapterGuid,
      explicitConfirmation: explicitConfirmation,
      expectedInterfaceIndex: expectedInterfaceIndex,
      expectedCurrentState: expectedCurrentState,
      confirmationText: confirmationText,
    );
  }
}

class _ObservedCandidatesPanelClient extends MockBackendClient {
  _ObservedCandidatesPanelClient({
    required this.candidates,
    this.coexistenceCandidates = const <Object?>[],
    this.managedSecondary,
    this.managedCoexistence,
  });

  final List<Object?> candidates;
  final List<Object?> coexistenceCandidates;
  final NicManagedSecondaryMarker? managedSecondary;
  final NicManagedCoexistenceMarker? managedCoexistence;

  @override
  Future<NicObservedState> getNicObservedState() async {
    return NicObservedState.fromJson(<String, Object?>{
      'selected_adapter_guid': _guid,
      'observed_at': 1.0,
      'diagnostics': <String>[],
      'last_error': null,
      'unmanaged_secondary_candidates': candidates,
      'unmanaged_coexistence_candidates': coexistenceCandidates,
      'adapters': [
        {
          'adapter_guid': _guid,
          'adapter_alias': 'Ethernet',
          'interface_index': 18,
          'status': 'Up',
          'dhcp_enabled': true,
          'primary_ipv4': '192.168.5.42',
          'primary_prefix_length': 24,
          'existing_secondary_ipv4': [
            {
              'ip_address': '192.168.5.99',
              'prefix_length': 24,
              'skip_as_source': true,
              'source': 'ActiveStore',
            },
          ],
          'default_route': {
            'route_digest': '0.0.0.0/0|if=18|gw=192.168.5.1|metric=25',
          },
          'dhcpstaticipcoexistence_state': 'unknown',
          'broadcast_candidates': {'limited_broadcast': '255.255.255.255'},
          'field_errors': <String, Object?>{},
        },
      ],
    });
  }

  @override
  Future<NicManagedState> getNicManagedState() async {
    return NicManagedState(
      schemaVersion: '0.5-C4b',
      managedSecondary: managedSecondary,
      managedCoexistence: managedCoexistence,
      commandsExecuted: const [],
    );
  }
}

class _TimeoutPanelClient extends MockBackendClient {
  @override
  Future<NicObservedState> getNicObservedState() {
    throw const BackendError(
      code: 'BACKEND_TIMEOUT',
      message:
          'Backend request timed out. Backend may still be running; retry or wait.',
    );
  }
}

class _AddTimeoutPanelClient extends _AddPanelClient {
  @override
  Future<NicAddSecondaryIpResult> addNicSecondaryIp({
    required String selectedAdapterGuid,
    required String candidateSecondaryIpv4,
    int? candidatePrefixLength,
    required bool explicitConfirmation,
    String? confirmationText,
  }) {
    throw const BackendError(
      code: 'BACKEND_TIMEOUT',
      message:
          'Backend request timed out. Backend may still be running; retry or wait.',
    );
  }
}

class _RefreshTimeoutPanelClient extends _CoexPanelClient {
  _RefreshTimeoutPanelClient() : super(coexState: 'disabled');

  int observedCalls = 0;
  int previewCalls = 0;

  @override
  Future<NicObservedState> getNicObservedState() {
    observedCalls++;
    if (observedCalls > 1) {
      throw const BackendError(
        code: 'BACKEND_TIMEOUT',
        message:
            'Backend request timed out. Backend may still be running; retry or wait.',
      );
    }
    return super.getNicObservedState();
  }

  @override
  Future<NicDryRunResult> previewNicChanges({
    required String selectedAdapterGuid,
    required String candidateSecondaryIpv4,
    int? candidatePrefixLength,
    bool crossSubnetOverrideEnabled = false,
  }) async {
    previewCalls++;
    return super.previewNicChanges(
      selectedAdapterGuid: selectedAdapterGuid,
      candidateSecondaryIpv4: candidateSecondaryIpv4,
      candidatePrefixLength: candidatePrefixLength,
      crossSubnetOverrideEnabled: crossSubnetOverrideEnabled,
    );
  }
}
