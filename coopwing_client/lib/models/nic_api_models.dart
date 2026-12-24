class NicSecondaryIpv4 {
  const NicSecondaryIpv4({
    required this.ipAddress,
    this.prefixLength,
    this.skipAsSource,
    this.source,
  });

  final String ipAddress;
  final int? prefixLength;
  final bool? skipAsSource;
  final String? source;

  factory NicSecondaryIpv4.fromJson(Map<String, Object?> json) {
    return NicSecondaryIpv4(
      ipAddress: _string(json['ip_address']) ?? '',
      prefixLength: _int(json['prefix_length']),
      skipAsSource: _boolOrNull(json['skip_as_source']),
      source: _string(json['source']),
    );
  }
}

class NicDefaultRoute {
  const NicDefaultRoute({
    this.gateway,
    this.interfaceIndex,
    this.metric,
    this.routeDigest,
  });

  final String? gateway;
  final int? interfaceIndex;
  final int? metric;
  final String? routeDigest;

  factory NicDefaultRoute.fromJson(Map<String, Object?> json) {
    return NicDefaultRoute(
      gateway: _string(json['gateway']),
      interfaceIndex: _int(json['interface_index']),
      metric: _int(json['metric']),
      routeDigest: _string(json['route_digest']),
    );
  }
}

class NicBroadcastCandidates {
  const NicBroadcastCandidates({
    this.limitedBroadcast,
    this.directedBroadcast,
    this.networkAddress,
  });

  final String? limitedBroadcast;
  final String? directedBroadcast;
  final String? networkAddress;

  factory NicBroadcastCandidates.fromJson(Map<String, Object?> json) {
    return NicBroadcastCandidates(
      limitedBroadcast: _string(json['limited_broadcast']),
      directedBroadcast: _string(json['directed_broadcast']),
      networkAddress: _string(json['network_address']),
    );
  }
}

class NicAdapterState {
  const NicAdapterState({
    this.adapterGuid,
    this.adapterAlias,
    this.interfaceIndex,
    this.adapterDescription,
    required this.status,
    this.dhcpEnabled,
    this.primaryIpv4,
    this.primaryPrefixLength,
    required this.existingSecondaryIpv4,
    this.defaultRoute,
    required this.dhcpstaticipcoexistenceState,
    required this.broadcastCandidates,
    required this.fieldErrors,
  });

  final String? adapterGuid;
  final String? adapterAlias;
  final int? interfaceIndex;
  final String? adapterDescription;
  final String status;
  final bool? dhcpEnabled;
  final String? primaryIpv4;
  final int? primaryPrefixLength;
  final List<NicSecondaryIpv4> existingSecondaryIpv4;
  final NicDefaultRoute? defaultRoute;
  final String dhcpstaticipcoexistenceState;
  final NicBroadcastCandidates broadcastCandidates;
  final Map<String, String> fieldErrors;

  String get displayName {
    return adapterAlias ??
        adapterDescription ??
        adapterGuid ??
        'Unknown adapter';
  }

  factory NicAdapterState.fromJson(Map<String, Object?> json) {
    final secondary = json['existing_secondary_ipv4'];
    final route = _map(json['default_route']);
    final broadcasts = _map(json['broadcast_candidates']);
    return NicAdapterState(
      adapterGuid: _string(json['adapter_guid']),
      adapterAlias: _string(json['adapter_alias']),
      interfaceIndex: _int(json['interface_index']),
      adapterDescription: _string(json['adapter_description']),
      status: _string(json['status']) ?? 'unknown',
      dhcpEnabled: _boolOrNull(json['dhcp_enabled']),
      primaryIpv4: _string(json['primary_ipv4']),
      primaryPrefixLength: _int(json['primary_prefix_length']),
      existingSecondaryIpv4: secondary is List
          ? secondary
                .whereType<Map>()
                .map((item) => NicSecondaryIpv4.fromJson(_map(item)!))
                .toList(growable: false)
          : const [],
      defaultRoute: route == null ? null : NicDefaultRoute.fromJson(route),
      dhcpstaticipcoexistenceState:
          _string(json['dhcpstaticipcoexistence_state']) ?? 'unknown',
      broadcastCandidates: NicBroadcastCandidates.fromJson(
        broadcasts ?? const {},
      ),
      fieldErrors: _stringMap(json['field_errors']),
    );
  }
}

