import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:coopwing_client/design/concentric.dart';
import 'package:coopwing_client/services/localization.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coopwing_client/app.dart';
import 'package:coopwing_client/models/backend_api_models.dart';
import 'package:coopwing_client/models/nic_api_models.dart';
import 'package:coopwing_client/services/backend_process_manager.dart';
import 'package:coopwing_client/services/graceful_exit_coordinator.dart';
import 'package:coopwing_client/services/mock_backend_client.dart';
import 'package:coopwing_client/services/window_close_gateway.dart';

const _guid = '{AAAA1111-0000-0000-0000-000000000001}';

void main() {
  setUp(() => Localization().resetForTesting(locale: const Locale('en')));
  group('GracefulExitCoordinator', () {
    test(
      'no backend this session skips a request only with positive evidence',
      () async {
        final client = _ExitClient(managedStateError: StateError('offline'));
        addTearDown(client.dispose);
        final result = await GracefulExitCoordinator(
          client: client,
          noBackendThisSession: () => true,
          stopOwnedBackend: () async => client.order.add('stop'),
        ).prepareForClose();
        expect(result.cleanupState, NicCleanupState.unchanged);
        expect(client.order, ['stop']);
      },
    );

    test('in-flight NIC writes cannot be treated as unchanged', () async {
      final client = _ExitClient();
      addTearDown(client.dispose);
      final result = await GracefulExitCoordinator(
        client: client,
        nicWriteInProgress: () => true,
        stopOwnedBackend: () async => client.order.add('stop'),
      ).prepareForClose();
      expect(result.cleanupState, NicCleanupState.unconfirmed);
      expect(client.order, isEmpty);
    });

    test('incomplete managed responses cannot parse as clean', () {
      for (final json in <Map<String, Object?>>[
        {},
        {'managed_secondary': null},
        {'managed_secondary': [], 'managed_coexistence': null},
        {'managed_secondary': null, 'managed_coexistence': {}},
      ]) {
        expect(() => NicManagedState.fromJson(json), throwsFormatException);
      }
    });

    test(
      'unowned coexistence is never restored or reported as a residual',
      () async {
        final client = _ExitClient(
          managedStates: [
            NicManagedState.fromJson({
              'managed_secondary': null,
              'managed_coexistence': {'coexistence_changed_by_us': false},
            }),
          ],
        );
        addTearDown(client.dispose);
        final result = await GracefulExitCoordinator(
          client: client,
          stopOwnedBackend: () async => client.order.add('stop'),
        ).prepareForClose();
        expect(result.cleanupState, NicCleanupState.unchanged);
        expect(client.order, ['managed-state', 'stop']);
      },
    );

    test('invalid markers never trigger a write', () async {
      final client = _ExitClient(
        managedStates: [
          NicManagedState.fromJson({
            'managed_secondary': {'adapter_guid': _guid},
            'managed_coexistence': null,
          }),
        ],
      );
      addTearDown(client.dispose);
      final result = await GracefulExitCoordinator(
        client: client,
        stopOwnedBackend: () async => client.order.add('stop'),
      ).prepareForClose();
      expect(result.cleanupState, NicCleanupState.unconfirmed);
      expect(client.order, ['managed-state']);
    });

    for (final ok in [true, false]) {
      test(
        'confirmed remaining markers are residual even when restore ok=$ok',
        () async {
          final client = _ExitClient(
            managedStates: [_managedSecondary(), _managedSecondary()],
            restoreResult: _restoreResult(
              status: ok ? 'restored' : 'failed',
              ok: ok,
            ),
          );
          addTearDown(client.dispose);
          final result = await GracefulExitCoordinator(
            client: client,
            stopOwnedBackend: () async => client.order.add('stop'),
          ).prepareForClose();
          expect(result.cleanupState, NicCleanupState.residual);
          expect(result.canClose, isFalse);
          expect(client.order, ['managed-state', 'restore', 'managed-state']);
        },
      );
    }

    test('no managed changes stops backend without Restore call', () async {
      final order = <String>[];
      final client = _ExitClient(
        managedStates: [const NicManagedState.empty()],
        order: order,
      );
      addTearDown(client.dispose);
      final coordinator = GracefulExitCoordinator(
        client: client,
        stopOwnedBackend: () async => order.add('stop'),
      );

      final result = await coordinator.prepareForClose();

      expect(result.status, GracefulExitStatus.readyNoManagedChanges);
      expect(client.restoreCalls, 0);
      expect(order, ['managed-state', 'stop']);
    });

    test('managed secondary restores before owned backend stop', () async {
      final order = <String>[];
      final client = _ExitClient(
        managedStates: [_managedSecondary(), const NicManagedState.empty()],
        order: order,
      );
      addTearDown(client.dispose);
      final coordinator = GracefulExitCoordinator(
        client: client,
        stopOwnedBackend: () async => order.add('stop'),
      );

      final result = await coordinator.prepareForClose();

      expect(result.status, GracefulExitStatus.readyAfterRestore);
      expect(result.cleanupState, NicCleanupState.restored);
      expect(client.restoreCalls, 1);
      expect(client.lastSelectedAdapterGuid, _guid);
      expect(client.lastExpectedManagedIp, '192.168.5.240');
      expect(client.lastExplicitConfirmation, isTrue);
      expect(order, ['managed-state', 'restore', 'managed-state', 'stop']);
    });

    test('managed coexistence uses the same Restore path', () async {
      final order = <String>[];
      final client = _ExitClient(
        managedStates: [_managedCoexistence(), const NicManagedState.empty()],
        order: order,
      );
      addTearDown(client.dispose);
      final coordinator = GracefulExitCoordinator(
        client: client,
        stopOwnedBackend: () async => order.add('stop'),
      );

      final result = await coordinator.prepareForClose();

      expect(result.status, GracefulExitStatus.readyAfterRestore);
      expect(result.cleanupState, NicCleanupState.restored);
      expect(client.restoreCalls, 1);
      expect(client.lastSelectedAdapterGuid, _guid);
      expect(client.lastExpectedManagedIp, isNull);
      expect(order, ['managed-state', 'restore', 'managed-state', 'stop']);
    });

    test(
      'restore failure leaves backend running and requires warning',
      () async {
        final order = <String>[];
        final client = _ExitClient(
          managedStates: [_managedSecondary()],
          restoreResult: _restoreResult(status: 'failed', ok: false),
          order: order,
        );
        addTearDown(client.dispose);
        final coordinator = GracefulExitCoordinator(
          client: client,
          stopOwnedBackend: () async => order.add('stop'),
        );

        final result = await coordinator.prepareForClose();

        expect(result.canClose, isFalse);
        expect(result.status, GracefulExitStatus.warningRestoreFailed);
        expect(order, ['managed-state', 'restore', 'managed-state']);
        expect(order, isNot(contains('stop')));
      },
    );

    test(
      'unknown restore status cannot authorize exit even if markers vanish',
      () async {
        final client = _ExitClient(
          managedStates: [_managedSecondary(), const NicManagedState.empty()],
          restoreResult: _restoreResult(status: 'unknown'),
        );
        addTearDown(client.dispose);
        final result = await GracefulExitCoordinator(
          client: client,
          stopOwnedBackend: () async => client.order.add('stop'),
        ).prepareForClose();
        expect(result.cleanupState, NicCleanupState.unconfirmed);
        expect(client.order, ['managed-state', 'restore', 'managed-state']);
      },
    );

    test('restore needs a successful independent confirmation', () async {
      final client = _ExitClient(
        managedStates: [_managedSecondary()],
        confirmationError: StateError('offline after restore'),
      );
      addTearDown(client.dispose);
      final result = await GracefulExitCoordinator(
        client: client,
        stopOwnedBackend: () async => client.order.add('stop'),
      ).prepareForClose();
      expect(result.cleanupState, NicCleanupState.unconfirmed);
      expect(result.status, GracefulExitStatus.warningRestoreNotConfirmed);
      expect(client.order, ['managed-state', 'restore', 'managed-state']);
    });

    test('restore timeout leaves backend running', () async {
      final client = _ExitClient(
        managedStates: [_managedSecondary()],
        restoreCompleter: Completer<NicRestoreManagedResult>(),
      );
      addTearDown(client.dispose);
      var stopped = false;
      final coordinator = GracefulExitCoordinator(
        client: client,
        stopOwnedBackend: () async => stopped = true,
        restoreTimeout: const Duration(milliseconds: 10),
      );

      final result = await coordinator.prepareForClose();

      expect(result.status, GracefulExitStatus.warningRestoreTimedOut);
      expect(stopped, isFalse);
    });

    test('backend offline on close requires warning', () async {
      final client = _ExitClient(managedStateError: StateError('offline'));
      addTearDown(client.dispose);
      var stopped = false;
      final coordinator = GracefulExitCoordinator(
        client: client,
        stopOwnedBackend: () async => stopped = true,
      );

      final result = await coordinator.prepareForClose();

      expect(result.status, GracefulExitStatus.warningManagedStateUnavailable);
      expect(client.restoreCalls, 0);
      expect(client.observedStateCalls, 0);
      expect(stopped, isFalse);
    });
  });

  testWidgets('close displays progress and closes when no markers exist', (
    tester,
  ) async {
    final managedState = Completer<NicManagedState>();
    final client = _ExitClient(managedStateCompleter: managedState);
    final gateway = _FakeWindowCloseGateway();
    final manager = _externalBackendManager();
    addTearDown(client.dispose);
    addTearDown(manager.dispose);

    await tester.pumpWidget(
      S2PassPreviewApp(
        exitBackendClient: client,
        backendProcessManager: manager,
        windowCloseGateway: gateway,
      ),
    );
    await tester.pumpAndSettle();

    final closeFuture = gateway.requestClose();
    await tester.pump();

    expect(
      find.byKey(const Key('graceful-exit-progress-dialog')),
      findsOneWidget,
    );
    expect(find.text('Checking network adapter settings'), findsOneWidget);
    expect(
      find.textContaining(
        'Checking for network changes managed by this session.',
      ),
      findsOneWidget,
    );

    await gateway.requestClose();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(
      find.byKey(const Key('graceful-exit-progress-dialog')),
      findsOneWidget,
    );
    expect(client.order, ['managed-state']);
    expect(gateway.closeNowCalls, 0);
    managedState.complete(const NicManagedState.empty());
    await tester.pumpAndSettle();
    await closeFuture;

    expect(client.restoreCalls, 0);
    expect(gateway.closeNowCalls, 1);
    expect(gateway.cancelCloseCalls, 0);
  });

  testWidgets('managed marker switches close dialog to restoring state', (
    tester,
  ) async {
    final restore = Completer<NicRestoreManagedResult>();
    final client = _ExitClient(
      managedStates: [_managedSecondary(), const NicManagedState.empty()],
      restoreCompleter: restore,
    );
    final gateway = _FakeWindowCloseGateway();
    final manager = _externalBackendManager();
    addTearDown(client.dispose);
    addTearDown(manager.dispose);

    await tester.pumpWidget(
      S2PassPreviewApp(
        exitBackendClient: client,
        backendProcessManager: manager,
        windowCloseGateway: gateway,
      ),
    );
    await tester.pumpAndSettle();

    final closeFuture = gateway.requestClose();
    await tester.pump(); // Mount the single exit route before its async read.
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Restoring network adapter settings'), findsOneWidget);
    expect(
      find.textContaining(
        'Undoing the secondary IP or coexistence settings managed by this session.',
      ),
      findsOneWidget,
    );
    expect(gateway.closeNowCalls, 0);

    restore.complete(_restoreResult());
    await tester.pumpAndSettle();
    await closeFuture;

    expect(client.restoreCalls, 1);
    expect(gateway.closeNowCalls, 1);
  });

  testWidgets(
    'close failure warns and Cancel keeps window open',
    (tester) async {
      final shades = <int>[];
      const channel = MethodChannel('coopwing/window_close');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'setCaptionShade') shades.add(call.arguments as int);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final client = _ExitClient(managedStateError: StateError('offline'));
      final gateway = _FakeWindowCloseGateway();
      final manager = _externalBackendManager();
      addTearDown(client.dispose);
      addTearDown(manager.dispose);

      await tester.pumpWidget(
        S2PassPreviewApp(
          exitBackendClient: client,
          backendProcessManager: manager,
          windowCloseGateway: gateway,
        ),
      );
      await tester.pumpAndSettle();

      final closeFuture = gateway.requestClose();
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('graceful-exit-warning-dialog')),
        findsOneWidget,
      );
      expect(find.text('Could not verify network settings'), findsOneWidget);
      expect(shades.last, 38);
      expect(shades, everyElement(inInclusiveRange(1, 38)));
      expect(
        find.textContaining('Could not read this session’s network records.'),
        findsOneWidget,
      );
      expect(gateway.closeNowCalls, 0);

      await tester.tap(find.byKey(const Key('graceful-exit-cancel-button')));
      await tester.pumpAndSettle();
      await closeFuture;

      expect(gateway.closeNowCalls, 0);
      expect(gateway.cancelCloseCalls, 1);
      expect(shades.last, 0);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'Chinese residual alert focuses Cancel and Enter does not force exit',
    (tester) async {
      Localization().setLanguage(Language.zh);
      final client = _ExitClient(
        managedStates: [_managedSecondary(), _managedSecondary()],
      );
      final gateway = _FakeWindowCloseGateway();
      final manager = _externalBackendManager();
      addTearDown(client.dispose);
      addTearDown(manager.dispose);
      await tester.pumpWidget(
        S2PassPreviewApp(
          exitBackendClient: client,
          backendProcessManager: manager,
          windowCloseGateway: gateway,
        ),
      );
      await tester.pumpAndSettle();
      final close = gateway.requestClose();
      await tester.pumpAndSettle();
      expect(find.text('仍有网卡更改未清理'), findsOneWidget);
      expect(find.text('取消退出'), findsOneWidget);
      final force = tester.widget<FilledButton>(
        find.byKey(const Key('graceful-exit-force-button')),
      );
      expect(force.style!.backgroundColor!.resolve({}), Concentric.danger);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(gateway.cancelCloseCalls, 1);
      expect(gateway.closeNowCalls, 0);
      await close;
    },
  );

  testWidgets('Force close remains available after cleanup failure', (
    tester,
  ) async {
    final client = _ExitClient(
      managedStates: [_managedSecondary()],
      restoreResult: _restoreResult(status: 'failed', ok: false),
    );
    final gateway = _FakeWindowCloseGateway();
    final manager = _externalBackendManager();
    addTearDown(client.dispose);
    addTearDown(manager.dispose);

    await tester.pumpWidget(
      S2PassPreviewApp(
        exitBackendClient: client,
        backendProcessManager: manager,
        windowCloseGateway: gateway,
      ),
    );
    await tester.pumpAndSettle();

    final closeFuture = gateway.requestClose();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('graceful-exit-force-button')));
    await tester.pumpAndSettle();
    await closeFuture;

    expect(gateway.closeNowCalls, 1);
    expect(gateway.cancelCloseCalls, 0);
  });
}

