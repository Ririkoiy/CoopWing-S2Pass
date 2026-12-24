import 'package:flutter/material.dart';

import '../services/graceful_exit_coordinator.dart';
import '../services/localization.dart';
import 'desktop_dialog.dart';
import '../design/concentric.dart';

enum ExitDecision { ready, force, cancel }

/// Keep a single modal route across checking, restoring and confirmation.
/// A second close request or Escape must never pop an underlying form.
class ExitDialog extends StatefulWidget {
  const ExitDialog({super.key, required this.coordinator});
  final GracefulExitCoordinator coordinator;

  @override
  State<ExitDialog> createState() => _ExitDialogState();
}

class _ExitDialogState extends State<ExitDialog> {
  bool _restoring = false;
  GracefulExitResult? _warning;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    final result = await widget.coordinator.prepareForClose(
      onManagedChangesFound: () {
        if (mounted) setState(() => _restoring = true);
      },
    );
    if (!mounted) return;
    if (result.canClose) {
      Navigator.of(context).pop(ExitDecision.ready);
    } else {
      setState(() => _warning = result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    final result = _warning;
    if (result == null) {
      return PopScope<ExitDecision>(
        canPop: false,
        child: DesktopPrompt(
          dialogKey: const Key('graceful-exit-progress-dialog'),
          icon: Icons.lan_outlined,
          title: loc.get(_restoring ? 'exitRestore' : 'exitCheck'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(loc.get(_restoring ? 'exitRestoreBody' : 'exitCheckBody')),
              const SizedBox(height: 16),
              const LinearProgressIndicator(minHeight: 3),
            ],
          ),
        ),
      );
    }
    final residual = result.cleanupState == NicCleanupState.residual;
    final detail = switch (result.status) {
      GracefulExitStatus.warningInvalidManagedMarker => 'exitInvalid',
      GracefulExitStatus.warningWriteInProgress => 'exitBusy',
      GracefulExitStatus.warningManagedStateUnavailable => 'exitUnavailable',
      GracefulExitStatus.warningRestoreTimedOut => 'exitTimeout',
      _ => 'exitFailed',
    };
    return DesktopPrompt(
      dialogKey: const Key('graceful-exit-warning-dialog'),
      title: loc.get(residual ? 'exitResidual' : 'exitUnknown'),
      icon: residual ? Icons.warning_amber_rounded : Icons.help_outline,
      danger: residual,
      content: Text(
        residual
            ? loc.get('exitResidualBody')
            : '${loc.get(detail)}\n\n${loc.get('exitUnknownBody')}',
      ),
      actions: [
        TextButton(
          key: const Key('graceful-exit-cancel-button'),
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(ExitDecision.cancel),
          child: Text(loc.get('exitCancel')),
        ),
        FilledButton(
          key: const Key('graceful-exit-force-button'),
          style: Concentric.dangerAction,
          onPressed: () => Navigator.of(context).pop(ExitDecision.force),
          child: Text(loc.get('exitForce')),
        ),
      ],
    );
  }
}
