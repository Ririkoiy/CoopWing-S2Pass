import 'package:flutter/material.dart';

import '../models/backend_api_models.dart';
import '../models/nic_api_models.dart';
import '../services/backend_client.dart';
import '../services/localization.dart';

class NicSafetyPanel extends StatefulWidget {
  const NicSafetyPanel({
    super.key,
    required this.client,
    required this.enabled,
  });

  final BackendClient client;
  final bool enabled;

  @override
  State<NicSafetyPanel> createState() => _NicSafetyPanelState();
}

class _NicSafetyPanelState extends State<NicSafetyPanel> {
  final TextEditingController _candidateController = TextEditingController();
  final TextEditingController _prefixController = TextEditingController(
    text: '24',
  );

  NicObservedState? _observed;
  NicManagedState _managedState = const NicManagedState.empty();
  NicDryRunResult? _preview;
  NicAddSecondaryIpResult? _addResult;
  NicEnableCoexistenceResult? _coexResult;
  NicRestoreManagedResult? _restoreResult;
  String? _selectedAdapterGuid;
  String? _error;
  String? _staleWarning;
  bool _crossSubnetOverrideEnabled = false;
  bool _refreshing = false;
  bool _previewing = false;
  bool _adding = false;
  bool _enablingCoex = false;
  bool _restoring = false;

  bool get _hasUsableObservedState =>
      _observed != null && _selectedAdapterGuid?.isNotEmpty == true;

  bool get _operationInProgress =>
      _previewing || _adding || _enablingCoex || _restoring;

