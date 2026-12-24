import 'package:flutter/material.dart';

import '../design/concentric.dart';
import '../models/backend_api_models.dart';
import '../services/mock_backend_client.dart' show MockBackendException;
import '../services/localization.dart';

/// Confirmation dialogs share a safe keyboard default and explicit destructive
/// styling. The caller controls the result type and any exit-specific policy.
class DesktopPrompt extends StatelessWidget {
  const DesktopPrompt({
    super.key,
    required this.title,
    required this.content,
    this.icon = Icons.info_outline,
    this.danger = false,
    this.actions = const [],
    this.dialogKey,
  });

  final String title;
  final Widget content;
  final IconData icon;
  final bool danger;
  final List<Widget> actions;
  final Key? dialogKey;

  @override
  Widget build(BuildContext context) => AlertDialog(
    key: dialogKey,
    constraints: const BoxConstraints(maxWidth: 500),
    titlePadding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
    contentPadding: const EdgeInsets.fromLTRB(24, 12, 24, 16),
    title: Row(
      children: [
        Icon(
          icon,
          size: 22,
          color: danger ? Concentric.danger : Concentric.link,
        ),
        const SizedBox(width: 12),
        Expanded(child: Text(title)),
      ],
    ),
    content: SingleChildScrollView(child: content),
    actionsOverflowButtonSpacing: 8,
    actions: actions,
  );
}

class DesktopConfirmation extends StatelessWidget {
  const DesktopConfirmation({
    super.key,
    required this.title,
    required this.content,
    required this.confirmLabel,
    this.danger = false,
    this.icon = Icons.info_outline,
    this.confirmKey,
    this.cancelKey,
    this.dialogKey,
  });
  final String title;
  final Widget content;
  final String confirmLabel;
  final bool danger;
  final IconData icon;
  final Key? cancelKey;
  final Key? confirmKey;
  final Key? dialogKey;

  @override
  Widget build(BuildContext context) => DesktopPrompt(
    title: title,
    content: content,
    danger: danger,
    icon: icon,
    dialogKey: dialogKey,
    actions: [
      TextButton(
        key: cancelKey,
        autofocus: true,
        onPressed: () => Navigator.pop(context, false),
        child: Text(Localization().get('cancel')),
      ),
      FilledButton(
        key: confirmKey,
        style: danger ? Concentric.dangerAction : null,
        onPressed: () => Navigator.pop(context, true),
        child: Text(confirmLabel),
      ),
    ],
  );
}

Future<bool> confirmGameRemoval(BuildContext context, String name) async {
  final loc = Localization();
  return await showDialog<bool>(
        context: context,
        builder: (_) => DesktopConfirmation(
          danger: true,
          icon: Icons.delete_outline,
          title: loc.get('delete_game'),
          content: Text(loc.format('deleteGameQuestion', {'name': name})),
          confirmLabel: loc.get('delete_game'),
        ),
      ) ??
      false;
}

class DesktopNotice extends StatelessWidget {
  const DesktopNotice(this.message, {super.key, this.isError = true});
  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final color = isError ? Concentric.danger : Concentric.live;
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Concentric.tint(color),
          borderRadius: Concentric.wellRadius,
        ),
        child: Row(
          children: [
            Icon(
              isError ? Icons.error_outline : Icons.info_outline,
              size: 18,
              color: color,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: Theme.of(
                  context,
                ).textTheme.bodyMedium?.copyWith(color: color),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

void showSystemNotice(
  BuildContext context,
  String message, {
  bool isError = false,
}) {
  final messenger = ScaffoldMessenger.of(context);
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      backgroundColor: isError ? Concentric.danger : null,
      content: Row(
        children: [
          Icon(
            isError ? Icons.error_outline : Icons.info_outline,
            color: Colors.white,
            size: 18,
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(message)),
        ],
      ),
    ),
  );
}

/// Resolve error codes at display time so an existing notice follows locale
/// changes. Never expose raw exception dumps or file paths in the banner.
String systemMessage(Object error) {
  final loc = Localization();
  if (error is String) return loc.get(error);
  final (code, message) = switch (error) {
    BackendError e => (e.code, e.message),
    MockBackendException e => (e.code, e.message),
    AdapterStatusError e => (e.code, e.message),
    _ => ('', ''),
  };
  if (code.isEmpty) return loc.get('noticeGeneric');
  final translated = loc.get(message);
  final key = switch (code) {
    'BACKEND_TIMEOUT' => 'noticeTimeout',
    'BACKEND_OFFLINE' => 'noticeOffline',
    'INVALID_RESPONSE' => 'noticeInvalid',
    'GAME_NOT_FOUND' => 'noticeMissingGame',
    'SESSION_NOT_FOUND' => 'noticeMissingSession',
    'PROFILE_INVALID_EXE' => 'invalid_exe_path',
    'SERVER_INVALID_HOST' => 'noticeHost',
    'DELETE_FAILED' => 'noticeDelete',
    'DOCTOR_UNAVAILABLE' => 'noticeDoctor',
    'INVALID_INPUT' => 'noticeInvalidInput',
    _ when code.startsWith('HTTP_') => 'noticeHttp',
    _ => 'noticeGeneric',
  };
  final text = translated != message ? translated : loc.get(key);
  return '$code: $text';
}
