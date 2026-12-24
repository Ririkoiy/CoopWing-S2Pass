import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'services/window_modal_observer.dart';
import 'widgets/exit_dialog.dart';

import 'design/concentric.dart';
import 'models/app_event.dart';
import 'models/app_settings.dart';
import 'models/backend_health.dart';
import 'models/doctor_report.dart';
import 'models/room_connection_prefill.dart';
import 'models/server_preset.dart';
import 'screens/about_screen.dart';
import 'screens/home_screen.dart';
import 'screens/my_games_screen.dart';
import 'screens/network_doctor_screen.dart';
import 'screens/room_connection_screen.dart';
import 'screens/settings_screen.dart';
import 'services/backend_client.dart';
import 'services/backend_process_manager.dart';
import 'services/graceful_exit_coordinator.dart';
import 'services/http_backend_client.dart';
import 'services/mock_backend_client.dart';
import 'services/localization.dart';
import 'services/window_close_gateway.dart';
import 'widgets/backend_bridge_panel.dart' show RoomSummary;

@visibleForTesting
BackendClient defaultPreviewBackendClient({
  required HttpBackendClient httpClient,
  BackendClient? injectedClient,
}) {
  return injectedClient ?? httpClient;
}

class S2PassPreviewApp extends StatefulWidget {
  const S2PassPreviewApp({
    super.key,
    this.backendClient,
    this.settingsClient,
    this.doctorClient,
    this.exitBackendClient,
    this.backendProcessManager,
    this.windowCloseGateway,
  });

  final BackendClient? backendClient;
  final BackendClient? settingsClient;
  final BackendClient? doctorClient;
  final BackendClient? exitBackendClient;
  final BackendProcessManager? backendProcessManager;
  final WindowCloseGateway? windowCloseGateway;

  @override
  State<S2PassPreviewApp> createState() => _S2PassPreviewAppState();
}

class _S2PassPreviewAppState extends State<S2PassPreviewApp> {
  final _modalObserver = WindowModalObserver();
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Localization(),
      builder: (context, _) {
        return MaterialApp(
          title: Localization().get('app_title'),
          debugShowCheckedModeBanner: false,
          themeMode: ThemeMode.light,
          theme: Concentric.theme(),
          locale: Locale(Localization().language.name),
          supportedLocales: const [Locale('zh'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          navigatorObservers: [_modalObserver],
          home: _PreviewShell(
            backendClient: widget.backendClient,
            settingsClient: widget.settingsClient,
            doctorClient: widget.doctorClient,
            exitBackendClient: widget.exitBackendClient,
            backendProcessManager: widget.backendProcessManager,
            windowCloseGateway: widget.windowCloseGateway,
          ),
        );
      },
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.selectedIndex,
    required this.onDestinationSelected,
  });

  // With the 12px outer inset and 8px gap this aligns with the native
  // caption's 176px (72px compact) sidebar in win32_window.cpp.
  static const double width = 156;

  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    final compact = MediaQuery.sizeOf(context).width < 720;
    final destinations = [
      _SidebarDestination(
        icon: Icons.dashboard_outlined,
        label: loc.get('home'),
      ),
      _SidebarDestination(
        icon: Icons.sports_esports_outlined,
        label: loc.get('my_games'),
      ),
      _SidebarDestination(
        icon: Icons.meeting_room_outlined,
        label: loc.get('room_connection'),
      ),
      _SidebarDestination(
        icon: Icons.health_and_safety_outlined,
        label: loc.get('doctor'),
      ),
      _SidebarDestination(
        icon: Icons.settings_outlined,
        label: loc.get('settings'),
      ),
      _SidebarDestination(icon: Icons.info_outline, label: loc.get('about')),
    ];