  String _operationError(BackendError error, String operation) {
    if (error.code == 'BACKEND_TIMEOUT') {
      return _nicText('nicSafetyOperationTimeout', <String, String>{
        'operation': operation,
      });
    }
    return '${error.code}: ${error.message}';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (widget.enabled) {
        _refresh();
      }
    });
  }

  @override
  void didUpdateWidget(covariant NicSafetyPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.enabled && widget.enabled && _observed == null) {
      _refresh();
    }
  }

  @override
  void dispose() {
    _candidateController.dispose();
    _prefixController.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_refreshing || !widget.enabled || _operationInProgress) return;
    setState(() {
      _refreshing = true;
      _staleWarning = null;
      _error = null;
    });
    try {
      final results = await Future.wait<Object>([
        widget.client.getNicObservedState(),
        widget.client.getNicManagedState(),
      ]);
      final observed = results[0] as NicObservedState;
      final managedState = results[1] as NicManagedState;
      if (!mounted) return;
      final selectable = observed.adapters
          .where((adapter) => adapter.adapterGuid?.isNotEmpty ?? false)
          .toList(growable: false);
      final inferred = observed.selectedAdapterGuid;
      final inferredExists = selectable.any(
        (adapter) => adapter.adapterGuid == inferred,
      );
      final currentExists = selectable.any(
        (adapter) => adapter.adapterGuid == _selectedAdapterGuid,
      );
      setState(() {
        _observed = observed;
        _managedState = managedState;
        _selectedAdapterGuid = currentExists
            ? _selectedAdapterGuid
            : (inferredExists
                  ? inferred
                  : (selectable.isEmpty ? null : selectable.first.adapterGuid));
        _error = null;
        _staleWarning = null;
        _preview = null;
        _addResult = null;
        _coexResult = null;
        _restoreResult = null;
      });
    } on BackendError catch (error) {
      if (mounted) {
        setState(() {
          if (error.code == 'BACKEND_TIMEOUT' && _observed != null) {
            _staleWarning = _nicText('nicSafetyStaleStateWarning');
          } else {
            _error = error.code == 'BACKEND_TIMEOUT'
                ? _nicText('nicSafetyStateTimeout')
                : '${error.code}: ${error.message}';
          }
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _refreshing = false);
      }
    }
  }

  Future<void> _runPreview() async {
    if (_operationInProgress || !_hasUsableObservedState || !widget.enabled) {
      return;
    }
    final guid = _selectedAdapterGuid;
    final candidate = _candidateController.text.trim();
    final prefixText = _prefixController.text.trim();
    final prefix = prefixText.isEmpty ? null : int.tryParse(prefixText);
    if (guid == null || guid.isEmpty) {
      setState(() => _error = _nicText('nicSafetySelectAdapter'));
      return;
    }
    if (candidate.isEmpty) {
      setState(() => _error = _nicText('nicSafetyCandidateRequired'));
      return;
    }
    if (prefixText.isNotEmpty &&
        (prefix == null || prefix < 0 || prefix > 32)) {
      setState(() => _error = _nicText('nicSafetyPrefixInvalid'));
      return;
    }

    setState(() {
      _previewing = true;
      _error = null;
    });
    try {
      final preview = await widget.client.previewNicChanges(
        selectedAdapterGuid: guid,
        candidateSecondaryIpv4: candidate,
        candidatePrefixLength: prefix,
        crossSubnetOverrideEnabled: _crossSubnetOverrideEnabled,
      );
      if (mounted) {
        setState(() {
          _preview = preview;
          _addResult = null;
        });
      }
    } on BackendError catch (error) {
      if (mounted) {
        setState(() => _error = '${error.code}: ${error.message}');
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _previewing = false);
      }
    }
  }

  bool get _coexistenceChangeBlocked {
    final preview = _preview;
    if (preview == null) return false;
    if (preview.blockedOptionalChanges.contains(
      'coexistence_state_unknown_modification_blocked',
    )) {
      return true;
    }
    return preview.dryRunPlan.plannedChanges.any(
      (change) => change.kind == 'enable_dhcpstaticipcoexistence',
    );
  }

  bool get _canAdd {
    final preview = _preview;
    if (preview == null) return false;
    if (!widget.enabled || !_hasUsableObservedState || _operationInProgress) {
      return false;
    }
    final guid = _selectedAdapterGuid;
    if (guid == null || guid.isEmpty) return false;
    if (_candidateController.text.trim().isEmpty) return false;
    if (!preview.dryRunPlan.isValidCandidate) return false;
    if (!preview.dryRunPlan.isSameSubnet) return false;
    if (preview.dryRunPlan.crossSubnetLocked) return false;
    if (preview.blockedReasons.isNotEmpty) return false;
    if (_coexistenceChangeBlocked) return false;
    return true;
  }

  Future<void> _confirmAndAdd() async {
    final preview = _preview;
    final adapter = _selectedAdapter;
    final guid = _selectedAdapterGuid;
    if (preview == null || adapter == null || guid == null || !_canAdd) {
      return;
    }
    final candidate = _candidateController.text.trim();
    final prefixText = _prefixController.text.trim();
    final prefix = prefixText.isEmpty ? null : int.tryParse(prefixText);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const Key('nic-add-confirm-dialog'),
        title: Text(_nicText('nicSafetyConfirmAddTitle')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_nicText('nicSafetyConfirmAddDescription')),
              const SizedBox(height: 10),
              _ConfirmLine(
                label: _nicText('nicSafetyAdapter'),
                value: adapter.displayName,
              ),
              _ConfirmLine(
                label: _nicText('nicSafetyAdapterGuid'),
                value: guid,
              ),
              _ConfirmLine(
                label: _nicText('nicSafetyPrimaryIpv4'),
                value: adapter.primaryIpv4 == null
                    ? _nicText('nicSafetyUnknown')
                    : '${adapter.primaryIpv4}/'
                          '${adapter.primaryPrefixLength ?? _nicText('nicSafetyUnknown')}',
              ),
              _ConfirmLine(
                label: _nicText('nicSafetyCandidateIp'),
                value: candidate,
              ),
              _ConfirmLine(
                label: _nicText('nicSafetyPrefixLength'),
                value: '${prefix ?? adapter.primaryPrefixLength ?? 24}',
              ),
              const _ConfirmLine(label: 'SkipAsSource', value: 'True'),
              const SizedBox(height: 10),
              Text(
                _nicText('nicSafetyWillNotModifyTitle'),
                style: Theme.of(dialogContext).textTheme.titleSmall,
              ),
              Text(_nicText('nicSafetyNoDefaultRoute')),
              Text(_nicText('nicSafetyNoPrimaryIpv4')),
              Text(_nicText('nicSafetyNoDhcpState')),
              Text(_nicText('nicSafetyNoCoexistenceDuringAdd')),
              const SizedBox(height: 6),
              Text(_nicText('nicSafetyAddRestoreSeparate')),
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const Key('nic-add-cancel-button'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(Localization().get('cancel')),
          ),
          FilledButton(
            key: const Key('nic-add-confirm-button'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(_nicText('nicSafetyConfirmAdd')),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() {
      _adding = true;
      _error = null;
    });
    try {
      final result = await widget.client.addNicSecondaryIp(
        selectedAdapterGuid: guid,
        candidateSecondaryIpv4: candidate,
        candidatePrefixLength: prefix,
        explicitConfirmation: true,
      );
      if (mounted) {
        setState(() {
          _addResult = result;
          final marker = result.managedStateMarker;
          if (result.isAdded && marker != null) {
            _managedState = NicManagedState(
              schemaVersion: '0.5-C4b',
              managedSecondary: NicManagedSecondaryMarker.fromJson(marker),
              managedCoexistence: _managedState.managedCoexistence,
              commandsExecuted: const [],
            );
          }
        });
      }
    } on BackendError catch (error) {
      if (mounted) {
        setState(
          () => _error = _operationError(
            error,
            _nicText('nicSafetyOperationAddSecondary'),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _adding = false);
      }
    }
  }

  NicAdapterState? get _selectedAdapter {
    final observed = _observed;
    if (observed == null) return null;
    for (final adapter in observed.adapters) {
      if (adapter.adapterGuid == _selectedAdapterGuid) {
        return adapter;
      }
    }
    return null;
  }

  Future<void> _confirmAndEnableCoexistence(NicAdapterState adapter) async {
    final guid = _selectedAdapterGuid;
    if (guid == null || guid.isEmpty) return;
    if (adapter.dhcpstaticipcoexistenceState != 'disabled') return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const Key('nic-coex-confirm-dialog'),
        title: Text(_nicText('nicSafetyEnableCoexistence')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_nicText('nicSafetyConfirmCoexistenceDescription')),
              const SizedBox(height: 10),
              _ConfirmLine(
                label: _nicText('nicSafetyAdapter'),
                value: adapter.displayName,
              ),
              _ConfirmLine(
                label: _nicText('nicSafetyAdapterGuid'),
                value: guid,
              ),
              _ConfirmLine(
                label: _nicText('nicSafetyInterfaceIndex'),
                value:
                    '${adapter.interfaceIndex ?? _nicText('nicSafetyUnknown')}',
              ),
              _ConfirmLine(
                label: _nicText('nicSafetyPrimaryIpv4'),
                value: adapter.primaryIpv4 == null
                    ? _nicText('nicSafetyUnknown')
                    : '${adapter.primaryIpv4}/'
                          '${adapter.primaryPrefixLength ?? _nicText('nicSafetyUnknown')}',
              ),
              _ConfirmLine(
                label: _nicText('nicSafetyCurrentCoexistenceState'),
                value: adapter.dhcpstaticipcoexistenceState,
              ),
              _ConfirmLine(
                label: _nicText('nicSafetyCommandScope'),
                value: _nicText('nicSafetyCommandScopeActive'),
              ),
              const SizedBox(height: 10),
              Text(
                _nicText('nicSafetyWillNotModifyTitle'),
                style: Theme.of(dialogContext).textTheme.titleSmall,
              ),
              Text(_nicText('nicSafetyNoDefaultRoute')),
              Text(_nicText('nicSafetyNoPrimaryIpv4')),
              Text(_nicText('nicSafetyNoDhcpState')),
              Text(_nicText('nicSafetyNoAddSecondary')),
              Text(_nicText('nicSafetyNoRemoveSecondary')),
              Text(_nicText('nicSafetyNoRestore')),
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const Key('nic-coex-cancel-button'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(Localization().get('cancel')),
          ),
          FilledButton(
            key: const Key('nic-coex-confirm-button'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(_nicText('nicSafetyEnableCoexistenceShort')),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() {
      _enablingCoex = true;
      _error = null;
    });
    try {
      final result = await widget.client.enableNicCoexistence(
        selectedAdapterGuid: guid,
        explicitConfirmation: true,
        expectedInterfaceIndex: adapter.interfaceIndex,
        expectedCurrentState: 'disabled',
      );
      if (mounted) {
        setState(() {
          _coexResult = result;
          final marker = result.managedStateMarker;
          if (result.isEnabled && marker != null) {
            _managedState = NicManagedState(
              schemaVersion: '0.5-C4b',
              managedSecondary: _managedState.managedSecondary,
              managedCoexistence: NicManagedCoexistenceMarker.fromJson(marker),
              commandsExecuted: const [],
            );
          }
        });
      }
    } on BackendError catch (error) {
      if (mounted) {
        setState(
          () => _error = _operationError(
            error,
            _nicText('nicSafetyOperationEnableCoexistence'),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _enablingCoex = false);
      }
    }
  }

  Widget _buildCoexistenceAction(
    BuildContext context,
    NicAdapterState adapter,
  ) {
    final state = adapter.dhcpstaticipcoexistenceState;
    final canEnable =
        widget.enabled &&
        _hasUsableObservedState &&
        !_operationInProgress &&
        state == 'disabled';

    return Column(
      key: const Key('nic-coexistence-action'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _nicText('nicSafetyCoexistenceSection'),
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 4),
        Text(
          key: const Key('nic-coex-status'),
          _nicText('nicSafetyCurrentState', <String, String>{'state': state}),
        ),
        const SizedBox(height: 6),
        if (state == 'enabled')
          Text(_nicText('nicSafetyCoexistenceAlreadyEnabled'))
        else if (state == 'unknown') ...[
          Text(_nicText('nicSafetyCoexistenceUnknown')),
          const SizedBox(height: 6),
          FilledButton.icon(
            key: const Key('nic-coex-enable-button'),
            onPressed: null,
            icon: const Icon(Icons.lan_outlined),
            label: Text(
              _nicText('nicSafetyEnableCoexistence'),
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                fontFamily: 'Microsoft YaHei UI',
                fontFamilyFallback: ['Microsoft YaHei', 'Segoe UI', 'Arial'],
              ),
            ),
          ),
        ] else ...[
          Text(_nicText('nicSafetyCoexistenceHelp')),
          const SizedBox(height: 6),
          Row(
            children: [
              FilledButton.icon(
                key: const Key('nic-coex-enable-button'),
                onPressed: canEnable
                    ? () => _confirmAndEnableCoexistence(adapter)
                    : null,
                icon: const Icon(Icons.lan_outlined),
                label: Text(
                  _nicText('nicSafetyEnableCoexistence'),
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontFamily: 'Microsoft YaHei UI',
                    fontFamilyFallback: [
                      'Microsoft YaHei',
                      'Segoe UI',
                      'Arial',
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 12),
              if (_enablingCoex) Text(_nicText('nicSafetyEnablingCoexistence')),
            ],
          ),
        ],
        if (_coexResult != null) ...[
          const SizedBox(height: 10),
          _CoexResultDetails(result: _coexResult!),
        ],
      ],
    );
  }

  bool get _hasManagedSecondary => _managedState.managedSecondary != null;

  bool get _hasManagedCoexistence => _managedState.managedCoexistence != null;

  bool get _hasManagedMarker => _hasManagedSecondary || _hasManagedCoexistence;

  String? get _managedSecondaryIp {
    return _managedState.managedSecondary?.ipAddress;
  }

  NicAdapterState? get _managedAdapter {
    final guid =
        _managedState.managedSecondary?.adapterGuid ??
        _managedState.managedCoexistence?.adapterGuid;
    if (guid == null) return null;
    for (final adapter in _observed?.adapters ?? const <NicAdapterState>[]) {
      if (adapter.adapterGuid == guid) return adapter;
    }
    return null;
  }

  bool get _managedSecondaryPresentInObservedState {
    final marker = _managedState.managedSecondary;
    final adapter = _managedAdapter;
    if (marker == null || adapter == null) return false;
    return adapter.existingSecondaryIpv4.any(
      (entry) => entry.ipAddress == marker.ipAddress,
    );
  }

  Future<void> _confirmAndRestore(NicAdapterState adapter) async {
    final guid =
        _managedState.managedSecondary?.adapterGuid ??
        _managedState.managedCoexistence?.adapterGuid;
    if (guid == null || guid.isEmpty || !_hasManagedMarker) return;
    final managedIp = _managedSecondaryIp;
    final willRevertCoex = _hasManagedCoexistence;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const Key('nic-restore-confirm-dialog'),
        title: Text(_nicText('nicSafetyRestoreConfirmTitle')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_nicText('nicSafetyRestoreConfirmDescription')),
              const SizedBox(height: 10),
              _ConfirmLine(
                label: _nicText('nicSafetyAdapter'),
                value: adapter.displayName,
              ),
              _ConfirmLine(
                label: _nicText('nicSafetyAdapterGuid'),
                value: guid,
              ),
              _ConfirmLine(
                label: _nicText('nicSafetyInterfaceIndex'),
                value:
                    '${adapter.interfaceIndex ?? _nicText('nicSafetyUnknown')}',
              ),
              if (managedIp != null)
                _ConfirmLine(
                  label: _nicText('nicSafetyManagedIpToRemove'),
                  value: managedIp,
                ),
              _ConfirmLine(
                label: _nicText('nicSafetyRestoreCoexistenceQuestion'),
                value: willRevertCoex
                    ? _nicText('nicSafetyYesManaged')
                    : Localization().get('noLabel'),
              ),
              const SizedBox(height: 10),
              Text(
                _nicText('nicSafetyWillNotDoTitle'),
                style: Theme.of(dialogContext).textTheme.titleSmall,
              ),
              Text(_nicText('nicSafetyNoDefaultRoute')),
              Text(_nicText('nicSafetyNoPrimaryIpv4')),
              Text(_nicText('nicSafetyNoDhcpState')),
              Text(_nicText('nicSafetyNoUserSecondary')),
              Text(_nicText('nicSafetyNoSnapshotRollback')),
              Text(_nicText('nicSafetyNoAbnormalExitRestore')),
              Text(_nicText('nicSafetyOnlyManagedMarker')),
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const Key('nic-restore-cancel-button'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(Localization().get('cancel')),
          ),
          FilledButton(
            key: const Key('nic-restore-confirm-button'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(_nicText('nicSafetyRestoreManaged')),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() {
      _restoring = true;
      _error = null;
    });
    try {
      final result = await widget.client.restoreNicManaged(
        selectedAdapterGuid: guid,
        explicitConfirmation: true,
        restoreCoexistenceIfManaged: willRevertCoex,
        expectedInterfaceIndex: adapter.interfaceIndex,
        expectedManagedIp: managedIp,
      );
      NicManagedState? confirmedManagedState;
      if (result.isRestored || result.isRemovedSecondary || result.isNothing) {
        confirmedManagedState = await widget.client.getNicManagedState();
      }
      if (mounted) {
        setState(() {
          _restoreResult = result;
          if (confirmedManagedState != null) {
            _managedState = confirmedManagedState;
          }
        });
      }
    } on BackendError catch (error) {
      if (mounted) {
        setState(
          () => _error = _operationError(
            error,
            _nicText('nicSafetyOperationRestoreManaged'),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _restoring = false);
      }
    }
  }

  Widget _buildManagedRestoreAction(
    BuildContext context,
    NicAdapterState? adapter,
  ) {
    return Column(
      key: const Key('nic-managed-restore-action'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _nicText('nicSafetyManagedChanges'),
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 4),
        if (!_hasManagedMarker)
          Text(
            key: const Key('nic-restore-not-managed'),
            _nicText('nicSafetyNoManagedChanges'),
          )
        else ...[
          if (_managedSecondaryIp != null)
            Text(
              _nicText('nicSafetyManagedSecondary', <String, String>{
                'ip': _managedSecondaryIp!,
              }),
            ),
          if (_managedState.managedSecondary != null)
            Text(
              _nicText('nicSafetyMarkerAdapter', <String, String>{
                'adapter':
                    _managedState.managedSecondary!.adapterGuid ??
                    _nicText('nicSafetyUnknown'),
                'index':
                    '${_managedState.managedSecondary!.interfaceIndex ?? _nicText('nicSafetyUnknown')}',
              }),
            ),
          Text(
            _nicText('nicSafetyManagedCoexistence', <String, String>{
              'state': _hasManagedCoexistence
                  ? _nicText('nicSafetyManagedBySession')
                  : _nicText('nicSafetyUnmanaged'),
            }),
          ),
          if (_hasManagedSecondary && !_managedSecondaryPresentInObservedState)
            Text(
              _nicText('nicSafetyManagedIpMissing'),
              key: const Key('nic-managed-ip-missing-warning'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          const SizedBox(height: 6),
          Row(
            children: [
              FilledButton.icon(
                key: const Key('nic-restore-button'),
                onPressed:
                    widget.enabled && adapter != null && !_operationInProgress
                    ? () => _confirmAndRestore(adapter)
                    : null,
                icon: const Icon(Icons.restore),
                label: Text(_nicText('nicSafetyRestoreManaged')),
              ),
              const SizedBox(width: 12),
              if (_restoring) Text(_nicText('nicSafetyRestoring')),
            ],
          ),
        ],
        if (_restoreResult != null) ...[
          const SizedBox(height: 10),
          _RestoreResultDetails(result: _restoreResult!),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final observed = _observed;
    final adapter = _selectedAdapter;
    final selectableAdapters =
        observed?.adapters
            .where((item) => item.adapterGuid?.isNotEmpty ?? false)
            .toList(growable: false) ??
        const <NicAdapterState>[];

    return Container(
      key: const Key('nic-safety-panel'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.security_outlined, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _nicText('nicSafetyTitle'),
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    fontFamily: 'Microsoft YaHei UI',
                    fontFamilyFallback: const [
                      'Microsoft YaHei',
                      'Segoe UI',
                      'Arial',
                    ],
                  ),
                ),
              ),
              IconButton(
                tooltip: _nicText('nicSafetyRefreshTooltip'),
                onPressed:
                    widget.enabled && !_refreshing && !_operationInProgress
                    ? _refresh
                    : null,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          const SizedBox(height: 6),
          _SafetyNotice(text: _nicText('nicSafetyAdvancedManual')),
          _SafetyNotice(text: _nicText('nicSafetyAddScope')),
          _SafetyNotice(text: _nicText('nicSafetyRestoreScope')),
          _SafetyNotice(text: _nicText('nicSafetyCrossSubnetRisk')),
          if (_refreshing || _previewing) ...[
            const SizedBox(height: 10),
            const LinearProgressIndicator(),
          ],
          if (_staleWarning != null) ...[
            const SizedBox(height: 10),
            Text(
              _staleWarning!,
              key: const Key('nic-stale-warning'),
              style: TextStyle(color: scheme.tertiary),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(_error!, style: TextStyle(color: scheme.error)),
          ],
          if (observed != null &&
              observed.unmanagedSecondaryCandidates.isNotEmpty) ...[
            const SizedBox(height: 12),
            _UnmanagedSecondaryWarning(
              candidates: observed.unmanagedSecondaryCandidates,
            ),
          ],
          if (observed != null &&
              observed.unmanagedCoexistenceCandidates.isNotEmpty) ...[
            const SizedBox(height: 12),
            _UnmanagedCoexistenceWarning(
              candidates: observed.unmanagedCoexistenceCandidates,
            ),
          ],
          const SizedBox(height: 12),
          if (observed == null && !_refreshing)
            Text(_nicText('nicSafetyStateNotLoaded'))
          else if (observed != null && observed.adapters.isEmpty)
            _MessageBlock(
              title: _nicText('nicSafetyDetectedNicList'),
              items: [
                _nicText('nicSafetyNoAdapters'),
                ...observed.diagnostics,
                if (observed.lastError != null) observed.lastError!,
              ],
            )
          else ...[
            DropdownButtonFormField<String>(
              key: const Key('nic-adapter-dropdown'),
              initialValue: _selectedAdapterGuid,
              decoration: InputDecoration(
                labelText: _nicText('nicSafetyDetectedNicList'),
                border: const OutlineInputBorder(),
              ),
              items: selectableAdapters
                  .map(
                    (item) => DropdownMenuItem<String>(
                      value: item.adapterGuid,
                      child: Text(
                        '${item.displayName} '
                        '(ifIndex ${item.interfaceIndex ?? 'unknown'})',
                      ),
                    ),
                  )
                  .toList(growable: false),
              onChanged: widget.enabled && !_operationInProgress
                  ? (value) {
                      setState(() {
                        _selectedAdapterGuid = value;
                        _preview = null;
                        _addResult = null;
                        _coexResult = null;
                      });
                    }
                  : null,
            ),
            if (adapter != null) ...[
              const SizedBox(height: 12),
              _AdapterDetails(adapter: adapter),
              const SizedBox(height: 12),
              _buildCoexistenceAction(context, adapter),
            ],
            const Divider(height: 28),
            _buildManagedRestoreAction(context, _managedAdapter),
          ],
          if (observed != null && observed.diagnostics.isNotEmpty) ...[
            const SizedBox(height: 10),
            _MessageBlock(
              title: _nicText('nicSafetyDetectorDiagnostics'),
              items: observed.diagnostics,
            ),
          ],
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 250,
                child: TextField(
                  key: const Key('nic-candidate-ip-field'),
                  controller: _candidateController,
                  enabled: widget.enabled && !_operationInProgress,
                  decoration: InputDecoration(
                    labelText: _nicText('nicSafetyCandidateIp'),
                    hintText: _nicText('nicSafetyCandidateIpHint'),
                    border: const OutlineInputBorder(),
                  ),
                ),
              ),
              SizedBox(
                width: 150,
                child: TextField(
                  key: const Key('nic-prefix-field'),
                  controller: _prefixController,
                  enabled: widget.enabled && !_operationInProgress,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: _nicText('nicSafetyCandidatePrefix'),
                    border: const OutlineInputBorder(),
                  ),
                ),
              ),
              FilledButton.icon(
                key: const Key('nic-dry-run-button'),
                onPressed:
                    widget.enabled &&
                        _hasUsableObservedState &&
                        !_operationInProgress
                    ? _runPreview
                    : null,
                icon: const Icon(Icons.preview_outlined),
                label: Text(_nicText('nicSafetyDryRunPreview')),
              ),
            ],
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(_nicText('nicSafetyCrossSubnetOverride')),
            subtitle: Text(_nicText('nicSafetyCrossSubnetOverrideHelp')),
            value: _crossSubnetOverrideEnabled,
            onChanged: widget.enabled && !_operationInProgress
                ? (value) {
                    setState(() {
                      _crossSubnetOverrideEnabled = value;
                      _preview = null;
                      _addResult = null;
                    });
                  }
                : null,
          ),
          if (_preview != null) ...[
            const Divider(height: 28),
            _PreviewDetails(preview: _preview!),
            const SizedBox(height: 12),
            Row(
              children: [
                FilledButton.icon(
                  key: const Key('nic-add-button'),
                  onPressed: _canAdd ? _confirmAndAdd : null,
                  icon: const Icon(Icons.add_circle_outline),
                  label: Text(_nicText('nicSafetyAddSecondary')),
                ),
                const SizedBox(width: 12),
                if (_adding) Text(_nicText('nicSafetyAdding')),
              ],
            ),
            if (!_canAdd)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  _coexistenceChangeBlocked
                      ? _nicText('nicSafetyAddBlockedCoexistence')
                      : _nicText('nicSafetyAddRequiresValidPreview'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
          ],
          if (_addResult != null) ...[
            const Divider(height: 28),
            _AddResultDetails(result: _addResult!),
          ],
        ],
      ),
    );
  }
}

class _AdapterDetails extends StatelessWidget {
  const _AdapterDetails({required this.adapter});

  final NicAdapterState adapter;

  @override
  Widget build(BuildContext context) {
    final secondary = adapter.existingSecondaryIpv4.isEmpty
        ? _nicText('nicSafetyNone')
        : adapter.existingSecondaryIpv4
              .map(
                (entry) =>
                    '${entry.ipAddress}/${entry.prefixLength ?? 'unknown'} '
                    '(SkipAsSource=${_unknownBool(entry.skipAsSource)})',
              )
              .join(', ');
    final broadcasts = [
      adapter.broadcastCandidates.limitedBroadcast,
      adapter.broadcastCandidates.directedBroadcast,
    ].whereType<String>().join(', ');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            _Datum(
              label: _nicText('nicSafetyAdapterGuid'),
              value: adapter.adapterGuid,
            ),
            _Datum(
              label: _nicText('nicSafetyAlias'),
              value: adapter.adapterAlias,
            ),
            _Datum(
              label: _nicText('nicSafetyInterfaceIndex'),
              value: adapter.interfaceIndex?.toString(),
            ),
            _Datum(label: _nicText('nicSafetyStatus'), value: adapter.status),
            _Datum(
              label: _nicText('nicSafetyPrimaryIpv4'),
              value: adapter.primaryIpv4 == null
                  ? null
                  : '${adapter.primaryIpv4}/'
                        '${adapter.primaryPrefixLength ?? 'unknown'}',
            ),
            _Datum(
              label: _nicText('nicSafetyDhcpEnabled'),
              value: _unknownBool(adapter.dhcpEnabled),
            ),
            _Datum(
              label: _nicText('nicSafetyCoexistenceSetting'),
              value: adapter.dhcpstaticipcoexistenceState,
            ),
            _Datum(
              label: _nicText('nicSafetyExistingSecondary'),
              value: secondary,
            ),
            _Datum(
              label: _nicText('nicSafetyDefaultRouteDigest'),
              value: adapter.defaultRoute?.routeDigest,
            ),
            _Datum(
              label: _nicText('nicSafetyBroadcastCandidates'),
              value: broadcasts.isEmpty ? null : broadcasts,
            ),
          ],
        ),
        if (adapter.fieldErrors.isNotEmpty) ...[
          const SizedBox(height: 10),
          _MessageBlock(
            title: _nicText('nicSafetyFieldErrors'),
            items: adapter.fieldErrors.entries
                .map((entry) => '${entry.key}: ${entry.value}')
                .toList(growable: false),
          ),
        ],
      ],
    );
  }
}

