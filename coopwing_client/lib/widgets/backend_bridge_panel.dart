import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/adapter_traffic_rate.dart';
import '../models/backend_api_models.dart';
import '../models/doctor_report.dart';
import '../models/room_connection_prefill.dart';
import '../services/backend_client.dart';
import '../services/localization.dart';
import 'nic_safety_panel.dart';

enum _SessionMode { create, join }

enum AdapterMode { bundle, udpOnly, tcpOnly }

typedef _AdapterMode = AdapterMode;

class BackendBridgePanel extends StatefulWidget {
  const BackendBridgePanel({
    super.key,
    required this.client,
    this.defaultServerHost = localPreviewRelayHost,
    required this.onRunDiagnostics,
    this.backendApiPort = defaultBackendHttpPort,
    this.leadingContent,
    this.initialMode,
    this.prefill,
  });

  static const defaultRelayRootHost = String.fromEnvironment(
    'COOPWING_DEFAULT_RELAY_HOST',
    defaultValue: 'relay.example.invalid',
  );
  static const localPreviewRelayHost = defaultRelayRootHost;
  static const defaultRelayTcpPort = 9000;
  static const defaultRelayUdpPort = 9001;
  static const defaultBackendHttpHost = '127.0.0.1';
  static const defaultBackendHttpPort = 21520;
  static const defaultGameBindHost = '127.0.0.1';

  final BackendClient client;
  final String defaultServerHost;
  final Future<DoctorReport> Function() onRunDiagnostics;
  final int backendApiPort;
  final Widget? leadingContent;

  /// Pre-select 'create' or 'join' mode. Ignored if null.
  final String? initialMode;

  /// UI-only prefill from My Games. It fills local form fields but never
  /// starts, creates, joins, or mutates protocol/session state.
  final RoomConnectionPrefill? prefill;

  @override
  State<BackendBridgePanel> createState() => _BackendBridgePanelState();
}

class _BackendBridgePanelState extends State<BackendBridgePanel> {
  late final TextEditingController _serverHostController;
  late final TextEditingController _backendHostController;
  late final TextEditingController _backendPortController;
  final TextEditingController _serverPortController = TextEditingController(
    text: BackendBridgePanel.defaultRelayTcpPort.toString(),
  );
  final TextEditingController _serverUdpPortController = TextEditingController(
    text: BackendBridgePanel.defaultRelayUdpPort.toString(),
  );
  final TextEditingController _playerNameController = TextEditingController();
  final TextEditingController _roomController = TextEditingController();
  final TextEditingController _gameServerHostController = TextEditingController(
    text: BackendBridgePanel.defaultGameBindHost,
  );
  final TextEditingController _gameServerPortController =
      TextEditingController();
  final TextEditingController _adapterTargetHostController =
      TextEditingController(text: BackendBridgePanel.defaultGameBindHost);
  final TextEditingController _adapterTargetPortController =
      TextEditingController();
  final TextEditingController _pidController = TextEditingController();

  HealthStatus _health = HealthStatus.offline();
  LanDiscoveryStatus _lanDiscoveryStatus = LanDiscoveryStatus.stopped();
  List<LanPeerDto> _lanDiscoveryPeers = const [];
  SessionInfo? _session;
  List<SessionEvent> _events = const [];
  BackendError? _error;
  String? _pendingActionText;
  AdapterTrafficRate _trafficRate = AdapterTrafficRate.zero;
  final AdapterTrafficRateCalculator _trafficRateCalculator =
      AdapterTrafficRateCalculator();
  _SessionMode _mode = _SessionMode.create;
  _AdapterMode _adapterMode = _AdapterMode.bundle;
  bool _forceRelay = true;
  List<ProcessPortCandidate> _processPortCandidates = const [];
  ProcessPortCandidate? _selectedProcessPortCandidate;
  String? _processPortHint;
  int _roomTabIndex = 0;
  bool _busy = false;
  bool _waitingForBackend = false;
  bool _pollingSession = false;
  bool _rehydrationAttempted = false;
  Timer? _sessionPollTimer;
  Timer? _healthRetryTimer;
  int _healthRetryAttempts = 0;
  int? _appliedPrefillRequestId;

  bool get _backendOnline => _health.isOnline;

  bool get _sessionStatusIsActive {
    return _isActiveSessionStatus(_session?.status);
  }

  static bool _isActiveSessionStatus(String? status) {
    return switch (status) {
      'starting' ||
      'room_created' ||
      'room_joined' ||
      'room_ready' ||
      'relay_ready' ||
      'running' => true,
      _ => false,
    };
  }

  bool get _hasPlayerName => _playerNameController.text.trim().isNotEmpty;

  bool get _hasRoomId => _roomController.text.trim().isNotEmpty;

  bool get _hasValidGamePort {
    final port = int.tryParse(_gameServerPortController.text.trim());
    return port != null && port >= 1 && port <= 65535;
  }

  bool get _canCreate =>
      !_busy && !_sessionStatusIsActive && _hasPlayerName && _hasValidGamePort;

  bool get _canJoin =>
      !_busy && !_sessionStatusIsActive && _hasPlayerName && _hasRoomId;
  bool get _canReadSession => !_busy && _backendOnline && _session != null;
  bool get _canStop => !_busy && _backendOnline && _sessionStatusIsActive;

