import 'dart:async';

import '../models/nic_api_models.dart';
import 'backend_client.dart';

enum GracefulExitStatus {
  readyNoManagedChanges,
  readyAfterRestore,
  warningManagedStateUnavailable,
  warningInvalidManagedMarker,
  warningRestoreTimedOut,
  warningRestoreFailed,
  warningRestoreNotConfirmed,
}

class GracefulExitResult {
  const GracefulExitResult({
    required this.status,
    required this.managedChangesFound,
    this.detail,
  });

  final GracefulExitStatus status;
  final bool managedChangesFound;
  final String? detail;

  bool get canClose =>
      status == GracefulExitStatus.readyNoManagedChanges ||
      status == GracefulExitStatus.readyAfterRestore;
}

class GracefulExitCoordinator {
  GracefulExitCoordinator({
    required BackendClient client,
    required Future<void> Function() stopOwnedBackend,
    this.managedStateTimeout = const Duration(seconds: 4),
    this.restoreTimeout = const Duration(seconds: 15),
    this.backendStopTimeout = const Duration(seconds: 5),
  }) : _client = client,
       _stopOwnedBackend = stopOwnedBackend;

  final BackendClient _client;
  final Future<void> Function() _stopOwnedBackend;
  final Duration managedStateTimeout;
  final Duration restoreTimeout;
  final Duration backendStopTimeout;

  Future<GracefulExitResult> prepareForClose({
    FutureOr<void> Function()? onManagedChangesFound,
  }) async {
    NicManagedState state;
    try {
      state = await _client.getNicManagedState().timeout(managedStateTimeout);
    } on TimeoutException {
      return const GracefulExitResult(
        status: GracefulExitStatus.warningManagedStateUnavailable,
        managedChangesFound: false,
        detail: 'managed-state request timed out',
      );
    } catch (error) {
      return GracefulExitResult(
        status: GracefulExitStatus.warningManagedStateUnavailable,
        managedChangesFound: false,
        detail: error.toString(),
      );
    }

    if (!state.hasManagedChanges) {
      await _stopBackendBestEffort();
      return const GracefulExitResult(
        status: GracefulExitStatus.readyNoManagedChanges,
        managedChangesFound: false,
      );
    }

    await onManagedChangesFound?.call();
    var previousFingerprint = _fingerprint(state);
    for (var pass = 0; pass < 3; pass++) {
      final secondary = state.managedSecondary;
      final coexistence = state.managedCoexistence;
      final adapterGuid = secondary?.adapterGuid ?? coexistence?.adapterGuid;
      final interfaceIndex =
          secondary?.interfaceIndex ?? coexistence?.interfaceIndex;
      if (adapterGuid == null || adapterGuid.isEmpty) {
        return const GracefulExitResult(
          status: GracefulExitStatus.warningInvalidManagedMarker,
          managedChangesFound: true,
          detail: 'managed marker has no adapter GUID',
        );
      }

      NicRestoreManagedResult restore;
      try {
        restore = await _client
            .restoreNicManaged(
              selectedAdapterGuid: adapterGuid,
              explicitConfirmation: true,
              restoreCoexistenceIfManaged: true,
              expectedInterfaceIndex: interfaceIndex,
              expectedManagedIp: secondary?.ipAddress,
              confirmationText: 'graceful_app_exit',
            )
            .timeout(restoreTimeout);
      } on TimeoutException {
        return const GracefulExitResult(
          status: GracefulExitStatus.warningRestoreTimedOut,
          managedChangesFound: true,
          detail: 'Restore managed request timed out',
        );
      } catch (error) {
        return GracefulExitResult(
          status: GracefulExitStatus.warningRestoreFailed,
          managedChangesFound: true,
          detail: error.toString(),
        );
      }

      if (!restore.ok && !restore.isNothing) {
        return GracefulExitResult(
          status: GracefulExitStatus.warningRestoreFailed,
          managedChangesFound: true,
          detail: restore.lastError ?? restore.status,
        );
      }

      try {
        state = await _client.getNicManagedState().timeout(managedStateTimeout);
      } on TimeoutException {
        return const GracefulExitResult(
          status: GracefulExitStatus.warningRestoreNotConfirmed,
          managedChangesFound: true,
          detail: 'post-restore managed-state confirmation timed out',
        );
      } catch (error) {
        return GracefulExitResult(
          status: GracefulExitStatus.warningRestoreNotConfirmed,
          managedChangesFound: true,
          detail: error.toString(),
        );
      }

      if (!state.hasManagedChanges) {
        await _stopBackendBestEffort();
        return const GracefulExitResult(
          status: GracefulExitStatus.readyAfterRestore,
          managedChangesFound: true,
        );
      }

      final fingerprint = _fingerprint(state);
      if (fingerprint == previousFingerprint) {
        return const GracefulExitResult(
          status: GracefulExitStatus.warningRestoreNotConfirmed,
          managedChangesFound: true,
          detail: 'managed markers remain after Restore managed',
        );
      }
      previousFingerprint = fingerprint;
    }

    return const GracefulExitResult(
      status: GracefulExitStatus.warningRestoreNotConfirmed,
      managedChangesFound: true,
      detail: 'managed markers remain after bounded restore attempts',
    );
  }

  Future<void> forceClose() => _stopBackendBestEffort();

  Future<void> _stopBackendBestEffort() async {
    try {
      await _stopOwnedBackend().timeout(backendStopTimeout);
    } catch (_) {
      // Closing must remain bounded after cleanup or explicit force-close.
    }
  }

  static String _fingerprint(NicManagedState state) {
    final secondary = state.managedSecondary;
    final coexistence = state.managedCoexistence;
    return [
      secondary?.adapterGuid,
      secondary?.interfaceIndex,
      secondary?.ipAddress,
      coexistence?.adapterGuid,
      coexistence?.interfaceIndex,
      coexistence?.changedByUs,
      coexistence?.revertTo,
    ].join('|');
  }
}