class _UnmanagedSecondaryWarning extends StatelessWidget {
  const _UnmanagedSecondaryWarning({required this.candidates});

  final List<NicUnmanagedSecondaryCandidate> candidates;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      key: const Key('nic-unmanaged-secondary-warning'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: scheme.error),
            const SizedBox(width: 8),
            Text(
              _nicText('nicSafetyUnmanagedSecondaryTitle'),
              style: Theme.of(
                context,
              ).textTheme.titleSmall?.copyWith(color: scheme.error),
            ),
          ],
        ),
        const SizedBox(height: 6),
        for (final candidate in candidates) ...[
          Text(
            _nicText('nicSafetyUnmanagedSecondarySummary', <String, String>{
              'ip': candidate.ipAddress,
              'prefix':
                  '${candidate.prefixLength ?? _nicText('nicSafetyUnknown')}',
              'adapter':
                  candidate.interfaceAlias ??
                  _nicText('nicSafetyUnknownAdapter'),
              'index':
                  '${candidate.interfaceIndex ?? _nicText('nicSafetyUnknown')}',
              'skip': _unknownBool(candidate.skipAsSource),
            }),
          ),
          Text(_nicText('nicSafetyUnmanagedSecondaryNoMarker')),
          Text(_nicText('nicSafetyRestoreWillNotRemove')),
          Text(_nicText('nicSafetyManualLeftoverCleanup')),
          if (candidate != candidates.last) const SizedBox(height: 8),
        ],
      ],
    );
  }
}