NicManagedState _managedSecondary() {
  return const NicManagedState(
    schemaVersion: '0.5-C4b',
    managedSecondary: NicManagedSecondaryMarker(
      ipAddress: '192.168.5.240',
      prefixLength: 24,
      skipAsSource: true,
      interfaceIndex: 18,
      adapterGuid: _guid,
      policyStore: 'ActiveStore',
    ),
    managedCoexistence: null,
    commandsExecuted: [],
  );
}

NicManagedState _managedCoexistence() {
  return const NicManagedState(
    schemaVersion: '0.5-C4b',
    managedSecondary: null,
    managedCoexistence: NicManagedCoexistenceMarker(
      adapterGuid: _guid,
      interfaceIndex: 18,
      changedByUs: true,
      revertTo: 'disabled',
      commandScope: 'per_interface',
    ),
    commandsExecuted: [],
  );
}

NicRestoreManagedResult _restoreResult({
  String status = 'restored',
  bool ok = true,
}) {
  return NicRestoreManagedResult.fromJson(<String, Object?>{
    'status': status,
    'ok': ok,
    'mutation_attempted': true,
    'secondary_remove_attempted': true,
    'secondary_removed': ok,
    'coexistence_revert_attempted': false,
    'managed_marker_found': true,
    'coexistence_marker_found': false,
    'last_error': ok ? null : 'restore failed',
    'blocked_reasons': <String>[],
    'warnings': <String>[],
    'commands_executed': <String>['remove_managed_secondary_ip'],
    'will_not_do': <String>[],
  });
}

