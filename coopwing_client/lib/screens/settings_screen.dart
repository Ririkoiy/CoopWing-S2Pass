import 'package:flutter/material.dart';
import '../widgets/desktop_dialog.dart';

import '../design/concentric.dart';

import '../models/app_event.dart';
import '../models/app_settings.dart';
import '../models/server_preset.dart';
import '../services/mock_backend_client.dart';
import '../services/localization.dart';
import '../widgets/app_log_panel.dart';
import '../widgets/content_column_page.dart';
import '../widgets/desktop.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.settings,
    required this.servers,
    required this.events,
    required this.onSaveSettings,
    required this.onSaveServerHost,
  });

  final AppSettings settings;
  final List<ServerPreset> servers;
  final List<AppEvent> events;
  final Future<void> Function(AppSettings settings) onSaveSettings;
  final Future<void> Function(String serverId, String host) onSaveServerHost;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final Map<String, TextEditingController> _serverControllers = {};
  bool _saving = false;

  @override
  void didUpdateWidget(covariant SettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A locale or navigation rebuild must not discard an in-progress edit.
    _syncControllers(oldWidget.servers);
  }

  @override
  void initState() {
    super.initState();
    _syncControllers();
  }

  @override
  void dispose() {
    for (final controller in _serverControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _syncControllers([List<ServerPreset> previous = const []]) {
    for (final server in widget.servers) {
      _serverControllers.putIfAbsent(
        server.serverId,
        () => TextEditingController(text: server.host),
      );
      if (previous.any(
        (old) => old.serverId == server.serverId && old.host == server.host,
      ))
        continue;
      if (_serverControllers[server.serverId]!.text != server.host) {
        _serverControllers[server.serverId]!.text = server.host;
      }
    }
  }

  Object? _saveError;

  Future<void> _save(Future<void> Function() operation) async {
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      await operation();
    } catch (error) {
      if (mounted) setState(() => _saveError = error);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _toggleDeveloperMode(bool value) => _save(
    () => widget.onSaveSettings(widget.settings.copyWith(developerMode: value)),
  );

  Future<void> _saveServer(ServerPreset server) => _save(
    () => widget.onSaveServerHost(
      server.serverId,
      _serverControllers[server.serverId]!.text,
    ),
  );

  Widget _serverRow(ServerPreset server, Localization loc) {
    final isDefault = server.displayName == 'Default VPS';
    final name = isDefault ? loc.get('default_vps') : server.displayName;
    return DesktopSettingRow(
      icon: Icons.dns_outlined,
      title: isDefault ? loc.get('relay_address') : name,
      description:
          server.description == 'Default Preview relay/signaling server preset'
          ? loc.get('default_vps_desc')
          : server.description,
      wide: true,
      control: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: _serverControllers[server.serverId],
                decoration: InputDecoration(
                  labelText: '$name (${server.serverId})',
                ),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: _saving ? null : () => _saveServer(server),
              icon: const Icon(Icons.save_outlined),
              label: Text(loc.get('save')),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    final text = Theme.of(context).textTheme;
    final settings = widget.settings;
    return ContentColumnPage(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DesktopPageHeader(title: loc.get('settings')),
          DesktopSectionHeading(loc.get('server_configuration')),
          const SizedBox(height: 8),
          DesktopGroup(
            indent: 48,
            children: [
              for (final server in widget.servers) _serverRow(server, loc),
              DesktopSettingRow(
                icon: Icons.lan_outlined,
                title: loc.get('backend_api_port'),
                control: Text('${settings.backendApiPort}'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (_saveError != null) ...[
            DesktopNotice(systemMessage(_saveError!)),
            const SizedBox(height: 8),
          ],
          Text(loc.get('server_presets_note'), style: text.bodySmall),
          const SizedBox(height: Concentric.sectionGap),
          DesktopSectionHeading(loc.get('general_settings')),
          const SizedBox(height: 8),
          DesktopGroup(
            indent: 48,
            children: [
              DesktopSettingRow(
                icon: Icons.palette_outlined,
                title: loc.get('ui_theme'),
                control: Text(loc.get('active_light_theme')),
              ),
              DesktopSettingRow(
                icon: Icons.translate_outlined,
                title: loc.get('language'),
                description: loc.get('current_language'),
                control: OutlinedButton(
                  onPressed: loc.toggleLanguage,
                  child: Text(loc.language == Language.zh ? 'English' : '中文'),
                ),
              ),
              DesktopSettingRow(
                icon: Icons.subject_outlined,
                title: loc.get('log_level'),
                control: Text(
                  loc.get('log_level_${settings.logLevel.toLowerCase()}'),
                ),
              ),
              MergeSemantics(
                child: InkWell(
                  onTap: _saving
                      ? null
                      : () => _toggleDeveloperMode(!settings.developerMode),
                  child: DesktopSettingRow(
                    icon: Icons.code_rounded,
                    title: loc.get('developer_mode'),
                    description: loc.get('developer_mode_desc'),
                    control: Transform.scale(
                      scale: .82,
                      alignment: Alignment.centerRight,
                      child: Switch(
                        value: settings.developerMode,
                        onChanged: _saving ? null : _toggleDeveloperMode,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (settings.developerMode) ...[
            const SizedBox(height: Concentric.sectionGap),
            DesktopSectionHeading(
              loc.get('dev_console_entry'),
              icon: Icons.terminal_rounded,
            ),
            const SizedBox(height: 8),
            Text(loc.get('dev_console_desc')),
            Text('💡 ${loc.get('meme_gremlins_off')}', style: text.bodySmall),
            const SizedBox(height: 12),
            AppLogPanel(events: widget.events, compact: true),
            const SizedBox(height: 16),
            Text(
              '${loc.get('default_fallback_note')} ${MockBackendClient.defaultRelayHost}',
              style: text.bodySmall,
            ),
          ],
        ],
      ),
    );
  }
}