class _UnmanagedCoexistenceWarning extends StatelessWidget {
  const _UnmanagedCoexistenceWarning({required this.candidates});

  final List<NicUnmanagedCoexistenceCandidate> candidates;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      key: const Key('nic-unmanaged-coexistence-warning'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: scheme.error),
            const SizedBox(width: 8),
            Text(
              _nicText('nicSafetyUnmanagedCoexistenceTitle'),
              style: Theme.of(
                context,
              ).textTheme.titleSmall?.copyWith(color: scheme.error),
            ),
          ],
        ),
        const SizedBox(height: 6),
        for (final candidate in candidates) ...[
          Text(
            _nicText('nicSafetyAdapterSummary', <String, String>{
              'adapter':
                  candidate.interfaceAlias ??
                  _nicText('nicSafetyUnknownAdapter'),
              'index':
                  '${candidate.interfaceIndex ?? _nicText('nicSafetyUnknown')}',
            }),
          ),
          Text(
            _nicText('nicSafetyCurrentState', <String, String>{
              'state': candidate.state,
            }),
          ),
          Text(_nicText('nicSafetyUnmanagedCoexistenceNoMarker')),
          Text(_nicText('nicSafetyRestoreWillNotModify')),
          Text(_nicText('nicSafetyManualLeftoverCleanup')),
          if (candidate != candidates.last) const SizedBox(height: 8),
        ],
      ],
    );
  }
}