class NicUnmanagedSecondaryCandidate {
  const NicUnmanagedSecondaryCandidate({
    this.adapterGuid,
    this.interfaceIndex,
    this.interfaceAlias,
    required this.ipAddress,
    this.prefixLength,
    this.skipAsSource,
    required this.reason,
  });

  final String? adapterGuid;
  final int? interfaceIndex;
  final String? interfaceAlias;
  final String ipAddress;
  final int? prefixLength;
  final bool? skipAsSource;
  final String reason;

  factory NicUnmanagedSecondaryCandidate.fromJson(Map<String, Object?> json) {
    return NicUnmanagedSecondaryCandidate(
      adapterGuid: _string(json['adapter_guid']),
      interfaceIndex: _int(json['interface_index']),
      interfaceAlias: _string(json['interface_alias']),
      ipAddress: _string(json['ip_address']) ?? '',
      prefixLength: _int(json['prefix_length']),
      skipAsSource: _boolOrNull(json['skip_as_source']),
      reason: _string(json['reason']) ?? '',
    );
  }
}

class NicUnmanagedCoexistenceCandidate {
  const NicUnmanagedCoexistenceCandidate({
    this.adapterGuid,
    this.interfaceIndex,
    this.interfaceAlias,
    required this.state,
    required this.reason,
  });

  final String? adapterGuid;
  final int? interfaceIndex;
  final String? interfaceAlias;
  final String state;
  final String reason;

  factory NicUnmanagedCoexistenceCandidate.fromJson(Map<String, Object?> json) {
    return NicUnmanagedCoexistenceCandidate(
      adapterGuid: _string(json['adapter_guid']),
      interfaceIndex: _int(json['interface_index']),
      interfaceAlias: _string(json['interface_alias']),
      state: _string(json['state']) ?? 'unknown',
      reason: _string(json['reason']) ?? '',
    );
  }
}

class NicObservedState {
  const NicObservedState({
    required this.adapters,
    required this.unmanagedSecondaryCandidates,
    required this.unmanagedCoexistenceCandidates,
    this.selectedAdapterGuid,
    required this.observedAt,
    required this.diagnostics,
    this.lastError,
  });

  final List<NicAdapterState> adapters;
  final List<NicUnmanagedSecondaryCandidate> unmanagedSecondaryCandidates;
  final List<NicUnmanagedCoexistenceCandidate> unmanagedCoexistenceCandidates;
  final String? selectedAdapterGuid;
  final double observedAt;
  final List<String> diagnostics;
  final String? lastError;

  bool get isDegraded => lastError != null || diagnostics.isNotEmpty;

  factory NicObservedState.fromJson(Map<String, Object?> json) {
    final adapters = json['adapters'];
    final unmanagedCandidates = json['unmanaged_secondary_candidates'];
    final unmanagedCoexistence = json['unmanaged_coexistence_candidates'];
    return NicObservedState(
      adapters: adapters is List
          ? adapters
                .whereType<Map>()
                .map((item) => NicAdapterState.fromJson(_map(item)!))
                .toList(growable: false)
          : const [],
      unmanagedSecondaryCandidates: unmanagedCandidates is List
          ? unmanagedCandidates
                .whereType<Map>()
                .map(
                  (item) =>
                      NicUnmanagedSecondaryCandidate.fromJson(_map(item)!),
                )
                .toList(growable: false)
          : const [],
      unmanagedCoexistenceCandidates: unmanagedCoexistence is List
          ? unmanagedCoexistence
                .whereType<Map>()
                .map(
                  (item) =>
                      NicUnmanagedCoexistenceCandidate.fromJson(_map(item)!),
                )
                .toList(growable: false)
          : const [],
      selectedAdapterGuid: _string(json['selected_adapter_guid']),
      observedAt: _double(json['observed_at']) ?? 0,
      diagnostics: _strings(json['diagnostics']),
      lastError: _string(json['last_error']),
    );
  }
}

class NicManagedSecondaryMarker {
  const NicManagedSecondaryMarker({
    required this.ipAddress,
    this.prefixLength,
    required this.skipAsSource,
    this.interfaceIndex,
    this.adapterGuid,
    this.policyStore,
  });

  final String ipAddress;
  final int? prefixLength;
  final bool skipAsSource;
  final int? interfaceIndex;
  final String? adapterGuid;
  final String? policyStore;