  @override
  void initState() {
    super.initState();
    _serverHostController = TextEditingController(
      text: widget.defaultServerHost,
    );
    _backendHostController = TextEditingController(
      text: BackendBridgePanel.defaultBackendHttpHost,
    );
    _backendPortController = TextEditingController(
      text: widget.backendApiPort.toString(),
    );
    if (widget.initialMode == 'join') {
      _mode = _SessionMode.join;
    }
    _applyRoomConnectionPrefill();
    _playerNameController.addListener(_handlePlayerNameChanged);
    _gameServerPortController.addListener(_handlePlayerNameChanged);
    _roomController.addListener(_handlePlayerNameChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkHealth();
    });
  }

  @override
  void didUpdateWidget(covariant BackendBridgePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialMode != widget.initialMode &&
        widget.initialMode != null &&
        !_busy &&
        !_sessionStatusIsActive) {
      _mode = widget.initialMode == 'join'
          ? _SessionMode.join
          : _SessionMode.create;
    }
    if (oldWidget.backendApiPort != widget.backendApiPort &&
        !_sessionStatusIsActive) {
      _backendPortController.text = widget.backendApiPort.toString();
    }
    if (oldWidget.defaultServerHost != widget.defaultServerHost &&
        !_sessionStatusIsActive &&
        _serverHostController.text == oldWidget.defaultServerHost) {
      _serverHostController.text = widget.defaultServerHost;
    }
    if (oldWidget.prefill?.requestId != widget.prefill?.requestId) {
      _applyRoomConnectionPrefill();
    }
  }

  @override
  void dispose() {
    _playerNameController.removeListener(_handlePlayerNameChanged);
    _gameServerPortController.removeListener(_handlePlayerNameChanged);
    _roomController.removeListener(_handlePlayerNameChanged);
    _serverHostController.dispose();
    _backendHostController.dispose();
    _backendPortController.dispose();
    _serverPortController.dispose();
    _serverUdpPortController.dispose();
    _playerNameController.dispose();
    _roomController.dispose();
    _gameServerHostController.dispose();
    _gameServerPortController.dispose();
    _adapterTargetHostController.dispose();
    _adapterTargetPortController.dispose();
    _pidController.dispose();
    _sessionPollTimer?.cancel();
    _healthRetryTimer?.cancel();
    super.dispose();
  }

  void _handlePlayerNameChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _applyRoomConnectionPrefill() {
    final prefill = widget.prefill;
    if (prefill == null ||
        prefill.requestId == _appliedPrefillRequestId ||
        _busy ||
        _sessionStatusIsActive ||
        prefill.gamePort <= 0 ||
        prefill.gamePort > 65535) {
      return;
    }
    final port = prefill.gamePort.toString();
    _gameServerPortController.text = port;
    _adapterTargetPortController.text = port;
    _roomTabIndex = 0;
    _mode = _SessionMode.create;
    _adapterMode = switch (prefill.protocol.toLowerCase()) {
      'tcp' => _AdapterMode.tcpOnly,
      'udp' => _AdapterMode.bundle,
      'bundle' => _AdapterMode.bundle,
      _ => _AdapterMode.bundle,
    };
    _appliedPrefillRequestId = prefill.requestId;
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    final scheme = Theme.of(context).colorScheme;
    final loc = Localization();

    final roomConnectionCard = Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _RoomConnectionHeader(
              health: _health,
              busy: _busy,
              waitingForBackend: _waitingForBackend,
              onRefresh: () => _checkHealth(),
            ),
            if (_pendingActionText != null) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    _pendingActionText!,
                    style: TextStyle(fontSize: 13, color: scheme.primary),
                  ),
                ],
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 10),
              _ErrorBanner(error: _error!),
            ],
            const SizedBox(height: 10),
            // ---- Tab row ----
            Row(
              children: [
                _TabChip(
                  label: loc.get('roomTabLabel'),
                  selected: _roomTabIndex == 0,
                  onTap: () => setState(() => _roomTabIndex = 0),
                ),
                const SizedBox(width: 8),
                _TabChip(
                  label: loc.get('advancedTabLabel'),
                  selected: _roomTabIndex == 1,
                  onTap: () => setState(() => _roomTabIndex = 1),
                ),
              ],
            ),
            const SizedBox(height: 14),
            // ---- Tab content ----
            if (_roomTabIndex == 0) ...[
              // ═══ ROOM TAB ═══
              if (_sessionStatusIsActive && session != null)
                _ActiveSessionCard(
                  session: session,
                  health: _health,
                  canStop: _canStop,
                  onStop: _stopSession,
                  onReset: _confirmResetDisplay,
                  onCopyRoomId: _copyRoomId,
                  onCopyGameAddress: _copyGameAddress,
                  onCopyRelayRoot: _copyRelayRoot,
                  trafficRate: _trafficRate,
                )
              else ...[
                _ModeSelector(
                  mode: _mode,
                  enabled: !_busy,
                  onChanged: (mode) => setState(() => _mode = mode),
                ),
                const SizedBox(height: 12),
                _ModeForm(
                  mode: _mode,
                  playerNameController: _playerNameController,
                  gameServerPortController: _gameServerPortController,
                  roomController: _roomController,
                  forceRelay: _forceRelay,
                  forceRelayEnabled: !_busy,
                  onForceRelayChanged: (value) {
                    setState(() => _forceRelay = value);
                  },
                  canCreate: _canCreate,
                  canJoin: _canJoin,
                  onCreate: _createSession,
                  onJoin: _joinSession,
                ),
              ],
              if (!_backendOnline && !_busy) ...[
                const SizedBox(height: 10),
                Text(
                  loc.get('backend_offline_note'),
                  style: TextStyle(fontSize: 12, color: scheme.error),
                ),
              ],
            ] else ...[
              _PidPortDetectionSection(
                pidController: _pidController,
                candidates: _processPortCandidates,
                selectedCandidate: _selectedProcessPortCandidate,
                hint: _processPortHint,
                controlsEnabled:
                    _backendOnline && !_busy && !_sessionStatusIsActive,
                onScan: _scanProcessPorts,
                onSelected: (candidate) {
                  setState(() {
                    _selectedProcessPortCandidate = candidate;
                    _processPortHint = null;
                  });
                },
                onApply: _applySelectedProcessPort,
              ),
              const SizedBox(height: 14),
              // ═══ ADVANCED TAB ═══
              _LanDiscoverySection(
                status: _lanDiscoveryStatus,
                peers: _lanDiscoveryPeers,
                backendOnline: _backendOnline,
                busy: _busy,
                onStart: _startLanDiscovery,
                onStop: _stopLanDiscovery,
                onRefreshPeers: _refreshLanDiscoveryPeers,
              ),
              const SizedBox(height: 14),
              NicSafetyPanel(client: widget.client, enabled: _backendOnline),
              const SizedBox(height: 14),
              _AdvancedBackendSettingsSection(
                backendHostController: _backendHostController,
                backendPortController: _backendPortController,
                serverHostController: _serverHostController,
                serverPortController: _serverPortController,
                serverUdpPortController: _serverUdpPortController,
                gameServerHostController: _gameServerHostController,
                gameServerPortController: _gameServerPortController,
                adapterTargetHostController: _adapterTargetHostController,
                adapterMode: _adapterMode,
                onAdapterModeChanged: (mode) {
                  setState(() => _adapterMode = mode);
                },
                controlsEnabled: !_busy && !_sessionStatusIsActive,
              ),
            ],
          ],
        ),
      ),
    );

    final leading = widget.leadingContent;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Main row: Game Library (left) + Room Connection (right)
        if (leading != null)
          LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth >= 920) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 35, child: leading),
                    const SizedBox(width: 18),
                    Expanded(flex: 65, child: roomConnectionCard),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  leading,
                  const SizedBox(height: 18),
                  roomConnectionCard,
                ],
              );
            },
          )
        else
          roomConnectionCard,

        // Full-width: Current Session (stopped sessions)
        if (session != null && !_sessionStatusIsActive) ...[
          const SizedBox(height: 12),
          _SessionSummary(
            session: session,
            health: _health,
            onReset: _confirmResetDisplay,
            onCopyRoomId: _copyRoomId,
            onCopyGameAddress: _copyGameAddress,
            onCopyRelayRoot: _copyRelayRoot,
            trafficRate: _trafficRate,
          ),
        ],

        // Full-width: Logs / Details
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
            child: _LogsDetailsSection(
              health: _health,
              canReadSession: _canReadSession,
              onRefreshStatus: _refreshSession,
              onLoadLogs: _refreshLogs,
              events: _events,
            ),
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Actions — kept identical to preserve state management
  // ---------------------------------------------------------------------------

  Future<void> _checkHealth() async {
    await _run(() async {
      try {
        final health = await widget.client.health();
        if (mounted) {
          setState(() {
            _health = health;
            if (_health.isOnline && _error?.code == 'BACKEND_OFFLINE') {
              _error = null;
            }
          });
        }
        if (_health.isOnline) {
          await _refreshLanDiscoveryStatusSnapshot();
          // Rehydrate the current session from the backend once the backend
          // is confirmed online. The backend is the source of truth, so a
          // freshly (re)mounted panel recovers any live session instead of
          // showing an empty card. Guarded to run at most once per mount and
          // never to clobber an already-present session.
          if (!_rehydrationAttempted) {
            _rehydrationAttempted = true;
            await _rehydrateActiveSession();
          }
        }
      } on BackendError catch (error) {
        if (error.code == 'BACKEND_OFFLINE') {
          if (mounted) {
            setState(() {
              _health = HealthStatus.offline();
            });
          }
        }
        rethrow;
      }
    }, requireOnline: false);
  }

  /// Rehydrate the current session from the backend when the panel mounts.
  ///
  /// The backend (and S2Pass Core) is the source of truth for session and
  /// managed-marker state. When this widget is (re)created — e.g. the screen
  /// remounts, or the app is reopened while the backend still has a live
  /// session — we re-fetch the active session, its status, and its logs so
  /// the current-session card, room id, diagnostics, and advertised address
  /// (including any backend-decided Secondary IP bind) are restored from the
  /// backend rather than lost with the previous widget State.
  ///
  /// This never infers ownership from observed NIC residue: it only reflects
  /// what the backend reports for the existing session.
  Future<void> _rehydrateActiveSession() async {
    if (_session != null) return;
    try {
      final sessions = await widget.client.listSessions();
      if (!mounted || _session != null || sessions.isEmpty) return;
      SessionInfo? candidate;
      for (final session in sessions) {
        if (_isActiveSessionStatus(session.status)) {
          candidate = session;
          break;
        }
      }
      candidate ??= sessions.first;
      final events = await widget.client.getSessionLogs(candidate.sessionId);
      if (!mounted || _session != null) return;
      setState(() {
        _applySessionSnapshot(candidate!, events);
      });
    } on BackendError {
      // Best-effort rehydrate: backend offline / not yet ready is non-fatal.
    } catch (_) {
      // Ignore rehydration errors; the panel still functions without it.
    }
  }

  Future<void> _createSession() async {
    await _run(() async {
      try {
        final playerName = _parsePlayerName();
        final gameServerPort = _parseCreateGamePort();
        _adapterTargetPortController.text = gameServerPort.toString();
        final session = await widget.client.createSession(
          serverHost: _serverHostController.text.trim(),
          serverPort: _parsePort(_serverPortController.text),
          serverUdpPort: _parsePort(_serverUdpPortController.text),
          playerName: playerName,
          gameServerPort: gameServerPort,
          bindHost: '127.0.0.1',
          bindPort: 0,
          forceRelay: _forceRelay,
          adapterConfig: _adapterConfigOrNull(includeTargetPort: true),
        );
        _applySessionSnapshot(
          session,
          await widget.client.getSessionLogs(session.sessionId),
        );
      } on BackendError catch (error) {
        throw _actionError('Create room failed', error);
      }
    }, pendingText: Localization().get('creating_room'));
  }

  Future<void> _joinSession() async {
    await _run(() async {
      try {
        final playerName = _parsePlayerName();
        final roomId = _parseRequiredRoomId();
        final gameServerHost = _normalizedGameHost();
        final adapterConfig = _joinAdapterConfig();

        final session = await widget.client.joinSession(
          serverHost: _serverHostController.text.trim(),
          serverPort: _parsePort(_serverPortController.text),
          serverUdpPort: _parsePort(_serverUdpPortController.text),
          roomId: roomId,
          playerName: playerName,
          gameServerHost: gameServerHost,
          forceRelay: _forceRelay,
          adapterConfig: adapterConfig,
        );
        _applySessionSnapshot(
          session,
          await widget.client.getSessionLogs(session.sessionId),
        );
      } on BackendError catch (error) {
        throw _actionError('Join room failed', error);
      }
    }, pendingText: Localization().get('joining_room'));
  }

  Future<void> _refreshSession() async {
    final session = _session;
    if (session == null) return;
    await _run(() async {
      await _refreshSessionSnapshot(session.sessionId);
    }, pendingText: Localization().get('refreshing_status'));
  }

  Future<void> _refreshLogs() async {
    final session = _session;
    if (session == null) return;
    await _run(() async {
      await _refreshSessionSnapshot(session.sessionId);
    }, pendingText: Localization().get('loading_logs'));
  }

  Future<void> _stopSession() async {
    final session = _session;
    if (session == null) return;
    await _run(() async {
      _applySessionSnapshot(
        await widget.client.stopSession(session.sessionId),
        await widget.client.getSessionLogs(session.sessionId),
      );
    }, pendingText: Localization().get('stopping_session'));
  }

  Future<void> _startLanDiscovery() async {
    await _run(() async {
      _lanDiscoveryStatus = await widget.client.startLanDiscovery();
      await _refreshLanDiscoveryPeersSnapshot();
    }, pendingText: Localization().get('lan_discovery_starting'));
  }

  Future<void> _stopLanDiscovery() async {
    await _run(() async {
      _lanDiscoveryStatus = await widget.client.stopLanDiscovery();
      _lanDiscoveryPeers = const [];
    }, pendingText: Localization().get('lan_discovery_stopping'));
  }

  Future<void> _refreshLanDiscoveryPeers() async {
    await _run(() async {
      await _refreshLanDiscoveryPeersSnapshot();
    }, pendingText: Localization().get('lan_discovery_refreshing_peers'));
  }

  Future<void> _scanProcessPorts() async {
    final pid = int.tryParse(_pidController.text.trim());
    if (pid == null || pid <= 0) {
      setState(() {
        _processPortCandidates = const [];
        _selectedProcessPortCandidate = null;
        _processPortHint = Localization().get('pid_port_invalid_pid');
      });
      return;
    }
    await _run(() async {
      final result = await widget.client.scanProcessPorts(pid);
      _processPortCandidates = result.candidates;
      _selectedProcessPortCandidate = result.candidates.isEmpty
          ? null
          : result.candidates.first;
      _processPortHint = result.candidates.isEmpty
          ? Localization().get('pid_port_no_candidates')
          : null;
    }, pendingText: Localization().get('pid_port_scanning'));
  }

  void _applySelectedProcessPort() {
    final candidate = _selectedProcessPortCandidate;
    if (candidate == null) return;
    final loc = Localization();
    if (_adapterMode == _AdapterMode.udpOnly &&
        candidate.protocol.toLowerCase() != 'udp') {
      setState(() {
        _processPortHint = loc.get('pid_port_udp_mismatch');
      });
      return;
    }
    if (_adapterMode == _AdapterMode.tcpOnly &&
        candidate.protocol.toLowerCase() != 'tcp') {
      setState(() {
        _processPortHint = loc.get('pid_port_tcp_mismatch');
      });
      return;
    }

    setState(() {
      final port = candidate.localPort.toString();
      _gameServerPortController.text = port;
      _adapterTargetPortController.text = port;
      _processPortHint = switch (_adapterMode) {
        _AdapterMode.bundle => loc.get('pid_port_applied_bundle'),
        _AdapterMode.udpOnly => loc.get('pid_port_applied_udp'),
        _AdapterMode.tcpOnly => loc.get('pid_port_applied_tcp'),
      };
    });
  }

  Future<void> _copyRoomId() async {
    final roomId = _session?.roomId;
    if (roomId == null || roomId.isEmpty) return;
    await _copyText(roomId);
  }

  Future<void> _copyGameAddress() async {
    final address = _session?.displayedGameAddress;
    if (address == null) return;
    await _copyText(address);
  }

  Future<void> _copyRelayRoot() async {
    final session = _session;
    if (session == null) return;
    await _copyText(
      '${session.serverHost} tcp:${session.serverPort} udp:${session.serverUdpPort}',
    );
  }

  Future<void> _copyText(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
  }

  Future<void> _run(
    Future<void> Function() action, {
    String? pendingText,
    bool requireOnline = true,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _pendingActionText = pendingText;
    });
    try {
      if (requireOnline && !_backendOnline) {
        setState(() {
          _waitingForBackend = true;
        });
        try {
          await _refreshHealthBeforeAction();
        } finally {
          if (mounted) {
            setState(() {
              _waitingForBackend = false;
              _pendingActionText = pendingText;
            });
          }
        }
        if (!_backendOnline) {
          throw const BackendError(
            code: 'BACKEND_OFFLINE',
            message: 'BACKEND_OFFLINE',
          );
        }
      }
      await action();
    } on BackendError catch (error) {
      if (error.code == 'SESSION_NOT_FOUND' || error.code == 'ROOM_NOT_FOUND') {
        if (mounted) {
          setState(() {
            _session = null;
            _events = const [];
            _trafficRate = AdapterTrafficRate.zero;
            _trafficRateCalculator.reset();
            _error = null;
          });
        }
      } else {
        if (mounted) {
          setState(() {
            _error = error;
          });
        }
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = BackendError(code: 'UI_ERROR', message: error.toString());
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _pendingActionText = null;
        });
        _syncSessionPolling();
        _syncHealthRetry();
      }
    }
  }

  Future<void> _refreshHealthBeforeAction() async {
    final loc = Localization();
    final startTime = DateTime.now();
    const graceDuration = Duration(seconds: 3);
    const pollInterval = Duration(milliseconds: 500);

    while (true) {
      try {
        final health = await widget.client.health();
        if (health.isOnline) {
          if (mounted) {
            setState(() {
              _health = health;
              if (_error?.code == 'BACKEND_OFFLINE') {
                _error = null;
              }
            });
          }
          return;
        }
      } catch (_) {
        // Suppress errors during grace period polling
      }

      final elapsed = DateTime.now().difference(startTime);
      if (elapsed >= graceDuration) {
        if (mounted) {
          setState(() {
            _health = HealthStatus.offline();
          });
        }
        throw const BackendError(
          code: 'BACKEND_OFFLINE',
          message: 'BACKEND_OFFLINE',
        );
      }

      if (mounted) {
        setState(() {
          _pendingActionText = loc.get('connecting_to_backend');
        });
      }

      await Future<void>.delayed(pollInterval);
    }
  }

  Future<void> _confirmResetDisplay() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        final loc = Localization();
        return AlertDialog(
          title: Text(loc.get('reset_display_title')),
          content: Text(loc.get('reset_display_body')),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(loc.get('cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(loc.get('reset')),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _session = null;
      _events = const [];
      _error = null;
      _pendingActionText = null;
      _roomController.clear();
      _serverHostController.text = widget.defaultServerHost;
      _mode = _SessionMode.create;
      _trafficRate = AdapterTrafficRate.zero;
      _trafficRateCalculator.reset();
      _adapterMode = _AdapterMode.bundle;
      _gameServerPortController.clear();
      _adapterTargetPortController.clear();
      _adapterTargetHostController.text =
          BackendBridgePanel.defaultGameBindHost;
      _selectedProcessPortCandidate = null;
      _processPortCandidates = const [];
    });
    _syncSessionPolling();
  }

  Future<void> _refreshSessionSnapshot(String sessionId) async {
    final status = await widget.client.getSessionStatus(sessionId);
    final events = await widget.client.getSessionLogs(sessionId);
    _applySessionSnapshot(status, events);
  }

  Future<void> _refreshLanDiscoveryStatusSnapshot() async {
    try {
      _lanDiscoveryStatus = await widget.client.getLanDiscoveryStatus();
      if (!_lanDiscoveryStatus.running) {
        _lanDiscoveryPeers = const [];
      }
    } catch (_) {
      _lanDiscoveryStatus = LanDiscoveryStatus.stopped();
      _lanDiscoveryPeers = const [];
    }
  }

  Future<void> _refreshLanDiscoveryPeersSnapshot() async {
    try {
      final response = await widget.client.getLanDiscoveryPeers();
      _lanDiscoveryPeers = response.peers;
      if (!response.running && _lanDiscoveryStatus.running) {
        await _refreshLanDiscoveryStatusSnapshot();
      }
    } catch (_) {
      // Keep existing peers or clear them
    }
  }

  Future<void> _pollSessionSnapshot() async {
    if (_busy || _pollingSession) return;
    final session = _session;
    if (session == null || !_sessionStatusNeedsPolling(session.status)) {
      _syncSessionPolling();
      return;
    }

    _pollingSession = true;
    try {
      final status = await widget.client.getSessionStatus(session.sessionId);
      final events = await widget.client.getSessionLogs(session.sessionId);
      if (!mounted || _session?.sessionId != session.sessionId) return;
      setState(() {
        _applySessionSnapshot(status, events);
      });
    } on BackendError catch (error) {
      if (!mounted) return;
      setState(() {
        if (error.code == 'SESSION_NOT_FOUND' ||
            error.code == 'ROOM_NOT_FOUND') {
          _session = null;
          _events = const [];
          _trafficRate = AdapterTrafficRate.zero;
          _trafficRateCalculator.reset();
          _error = null;
        } else {
          if (error.code == 'BACKEND_OFFLINE') {
            unawaited(_checkHealth());
          }
          _error = error;
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = BackendError(code: 'UI_ERROR', message: error.toString());
      });
    } finally {
      _pollingSession = false;
      _syncSessionPolling();
    }
  }

  void _applySessionSnapshot(SessionInfo session, List<SessionEvent> events) {
    _events = events;
    _session = _deriveDisplaySession(session, events);
    final adapterStatus = _session?.adapterStatus;
    _trafficRate = _trafficRateCalculator.update(
      sessionId: _session!.sessionId,
      adapterStatus: adapterStatus?.status ?? '',
      counters: adapterStatus?.counters,
      now: DateTime.now(),
    );

    // Keep join-field room-id in sync with the resolved display room-id.
    // During create the field is hidden; the value is prefill for a later
    // join after stop.
    final displayRoomId = _session?.roomId;
    if (displayRoomId != null && displayRoomId.isNotEmpty) {
      _roomController.text = displayRoomId;
    }

    _syncSessionPolling();
  }

  void _syncHealthRetry() {
    if (!mounted) return;
    if (_backendOnline) {
      _healthRetryTimer?.cancel();
      _healthRetryTimer = null;
      _healthRetryAttempts = 0;
      return;
    }
    if (_healthRetryTimer != null) return;
    if (_healthRetryAttempts >= 5) return;
    _healthRetryTimer = Timer(const Duration(seconds: 1), () {
      _healthRetryTimer = null;
      if (!mounted || _backendOnline) return;
      _healthRetryAttempts += 1;
      if (!_busy) {
        unawaited(_checkHealth());
      }
    });
  }

  void _syncSessionPolling() {
    if (_busy) return;
    final active = _session;
    if (_backendOnline &&
        active != null &&
        _sessionStatusNeedsPolling(active.status)) {
      _sessionPollTimer ??= Timer.periodic(
        const Duration(seconds: 1),
        (_) => _pollSessionSnapshot(),
      );
      return;
    }

    _sessionPollTimer?.cancel();
    _sessionPollTimer = null;
  }

  /// Resolve the room-id that should appear in the Room ID card, copy
  /// button, and join prefill.
  ///
  /// Priority:
  /// 1. *confirmed* room_id from room_created / room_joined log events
  ///    (this is the real room-id assigned by the S2Pass server).
  /// 2. null — for a create session that is still waiting for the first
  ///    room_created event (the UI shows a pending / "-" state).
  /// 3. session.room_id from the backend status response — used only after
  ///    the session has reached a terminal state or when the logs already
  ///    confirmed it via event data.
  static String? _resolveDisplayRoomId(
    SessionInfo session,
    List<SessionEvent> events,
  ) {
    // 1. Log-confirmed room_id (real Core / server room_id).
    final confirmed = _confirmedRoomIdFromEvents(events);
    if (confirmed != null) return confirmed;

    // 2. Active create session that has not yet received a room_created
    //    event → show pending / "-" so no stale backend-generated id leaks.
    if (session.role == 'create' &&
        _sessionStatusNeedsPolling(session.status) &&
        !_hasConfirmedCreateRoom(events)) {
      return null;
    }

    // 3. Join sessions and terminal sessions: the backend status room_id
    //    was either entered by the user (join) or updated by
    //    _emit_event when room_created fired (terminal create).
    return session.roomId;
  }

  SessionInfo _deriveDisplaySession(
    SessionInfo session,
    List<SessionEvent> events,
  ) {
    final roomId = _resolveDisplayRoomId(session, events);
    final eventStatus = _statusFromEvents(events);
    final status = _preferredStatus(session.status, eventStatus);

    return SessionInfo(
      sessionId: session.sessionId,
      role: session.role,
      status: status,
      roomId: roomId,
      playerName: session.playerName,
      serverHost: session.serverHost,
      serverPort: session.serverPort,
      serverUdpPort: session.serverUdpPort,
      adapterHost: session.adapterHost,
      adapterPort: session.adapterPort,
      gameServerHost: session.gameServerHost,
      gameServerPort: session.gameServerPort,
      forceRelay: session.forceRelay,
      createdAt: session.createdAt,
      updatedAt: session.updatedAt,
      stats: session.stats,
      adapterStatus: session.adapterStatus,
      error: session.error,
      playerId: session.playerId,
      protocolVersion: session.protocolVersion,
      maxPlayers: session.maxPlayers,
      participantCount: session.participantCount,
      participants: session.participants,
      hostPlayerId: session.hostPlayerId,
      lastRoomEvent: session.lastRoomEvent,
      roomReady: session.roomReady,
      roomClosed: session.roomClosed,
      relayReady: session.relayReady,
      relayTokenAvailable: session.relayTokenAvailable,
      relayTargetHost: session.relayTargetHost,
      relayTargetPort: session.relayTargetPort,
      peerEndpointHost: session.peerEndpointHost,
      peerEndpointPort: session.peerEndpointPort,
      peerEndpointSource: session.peerEndpointSource,
      serverTime: session.serverTime,
      secondaryIpEnabled: session.secondaryIpEnabled,
      secondaryIpFallbackUsed: session.secondaryIpFallbackUsed,
      secondaryIpWarning: session.secondaryIpWarning,
      backendAdmin: session.backendAdmin,
      secondaryIpBindAddress: session.secondaryIpBindAddress,
      secondaryIpInterfaceIndex: session.secondaryIpInterfaceIndex,
      secondaryIpInterfaceAlias: session.secondaryIpInterfaceAlias,
      secondaryIpCapabilityStatus: session.secondaryIpCapabilityStatus,
      secondaryIpCapabilityAddress: session.secondaryIpCapabilityAddress,
      secondaryIpCapabilityInterfaceIndex:
          session.secondaryIpCapabilityInterfaceIndex,
      secondaryIpCapabilityInterfaceAlias:
          session.secondaryIpCapabilityInterfaceAlias,
      secondaryIpCapabilityReason: session.secondaryIpCapabilityReason,
      secondaryIpAdvertiseStatus: session.secondaryIpAdvertiseStatus,
      secondaryIpAdvertiseReason: session.secondaryIpAdvertiseReason,
      secondaryIpGameAddressUsed: session.secondaryIpGameAddressUsed,
      adapterBindMode: session.adapterBindMode,
      advertisedAddress: session.advertisedAddress,
    );
  }

  // ---------------------------------------------------------------------------
  // Validation — kept identical
  // ---------------------------------------------------------------------------

  String _parsePlayerName() {
    final playerName = _playerNameController.text.trim();
    if (playerName.isEmpty) {
      throw const BackendError(
        code: 'INVALID_INPUT',
        message: 'invalid_player_name',
      );
    }
    return playerName;
  }

  int _parseCreateGamePort() {
    final text = _gameServerPortController.text.trim();
    if (text.isEmpty) {
      throw const BackendError(
        code: 'INVALID_INPUT',
        message: 'invalid_game_server_port',
      );
    }
    final parsed = int.tryParse(text);
    if (parsed == null || parsed < 1 || parsed > 65535) {
      throw const BackendError(
        code: 'INVALID_INPUT',
        message: 'invalid_game_server_port',
      );
    }
    return parsed;
  }

  int _parsePort(String value) {
    final parsed = int.tryParse(value.trim());
    if (parsed == null || parsed < 0 || parsed > 65535) {
      throw const BackendError(code: 'INVALID_INPUT', message: 'invalid_port');
    }
    return parsed;
  }

  String _parseRequiredRoomId() {
    final roomId = _roomController.text.trim();
    if (roomId.isEmpty) {
      throw const BackendError(
        code: 'INVALID_INPUT',
        message: 'invalid_room_id',
      );
    }
    return roomId;
  }

  String _normalizedGameHost() {
    final host = _gameServerHostController.text.trim();
    return host.isEmpty ? BackendBridgePanel.defaultGameBindHost : host;
  }

  String _normalizedAdapterTargetHost() {
    final host = _adapterTargetHostController.text.trim();
    return host.isEmpty ? BackendBridgePanel.defaultGameBindHost : host;
  }

  int _parseAdapterTargetPort() {
    final text = _adapterTargetPortController.text.trim();
    if (text.isEmpty) {
      throw const BackendError(
        code: 'INVALID_INPUT',
        message: 'invalid_game_server_port',
      );
    }
    final parsed = int.tryParse(text);
    if (parsed == null || parsed < 1 || parsed > 65535) {
      throw const BackendError(
        code: 'INVALID_INPUT',
        message: 'invalid_game_server_port',
      );
    }
    return parsed;
  }

  AdapterConfig? _adapterConfigOrNull({required bool includeTargetPort}) {
    final targetHost = _normalizedAdapterTargetHost();
    int? targetPort;
    if (includeTargetPort) {
      final portText = _adapterTargetPortController.text.trim();
      targetPort = portText.isNotEmpty ? _parseAdapterTargetPort() : null;
    }
    _adapterTargetHostController.text = targetHost;
    if (targetPort != null) {
      _adapterTargetPortController.text = targetPort.toString();
    }
    return switch (_adapterMode) {
      _AdapterMode.bundle => AdapterConfig.bundle(
        targetHost: targetHost,
        targetPort: targetPort!,
      ),
      _AdapterMode.udpOnly => AdapterConfig.udpExperimental(
        targetHost: targetHost,
        targetPort: targetPort,
      ),
      _AdapterMode.tcpOnly => AdapterConfig.tcpForward(
        targetHost: targetHost,
        targetPort: targetPort,
      ),
    };
  }

  AdapterConfig _joinAdapterConfig() {
    final targetHost = _normalizedAdapterTargetHost();
    _adapterTargetHostController.text = targetHost;
    return switch (_adapterMode) {
      _AdapterMode.bundle => AdapterConfig.bundle(
        targetHost: targetHost,
        targetPort: 0,
      ),
      _AdapterMode.udpOnly => AdapterConfig.udpExperimental(
        targetHost: targetHost,
      ),
      _AdapterMode.tcpOnly => AdapterConfig.tcpForward(targetHost: targetHost),
    };
  }

  BackendError _actionError(String action, BackendError error) {
    if (error.code == 'BACKEND_OFFLINE' || error.code == 'INVALID_INPUT') {
      return error;
    }
    return BackendError(
      code: error.code,
      message: '$action: ${error.message}',
      details: error.details,
    );
  }
}