class _PreviewDetails extends StatelessWidget {
  const _PreviewDetails({required this.preview});

  final NicDryRunResult preview;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _nicText('nicSafetyPreviewResult'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            _Datum(
              label: _nicText('nicSafetyRiskLevel'),
              value: preview.riskLevel,
            ),
            _Datum(
              label: _nicText('nicSafetyRequiresAdmin'),
              value: preview.requiresAdmin.toString(),
            ),
            _Datum(
              label: _nicText('nicSafetyRequiresConfirmation'),
              value: preview.requiresExplicitConfirmation.toString(),
            ),
            _Datum(
              label: _nicText('nicSafetySameSubnet'),
              value: preview.dryRunPlan.isSameSubnet.toString(),
            ),
            _Datum(
              label: _nicText('nicSafetyCrossSubnetLocked'),
              value: preview.dryRunPlan.crossSubnetLocked.toString(),
            ),
          ],
        ),
        if (preview.dryRunPlan.plannedChanges.isNotEmpty) ...[
          const SizedBox(height: 10),
          _MessageBlock(
            title: _nicText('nicSafetyPlannedChanges'),
            items: preview.dryRunPlan.plannedChanges
                .map((change) => '${change.kind}: ${change.description}')
                .toList(growable: false),
          ),
        ],
        if (preview.warnings.isNotEmpty)
          _MessageBlock(
            title: _nicText('nicSafetyWarnings'),
            items: preview.warnings,
          ),
        if (preview.errors.isNotEmpty)
          _MessageBlock(
            title: _nicText('nicSafetyErrors'),
            items: preview.errors,
          ),
        if (preview.blockedReasons.isNotEmpty)
          _MessageBlock(
            title: _nicText('nicSafetyBlockedReasons'),
            items: preview.blockedReasons,
          ),
        if (preview.blockedOptionalChanges.isNotEmpty)
          _MessageBlock(
            title: _nicText('nicSafetyBlockedOptionalChanges'),
            items: preview.blockedOptionalChanges,
          ),
        _MessageBlock(
          title: _nicText('nicSafetyWillNotExecute'),
          items: preview.willNotDo,
        ),
        const SizedBox(height: 6),
        Text(
          _nicText('nicSafetyRestorePreview'),
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 4),
        SelectableText(_formatMap(preview.restorePreview)),
      ],
    );
  }
}

