import 'package:flutter/material.dart';
import '../widgets/desktop_dialog.dart';

import '../design/concentric.dart';

import '../models/app_event.dart';
import '../services/audio_easter_egg_player.dart';
import '../services/mock_backend_client.dart';
import '../services/localization.dart';
import '../widgets/app_log_panel.dart';
import '../widgets/content_column_page.dart';
import '../widgets/desktop.dart';

class AboutScreen extends StatefulWidget {
  const AboutScreen({
    super.key,
    required this.developerMode,
    required this.events,
  });

  final bool developerMode;
  final List<AppEvent> events;

  @override
  State<AboutScreen> createState() => _AboutScreenState();
}

class _AboutScreenState extends State<AboutScreen> {
  final AudioEasterEggPlayer _audioPlayer = AudioEasterEggPlayer();

  @override
  void dispose() {
    _audioPlayer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    final scheme = Theme.of(context).colorScheme;
    return ContentColumnPage(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DesktopPageHeader(
            title: loc.get('about'),
            subtitle: loc.get('app_subtitle'),
          ),
          Text(loc.get('bundle_preview_summary')),
          const SizedBox(height: 4),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '${loc.get('version')}: ${MockBackendClient.previewVersion}',
              ),
              InkWell(
                onTap: () async {
                  try {
                    await _audioPlayer.playCiallo();
                  } catch (_) {
                    if (context.mounted) {
                      showSystemNotice(
                        context,
                        loc.get('noticeAudio'),
                        isError: true,
                      );
                    }
                  }
                },
                child: Text(
                  'Ciallo～(∠・ω< )⌒☆',
                  style: TextStyle(
                    color: scheme.primary,
                    decoration: TextDecoration.underline,
                  ),
                ),
              ),
            ],
          ),
          const Divider(height: 48),
          DesktopSectionHeading(
            loc.get('disclaimer_title'),
            icon: Icons.policy_outlined,
          ),
          const SizedBox(height: 12),
          for (var i = 1; i <= 5; i++)
            _DisclaimerLine(text: loc.get('disclaimer_$i')),
          if (widget.developerMode) ...[
            const SizedBox(height: 16),
            AppLogPanel(events: widget.events),
          ],
          const SizedBox(height: 20),
          // AE easter egg button
          Align(
            alignment: Alignment.centerRight,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: InkWell(
                onTap: () {
                  showDialog(
                    context: context,
                    builder: (context) => DesktopPrompt(
                      title: loc.get('ae_dialog_title'),
                      content: Text(loc.get('ae_dialog_body')),
                      actions: [
                        TextButton(
                          autofocus: true,
                          onPressed: () => Navigator.of(context).pop(),
                          child: Text(loc.get('ae_dialog_btn1')),
                        ),
                        TextButton(
                          onPressed: () => Navigator.of(context).pop(),
                          child: Text(loc.get('ae_dialog_btn2')),
                        ),
                      ],
                    ),
                  );
                },
                child: Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: const Color(0xFFEDEAF1),
                    borderRadius: Concentric.controlRadius,
                    border: Border.all(color: Concentric.line),
                  ),
                  alignment: Alignment.center,
                  child: const Text(
                    'AΞ',
                    style: TextStyle(
                      color: Color(0xFF635774),
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      fontFamily: Concentric.mono,
                      fontFamilyFallback: const [
                        'Consolas',
                        ...Concentric.fallbacks,
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DisclaimerLine extends StatelessWidget {
  const _DisclaimerLine({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.check_circle_outline,
            size: 18,
            color: Theme.of(context).colorScheme.primary,
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(text)),
        ],
      ),
    );
  }
}