  factory NicManagedSecondaryMarker.fromJson(Map<String, Object?> json) {
    return NicManagedSecondaryMarker(
      ipAddress: _string(json['ip_address']) ?? '',
      prefixLength: _int(json['prefix_length']),
      skipAsSource: _bool(json['skip_as_source']),
      interfaceIndex: _int(json['interface_index']),
      adapterGuid: _string(json['adapter_guid']),
      policyStore: _string(json['policy_store']),
    );
  }
}

class NicManagedCoexistenceMarker {
  const NicManagedCoexistenceMarker({
    this.adapterGuid,
    this.interfaceIndex,
    required this.changedByUs,
    this.revertTo,
    this.commandScope,
  });

  final String? adapterGuid;
  final int? interfaceIndex;
  final bool changedByUs;
  final String? revertTo;
  final String? commandScope;

  factory NicManagedCoexistenceMarker.fromJson(Map<String, Object?> json) {
    return NicManagedCoexistenceMarker(
      adapterGuid: _string(json['adapter_guid']),
      interfaceIndex: _int(json['interface_index']),
      changedByUs: _bool(json['coexistence_changed_by_us']),
      revertTo: _string(json['coexistence_revert_to']),
      commandScope: _string(json['command_scope']),
    );
  }
}

class NicManagedState {
  const NicManagedState({
    required this.schemaVersion,
    this.managedSecondary,
    this.managedCoexistence,
    required this.commandsExecuted,
  });

  const NicManagedState.empty()
    : schemaVersion = '0.5-C4b',
      managedSecondary = null,
      managedCoexistence = null,
      commandsExecuted = const [];

  final String schemaVersion;
  final NicManagedSecondaryMarker? managedSecondary;
  final NicManagedCoexistenceMarker? managedCoexistence;
  final List<String> commandsExecuted;

  bool get hasManagedChanges =>
      managedSecondary != null || managedCoexistence?.changedByUs == true;

  factory NicManagedState.fromJson(Map<String, Object?> json) {
    // Both keys are present even when the backend has nothing to restore.
    // A truncated response must never authorize an unattended close.
    for (final key in ['managed_secondary', 'managed_coexistence']) {
      if (!json.containsKey(key) || (json[key] != null && json[key] is! Map)) {
        throw const FormatException('Invalid NIC managed state');
      }
    }
    final secondary = _map(json['managed_secondary']);
    final coexistence = _map(json['managed_coexistence']);
    if (coexistence != null &&
        coexistence['coexistence_changed_by_us'] is! bool) {
      throw const FormatException('Missing NIC ownership');
    }
    return NicManagedState(
      schemaVersion: _string(json['schema_version']) ?? '0.5-C4b',
      managedSecondary: secondary == null
          ? null
          : NicManagedSecondaryMarker.fromJson(secondary),
      managedCoexistence: coexistence == null
          ? null
          : NicManagedCoexistenceMarker.fromJson(coexistence),
      commandsExecuted: _strings(json['commands_executed']),
    );
  }
}

class NicPlannedChange {
  const NicPlannedChange({
    required this.kind,
    required this.description,
    required this.managed,
    required this.params,
  });

  final String kind;
  final String description;
  final bool managed;
  final Map<String, Object?> params;

  factory NicPlannedChange.fromJson(Map<String, Object?> json) {
    return NicPlannedChange(
      kind: _string(json['kind']) ?? 'unknown',
      description: _string(json['description']) ?? '',
      managed: json['managed'] is bool ? json['managed'] as bool : false,
      params: _map(json['params']) ?? const {},
    );
  }
}

class NicDryRunPlan {
  const NicDryRunPlan({
    this.selectedAdapterGuid,
    this.candidateSecondaryIpv4,
    this.candidatePrefixLength,
    required this.isValidCandidate,
    required this.isSameSubnet,
    required this.crossSubnetLocked,
    required this.crossSubnetOverrideEnabled,
    required this.requiresAdmin,
    required this.willModifyNic,
    required this.plannedChanges,
    required this.managedStatePreview,
    required this.restorePreview,
    required this.warnings,
    required this.errors,
    required this.blockedReasons,
    required this.blockedOptionalChanges,
    required this.willNotDo,
    required this.riskLevel,
    required this.requiresExplicitConfirmation,
  });

