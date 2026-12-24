import 'desktop.dart';
import 'package:flutter/material.dart';

import '../design/concentric.dart';

import '../models/app_event.dart';
import '../services/localization.dart';

class AppLogPanel extends StatelessWidget {
  const AppLogPanel({super.key, required this.events, this.compact = false});

  final List<AppEvent> events;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final lines = events.reversed
        .take(compact ? 8 : 80)
        .map((event) {
          final time = TimeOfDay.fromDateTime(event.timestamp);
          final hour = time.hour.toString().padLeft(2, '0');
          final minute = time.minute.toString().padLeft(2, '0');
          return '$hour:$minute [${event.level}] ${event.source}: ${event.message}';
        })
        .join('\n');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DesktopSectionHeading(
          Localization().get(compact ? 'developer_console' : 'mock_event_log'),
          icon: Icons.terminal_rounded,
        ),
        const SizedBox(height: 12),
        Container(
          height: compact ? 180 : 300,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: Concentric.wellRadius,
          ),
          child: SingleChildScrollView(
            child: SelectableText(
              lines.isEmpty ? Localization().get('no_mock_events') : lines,
              style: const TextStyle(
                fontFamily: Concentric.mono,
                fontFamilyFallback: const ['Consolas', ...Concentric.fallbacks],
                height: 1.35,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