// =============================================================================
// Sub-widgets
// =============================================================================

class _RoomConnectionHeader extends StatelessWidget {
  const _RoomConnectionHeader({
    required this.health,
    required this.busy,
    this.waitingForBackend = false,
    required this.onRefresh,
  });

  final HealthStatus health;
  final bool busy;
  final bool waitingForBackend;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final loc = Localization();
    return Row(
      children: [
        Icon(Icons.meeting_room_outlined, color: scheme.primary),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                loc.get('room_panel_title'),
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 4),
              Text(
                loc.get('room_panel_subtitle'),
                style: TextStyle(
                  color: scheme.onSurfaceVariant,
                  fontFamily: 'monospace',
                ),
              ),
            ],
          ),
        ),
        _HealthBadge(health: health, waitingForBackend: waitingForBackend),
        const SizedBox(width: 8),
        IconButton(
          tooltip: loc.get('refresh_health'),
          onPressed: busy ? null : onRefresh,
          icon: const Icon(Icons.refresh),
        ),
      ],
    );
  }
}

class _ModeSelector extends StatelessWidget {
  const _ModeSelector({
    required this.mode,
    required this.enabled,
    required this.onChanged,
  });

  final _SessionMode mode;
  final bool enabled;
  final ValueChanged<_SessionMode> onChanged;

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    return SegmentedButton<_SessionMode>(
      segments: [
        ButtonSegment<_SessionMode>(
          value: _SessionMode.create,
          icon: const Icon(Icons.add_circle_outline),
          label: Text(loc.get('create_room')),
        ),
        ButtonSegment<_SessionMode>(
          value: _SessionMode.join,
          icon: const Icon(Icons.login),
          label: Text(loc.get('join_room')),
        ),
      ],
      selected: {mode},
      onSelectionChanged: enabled ? (values) => onChanged(values.single) : null,
    );
  }
}