class _RestoreResultDetails extends StatelessWidget {
  const _RestoreResultDetails({required this.result});

  final NicRestoreManagedResult result;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final String title;
    final Color color;
    if (result.isRestored || result.isRemovedSecondary) {
      title = _nicText('nicSafetyRestoreResultRestored');
      color = scheme.primary;
    } else if (result.isNothing) {
      title = _nicText('nicSafetyRestoreResultNothing');
      color = scheme.onSurfaceVariant;
    } else if (result.isNotManaged) {
      title = _nicText('nicSafetyRestoreResultNotManaged');
      color = scheme.onSurfaceVariant;
    } else if (result.isNeedsAdmin) {
      title = _nicText('nicSafetyNeedsAdmin');
      color = scheme.error;
    } else if (result.isPartial) {
      title = _nicText('nicSafetyRestoreResultPartial');
      color = scheme.error;
    } else {
      title = _nicText('nicSafetyRestoreResultFailed');
      color = scheme.error;
    }

    return Column(
      key: const Key('nic-restore-result'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: Theme.of(
            context,
          ).textTheme.titleMedium?.copyWith(color: color),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            _Datum(
              label: _nicText('nicSafetySecondaryRemoved'),
              value: _unknownBool(result.secondaryRemoved),
            ),
            _Datum(
              label: _nicText('nicSafetyCoexistenceRestored'),
              value: result.coexistenceRevertAttempted
                  ? _unknownBool(result.coexistenceReverted)
                  : _nicText('nicSafetySkipped'),
            ),
            _Datum(
              label: _nicText('nicSafetyPrimaryUnchanged'),
              value: _unknownBool(result.primaryIpv4Unchanged),
            ),
            _Datum(
              label: _nicText('nicSafetyExistingSecondaryPreserved'),
              value: _unknownBool(result.userExistingSecondaryPreserved),
            ),
          ],
        ),
        if (result.warnings.contains('coexistence_not_managed'))
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(_nicText('nicSafetyCoexistenceNotManagedSkipped')),
          ),
        if (result.lastError != null) ...[
          const SizedBox(height: 6),
          _MessageBlock(
            title: _nicText('nicSafetyLastError'),
            items: [result.lastError!],
          ),
        ],
        if (result.blockedReasons.isNotEmpty)
          _MessageBlock(
            title: _nicText('nicSafetyBlockedReasons'),
            items: result.blockedReasons,
          ),
        if (result.commandsExecuted.isNotEmpty)
          _MessageBlock(
            title: _nicText('nicSafetyCommandsExecuted'),
            items: result.commandsExecuted,
          ),
      ],
    );
  }
}