  final String? selectedAdapterGuid;
  final String? candidateSecondaryIpv4;
  final int? candidatePrefixLength;
  final bool isValidCandidate;
  final bool isSameSubnet;
  final bool crossSubnetLocked;
  final bool crossSubnetOverrideEnabled;
  final bool requiresAdmin;
  final bool willModifyNic;
  final List<NicPlannedChange> plannedChanges;
  final Map<String, Object?> managedStatePreview;
  final Map<String, Object?> restorePreview;
  final List<String> warnings;
  final List<String> errors;
  final List<String> blockedReasons;
  final List<String> blockedOptionalChanges;
  final List<String> willNotDo;
  final String riskLevel;
  final bool requiresExplicitConfirmation;

  factory NicDryRunPlan.fromJson(Map<String, Object?> json) {
    final changes = json['planned_changes'];
    return NicDryRunPlan(
      selectedAdapterGuid: _string(json['selected_adapter_guid']),
      candidateSecondaryIpv4: _string(json['candidate_secondary_ipv4']),
      candidatePrefixLength: _int(json['candidate_prefix_length']),
      isValidCandidate: _bool(json['is_valid_candidate']),
      isSameSubnet: _bool(json['is_same_subnet']),
      crossSubnetLocked: _bool(json['cross_subnet_locked']),
      crossSubnetOverrideEnabled: _bool(json['cross_subnet_override_enabled']),
      requiresAdmin: _bool(json['requires_admin']),
      willModifyNic: _bool(json['will_modify_nic']),
      plannedChanges: changes is List
          ? changes
                .whereType<Map>()
                .map((item) => NicPlannedChange.fromJson(_map(item)!))
                .toList(growable: false)
          : const [],
      managedStatePreview: _map(json['managed_state_preview']) ?? const {},
      restorePreview: _map(json['restore_preview']) ?? const {},
      warnings: _strings(json['warnings']),
      errors: _strings(json['errors']),
      blockedReasons: _strings(json['blocked_reasons']),
      blockedOptionalChanges: _strings(json['blocked_optional_changes']),
      willNotDo: _strings(json['will_not_do']),
      riskLevel: _string(json['risk_level']) ?? 'unknown',
      requiresExplicitConfirmation: _bool(
        json['requires_explicit_confirmation'],
      ),
    );
  }
}

class NicDryRunResult {
  const NicDryRunResult({
    this.snapshot,
    required this.dryRunPlan,
    required this.managedStatePreview,
    required this.restorePreview,
    required this.warnings,
    required this.errors,
    required this.blockedReasons,
    required this.blockedOptionalChanges,
    required this.willNotDo,
    required this.riskLevel,
    required this.requiresAdmin,
    required this.requiresExplicitConfirmation,
    required this.diagnostics,
    this.lastError,
  });

  final Map<String, Object?>? snapshot;
  final NicDryRunPlan dryRunPlan;
  final Map<String, Object?> managedStatePreview;
  final Map<String, Object?> restorePreview;
  final List<String> warnings;
  final List<String> errors;
  final List<String> blockedReasons;
  final List<String> blockedOptionalChanges;
  final List<String> willNotDo;
  final String riskLevel;
  final bool requiresAdmin;
  final bool requiresExplicitConfirmation;
  final List<String> diagnostics;
  final String? lastError;

  factory NicDryRunResult.fromJson(Map<String, Object?> json) {
    final plan = NicDryRunPlan.fromJson(_map(json['dry_run_plan']) ?? const {});
    return NicDryRunResult(
      snapshot: _map(json['snapshot']),
      dryRunPlan: plan,
      managedStatePreview:
          _map(json['managed_state_preview']) ?? plan.managedStatePreview,
      restorePreview: _map(json['restore_preview']) ?? plan.restorePreview,
      warnings: json.containsKey('warnings')
          ? _strings(json['warnings'])
          : plan.warnings,
      errors: json.containsKey('errors')
          ? _strings(json['errors'])
          : plan.errors,
      blockedReasons: json.containsKey('blocked_reasons')
          ? _strings(json['blocked_reasons'])
          : plan.blockedReasons,
      blockedOptionalChanges: json.containsKey('blocked_optional_changes')
          ? _strings(json['blocked_optional_changes'])
          : plan.blockedOptionalChanges,
      willNotDo: json.containsKey('will_not_do')
          ? _strings(json['will_not_do'])
          : plan.willNotDo,
      riskLevel: _string(json['risk_level']) ?? plan.riskLevel,
      requiresAdmin: json.containsKey('requires_admin')
          ? _bool(json['requires_admin'])
          : plan.requiresAdmin,
      requiresExplicitConfirmation:
          json.containsKey('requires_explicit_confirmation')
          ? _bool(json['requires_explicit_confirmation'])
          : plan.requiresExplicitConfirmation,
      diagnostics: _strings(json['diagnostics']),
      lastError: _string(json['last_error']),
    );
  }
}