BackendProcessManager _externalBackendManager() {
  return BackendProcessManager(
    healthProbe: () async => const HealthStatus(
      status: 'ok',
      version: '0.5.0',
      uptimeSeconds: 1,
      backend: 's2pass',
      mode: 'real_core',
    ),
  );
}

class _ExitClient extends MockBackendClient {
  _ExitClient({
    List<NicManagedState>? managedStates,
    this.managedStateError,
    this.confirmationError,
    this.managedStateCompleter,
    this.restoreResult,
    this.restoreCompleter,
    List<String>? order,
  }) : _managedStates = List<NicManagedState>.from(managedStates ?? const []),
       order = order ?? <String>[];

  final List<NicManagedState> _managedStates;
  final Object? managedStateError;
  final Object? confirmationError;
  final Completer<NicManagedState>? managedStateCompleter;
  final NicRestoreManagedResult? restoreResult;
  final Completer<NicRestoreManagedResult>? restoreCompleter;
  final List<String> order;

  int restoreCalls = 0;
  int observedStateCalls = 0;
  String? lastSelectedAdapterGuid;
  String? lastExpectedManagedIp;
  bool? lastExplicitConfirmation;

  @override
  Future<NicManagedState> getNicManagedState() async {
    order.add('managed-state');
    if (restoreCalls > 0 && confirmationError != null) throw confirmationError!;
    if (managedStateError != null) throw managedStateError!;
    if (managedStateCompleter != null) return managedStateCompleter!.future;
    if (_managedStates.isEmpty) return const NicManagedState.empty();
    return _managedStates.removeAt(0);
  }

  @override
  Future<NicObservedState> getNicObservedState() {
    observedStateCalls++;
    throw StateError('graceful exit must not inspect observed-state');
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
    order.add('restore');
    restoreCalls++;
    lastSelectedAdapterGuid = selectedAdapterGuid;
    lastExpectedManagedIp = expectedManagedIp;
    lastExplicitConfirmation = explicitConfirmation;
    if (restoreCompleter != null) return restoreCompleter!.future;
    return restoreResult ?? _restoreResult();
  }
}

class _FakeWindowCloseGateway implements WindowCloseGateway {
  Future<void> Function()? _handler;
  int closeNowCalls = 0;
  int cancelCloseCalls = 0;

  Future<void> requestClose() async {
    await _handler?.call();
  }

  @override
  void setCloseRequestHandler(Future<void> Function()? handler) {
    _handler = handler;
  }

  @override
  Future<void> closeNow() async {
    closeNowCalls++;
  }

  @override
  Future<void> cancelClose() async {
    cancelCloseCalls++;
  }
}
