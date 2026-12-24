import 'dart:async';
import 'dart:io';

import '../models/nic_api_models.dart';
import 'backend_client.dart';

enum NicCleanupState { unchanged, restored, residual, unconfirmed }

enum GracefulExitStatus {
  warningWriteInProgress,
  warningMarkersRemain,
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

  NicCleanupState get cleanupState => switch (status) {
    GracefulExitStatus.readyNoManagedChanges => NicCleanupState.unchanged,
    GracefulExitStatus.readyAfterRestore => NicCleanupState.restored,
    GracefulExitStatus.warningMarkersRemain => NicCleanupState.residual,
    _ => NicCleanupState.unconfirmed,
  };

  bool get canClose =>
      cleanupState == NicCleanupState.unchanged ||
      cleanupState == NicCleanupState.restored;
}

class GracefulExitCoordinator {
  GracefulExitCoordinator({
    required BackendClient client,
    required Future<void> Function() stopOwnedBackend,
    this.noBackendThisSession,
    this.nicWriteInProgress,
    this.managedStateTimeout = const Duration(seconds: 4),
    this.restoreTimeout = const Duration(seconds: 15),
    this.backendStopTimeout = const Duration(seconds: 5),
  }) : _client = client,
       _stopOwnedBackend = stopOwnedBackend;

  final BackendClient _client;
  final Future<void> Function() _stopOwnedBackend;
  final bool Function()? noBackendThisSession;
  final bool Function()? nicWriteInProgress;
  final Duration managedStateTimeout;
  final Duration restoreTimeout;
  final Duration backendStopTimeout;

  Future<GracefulExitResult> prepareForClose({
    FutureOr<void> Function()? onManagedChangesFound,
  }) async {
    if (nicWriteInProgress?.call() == true) {
      return const GracefulExitResult(
        status: GracefulExitStatus.warningWriteInProgress,
        managedChangesFound: false,
      );
    }
    // Only the host can positively identify a missing backend with no
    // successful contact or write attempt. Offline alone is not sufficient.
    if (noBackendThisSession?.call() == true) {
      return _finish(restored: false);
    }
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

    if (!_valid(state)) return _invalid;
    if (!state.hasManagedChanges) return _finish(restored: false);

    await onManagedChangesFound?.call();
    var previousFingerprint = _fingerprint(state);
    for (var pass = 0; pass < 3; pass++) {
      final secondary = state.managedSecondary;
      final coexistence = state.managedCoexistence;
      final adapterGuid = (secondary?.adapterGuid ?? coexistence!.adapterGuid)!;
      final interfaceIndex =
          secondary?.interfaceIndex ?? coexistence?.interfaceIndex;
      final revertCoexistence =
          coexistence?.changedByUs == true &&
          coexistence?.adapterGuid == adapterGuid &&
          coexistence?.interfaceIndex == interfaceIndex;
      NicRestoreManagedResult restore;
      try {
        restore = await _client
            .restoreNicManaged(
              selectedAdapterGuid: adapterGuid,
              explicitConfirmation: true,
              restoreCoexistenceIfManaged: revertCoexistence,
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

      // A restore response alone cannot establish either success or residue.
      // Read the current markers again, including after a partial failure.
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

      if (!_valid(state)) return _invalid;
      final failed =
          !restore.ok ||
          !(restore.isRestored ||
              restore.isRemovedSecondary ||
              restore.isNothing) ||
          restore.secondaryRemoved == false ||
          restore.coexistenceReverted == false ||
          restore.managedSecondaryAbsent == false ||
          restore.coexistenceExpectedStateVerified == false ||
          restore.primaryIpv4Unchanged == false ||
          restore.dhcpUnchanged == false ||
          restore.defaultRouteUnchanged == false ||
          restore.userExistingSecondaryPreserved == false;
      if (!state.hasManagedChanges) {
        if (failed) {
          return GracefulExitResult(
            status: GracefulExitStatus.warningRestoreFailed,
            managedChangesFound: true,
            detail: restore.lastError ?? restore.status,
          );
        }
        return _finish(restored: true);
      }

      final fingerprint = _fingerprint(state);
      if (failed || fingerprint == previousFingerprint) {
        return GracefulExitResult(
          status: GracefulExitStatus.warningMarkersRemain,
          managedChangesFound: true,
          detail: restore.lastError ?? restore.status,
        );
      }
      previousFingerprint = fingerprint;
    }

    return const GracefulExitResult(
      status: GracefulExitStatus.warningMarkersRemain,
      managedChangesFound: true,
      detail: 'managed markers remain after bounded restore attempts',
    );
  }

  static const _invalid = GracefulExitResult(
    status: GracefulExitStatus.warningInvalidManagedMarker,
    managedChangesFound: true,
  );

  static bool _valid(NicManagedState state) {
    final ip = state.managedSecondary;
    final coex = state.managedCoexistence;
    if (ip != null &&
        (ip.adapterGuid?.trim().isNotEmpty != true ||
            (ip.interfaceIndex ?? 0) <= 0 ||
            InternetAddress.tryParse(ip.ipAddress)?.type !=
                InternetAddressType.IPv4 ||
            !ip.skipAsSource ||
            ip.policyStore != 'ActiveStore')) {
      return false;
    }
    if (coex?.changedByUs == true &&
        (coex!.adapterGuid?.trim().isNotEmpty != true ||
            (coex.interfaceIndex ?? 0) <= 0 ||
            coex.revertTo != 'disabled' ||
            coex.commandScope != 'per_interface')) {
      return false;
    }
    return true;
  }

  Future<GracefulExitResult> _finish({required bool restored}) async {
    await _stopBackendBestEffort();
    return GracefulExitResult(
      status: restored
          ? GracefulExitStatus.readyAfterRestore
          : GracefulExitStatus.readyNoManagedChanges,
      managedChangesFound: restored,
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