class _CoexResultDetails extends StatelessWidget {
  const _CoexResultDetails({required this.result});

  final NicEnableCoexistenceResult result;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final String title;
    final Color color;
    if (result.isEnabled) {
      title = _nicText('nicSafetyCoexistenceEnabled');
      color = scheme.primary;
    } else if (result.isAlreadyEnabled) {
      title = _nicText('nicSafetyCoexistenceAlreadyEnabledResult');
      color = scheme.primary;
    } else if (result.isNeedsAdmin) {
      title = _nicText('nicSafetyNeedsAdmin');
      color = scheme.error;
    } else if (result.isRejected) {
      title = _nicText('nicSafetyEnableRejected');
      color = scheme.error;
    } else {
      title = _nicText('nicSafetyEnableFailed');
      color = scheme.error;
    }

    return Column(
      key: const Key('nic-coex-result'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: Theme.of(
            context,
          ).textTheme.titleMedium?.copyWith(color: color),
        ),
        const SizedBox(height: 6),
        _Datum(
          label: _nicText('nicSafetyCommandScope'),
          value: result.commandScope,
        ),
        if (result.isEnabled) ...[
          const SizedBox(height: 6),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _Datum(
                label: _nicText('nicSafetyCoexistenceEnabled'),
                value: _unknownBool(result.coexistenceEnabled),
              ),
              _Datum(
                label: _nicText('nicSafetyPrimaryUnchanged'),
                value: _unknownBool(result.primaryIpv4Unchanged),
              ),
              _Datum(
                label: _nicText('nicSafetyDhcpUnchanged'),
                value: _unknownBool(result.dhcpUnchanged),
              ),
              _Datum(
                label: _nicText('nicSafetyDefaultRouteUnchanged'),
                value: _unknownBool(result.defaultRouteUnchanged),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(_nicText('nicSafetyCoexistenceNoSecondaryAdded')),
        ],
        if (result.rollbackAttempted) ...[
          const SizedBox(height: 8),
          _Datum(label: _nicText('nicSafetyRollbackAttempted'), value: 'true'),
          _Datum(
            label: _nicText('nicSafetyRollbackSucceeded'),
            value: _unknownBool(result.rollbackSucceeded),
          ),
        ],
        if (result.manualWarning != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              result.manualWarning!,
              style: TextStyle(color: scheme.error),
            ),
          ),
        if (result.lastError != null) ...[
          const SizedBox(height: 6),
          _MessageBlock(
            title: _nicText('nicSafetyLastError'),
            items: [result.lastError!],
          ),
        ],
        if (result.blockedReasons.isNotEmpty)
          _MessageBlock(
            title: _nicText('nicSafetyBlockedReasons'),
            items: result.blockedReasons,
          ),
        if (result.errors.isNotEmpty)
          _MessageBlock(
            title: _nicText('nicSafetyErrors'),
            items: result.errors,
          ),
        if (result.commandsExecuted.isNotEmpty)
          _MessageBlock(
            title: _nicText('nicSafetyCommandsExecuted'),
            items: result.commandsExecuted,
          ),
      ],
    );
  }
}