class _ModeForm extends StatelessWidget {
  const _ModeForm({
    required this.mode,
    required this.playerNameController,
    required this.gameServerPortController,
    required this.roomController,
    required this.forceRelay,
    required this.forceRelayEnabled,
    required this.onForceRelayChanged,
    required this.canCreate,
    required this.canJoin,
    required this.onCreate,
    required this.onJoin,
  });

  final _SessionMode mode;
  final TextEditingController playerNameController;
  final TextEditingController gameServerPortController;
  final TextEditingController roomController;
  final bool forceRelay;
  final bool forceRelayEnabled;
  final ValueChanged<bool> onForceRelayChanged;
  final bool canCreate;
  final bool canJoin;
  final VoidCallback onCreate;
  final VoidCallback onJoin;

  static const double _fieldWidth = 200;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final loc = Localization();
    final isCreate = mode == _SessionMode.create;
    final enabled = isCreate ? canCreate : canJoin;
    return Container(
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
              Icon(
                isCreate ? Icons.add_circle_outline : Icons.login,
                color: scheme.primary,
              ),
              const SizedBox(width: 8),
              Text(
                isCreate ? loc.get('create_room') : loc.get('join_room'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (isCreate)
            Wrap(
              key: const Key('create-basic-fields'),
              spacing: 10,
              runSpacing: 10,
              children: [
                SizedBox(
                  width: _fieldWidth,
                  child: _Field(
                    controller: playerNameController,
                    label: loc.get('player_name'),
                    hintText: loc.get('player_name_hint'),
                  ),
                ),
                SizedBox(
                  width: _fieldWidth,
                  child: _Field(
                    key: const Key('create-game-port-field'),
                    controller: gameServerPortController,
                    label: loc.get('shared_game_port'),
                    number: true,
                    helperText: loc.get('game_server_port_hint'),
                  ),
                ),
              ],
            )
          else ...[
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                SizedBox(
                  width: _fieldWidth,
                  child: _Field(
                    controller: playerNameController,
                    label: loc.get('player_name'),
                    hintText: loc.get('player_name_hint'),
                  ),
                ),
                SizedBox(
                  width: _fieldWidth,
                  child: _Field(
                    key: const Key('join-room-id-field'),
                    controller: roomController,
                    label: loc.get('room_id'),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          CheckboxListTile(
            value: forceRelay,
            onChanged: forceRelayEnabled
                ? (value) => onForceRelayChanged(value ?? true)
                : null,
            contentPadding: EdgeInsets.zero,
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(loc.get('force_relay')),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              onPressed: enabled ? (isCreate ? onCreate : onJoin) : null,
              icon: Icon(isCreate ? Icons.add_circle_outline : Icons.login),
              label: Text(
                isCreate ? loc.get('create_room') : loc.get('join_room'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ActiveSessionCard extends StatelessWidget {
  const _ActiveSessionCard({
    required this.session,
    required this.health,
    required this.canStop,
    required this.onStop,
    required this.onReset,
    required this.onCopyRoomId,
    required this.onCopyGameAddress,
    required this.onCopyRelayRoot,
    required this.trafficRate,
  });

  final SessionInfo session;
  final HealthStatus health;
  final bool canStop;
  final VoidCallback onStop;
  final VoidCallback onReset;
  final VoidCallback onCopyRoomId;
  final VoidCallback onCopyGameAddress;
  final VoidCallback onCopyRelayRoot;
  final AdapterTrafficRate trafficRate;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final loc = Localization();
    final adapterStatus = session.adapterStatus;
    final gameAddress = session.displayedGameAddress;
    return Container(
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
              Icon(Icons.meeting_room_outlined, color: scheme.primary),
              const SizedBox(width: 8),
              Text(
                loc.get('current_session'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: scheme.primaryContainer.withValues(alpha: 0.36),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        loc.get('room_id'),
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                      const SizedBox(height: 3),
                      SelectableText(
                        session.roomId ?? '-',
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: loc.get('copy_room_id'),
                  onPressed: session.roomId == null ? null : onCopyRoomId,
                  icon: const Icon(Icons.copy),
                ),
              ],
            ),
          ),
          if (gameAddress != null) ...[
            const SizedBox(height: 10),
            _LocalGameConnectionSummary(
              session: session,
              gameAddress: gameAddress,
              onCopy: onCopyGameAddress,
            ),
            const SizedBox(height: 10),
            _SessionConnectionSummary(session: session),
          ],
          if (_hasParticipantSummary(session)) ...[
            const SizedBox(height: 10),
            _SessionParticipantsSummary(session: session),
          ],
          if (session.error != null) ...[
            const SizedBox(height: 10),
            _SessionErrorNotice(error: session.error!),
          ],
          if (adapterStatus?.counters != null) ...[
            const SizedBox(height: 12),
            _TrafficDetails(
              counters: adapterStatus!.counters!,
              trafficRate: trafficRate,
              adapterStatus: adapterStatus,
            ),
          ],
          const SizedBox(height: 10),
          _AdvancedDiagnosticsExpansion(
            session: session,
            health: health,
            adapterStatus: adapterStatus,
            onCopyRelayRoot: onCopyRelayRoot,
          ),
          const SizedBox(height: 10),
          Text(
            loc.get('relay_inactivity_note'),
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              FilledButton.icon(
                onPressed: canStop ? onStop : null,
                icon: const Icon(Icons.stop_circle_outlined),
                label: Text(loc.get('stop_session')),
              ),
              OutlinedButton.icon(
                onPressed: onReset,
                icon: const Icon(Icons.clear_all),
                label: Text(loc.get('reset_local_display')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _LocalGameConnectionSummary extends StatelessWidget {
  const _LocalGameConnectionSummary({
    required this.session,
    required this.gameAddress,
    required this.onCopy,
  });

  final SessionInfo session;
  final String gameAddress;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    final note = _localGameAddressNote(session);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _HighlightDatum(
          label: loc.get('local_game_connection'),
          value: gameAddress,
          icon: Icons.videogame_asset_outlined,
          onCopy: onCopy,
        ),
        const SizedBox(height: 8),
        _HelperText(text: loc.get('local_game_connection_helper')),
        if (note != null) ...[
          const SizedBox(height: 4),
          _HelperText(text: note),
        ],
      ],
    );
  }
}

class _SessionConnectionSummary extends StatelessWidget {
  const _SessionConnectionSummary({required this.session});

  final SessionInfo session;

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    final mode = session.role == 'join'
        ? loc.get('joinConnectionMode')
        : loc.get('hostConnectionMode');
    final status = _relayStatusLabel(session.status);
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            loc.get('connectionModeStatusLabel'),
            style: Theme.of(context).textTheme.labelSmall,
          ),
          const SizedBox(height: 3),
          Text(
            '$mode · $status',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ],
      ),
    );
  }
}

String? _localGameAddressNote(SessionInfo session) {
  final loc = Localization();
  if (session.secondaryIpAdvertiseStatus == 'advertised' &&
      session.advertisedAddress?.source == 'secondary_ip') {
    return session.role == 'join'
        ? loc.get('secondaryIpJoinPublishedNote')
        : loc.get('secondaryIpHostPublishedNote');
  }
  if (session.secondaryIpCapabilityStatus == 'verified' ||
      session.secondaryIpCapabilityStatus == 'advertised') {
    return session.role == 'create'
        ? loc.get('secondaryIpVerifiedHostUnusedNote')
        : loc.get('secondaryIpVerifiedUnusedNote');
  }
  return loc.get('localhostFallbackNote');
}

class _SessionErrorNotice extends StatelessWidget {
  const _SessionErrorNotice({required this.error});

  final BackendError error;

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: scheme.errorContainer.withValues(alpha: 0.28),
        border: Border.all(color: scheme.error.withValues(alpha: 0.36)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: _Datum(label: loc.get('label_error'), value: error.message),
    );
  }
}

class _SessionSummary extends StatelessWidget {
  const _SessionSummary({
    required this.session,
    required this.health,
    required this.onReset,
    required this.onCopyRoomId,
    required this.onCopyGameAddress,
    required this.onCopyRelayRoot,
    required this.trafficRate,
  });

  final SessionInfo session;
  final HealthStatus health;
  final VoidCallback onReset;
  final VoidCallback onCopyRoomId;
  final VoidCallback onCopyGameAddress;
  final VoidCallback onCopyRelayRoot;
  final AdapterTrafficRate trafficRate;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final loc = Localization();
    final adapterStatus = session.adapterStatus;
    final gameAddress = session.displayedGameAddress;
    return Container(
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
              Icon(Icons.meeting_room_outlined, color: scheme.primary),
              const SizedBox(width: 8),
              Text(
                loc.get('current_session_summary'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ],
          ),
          const SizedBox(height: 12),
          _HighlightDatum(
            label: loc.get('room_id'),
            value: session.roomId ?? '-',
            icon: Icons.meeting_room_outlined,
            onCopy: session.roomId == null ? null : onCopyRoomId,
          ),
          if (gameAddress != null) ...[
            const SizedBox(height: 10),
            _LocalGameConnectionSummary(
              session: session,
              gameAddress: gameAddress,
              onCopy: onCopyGameAddress,
            ),
            const SizedBox(height: 10),
            _SessionConnectionSummary(session: session),
          ],
          if (_hasParticipantSummary(session)) ...[
            const SizedBox(height: 10),
            _SessionParticipantsSummary(session: session),
          ],
          if (session.error != null) ...[
            const SizedBox(height: 10),
            _SessionErrorNotice(error: session.error!),
          ],
          if (adapterStatus?.counters != null) ...[
            const SizedBox(height: 12),
            _TrafficDetails(
              counters: adapterStatus!.counters!,
              trafficRate: trafficRate,
              adapterStatus: adapterStatus,
            ),
          ],
          const SizedBox(height: 10),
          _AdvancedDiagnosticsExpansion(
            session: session,
            health: health,
            adapterStatus: adapterStatus,
            onCopyRelayRoot: onCopyRelayRoot,
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              OutlinedButton.icon(
                onPressed: session.roomId == null ? null : onCopyRoomId,
                icon: const Icon(Icons.copy),
                label: Text(loc.get('copy_room_id')),
              ),
              OutlinedButton.icon(
                onPressed: onReset,
                icon: const Icon(Icons.clear_all),
                label: Text(loc.get('reset_local_display')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SessionParticipantsSummary extends StatelessWidget {
  const _SessionParticipantsSummary({required this.session});

  final SessionInfo session;

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    final players = _playersValue(session);
    final participants = session.participants;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (players != null)
          _Datum(label: loc.get('playersLabel'), value: players),
        if (players != null) const SizedBox(height: 12),
        Text(
          loc.get('participantsLabel'),
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 8),
        if (participants.isEmpty)
          _HelperText(text: loc.get('noParticipantsLabel'))
        else
          Column(
            children: participants
                .map(
                  (participant) => _ParticipantRow(
                    participant: participant,
                    currentPlayerId: session.playerId,
                    hostPlayerId: session.hostPlayerId,
                  ),
                )
                .toList(growable: false),
          ),
      ],
    );
  }
}

class _AdvancedDiagnosticsExpansion extends StatelessWidget {
  const _AdvancedDiagnosticsExpansion({
    required this.session,
    required this.health,
    required this.adapterStatus,
    required this.onCopyRelayRoot,
  });

  final SessionInfo session;
  final HealthStatus health;
  final AdapterStatus? adapterStatus;
  final VoidCallback onCopyRelayRoot;

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    final peerEndpoint = _peerEndpointValue(session);
    final relayTarget = _relayTargetValue(session);
    return Material(
      color: Colors.transparent,
      child: ExpansionTile(
        initiallyExpanded: false,
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(top: 8, bottom: 8),
        title: Text(loc.get('advanced_diagnostics_title')),
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _Datum(label: loc.get('label_role'), value: session.role),
              _Datum(label: loc.get('label_status'), value: session.status),
              _Datum(
                label: loc.get('label_relay_status'),
                value: _relayStatusLabel(session.status),
              ),
              _Datum(
                label: loc.get('label_backend_health'),
                value: _backendHealthLabel(health),
              ),
              if (session.error != null)
                _Datum(
                  label: loc.get('label_error'),
                  value: session.error!.message,
                ),
              if (session.protocolVersion != null)
                _Datum(
                  label: loc.get('protocolVersionLabel'),
                  value: _protocolLabel(session.protocolVersion!),
                ),
              if (session.maxPlayers != null)
                _Datum(
                  label: loc.get('maxPlayersLabel'),
                  value: session.maxPlayers.toString(),
                ),
              if (session.participantCount != null)
                _Datum(
                  label: loc.get('participantCountLabel'),
                  value: session.participantCount.toString(),
                ),
              _Datum(
                label: loc.get('roomReadyLabel'),
                value: _yesNo(session.roomReady),
              ),
              _Datum(
                label: loc.get('roomClosedLabel'),
                value: _yesNo(session.roomClosed),
              ),
              _Datum(
                label: loc.get('relayReadyLabel'),
                value: _yesNo(session.relayReady),
              ),
              if (session.lastRoomEvent != null)
                _Datum(
                  label: loc.get('lastRoomEventLabel'),
                  value: session.lastRoomEvent!,
                ),
              _Datum(
                label: loc.get('peerEndpointLabel'),
                value: peerEndpoint ?? loc.get('peerEndpointUnavailable'),
              ),
              if (relayTarget != null)
                _Datum(label: loc.get('relayTargetLabel'), value: relayTarget),
            ],
          ),
          if (_hasSecondaryIpInfo(session)) ...[
            const SizedBox(height: 10),
            _SecondaryIpDetails(session: session),
          ],
          if (adapterStatus != null) ...[
            const SizedBox(height: 10),
            _AdapterStatusDetails(
              session: session,
              adapterStatus: adapterStatus!,
              trafficRate: AdapterTrafficRate.zero,
              onCopyRelayRoot: onCopyRelayRoot,
              showTraffic: false,
            ),
          ],
          const SizedBox(height: 8),
          _HelperText(text: loc.get('relay_credential_hidden_note')),
        ],
      ),
    );
  }
}

class _ParticipantRow extends StatelessWidget {
  const _ParticipantRow({
    required this.participant,
    required this.currentPlayerId,
    required this.hostPlayerId,
  });

  final ParticipantDto participant;
  final String? currentPlayerId;
  final String? hostPlayerId;

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    final scheme = Theme.of(context).colorScheme;
    final isHost = participant.isHost || participant.playerId == hostPlayerId;
    final isCurrent =
        currentPlayerId != null && participant.playerId == currentPlayerId;
    final title = participant.playerName.isNotEmpty
        ? participant.playerName
        : '-';
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(title, style: Theme.of(context).textTheme.bodyMedium),
          if (isHost)
            Chip(
              label: Text(loc.get('hostLabel')),
              visualDensity: VisualDensity.compact,
            ),
          if (isCurrent)
            Chip(
              label: Text(loc.get('youLabel')),
              visualDensity: VisualDensity.compact,
            ),
        ],
      ),
    );
  }
}