class NicAddSecondaryIpResult {
  const NicAddSecondaryIpResult({
    required this.status,
    required this.ok,
    required this.added,
    this.selectedAdapterGuid,
    this.candidateSecondaryIpv4,
    this.candidatePrefixLength,
    required this.requiresAdmin,
    required this.needsAdmin,
    required this.mutationAttempted,
    required this.rollbackAttempted,
    this.rollbackSucceeded,
    this.lastError,
    required this.blockedReasons,
    required this.warnings,
    required this.errors,
    this.candidatePresent,
    this.skipAsSourceVerified,
    this.primaryIpv4Unchanged,
    this.dhcpUnchanged,
    this.defaultRouteUnchanged,
    this.managedStateMarker,
    this.postState,
    required this.commandsExecuted,
    required this.willNotDo,
    required this.restoreNotImplementedNote,
  });

  final String status;
  final bool ok;
  final bool added;
  final String? selectedAdapterGuid;
  final String? candidateSecondaryIpv4;
  final int? candidatePrefixLength;
  final bool requiresAdmin;
  final bool needsAdmin;
  final bool mutationAttempted;
  final bool rollbackAttempted;
  final bool? rollbackSucceeded;
  final String? lastError;
  final List<String> blockedReasons;
  final List<String> warnings;
  final List<String> errors;
  final bool? candidatePresent;
  final bool? skipAsSourceVerified;
  final bool? primaryIpv4Unchanged;
  final bool? dhcpUnchanged;
  final bool? defaultRouteUnchanged;
  final Map<String, Object?>? managedStateMarker;
  final Map<String, Object?>? postState;
  final List<String> commandsExecuted;
  final List<String> willNotDo;
  final String restoreNotImplementedNote;

  bool get isAdded => status == 'added';
  bool get isRejected => status == 'add_rejected';
  bool get isNeedsAdmin => status == 'needs_admin';
  bool get isFailed => status == 'add_failed';

  factory NicAddSecondaryIpResult.fromJson(Map<String, Object?> json) {
    return NicAddSecondaryIpResult(
      status: _string(json['status']) ?? 'unknown',
      ok: _bool(json['ok']),
      added: _bool(json['added']),
      selectedAdapterGuid: _string(json['selected_adapter_guid']),
      candidateSecondaryIpv4: _string(json['candidate_secondary_ipv4']),
      candidatePrefixLength: _int(json['candidate_prefix_length']),
      requiresAdmin: _bool(json['requires_admin']),
      needsAdmin: _bool(json['needs_admin']),
      mutationAttempted: _bool(json['mutation_attempted']),
      rollbackAttempted: _bool(json['rollback_attempted']),
      rollbackSucceeded: _boolOrNull(json['rollback_succeeded']),
      lastError: _string(json['last_error']),
      blockedReasons: _strings(json['blocked_reasons']),
      warnings: _strings(json['warnings']),
      errors: _strings(json['errors']),
      candidatePresent: _boolOrNull(json['candidate_present']),
      skipAsSourceVerified: _boolOrNull(json['skip_as_source_verified']),
      primaryIpv4Unchanged: _boolOrNull(json['primary_ipv4_unchanged']),
      dhcpUnchanged: _boolOrNull(json['dhcp_unchanged']),
      defaultRouteUnchanged: _boolOrNull(json['default_route_unchanged']),
      managedStateMarker: _map(json['managed_state_marker']),
      postState: _map(json['post_state']),
      commandsExecuted: _strings(json['commands_executed']),
      willNotDo: _strings(json['will_not_do']),
      restoreNotImplementedNote:
          _string(json['restore_not_implemented_note']) ?? '',
    );
  }
}