class _ConfirmLine extends StatelessWidget {
  const _ConfirmLine({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Text('$label: $value'),
    );
  }
}

class _AddResultDetails extends StatelessWidget {
  const _AddResultDetails({required this.result});

  final NicAddSecondaryIpResult result;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final String title;
    final Color color;
    if (result.isAdded) {
      title = _nicText('nicSafetyAddSucceeded');
      color = scheme.primary;
    } else if (result.isNeedsAdmin) {
      title = _nicText('nicSafetyNeedsAdmin');
      color = scheme.error;
    } else if (result.isRejected) {
      title = _nicText('nicSafetyAddRejected');
      color = scheme.error;
    } else {
      title = _nicText('nicSafetyAddFailed');
      color = scheme.error;
    }

    return Column(
      key: const Key('nic-add-result'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: Theme.of(
            context,
          ).textTheme.titleMedium?.copyWith(color: color),
        ),
        const SizedBox(height: 8),
        if (result.isAdded) ...[
          _Datum(
            label: _nicText('nicSafetySecondaryAdded'),
            value: result.candidateSecondaryIpv4 == null
                ? null
                : '${result.candidateSecondaryIpv4}/'
                      '${result.candidatePrefixLength ?? 'unknown'}',
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _Datum(
                label: _nicText('nicSafetySkipAsSourceVerified'),
                value: _unknownBool(result.skipAsSourceVerified),
              ),
              _Datum(
                label: _nicText('nicSafetyPrimaryUnchanged'),
                value: _unknownBool(result.primaryIpv4Unchanged),
              ),
              _Datum(
                label: _nicText('nicSafetyDhcpUnchanged'),
                value: _unknownBool(result.dhcpUnchanged),
              ),
              _Datum(
                label: _nicText('nicSafetyDefaultRouteUnchanged'),
                value: _unknownBool(result.defaultRouteUnchanged),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(_nicText('nicSafetyUseRestoreToRemove')),
        ],
        if (result.rollbackAttempted) ...[
          const SizedBox(height: 8),
          _Datum(label: _nicText('nicSafetyRollbackAttempted'), value: 'true'),
          _Datum(
            label: _nicText('nicSafetyRollbackSucceeded'),
            value: _unknownBool(result.rollbackSucceeded),
          ),
          if (result.rollbackSucceeded == false)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                _nicText('nicSafetyRollbackUnverified'),
                style: TextStyle(color: scheme.error),
              ),
            ),
        ],
        if (result.lastError != null) ...[
          const SizedBox(height: 6),
          _MessageBlock(
            title: _nicText('nicSafetyLastError'),
            items: [result.lastError!],
          ),
        ],
        if (result.blockedReasons.isNotEmpty)
          _MessageBlock(
            title: _nicText('nicSafetyBlockedReasons'),
            items: result.blockedReasons,
          ),
        if (result.errors.isNotEmpty)
          _MessageBlock(
            title: _nicText('nicSafetyErrors'),
            items: result.errors,
          ),
        if (result.commandsExecuted.isNotEmpty)
          _MessageBlock(
            title: _nicText('nicSafetyCommandsExecuted'),
            items: result.commandsExecuted,
          ),
      ],
    );
  }
}

class _SafetyNotice extends StatelessWidget {
  const _SafetyNotice({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Text(
        text,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _Datum extends StatelessWidget {
  const _Datum({required this.label, this.value});

  final String label;
  final String? value;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minWidth: 150, maxWidth: 360),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.labelSmall),
          const SizedBox(height: 2),
          SelectableText(
            value?.isNotEmpty == true ? value! : _nicText('nicSafetyUnknown'),
          ),
        ],
      ),
    );
  }
}

class _MessageBlock extends StatelessWidget {
  const _MessageBlock({required this.title, required this.items});

  final String title;
  final List<String> items;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 3),
          if (items.isEmpty)
            Text(_nicText('nicSafetyNone'))
          else
            ...items.map(
              (item) => Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: SelectableText('- $item'),
              ),
            ),
        ],
      ),
    );
  }
}

String _unknownBool(bool? value) {
  if (value == null) return 'unknown';
  return value ? 'true' : 'false';
}

String _formatMap(Map<String, Object?> value) {
  if (value.isEmpty) return 'unknown';
  return value.entries
      .map((entry) => '${entry.key}: ${_formatValue(entry.value)}')
      .join('\n');
}

String _formatValue(Object? value) {
  if (value == null) return 'unknown';
  if (value is Map) {
    final map = value.map((key, item) => MapEntry(key.toString(), item));
    return '{${map.entries.map((e) => '${e.key}=${_formatValue(e.value)}').join(', ')}}';
  }
  if (value is List) {
    return value.map(_formatValue).join(', ');
  }
  return value.toString();
}

String _nicText(String key, [Map<String, String> values = const {}]) {
  var text = Localization().get(key);
  for (final entry in values.entries) {
    text = text.replaceAll('{${entry.key}}', entry.value);
  }
  return text;
}