    return Container(
      key: const ValueKey('shell-navigation'),
      width: compact ? 52 : width,
      padding: const EdgeInsets.fromLTRB(0, 4, 4, 20),
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, bounds) => SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: bounds.maxHeight),
              child: IntrinsicHeight(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (
                      var index = 0;
                      index < destinations.length;
                      index++
                    ) ...[
                      if (index == 5) const Spacer(),
                      _SidebarItem(
                        key: ValueKey('nav-$index'),
                        compact: compact,
                        destination: destinations[index],
                        selected: selectedIndex == index,
                        onTap: () => onDestinationSelected(index),
                      ),
                      const SizedBox(height: 4),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SidebarDestination {
  const _SidebarDestination({required this.icon, required this.label});

  final IconData icon;
  final String label;
}

class _SidebarItem extends StatelessWidget {
  const _SidebarItem({
    super.key,
    required this.compact,
    required this.destination,
    required this.selected,
    required this.onTap,
  });

  final bool compact;
  final _SidebarDestination destination;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final foreground = selected
        ? Concentric.link
        : colorScheme.onSurfaceVariant;

    return Semantics(
      selected: selected,
      button: true,
      child: Tooltip(
        message: destination.label,
        child: Material(
          color: Colors.transparent,
          borderRadius: Concentric.wellRadius,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: AnimatedContainer(
              duration: Concentric.transition,
              curve: Concentric.curve,
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: selected ? Concentric.selected : Colors.transparent,
                borderRadius: Concentric.wellRadius,
              ),
              child: Stack(
                alignment: Alignment.centerLeft,
                clipBehavior: Clip.none,
                children: [
                  Positioned(
                    left: -10,
                    child: AnimatedContainer(
                      duration: Concentric.transition,
                      curve: Concentric.curve,
                      width: 3,
                      height: selected ? 18 : 0,
                      decoration: const BoxDecoration(
                        color: Concentric.link,
                        borderRadius: Concentric.microRadius,
                      ),
                    ),
                  ),
                  compact
                      ? Center(
                          child: Icon(
                            destination.icon,
                            size: 20,
                            color: foreground,
                          ),
                        )
                      : Row(
                          children: [
                            Icon(destination.icon, size: 20, color: foreground),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                destination.label,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.labelMedium
                                    ?.copyWith(
                                      color: foreground,
                                      fontSize: 14,
                                      fontWeight: selected
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                      height: 1.2,
                                    ),
                              ),
                            ),
                          ],
                        ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PreviewShell extends StatefulWidget {
  const _PreviewShell({
    this.backendClient,
    this.settingsClient,
    this.doctorClient,
    this.exitBackendClient,
    this.backendProcessManager,
    this.windowCloseGateway,
  });

  final BackendClient? backendClient;
  final BackendClient? settingsClient;
  final BackendClient? doctorClient;
  final BackendClient? exitBackendClient;
  final BackendProcessManager? backendProcessManager;
  final WindowCloseGateway? windowCloseGateway;

  @override
  State<_PreviewShell> createState() => _PreviewShellState();
}

class _PreviewShellState extends State<_PreviewShell> {
  late final MockBackendClient _mockClient;
  late final HttpBackendClient _httpClient;
  late final BackendProcessManager _backendProcessManager;
  late final BackendClient _client;
  late final BackendClient _settingsClient;
  late final BackendClient _doctorClient;
  late final BackendClient _exitBackendClient;
  late final WindowCloseGateway _windowCloseGateway;
  late final GracefulExitCoordinator _exitCoordinator;
  late final bool _ownsBackendProcessManager;
  final List<AppEvent> _events = [];
  StreamSubscription<AppEvent>? _eventSubscription;

  int _selectedIndex = 0;
  final _gamesKey = GlobalKey<MyGamesScreenState>();
  AsyncSnapshot<GameProfileList> _library = const AsyncSnapshot.waiting();
  RoomSummary? _roomSummary;
  int _modeRequestId = 0;
  String? _roomConnectionMode;
  RoomConnectionPrefill? _roomConnectionPrefill;
  int _roomConnectionPrefillSeq = 0;
  bool _loading = true;
  bool _closeInProgress = false;
  BackendHealth? _health;
  AppSettings? _settings;
  List<ServerPreset> _servers = [];

  bool get _developerMode => _settings?.developerMode ?? false;

  String get _defaultServerHost {
    final settings = _settings;
    if (settings == null || _servers.isEmpty) {
      return MockBackendClient.defaultRelayHost;
    }
    return _servers
        .firstWhere(
          (server) => server.serverId == settings.defaultServerId,
          orElse: () => _servers.first,
        )
        .host;
  }

  @override
  void initState() {
    super.initState();
    _mockClient = MockBackendClient();
    _httpClient = HttpBackendClient();
    _client = defaultPreviewBackendClient(
      httpClient: _httpClient,
      injectedClient: widget.backendClient,
    );
    _settingsClient = widget.settingsClient ?? _mockClient;
    _doctorClient = widget.doctorClient ?? _client;
    _exitBackendClient = widget.exitBackendClient ?? _client;
    _ownsBackendProcessManager = widget.backendProcessManager == null;
    _backendProcessManager =
        widget.backendProcessManager ?? BackendProcessManager();
    _windowCloseGateway =
        widget.windowCloseGateway ?? MethodChannelWindowCloseGateway.instance;
    _exitCoordinator = GracefulExitCoordinator(
      client: _exitBackendClient,
      stopOwnedBackend: _backendProcessManager.stop,
      noBackendThisSession: () =>
          identical(_exitBackendClient, _httpClient) &&
          identical(_client, _httpClient) &&
          _backendProcessManager.error == 'backend_not_found' &&
          !_backendProcessManager.starting &&
          !_backendProcessManager.online &&
          !_backendProcessManager.startedByUs &&
          _httpClient.neverReachedBackend,
      nicWriteInProgress: () =>
          _exitBackendClient is HttpBackendClient &&
          _exitBackendClient.nicWriteInProgress,
    );
    _windowCloseGateway.setCloseRequestHandler(_handleCloseRequested);
    _eventSubscription = _settingsClient.streamEvents().listen((event) {
      if (!mounted) {
        return;
      }
      setState(() {
        _events.insert(0, event);
        if (_events.length > 120) {
          _events.removeLast();
        }
      });
    });
    _backendProcessManager.addListener(_onBackendProcessChanged);
    unawaited(_initializeBackendAndLoad());
  }

  Future<void> _initializeBackendAndLoad() async {
    await _backendProcessManager.ensureBackendRunning();
    await _load();
  }

  void _onBackendProcessChanged() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  void dispose() {
    _windowCloseGateway.setCloseRequestHandler(null);
    _eventSubscription?.cancel();
    _httpClient.dispose();
    _mockClient.dispose();
    if (_ownsBackendProcessManager) {
      _backendProcessManager.dispose();
    }
    super.dispose();
  }

  Future<void> _handleCloseRequested() async {
    if (_closeInProgress || !mounted) return;
    _closeInProgress = true;
    final decision = await showDialog<ExitDecision>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ExitDialog(coordinator: _exitCoordinator),
    );
    if (!mounted) return;
    if (decision == ExitDecision.ready || decision == ExitDecision.force) {
      if (decision == ExitDecision.force) await _exitCoordinator.forceClose();
      await _windowCloseGateway.closeNow();
      return;
    }
    _closeInProgress = false;
    await _windowCloseGateway.cancelClose();
  }

  Future<void> _load() async {
    BackendHealth health;
    try {
      health = await _client.getHealth();
    } catch (_) {
      health = const BackendHealth(
        version: '',
        uptimeSeconds: 0,
        status: BackendConnectionStatus.disconnected,
      );
    }
    final settings = await _settingsClient.getSettings();
    final servers = await _settingsClient.getServers();
    if (!mounted) {
      return;
    }
    setState(() {
      _health = health;
      _settings = settings;
      _servers = servers;
      _loading = false;
    });
  }

  Future<void> _refreshSettings() async {
    final settings = await _settingsClient.getSettings();
    final servers = await _settingsClient.getServers();
    if (mounted) {
      setState(() {
        _settings = settings;
        _servers = servers;
      });
    }
  }

  Future<DoctorReport> _runDoctor() {
    setState(() => _selectedIndex = 3);
    return _doctorClient.runDoctor();
  }

  Future<void> _saveSettings(AppSettings settings) async {
    await _settingsClient.saveSettings(settings);
    await _refreshSettings();
  }

  Future<void> _saveServerHost(String serverId, String host) async {
    await _settingsClient.updateServerHost(serverId, host);
    await _refreshSettings();
  }

  void _usePortInRoomConnection(RoomConnectionPrefill prefill) {
    setState(() {
      _roomConnectionPrefillSeq += 1;
      _roomConnectionPrefill = RoomConnectionPrefill(
        gamePort: prefill.gamePort,
        protocol: prefill.protocol,
        source: prefill.source,
        gameName: prefill.gameName,
        executablePath: prefill.executablePath,
        requestId: _roomConnectionPrefillSeq,
      );
      _roomConnectionMode = 'create';
      _selectedIndex = 2;
    });
  }

  @override
  Widget build(BuildContext context) {
    final settings = _settings;
    final health = _health;
    final pages = [
      // 0 Home
      HomeScreen(
        health: health,
        room: _roomSummary,
        library: _library,
        onAddGame: () => _gamesKey.currentState?.addGame(),
        onRetry: () => _gamesKey.currentState?.reloadLibrary(),
        onNavigateMyGames: () => setState(() => _selectedIndex = 1),
        onShowGame: (id) {
          setState(() => _selectedIndex = 1);
          _gamesKey.currentState?.showGame(id);
        },
        onNavigateRoomConnection: (mode) {
          setState(() {
            _modeRequestId++;
            _roomConnectionMode = mode;
            _selectedIndex = 2;
          });
        },
      ),
      // 1 My Games
      MyGamesScreen(
        key: _gamesKey,
        client: _client,
        onLibraryChanged: (library) => setState(() => _library = library),
        onUsePortInRoomConnection: _usePortInRoomConnection,
      ),
      // 2 Room Connection
      RoomConnectionScreen(
        backendClient: _httpClient,
        defaultServerHost: _defaultServerHost,
        backendApiPort: settings?.backendApiPort ?? 21520,
        onRunDiagnostics: _runDoctor,
        initialMode: _roomConnectionMode,
        modeRequestId: _modeRequestId,
        onSummaryChanged: (summary) {
          if (mounted && _roomSummary != summary) {
            setState(() => _roomSummary = summary);
          }
        },
        prefill: _roomConnectionPrefill,
      ),
      // 3 Network Diagnostics
      NetworkDoctorScreen(client: _doctorClient),
      // 4 Settings
      if (settings != null)
        SettingsScreen(
          settings: settings,
          servers: _servers,
          events: _events,
          onSaveSettings: _saveSettings,
          onSaveServerHost: _saveServerHost,
        )
      else
        const Center(child: CircularProgressIndicator()),
      // 5 About
      AboutScreen(developerMode: _developerMode, events: _events),
    ];

    return Scaffold(
      backgroundColor: Concentric.canvas,
      body: Padding(
        padding: const EdgeInsets.only(left: Concentric.gap),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Sidebar(
              selectedIndex: _selectedIndex,
              onDestinationSelected: (index) {
                setState(() => _selectedIndex = index);
              },
            ),
            const SizedBox(width: Concentric.inset),
            Expanded(
              child: DecoratedBox(
                key: const ValueKey('shell-content'),
                decoration: Concentric.panel,
                child: Material(
                  borderRadius: Concentric.shellRadius,
                  clipBehavior: Clip.antiAlias,
                  color: Concentric.surface,
                  child: _loading
                      ? const Center(child: CircularProgressIndicator())
                      : IndexedStack(
                          // Keep tab state and form inputs alive during navigation.
                          index: _selectedIndex,
                          sizing: StackFit.expand,
                          children: pages,
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