class _SecondaryIpDetails extends StatelessWidget {
  const _SecondaryIpDetails({required this.session});

  final SessionInfo session;

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    final interfaceValue = _secondaryIpInterfaceValue(session);
    final capabilityAddress =
        session.secondaryIpCapabilityAddress ??
        session.secondaryIpBindAddress ??
        '-';
    final gameTarget =
        _adapterTargetAddress(session.adapterStatus) ??
        (session.gameServerPort == null
            ? '-'
            : '${session.gameServerHost}:${session.gameServerPort}');
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        _Datum(
          label: loc.get('backendAdminLabel'),
          value: _yesNo(session.backendAdmin),
        ),
        _Datum(
          label: loc.get('secondaryIpBindStatusLabel'),
          value: _secondaryIpBindStatusLabel(session),
        ),
        _Datum(
          label: loc.get('secondaryIpAddressLabel'),
          value: capabilityAddress,
        ),
        _Datum(
          label: loc.get('secondaryIpTargetInterfaceLabel'),
          value: interfaceValue,
        ),
        if (session.secondaryIpBindAddress != null)
          _Datum(
            label: loc.get('secondaryIpBindAddressLabel'),
            value: session.secondaryIpBindAddress!,
          ),
        _Datum(
          label: loc.get('adapterBindModeLabel'),
          value: session.adapterBindMode,
        ),
        _Datum(label: loc.get('gameTargetAddressLabel'), value: gameTarget),
        _Datum(
          label: loc.get('secondaryIpGameAddressModeLabel'),
          value: _secondaryIpAdvertiseStatusLabel(session),
        ),
        if (session.secondaryIpAdvertiseReason?.isNotEmpty ?? false)
          _Datum(
            label: loc.get('secondaryIpGameAddressReasonLabel'),
            value: session.secondaryIpAdvertiseReason!,
          ),
        if (session.secondaryIpWarning != null &&
            session.secondaryIpWarning!.isNotEmpty &&
            session.secondaryIpWarning != session.secondaryIpAdvertiseReason)
          _Datum(
            label: loc.get('secondaryIpWarningLabel'),
            value: session.secondaryIpWarning!,
          ),
      ],
    );
  }
}

String _secondaryIpBindStatusLabel(SessionInfo session) {
  final loc = Localization();
  switch (session.secondaryIpCapabilityStatus) {
    case 'advertised':
      return loc.get('secondaryIpAssigned');
    case 'verified':
      return loc.get('secondaryIpVerified');
    case 'failed':
      return loc.get('secondaryIpFailed');
    case 'not_applicable':
      return loc.get('secondaryIpDisabled');
    case 'unavailable':
      return loc.get('secondaryIpUnmanaged');
  }
  if (session.secondaryIpEnabled) {
    return loc.get('secondaryIpAssigned');
  }
  if (session.secondaryIpFallbackUsed ||
      (session.secondaryIpWarning?.isNotEmpty ?? false)) {
    return loc.get('secondaryIpFailed');
  }
  return loc.get('secondaryIpDisabled');
}

String _secondaryIpAdvertiseStatusLabel(SessionInfo session) {
  final loc = Localization();
  switch (session.secondaryIpAdvertiseStatus) {
    case 'advertised':
      return loc.get('secondaryIpGameAddressAdvertised');
    case 'not_supported_for_create':
      return loc.get('secondaryIpGameAddressCreateFallback');
    case 'failed':
      return loc.get('secondaryIpGameAddressFailed');
    case 'not_applicable':
      return loc.get('secondaryIpGameAddressNotApplicable');
    default:
      return loc.get('secondaryIpGameAddressLocalhostFallback');
  }
}

String _secondaryIpInterfaceValue(SessionInfo session) {
  final alias =
      session.secondaryIpCapabilityInterfaceAlias ??
      session.secondaryIpInterfaceAlias;
  final index =
      session.secondaryIpCapabilityInterfaceIndex ??
      session.secondaryIpInterfaceIndex;
  if ((alias == null || alias.isEmpty) && index == null) {
    return '-';
  }
  if (alias == null || alias.isEmpty) {
    return 'ifIndex $index';
  }
  if (index == null) {
    return alias;
  }
  return '$alias (ifIndex $index)';
}