class NicEnableCoexistenceResult {
  const NicEnableCoexistenceResult({
    required this.status,
    required this.ok,
    required this.changed,
    this.selectedAdapterGuid,
    this.interfaceIndex,
    required this.commandScope,
    required this.commandScopeNote,
    required this.requiresAdmin,
    required this.needsAdmin,
    this.originalCoexistenceState,
    this.coexistenceState,
    required this.mutationAttempted,
    required this.rollbackAttempted,
    this.rollbackSucceeded,
    this.lastError,
    this.manualWarning,
    required this.blockedReasons,
    required this.warnings,
    required this.errors,
    this.coexistenceEnabled,
    this.primaryIpv4Unchanged,
    this.dhcpUnchanged,
    this.defaultRouteUnchanged,
    this.existingSecondaryUnchanged,
    this.managedStateMarker,
    required this.commandsExecuted,
    required this.willNotDo,
    required this.restoreNotImplementedNote,
  });

  final String status;
  final bool ok;
  final bool changed;
  final String? selectedAdapterGuid;
  final int? interfaceIndex;
  final String commandScope;
  final String commandScopeNote;
  final bool requiresAdmin;
  final bool needsAdmin;
  final String? originalCoexistenceState;
  final String? coexistenceState;
  final bool mutationAttempted;
  final bool rollbackAttempted;
  final bool? rollbackSucceeded;
  final String? lastError;
  final String? manualWarning;
  final List<String> blockedReasons;
  final List<String> warnings;
  final List<String> errors;
  final bool? coexistenceEnabled;
  final bool? primaryIpv4Unchanged;
  final bool? dhcpUnchanged;
  final bool? defaultRouteUnchanged;
  final bool? existingSecondaryUnchanged;
  final Map<String, Object?>? managedStateMarker;
  final List<String> commandsExecuted;
  final List<String> willNotDo;
  final String restoreNotImplementedNote;

  bool get isEnabled => status == 'enabled';
  bool get isAlreadyEnabled => status == 'already_enabled';
  bool get isRejected => status == 'enable_rejected';
  bool get isNeedsAdmin => status == 'needs_admin';
  bool get isFailed => status == 'enable_failed';

  factory NicEnableCoexistenceResult.fromJson(Map<String, Object?> json) {
    return NicEnableCoexistenceResult(
      status: _string(json['status']) ?? 'unknown',
      ok: _bool(json['ok']),
      changed: _bool(json['changed']),
      selectedAdapterGuid: _string(json['selected_adapter_guid']),
      interfaceIndex: _int(json['interface_index']),
      commandScope: _string(json['command_scope']) ?? 'unknown',
      commandScopeNote: _string(json['command_scope_note']) ?? '',
      requiresAdmin: _bool(json['requires_admin']),
      needsAdmin: _bool(json['needs_admin']),
      originalCoexistenceState: _string(json['original_coexistence_state']),
      coexistenceState: _string(json['coexistence_state']),
      mutationAttempted: _bool(json['mutation_attempted']),
      rollbackAttempted: _bool(json['rollback_attempted']),
      rollbackSucceeded: _boolOrNull(json['rollback_succeeded']),
      lastError: _string(json['last_error']),
      manualWarning: _string(json['manual_warning']),
      blockedReasons: _strings(json['blocked_reasons']),
      warnings: _strings(json['warnings']),
      errors: _strings(json['errors']),
      coexistenceEnabled: _boolOrNull(json['coexistence_enabled']),
      primaryIpv4Unchanged: _boolOrNull(json['primary_ipv4_unchanged']),
      dhcpUnchanged: _boolOrNull(json['dhcp_unchanged']),
      defaultRouteUnchanged: _boolOrNull(json['default_route_unchanged']),
      existingSecondaryUnchanged: _boolOrNull(
        json['existing_secondary_unchanged'],
      ),
      managedStateMarker: _map(json['managed_state_marker']),
      commandsExecuted: _strings(json['commands_executed']),
      willNotDo: _strings(json['will_not_do']),
      restoreNotImplementedNote:
          _string(json['restore_not_implemented_note']) ?? '',
    );
  }
}

