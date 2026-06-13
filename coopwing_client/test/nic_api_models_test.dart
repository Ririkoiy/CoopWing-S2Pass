import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:s2pass_flutter_mock/models/backend_api_models.dart';
import 'package:s2pass_flutter_mock/models/nic_api_models.dart';
import 'package:s2pass_flutter_mock/services/http_backend_client.dart';
import 'package:s2pass_flutter_mock/services/mock_backend_client.dart';

void main() {
  group('NIC API models', () {
    test('observed-state payload parses adapter safety fields', () {
      final observed = NicObservedState.fromJson(_observedPayload());

      expect(observed.adapters, hasLength(1));
      expect(
        observed.selectedAdapterGuid,
        '{AAAA1111-0000-0000-0000-000000000001}',
      );
      final adapter = observed.adapters.single;
      expect(adapter.adapterAlias, 'Ethernet');
      expect(adapter.interfaceIndex, 18);
      expect(adapter.primaryIpv4, '192.168.5.42');
      expect(adapter.primaryPrefixLength, 24);
      expect(adapter.dhcpEnabled, isTrue);
      expect(adapter.existingSecondaryIpv4.single.ipAddress, '192.168.5.99');
      expect(adapter.existingSecondaryIpv4.single.skipAsSource, isTrue);
      expect(observed.unmanagedSecondaryCandidates, hasLength(1));
      final candidate = observed.unmanagedSecondaryCandidates.single;
      expect(candidate.interfaceAlias, 'Ethernet');
      expect(candidate.interfaceIndex, 18);
      expect(candidate.ipAddress, '192.168.5.99');
      expect(candidate.prefixLength, 24);
      expect(candidate.skipAsSource, isTrue);
      expect(
        candidate.reason,
        'secondary_ip_present_without_current_session_marker',
      );
      expect(observed.unmanagedCoexistenceCandidates, hasLength(1));
      final coexistence = observed.unmanagedCoexistenceCandidates.single;
      expect(coexistence.interfaceAlias, 'Ethernet');
      expect(coexistence.interfaceIndex, 18);
      expect(coexistence.state, 'enabled');
      expect(
        coexistence.reason,
        'dhcpstaticipcoexistence_enabled_without_current_session_marker',
      );
      expect(
        adapter.defaultRoute?.routeDigest,
        '0.0.0.0/0|if=18|gw=192.168.5.1|metric=25',
      );
      expect(adapter.broadcastCandidates.directedBroadcast, '192.168.5.255');
    });

    test('dry-run payload parses previews and safety flags', () {
      final result = NicDryRunResult.fromJson(_dryRunPayload());

      expect(result.snapshot?['adapter_alias'], 'Ethernet');
      expect(result.dryRunPlan.isValidCandidate, isTrue);
      expect(result.dryRunPlan.plannedChanges.single.kind, 'add_secondary_ip');
      expect(result.riskLevel, 'medium');
      expect(result.requiresAdmin, isTrue);
      expect(result.requiresExplicitConfirmation, isTrue);
      expect(result.warnings, contains('preview warning'));
      expect(result.blockedReasons, isEmpty);
      expect(result.blockedOptionalChanges, [
        'coexistence_state_unknown_modification_blocked',
      ]);
      expect(result.willNotDo, contains('will_not_modify_default_route'));
      expect(result.restorePreview['note'], 'preview only; not executed');
    });

    test('managed-state payload parses backend current-session markers', () {
      final state = NicManagedState.fromJson(_managedStatePayload());

      expect(state.schemaVersion, '0.5-C4b');
      expect(state.managedSecondary?.ipAddress, '192.168.5.240');
      expect(state.managedSecondary?.interfaceIndex, 18);
      expect(state.managedSecondary?.skipAsSource, isTrue);
      expect(state.managedCoexistence?.changedByUs, isTrue);
      expect(state.commandsExecuted, isEmpty);
    });

    test('missing and unknown fields degrade without throwing', () {
      final observed = NicObservedState.fromJson({
        'adapters': [
          {
            'status': null,
            'dhcp_enabled': 'unknown',
            'existing_secondary_ipv4': 'not-a-list',
            'broadcast_candidates': null,
            'field_errors': {'primary_ipv4': 'query failed', 'bad': 42},
          },
        ],
        'diagnostics': [42, 'partial'],
      });
      final result = NicDryRunResult.fromJson({});

      expect(observed.adapters.single.status, 'unknown');
      expect(observed.adapters.single.dhcpEnabled, isNull);
      expect(observed.adapters.single.existingSecondaryIpv4, isEmpty);
      expect(observed.adapters.single.fieldErrors, {
        'primary_ipv4': 'query failed',
      });
      expect(observed.diagnostics, ['partial']);
      expect(result.snapshot, isNull);
      expect(result.riskLevel, 'unknown');
      expect(result.requiresAdmin, isFalse);
      expect(result.restorePreview, isEmpty);
      expect(result.blockedOptionalChanges, isEmpty);
    });
  });

  group('NIC backend clients', () {
    test('NIC endpoints use extended read and mutation timeouts', () {
      expect(HttpBackendClient.nicReadTimeout, const Duration(seconds: 15));
      expect(HttpBackendClient.nicMutationTimeout, const Duration(seconds: 45));
    });

    test('HttpBackendClient uses read-only observed-state endpoint', () async {
      final captured = await _captureRequest(
        response: _observedPayload(),
        action: (client) => client.getNicObservedState(),
      );

      expect(captured.method, 'GET');
      expect(captured.path, '/api/nic/observed-state');
      expect(captured.body, isEmpty);
    });

    test('HttpBackendClient uses read-only managed-state endpoint', () async {
      final captured = await _captureRequest(
        response: _managedStatePayload(),
        action: (client) => client.getNicManagedState(),
      );

      expect(captured.method, 'GET');
      expect(captured.path, '/api/nic/managed-state');
      expect(captured.body, isEmpty);
    });

    test(
      'observed-state uses a longer timeout than the client default',
      () async {
        final observed = await _withDelayedResponse(
          response: _observedPayload(),
          delay: const Duration(milliseconds: 100),
          clientTimeout: const Duration(milliseconds: 20),
          action: (client) => client.getNicObservedState(),
        );

        expect(observed.adapters, hasLength(1));
      },
    );

    test('request timeout is not classified as backend offline', () async {
      try {
        await _withDelayedResponse(
          response: _observedPayload(),
          delay: const Duration(milliseconds: 100),
          clientTimeout: const Duration(milliseconds: 20),
          action: (client) => client.health(),
        );
        fail('expected BackendError');
      } on BackendError catch (error) {
        expect(error.code, 'BACKEND_TIMEOUT');
        expect(error.message, contains('may still be running'));
      }
    });

    test('HttpBackendClient sends dry-run planner fields only', () async {
      final captured = await _captureRequest(
        response: _dryRunPayload(),
        action: (client) => client.previewNicChanges(
          selectedAdapterGuid: '{GUID}',
          candidateSecondaryIpv4: '192.168.5.233',
          candidatePrefixLength: 24,
        ),
      );

      expect(captured.method, 'POST');
      expect(captured.path, '/api/nic/dry-run');
      expect(jsonDecode(captured.body), {
        'selected_adapter_guid': '{GUID}',
        'candidate_secondary_ipv4': '192.168.5.233',
        'candidate_prefix_length': 24,
        'cross_subnet_override_enabled': false,
      });
    });

    test('MockBackendClient matches real NIC field semantics', () async {
      final client = MockBackendClient();
      addTearDown(client.dispose);

      final observed = await client.getNicObservedState();
      final preview = await client.previewNicChanges(
        selectedAdapterGuid: observed.selectedAdapterGuid!,
        candidateSecondaryIpv4: '192.168.5.233',
      );

      expect(observed.adapters.single.adapterGuid, isNotNull);
      expect(observed.adapters.single.primaryIpv4, '192.168.5.42');
      expect(observed.adapters.single.dhcpstaticipcoexistenceState, 'unknown');
      expect(preview.dryRunPlan.plannedChanges.single.managed, isTrue);
      expect(preview.blockedReasons, isEmpty);
      expect(
        preview.blockedOptionalChanges,
        contains('coexistence_state_unknown_modification_blocked'),
      );
      expect(preview.restorePreview, contains('would_remove_secondary_ipv4'));
      expect(preview.willNotDo, contains('will_not_modify_default_route'));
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
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(response));
    await request.response.close();
  });
  final client = HttpBackendClient(baseUrl: 'http://127.0.0.1:${server.port}');
  try {
    await action(client);
    return await completer.future;
  } finally {
    client.dispose();
    await subscription.cancel();
    await server.close(force: true);
  }
}

Future<T> _withDelayedResponse<T>({
  required Map<String, Object?> response,
  required Duration delay,
  required Duration clientTimeout,
  required Future<T> Function(HttpBackendClient client) action,
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final handlerDone = Completer<void>();
  final subscription = server.listen((request) async {
    await Future<void>.delayed(delay);
    try {
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(response));
      await request.response.close();
    } finally {
      if (!handlerDone.isCompleted) {
        handlerDone.complete();
      }
    }
  });
  final client = HttpBackendClient(
    baseUrl: 'http://127.0.0.1:${server.port}',
    timeout: clientTimeout,
  );
  try {
    return await action(client);
  } finally {
    await handlerDone.future.timeout(const Duration(seconds: 1));
    client.dispose();
    await subscription.cancel();
    await server.close(force: true);
  }
}

Map<String, Object?> _observedPayload() {
  return {
    'adapters': [
      {
        'adapter_guid': '{AAAA1111-0000-0000-0000-000000000001}',
        'adapter_alias': 'Ethernet',
        'interface_index': 18,
        'adapter_description': 'Intel Ethernet',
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
          'gateway': '192.168.5.1',
          'interface_index': 18,
          'metric': 25,
          'route_digest': '0.0.0.0/0|if=18|gw=192.168.5.1|metric=25',
        },
        'dhcpstaticipcoexistence_state': 'disabled',
        'broadcast_candidates': {
          'limited_broadcast': '255.255.255.255',
          'directed_broadcast': '192.168.5.255',
          'network_address': '192.168.5.0',
        },
        'field_errors': <String, String>{},
      },
    ],
    'unmanaged_secondary_candidates': [
      {
        'adapter_guid': '{AAAA1111-0000-0000-0000-000000000001}',
        'interface_index': 18,
        'interface_alias': 'Ethernet',
        'ip_address': '192.168.5.99',
        'prefix_length': 24,
        'skip_as_source': true,
        'reason': 'secondary_ip_present_without_current_session_marker',
      },
    ],
    'unmanaged_coexistence_candidates': [
      {
        'adapter_guid': '{AAAA1111-0000-0000-0000-000000000001}',
        'interface_index': 18,
        'interface_alias': 'Ethernet',
        'state': 'enabled',
        'reason':
            'dhcpstaticipcoexistence_enabled_without_current_session_marker',
      },
    ],
    'selected_adapter_guid': '{AAAA1111-0000-0000-0000-000000000001}',
    'observed_at': 1234.5,
    'diagnostics': <String>[],
    'last_error': null,
  };
}