class _AdapterStatusDetails extends StatelessWidget {
  const _AdapterStatusDetails({
    required this.session,
    required this.adapterStatus,
    required this.trafficRate,
    required this.onCopyRelayRoot,
    this.showTraffic = true,
  });

  final SessionInfo session;
  final AdapterStatus adapterStatus;
  final AdapterTrafficRate trafficRate;
  final VoidCallback onCopyRelayRoot;
  final bool showTraffic;

  @override
  Widget build(BuildContext context) {
    final counters = adapterStatus.counters;
    final loc = Localization();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            _Datum(
              label: loc.get('relay_root_host'),
              value: session.serverHost,
              onCopy: onCopyRelayRoot,
            ),
            _Datum(
              label: loc.get('relay_tcp_port'),
              value: session.serverPort.toString(),
            ),
            _Datum(
              label: loc.get('relay_udp_port'),
              value: session.serverUdpPort.toString(),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _HelperText(text: loc.get('relay_address_warning')),
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            _Datum(
              label: loc.get('label_adapter'),
              value: _adapterStatusLabel(adapterStatus),
            ),
          ],
        ),
        if (showTraffic && counters != null) ...[
          const SizedBox(height: 12),
          _TrafficDetails(
            counters: counters,
            trafficRate: trafficRate,
            adapterStatus: adapterStatus,
          ),
        ],
        if (adapterStatus.error != null) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _Datum(
                label: loc.get('label_adapter_error_code'),
                value: adapterStatus.error!.code,
              ),
              _Datum(
                label: loc.get('label_adapter_error'),
                value: adapterStatus.error!.message,
              ),
            ],
          ),
        ],
        () {
          final diag = adapterStatus.payloadDiagnostics;
          final rulesList = diag != null ? diag['rules'] : null;
          final List<Map<String, Object?>> rules = [];
          if (rulesList is List) {
            for (final item in rulesList) {
              if (item is Map) {
                rules.add(item.map((k, v) => MapEntry(k.toString(), v)));
              }
            }
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 12),
              ExpansionTile(
                title: Text(loc.get('adapterDiagnosticsTitle')),
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: 4,
                      horizontal: 8,
                    ),
                    child: Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        _Datum(
                          label: loc.get('label_session_id'),
                          value: session.sessionId,
                        ),
                        if (session.advertisedAddress != null) ...[
                          _Datum(
                            label: 'Address source',
                            value: session.advertisedAddress!.source,
                          ),
                          _Datum(
                            label: 'Bind verified',
                            value: _yesNo(
                              session.advertisedAddress!.bindVerified,
                            ),
                          ),
                          _Datum(
                            label: 'Confidence',
                            value: session.advertisedAddress!.confidence,
                          ),
                          if (session.advertisedAddress!.reason != null)
                            _Datum(
                              label: 'Reason',
                              value: session.advertisedAddress!.reason!,
                            ),
                        ],
                        if (adapterStatus.startedRuleIds.isNotEmpty)
                          _Datum(
                            label: 'started_rule_ids',
                            value: adapterStatus.startedRuleIds.join(', '),
                          ),
                        if (adapterStatus.diagnosticsLastError != null)
                          _Datum(
                            label: 'last_error',
                            value: adapterStatus.diagnosticsLastError!,
                          ),
                      ],
                    ),
                  ),
                  ...rules.map((rule) {
                    final id = rule['id'] as String? ?? '-';
                    final kind = rule['kind'] as String? ?? '-';
                    final running = rule['running'] as bool? ?? false;
                    final bindHost =
                        rule['local_bind_host'] as String? ??
                        rule['bind_host'] ??
                        '-';
                    final bindPort =
                        rule['local_bind_port'] as int? ??
                        rule['bind_port'] as int? ??
                        0;
                    final targetHost =
                        rule['remote_target_host'] as String? ??
                        rule['target_host'] ??
                        '-';
                    final targetPort =
                        rule['remote_target_port'] as int? ??
                        rule['target_port'] as int? ??
                        0;
                    final stats = rule['stats'] as Map?;
                    final packetsFromGame = stats != null
                        ? stats['packets_from_game']
                        : null;
                    final packetsToTransport = stats != null
                        ? stats['packets_to_transport']
                        : null;
                    final packetsFromTransport = stats != null
                        ? stats['packets_from_transport']
                        : null;
                    final packetsToGame = stats != null
                        ? stats['packets_to_game']
                        : null;
                    final bindResult = rule['bind_result'] as Map?;
                    final bindStatus =
                        bindResult?['status'] ??
                        (running ? 'bound' : 'not_running');
                    final lastError =
                        rule['last_error'] ?? stats?['last_error'];

                    return Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 4,
                        horizontal: 8,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                running
                                    ? Icons.check_circle_outline
                                    : Icons.error_outline,
                                color: running ? Colors.green : Colors.red,
                                size: 16,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '$id ($kind)',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Padding(
                            padding: const EdgeInsets.only(left: 24),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Bind: $bindHost:$bindPort ($bindStatus)',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurfaceVariant,
                                  ),
                                ),
                                if (targetPort > 0)
                                  Text(
                                    'Target: $targetHost:$targetPort',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                if (packetsFromGame != null ||
                                    packetsFromTransport != null)
                                  Text(
                                    'Counters: ${packetsFromGame ?? 0}/${packetsToTransport ?? 0}/${packetsFromTransport ?? 0}/${packetsToGame ?? 0}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                if (lastError is String && lastError.isNotEmpty)
                                  Text(
                                    'Last error: $lastError',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.error,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const Divider(),
                        ],
                      ),
                    );
                  }),
                ],
              ),
            ],
          );
        }(),
      ],
    );
  }
}

class _TrafficDetails extends StatelessWidget {
  const _TrafficDetails({
    required this.counters,
    required this.trafficRate,
    required this.adapterStatus,
  });

  final AdapterCounters counters;
  final AdapterTrafficRate trafficRate;
  final AdapterStatus adapterStatus;

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    final isBundle = adapterStatus.adapterType == 'bundle';

    if (isBundle) {
      return _BundleTrafficDetails(
        counters: counters,
        trafficRate: trafficRate,
        adapterStatus: adapterStatus,
      );
    }

    final hasTraffic =
        counters.packetsFromGame > 0 || counters.packetsFromTransport > 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          loc.get('realtime_traffic'),
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            _Datum(
              label: loc.get('label_game_to_relay'),
              value: _formatTrafficRate(
                trafficRate.gameToRelayPacketsPerSecond,
                trafficRate.gameToRelayKilobytesPerSecond,
              ),
            ),
            _Datum(
              label: loc.get('label_relay_to_game'),
              value: _formatTrafficRate(
                trafficRate.relayToGamePacketsPerSecond,
                trafficRate.relayToGameKilobytesPerSecond,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          loc.get('cumulative_packets'),
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            _Datum(
              label: loc.get('label_game_to_relay'),
              value: counters.packetsFromGame.toString(),
            ),
            _Datum(
              label: loc.get('label_relay_to_game'),
              value: counters.packetsFromTransport.toString(),
            ),
            _Datum(
              label: loc.get('label_game_to_transport'),
              value:
                  '${counters.packetsFromGame}/${counters.packetsToTransport}',
            ),
            _Datum(
              label: loc.get('label_transport_to_game'),
              value:
                  '${counters.packetsFromTransport}/${counters.packetsToGame}',
            ),
          ],
        ),
        if (!hasTraffic) ...[
          const SizedBox(height: 8),
          _HelperText(text: loc.get('no_game_traffic')),
        ],
      ],
    );
  }
}

class _BundleTrafficDetails extends StatelessWidget {
  const _BundleTrafficDetails({
    required this.counters,
    required this.trafficRate,
    required this.adapterStatus,
  });

  final AdapterCounters counters;
  final AdapterTrafficRate trafficRate;
  final AdapterStatus adapterStatus;

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    final tcpRelayCounters = adapterStatus.getRuleCounters('tcp_relay');
    final udpRawCounters = adapterStatus.getRuleCounters('udp_raw_bridge');
    final broadcastCounters = adapterStatus.getRuleCounters(
      'udp_broadcast_forward',
    );

    final tcpRunning = adapterStatus.isRuleRunning('tcp_relay');
    final udpRunning = adapterStatus.isRuleRunning('udp_raw_bridge');
    final broadcastRunning = adapterStatus.isRuleRunning(
      'udp_broadcast_forward',
    );

    // Use rule-level counters if available, fallback to top-level
    final hasTcpTraffic =
        tcpRelayCounters != null &&
        (tcpRelayCounters.packetsFromGame > 0 ||
            tcpRelayCounters.packetsFromTransport > 0);
    final hasUdpTraffic =
        udpRawCounters != null &&
        (udpRawCounters.packetsFromGame > 0 ||
            udpRawCounters.packetsFromTransport > 0);
    final hasBroadcastTraffic =
        broadcastCounters != null &&
        (broadcastCounters.packetsFromGame > 0 ||
            broadcastCounters.packetsFromTransport > 0);

    final hasAnyGameplayTraffic =
        hasTcpTraffic ||
        hasUdpTraffic ||
        (counters.packetsFromGame > 0 || counters.packetsFromTransport > 0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          loc.get('gameplay_traffic'),
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 8),

        // TCP gameplay
        if (tcpRelayCounters != null || tcpRunning) ...[
          KeyedSubtree(
            key: const Key('bundle-tcp-gameplay-section'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  loc.get('tcp_gameplay'),
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                const SizedBox(height: 4),
                if (tcpRelayCounters != null && hasTcpTraffic)
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      _Datum(
                        label: loc.get('label_game_to_relay'),
                        value: tcpRelayCounters.packetsFromGame.toString(),
                      ),
                      _Datum(
                        label: loc.get('label_relay_to_game'),
                        value: tcpRelayCounters.packetsFromTransport.toString(),
                      ),
                    ],
                  )
                else if (tcpRunning)
                  _HelperText(
                    text: '${loc.get('tcp_gameplay_status')}: running / ready',
                  )
                else
                  _HelperText(
                    text: '${loc.get('tcp_gameplay_status')}: no traffic',
                  ),
              ],
            ),
          ),
          const SizedBox(height: 10),
        ],

        // UDP gameplay
        if (udpRawCounters != null || udpRunning) ...[
          KeyedSubtree(
            key: const Key('bundle-udp-gameplay-section'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  loc.get('udp_gameplay'),
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                const SizedBox(height: 2),
                Text(
                  loc.get('raw_udp_gameplay'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 4),
                if (udpRawCounters != null && hasUdpTraffic)
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      _Datum(
                        label: loc.get('label_game_to_relay'),
                        value: udpRawCounters.packetsFromGame.toString(),
                      ),
                      _Datum(
                        label: loc.get('label_relay_to_game'),
                        value: udpRawCounters.packetsFromTransport.toString(),
                      ),
                    ],
                  )
                else if (udpRunning)
                  _HelperText(
                    text: '${loc.get('udp_gameplay_status')}: running / ready',
                  )
                else
                  _HelperText(
                    text: '${loc.get('udp_gameplay_status')}: no traffic',
                  ),
              ],
            ),
          ),
          const SizedBox(height: 10),
        ],

        // Top-level gameplay total (only if rule counters aren't showing everything)
        if (counters.packetsFromGame > 0 ||
            counters.packetsFromTransport > 0) ...[
          Text(
            loc.get('realtime_traffic'),
            style: Theme.of(context).textTheme.labelLarge,
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _Datum(
                label: loc.get('label_game_to_relay'),
                value: _formatTrafficRate(
                  trafficRate.gameToRelayPacketsPerSecond,
                  trafficRate.gameToRelayKilobytesPerSecond,
                ),
              ),
              _Datum(
                label: loc.get('label_relay_to_game'),
                value: _formatTrafficRate(
                  trafficRate.relayToGamePacketsPerSecond,
                  trafficRate.relayToGameKilobytesPerSecond,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
        ],

        // LAN discovery helper
        if (broadcastCounters != null || broadcastRunning) ...[
          const Divider(),
          const SizedBox(height: 8),
          KeyedSubtree(
            key: const Key('bundle-discovery-helper-section'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  loc.get('discovery_helper_traffic'),
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 8),
                if (broadcastCounters != null && hasBroadcastTraffic)
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      _Datum(
                        label: loc.get('label_game_to_relay'),
                        value: broadcastCounters.packetsFromGame.toString(),
                      ),
                      _Datum(
                        label: loc.get('label_relay_to_game'),
                        value: broadcastCounters.packetsFromTransport
                            .toString(),
                      ),
                    ],
                  )
                else
                  _HelperText(
                    text:
                        'LAN discovery: ${broadcastRunning ? "running" : "stopped"}',
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],

        if (!hasAnyGameplayTraffic) ...[
          _HelperText(text: loc.get('no_game_traffic')),
        ],
      ],
    );
  }
}