class NicRestoreManagedResult {
  const NicRestoreManagedResult({
    required this.status,
    required this.ok,
    this.selectedAdapterGuid,
    this.interfaceIndex,
    required this.mutationAttempted,
    required this.secondaryRemoveAttempted,
    this.secondaryRemoved,
    required this.coexistenceRevertAttempted,
    this.coexistenceReverted,
    required this.managedMarkerFound,
    required this.coexistenceMarkerFound,
    this.lastError,
    required this.blockedReasons,
    required this.warnings,
    this.managedSecondaryAbsent,
    this.primaryIpv4Unchanged,
    this.dhcpUnchanged,
    this.defaultRouteUnchanged,
    this.userExistingSecondaryPreserved,
    this.coexistenceExpectedStateVerified,
    required this.commandsExecuted,
    required this.willNotDo,
  });

  final String status;
  final bool ok;
  final String? selectedAdapterGuid;
  final int? interfaceIndex;
  final bool mutationAttempted;
  final bool secondaryRemoveAttempted;
  final bool? secondaryRemoved;
  final bool coexistenceRevertAttempted;
  final bool? coexistenceReverted;
  final bool managedMarkerFound;
  final bool coexistenceMarkerFound;
  final String? lastError;
  final List<String> blockedReasons;
  final List<String> warnings;
  final bool? managedSecondaryAbsent;
  final bool? primaryIpv4Unchanged;
  final bool? dhcpUnchanged;
  final bool? defaultRouteUnchanged;
  final bool? userExistingSecondaryPreserved;
  final bool? coexistenceExpectedStateVerified;
  final List<String> commandsExecuted;
  final List<String> willNotDo;

  bool get isRestored => status == 'restored';
  bool get isRemovedSecondary => status == 'removed_secondary';
  bool get isNothing => status == 'nothing_to_restore';
  bool get isNotManaged => status == 'not_managed';
  bool get isNeedsAdmin => status == 'needs_admin';
  bool get isPartial => status == 'partial';
  bool get isFailed => status == 'failed';

  factory NicRestoreManagedResult.fromJson(Map<String, Object?> json) {
    return NicRestoreManagedResult(
      status: _string(json['status']) ?? 'unknown',
      ok: _bool(json['ok']),
      selectedAdapterGuid: _string(json['selected_adapter_guid']),
      interfaceIndex: _int(json['interface_index']),
      mutationAttempted: _bool(json['mutation_attempted']),
      secondaryRemoveAttempted: _bool(json['secondary_remove_attempted']),
      secondaryRemoved: _boolOrNull(json['secondary_removed']),
      coexistenceRevertAttempted: _bool(json['coexistence_revert_attempted']),
      coexistenceReverted: _boolOrNull(json['coexistence_reverted']),
      managedMarkerFound: _bool(json['managed_marker_found']),
      coexistenceMarkerFound: _bool(json['coexistence_marker_found']),
      lastError: _string(json['last_error']),
      blockedReasons: _strings(json['blocked_reasons']),
      warnings: _strings(json['warnings']),
      managedSecondaryAbsent: _boolOrNull(json['managed_secondary_absent']),
      primaryIpv4Unchanged: _boolOrNull(json['primary_ipv4_unchanged']),
      dhcpUnchanged: _boolOrNull(json['dhcp_unchanged']),
      defaultRouteUnchanged: _boolOrNull(json['default_route_unchanged']),
      userExistingSecondaryPreserved: _boolOrNull(
        json['user_existing_secondary_preserved'],
      ),
      coexistenceExpectedStateVerified: _boolOrNull(
        json['coexistence_expected_state_verified'],
      ),
      commandsExecuted: _strings(json['commands_executed']),
      willNotDo: _strings(json['will_not_do']),
    );
  }
}

Map<String, Object?>? _map(Object? value) {
  if (value is Map) {
    return value.map((key, item) => MapEntry(key.toString(), item));
  }
  return null;
}

String? _string(Object? value) => value is String ? value : null;

int? _int(Object? value) => value is num ? value.toInt() : null;

double? _double(Object? value) => value is num ? value.toDouble() : null;

bool _bool(Object? value) => value is bool ? value : false;

bool? _boolOrNull(Object? value) => value is bool ? value : null;

List<String> _strings(Object? value) {
  return value is List
      ? value.whereType<String>().toList(growable: false)
      : const [];
}

Map<String, String> _stringMap(Object? value) {
  final map = _map(value);
  if (map == null) return const {};
  return {
    for (final entry in map.entries)
      if (entry.value is String) entry.key: entry.value! as String,
  };
}