Map<String, Object?> _managedStatePayload() {
  return {
    'schema_version': '0.5-C4b',
    'managed_secondary': {
      'ip_address': '192.168.5.240',
      'prefix_length': 24,
      'skip_as_source': true,
      'interface_index': 18,
      'adapter_guid': '{AAAA1111-0000-0000-0000-000000000001}',
      'policy_store': 'ActiveStore',
    },
    'managed_coexistence': {
      'adapter_guid': '{AAAA1111-0000-0000-0000-000000000001}',
      'interface_index': 18,
      'coexistence_changed_by_us': true,
      'coexistence_revert_to': 'disabled',
      'command_scope': 'per_interface',
    },
    'commands_executed': <String>[],
  };
}

Map<String, Object?> _dryRunPayload() {
  final managed = {
    'adapter_guid': '{GUID}',
    'managed_secondary_ipv4': {
      'ip_address': '192.168.5.233',
      'prefix_length': 24,
      'skip_as_source': true,
    },
  };
  final restore = {
    'would_remove_secondary_ipv4': managed['managed_secondary_ipv4'],
    'would_revert_coexistence': false,
    'explicitly_excludes': ['default_route', 'primary_ipv4'],
    'note': 'preview only; not executed',
  };
  final plan = {
    'selected_adapter_guid': '{GUID}',
    'candidate_secondary_ipv4': '192.168.5.233',
    'candidate_prefix_length': 24,
    'is_valid_candidate': true,
    'is_same_subnet': true,
    'cross_subnet_locked': false,
    'cross_subnet_override_enabled': false,
    'requires_admin': true,
    'will_modify_nic': true,
    'planned_changes': [
      {
        'kind': 'add_secondary_ip',
        'description': 'Add Secondary IPv4 with SkipAsSource=True',
        'managed': true,
        'params': <String, Object?>{},
      },
    ],
    'managed_state_preview': managed,
    'restore_preview': restore,
    'warnings': ['preview warning'],
    'errors': <String>[],
    'blocked_reasons': <String>[],
    'blocked_optional_changes': [
      'coexistence_state_unknown_modification_blocked',
    ],
    'will_not_do': ['will_not_modify_default_route'],
    'risk_level': 'medium',
    'requires_explicit_confirmation': true,
  };
  return {
    'snapshot': {'adapter_alias': 'Ethernet'},
    'dry_run_plan': plan,
    'managed_state_preview': managed,
    'restore_preview': restore,
    'warnings': ['preview warning'],
    'errors': <String>[],
    'blocked_reasons': <String>[],
    'blocked_optional_changes': [
      'coexistence_state_unknown_modification_blocked',
    ],
    'will_not_do': ['will_not_modify_default_route'],
    'risk_level': 'medium',
    'requires_admin': true,
    'requires_explicit_confirmation': true,
    'diagnostics': <String>[],
  };
}