String _formatTrafficRate(double packetsPerSecond, double? kilobytesPerSecond) {
  final packets = packetsPerSecond.isFinite ? packetsPerSecond : 0;
  final packetText = '${packets.toStringAsFixed(0)} pkt/s';
  if (kilobytesPerSecond == null || !kilobytesPerSecond.isFinite) {
    return packetText;
  }
  return '$packetText, ${kilobytesPerSecond.toStringAsFixed(1)} KB/s';
}

String _formatLastSeenAge(num seconds) {
  final safeSeconds = seconds < 0 ? 0 : seconds;
  if (safeSeconds < 10) {
    return '${safeSeconds.toStringAsFixed(1)}s ago';
  }
  return '${safeSeconds.round()}s ago';
}

bool _hasParticipantSummary(SessionInfo session) {
  return _playersValue(session) != null || session.participants.isNotEmpty;
}

bool _hasSecondaryIpInfo(SessionInfo session) {
  return session.secondaryIpEnabled ||
      session.secondaryIpFallbackUsed ||
      (session.secondaryIpCapabilityStatus.isNotEmpty &&
          session.secondaryIpCapabilityStatus != 'unavailable') ||
      session.secondaryIpCapabilityReason != null ||
      (session.secondaryIpWarning != null &&
          session.secondaryIpWarning!.isNotEmpty);
}

String _protocolLabel(int version) {
  final loc = Localization();
  if (version == 2) {
    return 'v2 ${loc.get('relayOnlyLabel')}';
  }
  return 'v$version';
}

String? _playersValue(SessionInfo session) {
  final count = session.participantCount ?? session.participants.length;
  final maxPlayers = session.maxPlayers;
  if (count == 0 && maxPlayers == null) return null;
  if (maxPlayers == null) return '$count';
  return '$count / $maxPlayers';
}

String? _relayTargetValue(SessionInfo session) {
  final host = session.relayTargetHost;
  final port = session.relayTargetPort;
  if (host == null || host.isEmpty || port == null || port <= 0) {
    return null;
  }
  return '$host:$port';
}

String? _peerEndpointValue(SessionInfo session) {
  final host = session.peerEndpointHost;
  final port = session.peerEndpointPort;
  if (host != null && host.isNotEmpty && port != null && port > 0) {
    return '$host:$port';
  }
  return session.adapterStatus?.peerEndpointAddress;
}

String _yesNo(bool value) {
  return Localization().get(value ? 'yesLabel' : 'noLabel');
}

class _HighlightDatum extends StatelessWidget {
  const _HighlightDatum({
    required this.label,
    required this.value,
    required this.icon,
    this.onCopy,
  });

  final String label;
  final String value;
  final IconData icon;
  final VoidCallback? onCopy;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 220,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: 0.28),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.36)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: scheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: Theme.of(context).textTheme.labelMedium),
                const SizedBox(height: 3),
                SelectableText(
                  value,
                  maxLines: 1,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ],
            ),
          ),
          if (onCopy != null)
            IconButton(
              tooltip: Localization().get('copy'),
              onPressed: onCopy,
              icon: const Icon(Icons.copy),
              visualDensity: VisualDensity.compact,
            ),
        ],
      ),
    );
  }
}

class _HelperText extends StatelessWidget {
  const _HelperText({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Text(
      text,
      style: Theme.of(
        context,
      ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
    );
  }
}

class _LanDiscoverySection extends StatelessWidget {
  const _LanDiscoverySection({
    required this.status,
    required this.peers,
    required this.backendOnline,
    required this.busy,
    required this.onStart,
    required this.onStop,
    required this.onRefreshPeers,
  });

  final LanDiscoveryStatus status;
  final List<LanPeerDto> peers;
  final bool backendOnline;
  final bool busy;
  final VoidCallback onStart;
  final VoidCallback onStop;
  final VoidCallback onRefreshPeers;

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    final running = status.running;
    return Material(
      color: Colors.transparent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      loc.get('lan_discovery_title'),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 4),
                    _HelperText(text: loc.get('lan_discovery_note')),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Chip(
                avatar: Icon(
                  Icons.circle,
                  size: 10,
                  color: running ? Colors.teal : Colors.redAccent,
                ),
                label: Text(
                  running
                      ? loc.get('lan_discovery_running')
                      : loc.get('lan_discovery_stopped'),
                ),
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _Datum(
                label: loc.get('label_status'),
                value: running
                    ? loc.get('lan_discovery_running')
                    : loc.get('lan_discovery_stopped'),
              ),
              if (running && (status.peerId?.isNotEmpty ?? false))
                _Datum(
                  label: loc.get('lan_discovery_local_peer_id'),
                  value: status.peerId!,
                ),
              _Datum(
                label: loc.get('lan_discovery_instance_name'),
                value: status.instanceName.isEmpty ? '-' : status.instanceName,
              ),
              _Datum(
                label: loc.get('lan_discovery_service_port'),
                value: status.servicePort > 0 ? '${status.servicePort}' : '-',
              ),
              _Datum(
                label: loc.get('lan_discovery_broadcast_port'),
                value: status.broadcastPort > 0
                    ? '${status.broadcastPort}'
                    : '-',
              ),
              _Datum(
                label: loc.get('lan_discovery_peer_count'),
                value: '${status.peerCount}',
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              FilledButton.icon(
                onPressed: backendOnline && !busy && !running ? onStart : null,
                icon: const Icon(Icons.wifi_tethering),
                label: Text(
                  loc.get('lan_discovery_start'),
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
              OutlinedButton.icon(
                onPressed: backendOnline && !busy && running ? onStop : null,
                icon: const Icon(Icons.stop_circle_outlined),
                label: Text(
                  loc.get('lan_discovery_stop'),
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
              OutlinedButton.icon(
                onPressed: backendOnline && !busy ? onRefreshPeers : null,
                icon: const Icon(Icons.sync),
                label: Text(
                  loc.get('lan_discovery_refresh_peers'),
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
            ],
          ),
          const SizedBox(height: 12),
          Text(
            loc.get('lan_discovery_peers'),
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 8),
          if (peers.isEmpty)
            _HelperText(text: loc.get('lan_discovery_no_peers'))
          else
            Column(
              children: peers
                  .map((peer) => _LanPeerRow(peer: peer))
                  .toList(growable: false),
            ),
        ],
      ),
    );
  }
}

class _LanPeerRow extends StatelessWidget {
  const _LanPeerRow({required this.peer});

  final LanPeerDto peer;

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    final scheme = Theme.of(context).colorScheme;
    final title = peer.name.isEmpty ? peer.host : peer.name;
    final address = '${peer.host}:${peer.port}';
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 6),
          Wrap(
            spacing: 10,
            runSpacing: 6,
            children: [
              Text(address),
              Text('${loc.get('version')}: ${peer.version}'),
              Text(
                '${loc.get('lan_discovery_last_seen')}: '
                '${_formatLastSeenAge(peer.lastSeenAgeSeconds)}',
              ),
            ],
          ),
          if (peer.peerId.isNotEmpty) ...[
            const SizedBox(height: 6),
            SelectableText(
              'peer_id: ${peer.peerId}',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }
}

class _LogsDetailsSection extends StatelessWidget {
  const _LogsDetailsSection({
    required this.health,
    required this.canReadSession,
    required this.onRefreshStatus,
    required this.onLoadLogs,
    required this.events,
  });

  final HealthStatus health;
  final bool canReadSession;
  final VoidCallback onRefreshStatus;
  final VoidCallback onLoadLogs;
  final List<SessionEvent> events;

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    return Material(
      color: Colors.transparent,
      child: ExpansionTile(
        initiallyExpanded: false,
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(top: 8, bottom: 8),
        title: Text(loc.get('logs_details')),
        subtitle: Text(loc.get('logs_details_subtitle')),
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _Datum(
                label: loc.get('label_backend_health'),
                value: health.isOnline
                    ? '${health.backend} / ${health.mode}'
                    : loc.get('backend_health_offline'),
              ),
              _Datum(
                label: loc.get('backendAdminLabel'),
                value: _yesNo(health.backendAdmin),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              OutlinedButton.icon(
                onPressed: canReadSession ? onRefreshStatus : null,
                icon: const Icon(Icons.sync),
                label: Text(loc.get('refresh_status')),
              ),
              OutlinedButton.icon(
                onPressed: canReadSession ? onLoadLogs : null,
                icon: const Icon(Icons.receipt_long),
                label: Text(loc.get('load_logs')),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _LogList(events: events),
        ],
      ),
    );
  }
}

class _PidPortDetectionSection extends StatelessWidget {
  const _PidPortDetectionSection({
    required this.pidController,
    required this.candidates,
    required this.selectedCandidate,
    required this.hint,
    required this.controlsEnabled,
    required this.onScan,
    required this.onSelected,
    required this.onApply,
  });

  final TextEditingController pidController;
  final List<ProcessPortCandidate> candidates;
  final ProcessPortCandidate? selectedCandidate;
  final String? hint;
  final bool controlsEnabled;
  final VoidCallback onScan;
  final ValueChanged<ProcessPortCandidate> onSelected;
  final VoidCallback onApply;

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            loc.get('pid_port_title'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Text(
            loc.get('pid_port_note'),
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 180,
                child: _Field(
                  controller: pidController,
                  label: loc.get('pid_port_pid'),
                  number: true,
                  enabled: controlsEnabled,
                ),
              ),
              FilledButton.icon(
                onPressed: controlsEnabled ? onScan : null,
                icon: const Icon(Icons.search),
                label: Text(loc.get('pid_port_scan')),
              ),
              OutlinedButton.icon(
                onPressed: controlsEnabled && selectedCandidate != null
                    ? onApply
                    : null,
                icon: const Icon(Icons.check),
                label: Text(loc.get('pid_port_apply')),
              ),
            ],
          ),
          if (candidates.isNotEmpty) ...[
            const SizedBox(height: 12),
            ...candidates.map(
              (candidate) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: InkWell(
                  onTap: controlsEnabled ? () => onSelected(candidate) : null,
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: identical(candidate, selectedCandidate)
                            ? scheme.primary
                            : scheme.outlineVariant,
                      ),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          identical(candidate, selectedCandidate)
                              ? Icons.radio_button_checked
                              : Icons.radio_button_off,
                          color: identical(candidate, selectedCandidate)
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${candidate.protocol.toUpperCase()} '
                                '${candidate.localAddress}:${candidate.localPort}',
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                              const SizedBox(height: 3),
                              Text(
                                [
                                  if (candidate.state != null) candidate.state!,
                                  candidate.confidence,
                                ].join(' / '),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                candidate.reason,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
          if (hint != null) ...[
            const SizedBox(height: 8),
            Text(
              hint!,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: scheme.primary),
            ),
          ],
        ],
      ),
    );
  }
}

class _AdvancedBackendSettingsSection extends StatelessWidget {
  const _AdvancedBackendSettingsSection({
    required this.backendHostController,
    required this.backendPortController,
    required this.serverHostController,
    required this.serverPortController,
    required this.serverUdpPortController,
    required this.gameServerHostController,
    required this.gameServerPortController,
    required this.adapterTargetHostController,
    required this.adapterMode,
    required this.onAdapterModeChanged,
    required this.controlsEnabled,
  });

  final TextEditingController backendHostController;
  final TextEditingController backendPortController;
  final TextEditingController serverHostController;
  final TextEditingController serverPortController;
  final TextEditingController serverUdpPortController;
  final TextEditingController gameServerHostController;
  final TextEditingController gameServerPortController;
  final TextEditingController adapterTargetHostController;
  final _AdapterMode adapterMode;
  final ValueChanged<_AdapterMode> onAdapterModeChanged;
  final bool controlsEnabled;

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    return Material(
      color: Colors.transparent,
      child: ExpansionTile(
        initiallyExpanded: false,
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(top: 8, bottom: 8),
        title: Text(loc.get('advanced_backend_settings')),
        subtitle: Text(
          '${loc.get('advanced_backend_settings_subtitle')} ${loc.get('relay_inactivity_note')}',
        ),
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              SizedBox(
                width: 190,
                child: _Field(
                  controller: backendHostController,
                  label: loc.get('backend_http_host'),
                  enabled: false,
                ),
              ),
              SizedBox(
                width: 150,
                child: _Field(
                  controller: backendPortController,
                  label: loc.get('backend_http_port'),
                  number: true,
                  enabled: false,
                ),
              ),
              SizedBox(
                width: 260,
                child: _Field(
                  controller: serverHostController,
                  label: loc.get('relay_root_host'),
                  helperText: loc.get('default_relay_host'),
                  enabled: controlsEnabled,
                ),
              ),
              SizedBox(
                width: 130,
                child: _Field(
                  controller: serverPortController,
                  label: loc.get('relay_tcp_port'),
                  number: true,
                  helperText: loc.get('default_port_9000'),
                  enabled: controlsEnabled,
                ),
              ),
              SizedBox(
                width: 130,
                child: _Field(
                  controller: serverUdpPortController,
                  label: loc.get('relay_udp_port'),
                  number: true,
                  helperText: loc.get('default_port_9001'),
                  enabled: controlsEnabled,
                ),
              ),
              SizedBox(
                width: 210,
                child: _Field(
                  controller: gameServerHostController,
                  label: loc.get('game_bind_host'),
                  helperText: loc.get('default_host_127'),
                  enabled: controlsEnabled,
                ),
              ),
              SizedBox(
                width: 170,
                child: _Field(
                  key: const Key('advanced-game-port-field'),
                  controller: gameServerPortController,
                  label: loc.get('game_bind_port'),
                  number: true,
                  helperText: loc.get('game_server_port_hint'),
                  enabled: controlsEnabled,
                ),
              ),
              SizedBox(
                width: 210,
                child: DropdownButtonFormField<_AdapterMode>(
                  key: ValueKey(adapterMode),
                  initialValue: adapterMode,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: loc.get('adapter_mode'),
                    isDense: true,
                    border: const OutlineInputBorder(),
                  ),
                  items: [
                    DropdownMenuItem<_AdapterMode>(
                      value: _AdapterMode.bundle,
                      child: Text(loc.get('adapter_bundle')),
                    ),
                    DropdownMenuItem<_AdapterMode>(
                      value: _AdapterMode.udpOnly,
                      child: Text(loc.get('adapter_udp_only')),
                    ),
                    DropdownMenuItem<_AdapterMode>(
                      value: _AdapterMode.tcpOnly,
                      child: Text(loc.get('adapter_tcp_only')),
                    ),
                  ],
                  onChanged: controlsEnabled
                      ? (mode) {
                          if (mode != null) {
                            onAdapterModeChanged(mode);
                          }
                        }
                      : null,
                ),
              ),
              if (adapterMode == _AdapterMode.tcpOnly)
                SizedBox(
                  width: 430,
                  child: _HelperText(text: loc.get('adapter_tcp_only_helper')),
                ),
              if (adapterMode == _AdapterMode.bundle)
                SizedBox(
                  width: 430,
                  child: _HelperText(text: loc.get('adapter_bundle_helper')),
                ),
              SizedBox(
                width: 210,
                child: _Field(
                  controller: adapterTargetHostController,
                  label: loc.get('adapter_target_host'),
                  helperText: loc.get('default_host_127'),
                  enabled: controlsEnabled,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

String _backendHealthLabel(HealthStatus health) {
  final loc = Localization();
  if (!health.isOnline) {
    return loc.get('backend_health_offline');
  }
  if (health.isFakeMode) {
    return loc.get('backend_health_online_fake');
  }
  return loc
      .get('backend_health_online_mode')
      .replaceAll('{mode}', health.mode);
}

String _relayStatusLabel(String status) {
  final loc = Localization();
  return switch (status) {
    'relay_ready' => loc.get('relay_ready'),
    'running' => loc.get('relay_running'),
    'failed' => loc.get('relay_failed'),
    'stopped' => loc.get('relay_stopped'),
    'starting' ||
    'room_created' ||
    'room_joined' ||
    'room_ready' => loc.get('relay_waiting'),
    _ => loc.get('relay_not_ready'),
  };
}

String _adapterStatusLabel(AdapterStatus status) {
  final loc = Localization();
  if (!status.enabled) return loc.get('adapter_disabled');
  return switch (status.status) {
    'ready' => loc.get('adapter_ready'),
    'error' => loc.get('adapter_error'),
    'stopped' => loc.get('adapter_stopped_configured'),
    'disabled' => loc.get('adapter_disabled'),
    _ => status.status.isEmpty ? loc.get('adapter_unknown') : status.status,
  };
}

String? _adapterTargetAddress(AdapterStatus? status) {
  final targetHost = status?.targetHost;
  final targetPort = status?.targetPort;
  if (targetHost == null || targetPort == null || targetPort <= 0) {
    return null;
  }
  return '$targetHost:$targetPort';
}

bool _sessionStatusNeedsPolling(String status) {
  return switch (status) {
    'starting' ||
    'room_created' ||
    'room_joined' ||
    'room_ready' ||
    'relay_ready' ||
    'running' => true,
    _ => false,
  };
}

String? _confirmedRoomIdFromEvents(List<SessionEvent> events) {
  String? roomId;
  for (final event in events) {
    if (event.type != 'room_created' && event.type != 'room_joined') {
      continue;
    }
    final value = event.data['room_id'];
    if (value == null) continue;
    final candidate = value.toString().trim();
    if (candidate.isNotEmpty) {
      roomId = candidate;
    }
  }
  return roomId;
}

bool _hasConfirmedCreateRoom(List<SessionEvent> events) {
  return events.any(
    (event) =>
        event.type == 'room_created' &&
        (event.data['room_id']?.toString().trim().isNotEmpty ?? false),
  );
}

String? _statusFromEvents(List<SessionEvent> events) {
  String? status;
  for (final event in events) {
    status = switch (event.type) {
      'session_starting' => 'starting',
      'room_created' => 'room_created',
      'room_joined' => 'room_joined',
      'room_ready' => 'room_ready',
      'room_closed' => 'closed',
      'relay_ready' => 'relay_ready',
      'session_running' => 'running',
      'session_stopping' => 'stopping',
      'session_stopped' => 'stopped',
      'session_failed' => 'failed',
      _ => status,
    };
  }
  return status;
}

String _preferredStatus(String status, String? eventStatus) {
  if (eventStatus == null) return status;
  if (_statusRank(eventStatus) >= _statusRank(status)) {
    return eventStatus;
  }
  return status;
}

int _statusRank(String status) {
  return switch (status) {
    'idle' => 0,
    'starting' => 1,
    'room_created' || 'room_joined' => 2,
    'relay_ready' => 3,
    'running' => 4,
    'stopping' => 5,
    'stopped' || 'failed' => 6,
    _ => -1,
  };
}

// =============================================================================
// Leaf widgets
// =============================================================================

class _Field extends StatelessWidget {
  const _Field({
    super.key,
    required this.controller,
    required this.label,
    this.number = false,
    this.helperText,
    this.hintText,
    this.enabled = true,
  });

  final TextEditingController controller;
  final String label;
  final bool number;
  final String? helperText;
  final String? hintText;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      enabled: enabled,
      keyboardType: number ? TextInputType.number : TextInputType.text,
      decoration: InputDecoration(
        labelText: label,
        hintText: hintText,
        helperText: helperText,
        isDense: true,
        border: const OutlineInputBorder(),
      ),
    );
  }
}

class _HealthBadge extends StatelessWidget {
  const _HealthBadge({required this.health, this.waitingForBackend = false});

  final HealthStatus health;
  final bool waitingForBackend;

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    final Color color;
    final String label;
    if (waitingForBackend) {
      color = Colors.orange;
      label = loc.get('status_reconnecting');
    } else {
      color = health.isOnline ? Colors.teal : Colors.redAccent;
      label = _backendHealthLabel(health);
    }
    return Chip(
      avatar: Icon(Icons.circle, size: 10, color: color),
      label: Text(label),
      visualDensity: VisualDensity.compact,
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.error});

  final BackendError error;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final loc = Localization();
    final message = loc.get(error.message);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.errorContainer.withValues(alpha: 0.42),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        '${error.code}: $message',
        style: TextStyle(color: scheme.onErrorContainer),
      ),
    );
  }
}

class _Datum extends StatelessWidget {
  const _Datum({required this.label, required this.value, this.onCopy});

  final String label;
  final String value;
  final VoidCallback? onCopy;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 190,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: Theme.of(context).textTheme.labelMedium),
                const SizedBox(height: 3),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ],
            ),
          ),
          if (onCopy != null)
            IconButton(
              tooltip: Localization().get('copy'),
              onPressed: onCopy,
              icon: const Icon(Icons.copy),
              visualDensity: VisualDensity.compact,
            ),
        ],
      ),
    );
  }
}

class _LogList extends StatelessWidget {
  const _LogList({required this.events});

  final List<SessionEvent> events;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      constraints: const BoxConstraints(minHeight: 84, maxHeight: 220),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.32),
        borderRadius: BorderRadius.circular(8),
      ),
      child: events.isEmpty
          ? Text(
              Localization().get('no_session_logs'),
              style: TextStyle(color: scheme.onSurfaceVariant),
            )
          : ListView.separated(
              shrinkWrap: true,
              itemCount: events.length,
              separatorBuilder: (_, _) => const Divider(height: 10),
              itemBuilder: (context, index) {
                final event = events[index];
                return Text(
                  '${event.type}: ${event.message}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                );
              },
            ),
    );
  }
}

class _TabChip extends StatelessWidget {
  const _TabChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? scheme.primaryContainer
              : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: selected ? scheme.primary : scheme.outlineVariant,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            color: selected
                ? scheme.onPrimaryContainer
                : scheme.onSurfaceVariant,
            fontSize: 13,
          ),
        ),
      ),
    );
  }
}
