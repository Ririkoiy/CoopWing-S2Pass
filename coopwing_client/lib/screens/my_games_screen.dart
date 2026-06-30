import 'dart:convert';
import 'dart:io';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';

import '../models/backend_api_models.dart';
import '../models/game_profile.dart';
import '../models/room_connection_prefill.dart';
import '../services/backend_client.dart';
import '../services/localization.dart';
import '../services/mock_backend_client.dart';
import '../widgets/content_column_page.dart';

@visibleForTesting
bool disableDesktopDropForTesting = false;

class ExecutablePathDraft {
  const ExecutablePathDraft({
    required this.executablePath,
    required this.displayName,
    required this.workingDirectory,
  });

  final String executablePath;
  final String displayName;
  final String workingDirectory;
}

String cleanExecutablePathInput(String value) {
  var path = value.trim();
  if (path.length >= 2 &&
      ((path.startsWith('"') && path.endsWith('"')) ||
          (path.startsWith("'") && path.endsWith("'")))) {
    path = path.substring(1, path.length - 1).trim();
  }
  return path;
}

bool isExeExecutablePath(String value) =>
    cleanExecutablePathInput(value).toLowerCase().endsWith('.exe');

class BestCandidatePort {
  const BestCandidatePort({
    required this.port,
    required this.protocol,
    required this.displayProtocol,
    required this.rule,
  });

  final int port;
  final String protocol;
  final String displayProtocol;
  final CandidateRuleDto rule;
}

bool _isRoomPrefillSafeRule(CandidateRuleDto rule) {
  final protocol = rule.protocol.toLowerCase();
  final confidence = rule.confidence.toLowerCase();
  if (protocol != 'tcp' && protocol != 'udp') return false;
  if (rule.localPort <= 0 || rule.localPort > 65535) return false;
  if (rule.targetPort <= 0 || rule.targetPort > 65535) return false;
  if (confidence != 'high' && confidence != 'medium') return false;

  final evidenceText = [
    rule.type,
    rule.source ?? '',
    ...rule.reasons,
  ].join(' ').toLowerCase();
  if (evidenceText.contains('ignored') ||
      evidenceText.contains('unrelated') ||
      evidenceText.contains('diagnostic-only') ||
      evidenceText.contains('diagnostic only') ||
      evidenceText.contains('helper noise')) {
    return false;
  }
  if (rule.source == 'steam_preset' && !evidenceText.contains('observed')) {
    return false;
  }
  return true;
}

int _candidateRuleScore(CandidateRuleDto rule) {
  final text = [
    rule.type,
    rule.source ?? '',
    ...rule.reasons,
  ].join(' ').toLowerCase();
  var score = rule.confidence.toLowerCase() == 'high' ? 100 : 50;
  if (rule.source == 'observed') score += 20;
  if (text.contains('target_game')) score += 20;
  if (text.contains('observed')) score += 10;
  if (rule.localPort == rule.targetPort) score += 5;
  return score;
}

@visibleForTesting
BestCandidatePort? selectBestCandidatePort(ProfileSuggestionDto suggestion) {
  final safeRules = suggestion.candidateRules
      .where(_isRoomPrefillSafeRule)
      .toList(growable: false);
  if (safeRules.isEmpty) return null;

  final sorted = [...safeRules]
    ..sort((a, b) {
      final scoreCompare = _candidateRuleScore(
        b,
      ).compareTo(_candidateRuleScore(a));
      if (scoreCompare != 0) return scoreCompare;
      return a.targetPort.compareTo(b.targetPort);
    });
  final best = sorted.first;
  final port = best.targetPort;
  final samePortProtocols = safeRules
      .where((rule) => rule.targetPort == port)
      .map((rule) => rule.protocol.toLowerCase())
      .toSet();
  if (samePortProtocols.contains('tcp') && samePortProtocols.contains('udp')) {
    return BestCandidatePort(
      port: port,
      protocol: 'bundle',
      displayProtocol: 'TCP+UDP',
      rule: best,
    );
  }
  final protocol = best.protocol.toLowerCase();
  return BestCandidatePort(
    port: port,
    protocol: protocol,
    displayProtocol: protocol.toUpperCase(),
    rule: best,
  );
}

// ── v0.6 two-step scan snapshot helpers ──────────────────────────────────
// The primary workflow keeps exactly one snapshot per stage:
//   step 1 → after_launch, step 2 → room_created.

const String kLaunchStage = 'after_launch';
const String kRoomStage = 'room_created';

ScanSnapshotDto? _snapshotForStage(
  List<ScanSnapshotDto> snapshots,
  String stage,
) {
  for (final snapshot in snapshots) {
    if (snapshot.stage == stage) return snapshot;
  }
  return null;
}

@visibleForTesting
bool hasLaunchSnapshot(List<ScanSnapshotDto> snapshots) =>
    _snapshotForStage(snapshots, kLaunchStage) != null;

@visibleForTesting
bool hasRoomSnapshot(List<ScanSnapshotDto> snapshots) =>
    _snapshotForStage(snapshots, kRoomStage) != null;

@visibleForTesting
bool canGenerateTwoStepSuggestion(List<ScanSnapshotDto> snapshots) =>
    hasLaunchSnapshot(snapshots) && hasRoomSnapshot(snapshots);

/// Clicking "Game is running" replaces the after_launch snapshot and removes
/// any prior room_created snapshot (step two is invalidated).
@visibleForTesting
List<ScanSnapshotDto> applyLaunchSnapshot(
  List<ScanSnapshotDto> current,
  ScanSnapshotDto snapshot,
) {
  return [snapshot];
}

/// Clicking "Room is open" replaces the room_created snapshot while keeping the
/// existing after_launch snapshot. No duplicate stages are retained.
@visibleForTesting
List<ScanSnapshotDto> applyRoomSnapshot(
  List<ScanSnapshotDto> current,
  ScanSnapshotDto snapshot,
) {
  final launch = current
      .where((s) => s.stage == kLaunchStage)
      .toList(growable: false);
  return [...launch, snapshot];
}

// ── Useful-port display + continuous-range collapsing ────────────────────

class DisplayPortRange {
  const DisplayPortRange({
    required this.protocol,
    required this.startPort,
    required this.endPort,
    required this.confidence,
    this.isNew = false,
  });

  final String protocol; // 'tcp' | 'udp'
  final int startPort;
  final int endPort;
  final String confidence; // 'high' | 'medium'
  final bool isNew;

  bool get isSingle => startPort == endPort;

  String get portText => isSingle ? '$startPort' : '$startPort–$endPort';

  String get label => '${protocol.toUpperCase()} $portText';
}

int _confidenceWeight(String confidence) {
  switch (confidence.toLowerCase()) {
    case 'high':
      return 2;
    case 'medium':
      return 1;
    default:
      return 0;
  }
}

bool _isPrimaryConfidence(String confidence) {
  final c = confidence.toLowerCase();
  return c == 'high' || c == 'medium';
}

/// Collapses high/medium concrete ports into continuous same-protocol ranges.
///
/// When [priorKeys] is provided (room stage), ports not present in the prior
/// (launch) stage are marked `isNew` and sorted ahead of persistent ports.
@visibleForTesting
List<DisplayPortRange> collapseUsefulPorts(
  List<PortObservationDto> observations, {
  Set<String>? priorKeys,
}) {
  // protocol -> port -> best primary confidence ('high' wins over 'medium').
  final byProtocol = <String, Map<int, String>>{};
  for (final obs in observations) {
    if (!_isPrimaryConfidence(obs.confidence)) continue;
    final protocol = obs.protocol.toLowerCase();
    if (protocol != 'tcp' && protocol != 'udp') continue;
    if (obs.localPort <= 0 || obs.localPort > 65535) continue;
    final ports = byProtocol.putIfAbsent(protocol, () => <int, String>{});
    final existing = ports[obs.localPort];
    if (existing == null ||
        _confidenceWeight(obs.confidence) > _confidenceWeight(existing)) {
      ports[obs.localPort] = obs.confidence.toLowerCase();
    }
  }

  final ranges = <DisplayPortRange>[];
  for (final entry in byProtocol.entries) {
    final protocol = entry.key;
    final ports = entry.value.keys.toList()..sort();
    int idx = 0;
    while (idx < ports.length) {
      final startPort = ports[idx];
      final confidence = entry.value[startPort]!;
      final isNew =
          priorKeys != null && !priorKeys.contains('$protocol:$startPort');
      var endPort = startPort;
      var next = idx + 1;
      // Collapse only consecutive ports sharing protocol, confidence, and the
      // new/persistent flag.
      while (next < ports.length && ports[next] == endPort + 1) {
        final candidate = ports[next];
        final candidateConfidence = entry.value[candidate]!;
        final candidateNew =
            priorKeys != null && !priorKeys.contains('$protocol:$candidate');
        if (candidateConfidence != confidence || candidateNew != isNew) {
          break;
        }
        endPort = candidate;
        next++;
      }
      ranges.add(
        DisplayPortRange(
          protocol: protocol,
          startPort: startPort,
          endPort: endPort,
          confidence: confidence,
          isNew: isNew,
        ),
      );
      idx = next;
    }
  }

  ranges.sort((a, b) {
    // New ports first (room stage), then higher confidence, then port number.
    if (a.isNew != b.isNew) return a.isNew ? -1 : 1;
    final conf =
        _confidenceWeight(b.confidence) - _confidenceWeight(a.confidence);
    if (conf != 0) return conf;
    final proto = a.protocol.compareTo(b.protocol);
    if (proto != 0) return proto;
    return a.startPort.compareTo(b.startPort);
  });
  return ranges;
}

/// Low-confidence concrete ports collapsed into ranges (Advanced only).
@visibleForTesting
List<DisplayPortRange> collapseLowConfidencePorts(
  List<PortObservationDto> observations,
) {
  final lowObs = observations
      .where((o) => o.confidence.toLowerCase() == 'low')
      .toList(growable: false);
  // Reuse the collapse routine by temporarily treating 'low' as the primary
  // bucket.
  final byProtocol = <String, List<int>>{};
  for (final obs in lowObs) {
    final protocol = obs.protocol.toLowerCase();
    if (protocol != 'tcp' && protocol != 'udp') continue;
    if (obs.localPort <= 0 || obs.localPort > 65535) continue;
    byProtocol.putIfAbsent(protocol, () => <int>[]).add(obs.localPort);
  }
  final ranges = <DisplayPortRange>[];
  for (final entry in byProtocol.entries) {
    final ports = entry.value.toSet().toList()..sort();
    int idx = 0;
    while (idx < ports.length) {
      final startPort = ports[idx];
      var endPort = startPort;
      var next = idx + 1;
      while (next < ports.length && ports[next] == endPort + 1) {
        endPort = ports[next];
        next++;
      }
      ranges.add(
        DisplayPortRange(
          protocol: entry.key,
          startPort: startPort,
          endPort: endPort,
          confidence: 'low',
        ),
      );
      idx = next;
    }
  }
  ranges.sort((a, b) {
    final proto = a.protocol.compareTo(b.protocol);
    if (proto != 0) return proto;
    return a.startPort.compareTo(b.startPort);
  });
  return ranges;
}

/// Port keys ('proto:port') observed in a snapshot (any confidence). Used to
/// detect ports that newly appear after the room is opened.
Set<String> _observedPortKeys(ScanSnapshotDto? snapshot) {
  if (snapshot == null) return const {};
  final keys = <String>{};
  for (final obs in snapshot.observations) {
    final protocol = obs.protocol.toLowerCase();
    if (protocol != 'tcp' && protocol != 'udp') continue;
    keys.add('$protocol:${obs.localPort}');
  }
  return keys;
}

/// True when several safe candidate rules tie for the strongest evidence on
/// different ports, so no single port should be presented as definitively best.
@visibleForTesting
bool hasTiedTopCandidates(ProfileSuggestionDto suggestion) {
  final safeRules = suggestion.candidateRules
      .where(_isRoomPrefillSafeRule)
      .toList(growable: false);
  if (safeRules.length < 2) return false;
  var topScore = _candidateRuleScore(safeRules.first);
  for (final rule in safeRules) {
    final score = _candidateRuleScore(rule);
    if (score > topScore) topScore = score;
  }
  final topPorts = safeRules
      .where((rule) => _candidateRuleScore(rule) == topScore)
      .map((rule) => rule.targetPort)
      .toSet();
  return topPorts.length > 1;
}

bool _hasUnsupportedDropUriScheme(String value) {
  if (RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(value)) {
    return false;
  }
  final match = RegExp(r'^([a-zA-Z][a-zA-Z0-9+.-]*):').firstMatch(value);
  return match != null && match.group(1)!.toLowerCase() != 'file';
}

@visibleForTesting
String? normalizeDroppedExecutablePath(String value) {
  var path = cleanExecutablePathInput(value);
  if (path.isEmpty || _hasUnsupportedDropUriScheme(path)) {
    return null;
  }

  if (path.toLowerCase().startsWith('file:')) {
    final uri = Uri.tryParse(path);
    if (uri == null || uri.scheme.toLowerCase() != 'file') {
      return null;
    }
    try {
      path = uri.toFilePath(windows: true);
    } catch (_) {
      return null;
    }
  }

  path = cleanExecutablePathInput(path);
  if (path.isEmpty || !isExeExecutablePath(path)) {
    return null;
  }

  try {
    if (FileSystemEntity.typeSync(path, followLinks: false) ==
        FileSystemEntityType.directory) {
      return null;
    }
  } catch (_) {
    return null;
  }
  return path;
}

int _lastPathSeparator(String path) {
  final slash = path.lastIndexOf('/');
  final backslash = path.lastIndexOf('\\');
  return slash > backslash ? slash : backslash;
}

ExecutablePathDraft? executablePathDraftFromPath(String value) {
  final clean = cleanExecutablePathInput(value);
  if (clean.isEmpty || !isExeExecutablePath(clean)) {
    return null;
  }
  final separator = _lastPathSeparator(clean);
  final filename = separator >= 0 ? clean.substring(separator + 1) : clean;
  final displayName = filename.substring(0, filename.length - 4);
  final workingDirectory = separator >= 0 ? clean.substring(0, separator) : '';
  return ExecutablePathDraft(
    executablePath: clean,
    displayName: displayName,
    workingDirectory: workingDirectory,
  );
}

class MyGamesScreen extends StatefulWidget {
  const MyGamesScreen({
    super.key,
    required this.client,
    this.onUsePortInRoomConnection,
  });

  final BackendClient client;
  final ValueChanged<RoomConnectionPrefill>? onUsePortInRoomConnection;

  @override
  State<MyGamesScreen> createState() => _MyGamesScreenState();
}

class _MyGamesScreenState extends State<MyGamesScreen> {
  List<GameProfileDto> _games = [];
  bool _loading = true;
  String? _error;
  bool _draggingExecutable = false;
  bool _detectingRunningGames = false;
  bool _runningGamesChecked = false;
  List<RunningGameCandidateDto> _runningGames = [];
  final Set<String> _selectedCandidateKeys = {};
  final Set<String> _expandedGameIds = {};

  final Map<String, List<ScanSnapshotDto>> _snapshotsByGame = {};
  final Map<String, ProfileSuggestionDto> _suggestionsByGame = {};
  final Map<String, bool> _scanningByGame = {};
  final Map<String, bool> _suggestingByGame = {};
  final Set<String> _expandedDirectScanKeys = {};
  final Map<String, List<ScanSnapshotDto>> _directSnapshotsByCandidate = {};
  final Map<String, ProfileSuggestionDto> _directSuggestionsByCandidate = {};
  final Map<String, bool> _directScanningByCandidate = {};
  final Map<String, bool> _directSuggestingByCandidate = {};

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      _games = await widget.client.listGames();
    } catch (e) {
      _error = e.toString();
      _games = [];
    }
    if (mounted) setState(() => _loading = false);
  }

  String _candidateKey(PortCandidateDto c) => '${c.protocol}:${c.port}';

  String _runningCandidateKey(RunningGameCandidateDto candidate) =>
      '${candidate.pid}:${cleanExecutablePathInput(candidate.exe).toLowerCase()}';

  String _runningCandidateWidgetKey(RunningGameCandidateDto candidate) =>
      candidate.pid.toString();

  String _candidateTitle(RunningGameCandidateDto candidate) {
    return (candidate.displayName?.trim().isNotEmpty ?? false)
        ? candidate.displayName!.trim()
        : candidate.processName;
  }

  String _platformHintOrNull(String platform) {
    final value = platform.trim();
    return value.isEmpty || value == 'unknown' ? '' : value;
  }

  Future<void> _scanStagedPort(GameProfileDto game, String stage) async {
    setState(() {
      _scanningByGame[game.gameId] = true;
      _error = null;
    });
    try {
      final snapshot = await widget.client.scanProcessPortSnapshot(
        stage: stage,
        targetExe: game.executablePath,
      );
      setState(() {
        final current = _snapshotsByGame[game.gameId] ?? const [];
        _snapshotsByGame[game.gameId] = stage == kLaunchStage
            ? applyLaunchSnapshot(current, snapshot)
            : applyRoomSnapshot(current, snapshot);
        // Re-scanning either step invalidates the prior suggestion.
        _suggestionsByGame.remove(game.gameId);
      });
    } catch (e) {
      setState(
        () => _error = e is BackendError && e.code == 'BACKEND_TIMEOUT'
            ? Localization().get('portScanTimeoutMessage')
            : e.toString(),
      );
    } finally {
      setState(() {
        _scanningByGame[game.gameId] = false;
      });
    }
  }

  Future<void> _generateSuggestion(GameProfileDto game) async {
    final snapshots = _snapshotsByGame[game.gameId];
    if (snapshots == null || snapshots.isEmpty) return;
    setState(() {
      _suggestingByGame[game.gameId] = true;
      _error = null;
    });
    try {
      final suggestion = await widget.client.suggestProcessPortProfile(
        snapshots: snapshots,
        gameName: game.displayName,
      );
      setState(() {
        _suggestionsByGame[game.gameId] = suggestion;
      });
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      setState(() {
        _suggestingByGame[game.gameId] = false;
      });
    }
  }

  Future<void> _detectRunningGames() async {
    setState(() {
      _detectingRunningGames = true;
      _runningGamesChecked = false;
      _error = null;
    });
    try {
      final games = await widget.client.detectRunningGames();
      if (!mounted) return;
      setState(() {
        _runningGames = games;
        _runningGamesChecked = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _runningGames = [];
        _runningGamesChecked = true;
        _error = e.toString();
      });
    } finally {
      if (mounted) {
        setState(() => _detectingRunningGames = false);
      }
    }
  }

  Future<void> _useRunningGame(RunningGameCandidateDto candidate) async {
    final exe = cleanExecutablePathInput(candidate.exe);
    if (exe.isEmpty || !isExeExecutablePath(exe) || !File(exe).existsSync()) {
      setState(() => _error = Localization().get('detectedExecutableMissing'));
      return;
    }
    setState(() => _error = null);
    await _openAddGame(exe);
  }

  Future<void> _scanRunningGameCandidate(
    RunningGameCandidateDto candidate,
    String stage,
  ) async {
    final key = _runningCandidateKey(candidate);
    setState(() {
      _expandedDirectScanKeys.add(key);
      _directScanningByCandidate[key] = true;
      _error = null;
    });
    try {
      final platformHint = _platformHintOrNull(candidate.platform);
      final snapshot = await widget.client.scanProcessPortSnapshot(
        targetPid: candidate.pid,
        targetExe: cleanExecutablePathInput(candidate.exe),
        stage: stage,
        platformHint: platformHint.isEmpty ? null : platformHint,
      );
      if (!mounted) return;
      setState(() {
        final current = _directSnapshotsByCandidate[key] ?? const [];
        _directSnapshotsByCandidate[key] = stage == kLaunchStage
            ? applyLaunchSnapshot(current, snapshot)
            : applyRoomSnapshot(current, snapshot);
        _directSuggestionsByCandidate.remove(key);
      });
    } catch (e) {
      if (!mounted) return;
      setState(
        () => _error = e is BackendError && e.code == 'BACKEND_TIMEOUT'
            ? Localization().get('portScanTimeoutMessage')
            : e.toString(),
      );
    } finally {
      if (mounted) {
        setState(() => _directScanningByCandidate[key] = false);
      }
    }
  }

  Future<void> _generateDirectSuggestion(
    RunningGameCandidateDto candidate,
  ) async {
    final key = _runningCandidateKey(candidate);
    final snapshots = _directSnapshotsByCandidate[key];
    if (snapshots == null || snapshots.isEmpty) return;
    setState(() {
      _directSuggestingByCandidate[key] = true;
      _error = null;
    });
    try {
      final platformHint = _platformHintOrNull(candidate.platform);
      final suggestion = await widget.client.suggestProcessPortProfile(
        snapshots: snapshots,
        platformHint: platformHint.isEmpty ? null : platformHint,
        steamAppid: candidate.steamAppid,
        gameName: _candidateTitle(candidate),
      );
      if (!mounted) return;
      setState(() {
        _directSuggestionsByCandidate[key] = suggestion;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted) {
        setState(() => _directSuggestingByCandidate[key] = false);
      }
    }
  }

  void _useBestPortInRoomConnection({
    required ProfileSuggestionDto suggestion,
    required String source,
    String? gameName,
    String? executablePath,
  }) {
    final best = selectBestCandidatePort(suggestion);
    if (best == null) return;
    widget.onUsePortInRoomConnection?.call(
      RoomConnectionPrefill(
        gamePort: best.port,
        protocol: best.protocol,
        source: source,
        gameName: gameName,
        executablePath: executablePath,
        requestId: DateTime.now().microsecondsSinceEpoch,
      ),
    );
  }

  bool _isSafeRule(CandidateRuleDto rule) {
    if (rule.protocol != 'tcp' && rule.protocol != 'udp') return false;
    if (rule.localPort <= 0 || rule.targetPort <= 0) return false;
    if (rule.confidence != 'high' && rule.confidence != 'medium') return false;
    if (rule.source == 'steam_preset') {
      final isObserved =
          rule.reasons.any((r) => r.toLowerCase().contains('observed')) ||
          rule.source == 'observed';
      if (!isObserved) return false;
    }
    return true;
  }

  bool _warningMentionsSteamP2p(String warning) {
    final lower = warning.toLowerCase();
    return lower.contains('steam') ||
        lower.contains('steamworks') ||
        lower.contains('p2p') ||
        lower.contains('sdr');
  }

  bool _hasHighConfidenceSignal(ProfileSuggestionDto suggestion) =>
      suggestion.confidence.toLowerCase() == 'high' ||
      suggestion.candidateRules.any(
        (rule) => rule.confidence.toLowerCase() == 'high',
      );

  bool _isMediumLowOnlyWarning(String warning) {
    final lower = warning.toLowerCase();
    return lower.contains('medium') &&
        lower.contains('low') &&
        lower.contains('candidate');
  }

  String? _localizedPrimaryWarning(
    ProfileSuggestionDto suggestion,
    Localization loc,
  ) {
    for (final warning in suggestion.warnings) {
      final clean = warning.trim();
      if (clean.isEmpty) {
        continue;
      }
      if (_warningMentionsSteamP2p(clean) ||
          (_hasHighConfidenceSignal(suggestion) &&
              _isMediumLowOnlyWarning(clean))) {
        return loc.get('steamP2pMayNotConvertWarning');
      }
      return clean;
    }
    return null;
  }

  List<CandidateRuleDto> _getSafeRules(ProfileSuggestionDto suggestion) {
    return suggestion.candidateRules.where(_isSafeRule).toList();
  }

  bool _canApplySuggestion(ProfileSuggestionDto suggestion) {
    if (suggestion.recommendedMode == 'not_recommended') return false;
    if (suggestion.candidateRules.isEmpty) return false;
    final safeRules = _getSafeRules(suggestion);
    return safeRules.isNotEmpty;
  }

  Future<void> _applySuggestion(
    GameProfileDto game,
    ProfileSuggestionDto suggestion,
  ) async {
    final safeRules = _getSafeRules(suggestion);
    final tcpPorts =
        safeRules
            .where((r) => r.protocol == 'tcp')
            .map((r) => r.localPort)
            .toSet()
            .toList()
          ..sort();
    final udpPorts =
        safeRules
            .where((r) => r.protocol == 'udp')
            .map((r) => r.localPort)
            .toSet()
            .toList()
          ..sort();

    final loc = Localization();
    final isSteamProfile = suggestion.recommendedMode == 'steam_profile';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(loc.get('applyRecommendedProfileConfirmTitle')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(loc.get('applyRecommendedProfileConfirmBody')),
              const SizedBox(height: 12),
              if (tcpPorts.isNotEmpty)
                Text('${loc.get('tcp_ports')}: ${tcpPorts.join(', ')}'),
              if (udpPorts.isNotEmpty)
                Text('${loc.get('udp_ports')}: ${udpPorts.join(', ')}'),
              if (isSteamProfile) ...[
                const SizedBox(height: 12),
                Text(
                  loc.get('steamP2pMayNotConvertWarning'),
                  style: TextStyle(
                    color: Theme.of(ctx).colorScheme.error,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(loc.get('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(loc.get('applyRecommendedProfile')),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      setState(() {
        _error = null;
      });
      try {
        await widget.client.confirmGamePorts(
          game.gameId,
          tcpPorts: tcpPorts,
          udpPorts: udpPorts,
        );
        setState(() {
          _snapshotsByGame.remove(game.gameId);
          _suggestionsByGame.remove(game.gameId);
        });
        await _refresh();
      } catch (e) {
        setState(() => _error = e.toString());
      }
    }
  }

  String _getRecommendedModeLabel(String mode, Localization loc) {
    switch (mode) {
      case 'tcp_only':
        return 'TCP Only';
      case 'udp_only':
        return 'UDP Only';
      case 'bundle':
        return 'UDP + TCP Bundle';
      case 'steam_profile':
        return 'Steam Profile';
      case 'not_recommended':
      default:
        return 'Not recommended';
    }
  }

  // 鈹€鈹€ build 鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    final theme = Theme.of(context);
    final content = AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        border: Border.all(
          color: _draggingExecutable
              ? theme.colorScheme.primary
              : Colors.transparent,
          width: 1.5,
        ),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeader(loc, theme),
          const SizedBox(height: 10),
          _buildRunningGamesControls(loc, theme),
          if (_runningGamesChecked || _runningGames.isNotEmpty) ...[
            const SizedBox(height: 12),
            _buildRunningGamesPanel(loc, theme),
          ],
          const SizedBox(height: 18),
          if (_error != null) _MessageBanner(message: _error!, isError: true),
          if (_loading)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: CircularProgressIndicator(),
              ),
            )
          else if (_games.isEmpty)
            _buildEmptyState(loc, theme)
          else
            ..._games.map((g) => _buildGameCard(g, loc, theme)),
          const SizedBox(height: 24),
          Text(
            loc.get('port_detection_note'),
            style: TextStyle(
              fontSize: 12,
              color: theme.colorScheme.onSurfaceVariant,
              fontFamily: 'Microsoft YaHei UI',
              fontFamilyFallback: const [
                'Microsoft YaHei',
                'Segoe UI',
                'Arial',
              ],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            loc.get('port_detection_no_mutate'),
            style: TextStyle(
              fontSize: 12,
              color: theme.colorScheme.onSurfaceVariant,
              fontStyle: FontStyle.italic,
              fontFamily: 'Microsoft YaHei UI',
              fontFamilyFallback: const [
                'Microsoft YaHei',
                'Segoe UI',
                'Arial',
              ],
            ),
          ),
        ],
      ),
    );

    return ContentColumnPage(
      child: disableDesktopDropForTesting
          ? content
          : DropTarget(
              onDragDone: _handlePageDrop,
              onDragEntered: (_) => setState(() => _draggingExecutable = true),
              onDragExited: (_) => setState(() => _draggingExecutable = false),
              child: content,
            ),
    );
  }

  Widget _buildHeader(Localization loc, ThemeData theme) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                loc.get('my_games'),
                style: theme.textTheme.headlineMedium?.copyWith(
                  fontFamily: 'Microsoft YaHei UI',
                  fontFamilyFallback: const [
                    'Microsoft YaHei',
                    'Segoe UI',
                    'Arial',
                  ],
                ),
              ),
              const SizedBox(height: 4),
              Text(
                loc.get('my_games_desc'),
                style: TextStyle(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontFamily: 'Microsoft YaHei UI',
                  fontFamilyFallback: const [
                    'Microsoft YaHei',
                    'Segoe UI',
                    'Arial',
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildRunningGamesControls(Localization loc, ThemeData theme) {
    return Wrap(
      spacing: 10,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        FilledButton.tonalIcon(
          onPressed: _openAddGame,
          icon: const Icon(Icons.add),
          label: Text(
            loc.get('add_game'),
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
        OutlinedButton.icon(
          onPressed: _detectingRunningGames ? null : _detectRunningGames,
          icon: _detectingRunningGames
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.radar_outlined),
          label: Text(
            loc.get('detectRunningGames'),
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
        Text(
          loc.get('detectRunningGamesHint'),
          style: TextStyle(
            fontSize: 12,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _buildRunningGamesPanel(Localization loc, ThemeData theme) {
    final scheme = theme.colorScheme;
    if (_runningGames.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          border: Border.all(color: scheme.outlineVariant),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          widget.client is MockBackendClient
              ? '${loc.get('noRunningGamesDetected')}\n${loc.get('mockRunningGamesDisabledHint')}'
              : loc.get('noRunningGamesDetected'),
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            loc.get('runningGamesDetected'),
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          ..._runningGames.map(
            (candidate) => _buildRunningGameCandidate(candidate, loc, theme),
          ),
        ],
      ),
    );
  }

  Widget _buildRunningGameCandidate(
    RunningGameCandidateDto candidate,
    Localization loc,
    ThemeData theme,
  ) {
    final scheme = theme.colorScheme;
    final key = _runningCandidateKey(candidate);
    final widgetKey = _runningCandidateWidgetKey(candidate);
    final title = _candidateTitle(candidate);
    final expanded = _expandedDirectScanKeys.contains(key);
    final details = <String>[
      candidate.platform,
      if (candidate.steamAppid != null)
        '${loc.get('steamAppId')}: ${candidate.steamAppid}',
      '${loc.get('processId')}: ${candidate.pid}',
      '${loc.get('runningGameConfidence')}: ${candidate.confidence}',
    ];

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLowest,
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 10,
                      runSpacing: 4,
                      children: details
                          .map(
                            (item) => Text(
                              item,
                              style: TextStyle(
                                fontSize: 12,
                                color: scheme.onSurfaceVariant,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          )
                          .toList(growable: false),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: () => _useRunningGame(candidate),
                    icon: const Icon(Icons.add),
                    label: Text(
                      loc.get('useThisGame'),
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  OutlinedButton.icon(
                    key: Key('direct_scan_running_$widgetKey'),
                    onPressed: () {
                      setState(() {
                        _expandedDirectScanKeys.add(key);
                      });
                    },
                    icon: const Icon(Icons.radar),
                    label: Text(
                      loc.get('scanPortsDirectly'),
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ],
          ),
          if (expanded) ...[
            const SizedBox(height: 10),
            _buildDirectScanPanel(candidate, loc, theme),
          ],
          const SizedBox(height: 8),
          Text(
            candidate.exe,
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _buildDirectScanPanel(
    RunningGameCandidateDto candidate,
    Localization loc,
    ThemeData theme,
  ) {
    final key = _runningCandidateKey(candidate);
    final widgetKey = _runningCandidateWidgetKey(candidate);
    final snapshots = _directSnapshotsByCandidate[key] ?? const [];
    final suggestion = _directSuggestionsByCandidate[key];
    final isScanning = _directScanningByCandidate[key] == true;
    final isSuggesting = _directSuggestingByCandidate[key] == true;
    final canGenerate = canGenerateTwoStepSuggestion(snapshots);
    final scheme = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            loc.get('temporaryScanNotSaved'),
            style: TextStyle(
              color: scheme.onSurfaceVariant,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          _buildTwoStepScanControls(
            keyPrefix: 'direct_$widgetKey',
            snapshots: snapshots,
            isScanning: isScanning,
            onLaunch: () => _scanRunningGameCandidate(candidate, kLaunchStage),
            onRoom: () => _scanRunningGameCandidate(candidate, kRoomStage),
            loc: loc,
            theme: theme,
          ),
          _buildStagePortsDisplay(snapshots, loc, theme),
          if (canGenerate) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                FilledButton.icon(
                  key: Key('generate_direct_suggestion_$widgetKey'),
                  onPressed: isScanning || isSuggesting
                      ? null
                      : () => _generateDirectSuggestion(candidate),
                  icon: const Icon(Icons.psychology, size: 18),
                  label: Text(loc.get('generateProfileSuggestion')),
                ),
              ],
            ),
          ] else ...[
            const SizedBox(height: 8),
            Text(
              loc.get('completeBothScansFirst'),
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ],
          if (suggestion != null) ...[
            const SizedBox(height: 10),
            _buildDirectRecommendationCard(candidate, suggestion, loc, theme),
          ],
        ],
      ),
    );
  }

  /// Shared two-step scan controls used by both saved-game and direct
  /// running-game panels.
  Widget _buildTwoStepScanControls({
    required String keyPrefix,
    required List<ScanSnapshotDto> snapshots,
    required bool isScanning,
    required VoidCallback onLaunch,
    required VoidCallback onRoom,
    required Localization loc,
    required ThemeData theme,
  }) {
    final scheme = theme.colorScheme;
    final launchDone = hasLaunchSnapshot(snapshots);
    final roomDone = hasRoomSnapshot(snapshots);

    Widget stepLabel(String text) =>
        Text(text, style: const TextStyle(fontWeight: FontWeight.w700));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          loc.get('twoStepScanHint'),
          style: TextStyle(
            fontSize: 12,
            color: scheme.onSurfaceVariant,
            fontStyle: FontStyle.italic,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            stepLabel('①'),
            OutlinedButton.icon(
              key: Key('${keyPrefix}_scan_launch'),
              onPressed: isScanning ? null : onLaunch,
              icon: launchDone
                  ? const Icon(
                      Icons.check_circle,
                      color: Colors.green,
                      size: 16,
                    )
                  : const Icon(Icons.circle_outlined, size: 16),
              label: Text(loc.get('gameIsRunning')),
              style: OutlinedButton.styleFrom(
                foregroundColor: launchDone ? Colors.green : null,
                side: launchDone ? const BorderSide(color: Colors.green) : null,
              ),
            ),
            stepLabel('②'),
            OutlinedButton.icon(
              key: Key('${keyPrefix}_scan_room'),
              onPressed: (isScanning || !launchDone) ? null : onRoom,
              icon: roomDone
                  ? const Icon(
                      Icons.check_circle,
                      color: Colors.green,
                      size: 16,
                    )
                  : const Icon(Icons.circle_outlined, size: 16),
              label: Text(loc.get('roomIsOpen')),
              style: OutlinedButton.styleFrom(
                foregroundColor: roomDone ? Colors.green : null,
                side: roomDone ? const BorderSide(color: Colors.green) : null,
              ),
            ),
          ],
        ),
        if (!launchDone) ...[
          const SizedBox(height: 6),
          Text(
            loc.get('completeLaunchScanFirst'),
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
        if (launchDone) ...[
          const SizedBox(height: 6),
          Text(
            loc.get('launchScanComplete'),
            style: const TextStyle(
              fontSize: 12,
              color: Colors.green,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
        if (roomDone)
          Text(
            loc.get('roomScanComplete'),
            style: const TextStyle(
              fontSize: 12,
              color: Colors.green,
              fontWeight: FontWeight.w600,
            ),
          ),
      ],
    );
  }

  /// Renders per-stage useful (high/medium) ports after each scan, with
  /// continuous ranges collapsed and low-confidence ports hidden under an
  /// Advanced expander.
  Widget _buildStagePortsDisplay(
    List<ScanSnapshotDto> snapshots,
    Localization loc,
    ThemeData theme,
  ) {
    final launch = _snapshotForStage(snapshots, kLaunchStage);
    final room = _snapshotForStage(snapshots, kRoomStage);
    final sections = <Widget>[];

    if (launch != null) {
      sections.add(
        _buildStagePortsSection(
          title: loc.get('portsAfterLaunch'),
          ranges: collapseUsefulPorts(launch.observations),
          lowRanges: collapseLowConfidencePorts(launch.observations),
          loc: loc,
          theme: theme,
        ),
      );
    }
    if (room != null) {
      sections.add(
        _buildStagePortsSection(
          title: loc.get('portsAfterRoomOpen'),
          ranges: collapseUsefulPorts(
            room.observations,
            priorKeys: _observedPortKeys(launch),
          ),
          lowRanges: collapseLowConfidencePorts(room.observations),
          loc: loc,
          theme: theme,
        ),
      );
    }
    if (sections.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 10),
        for (final section in sections) ...[section, const SizedBox(height: 8)],
      ],
    );
  }

  Widget _buildStagePortsSection({
    required String title,
    required List<DisplayPortRange> ranges,
    required List<DisplayPortRange> lowRanges,
    required Localization loc,
    required ThemeData theme,
  }) {
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        if (ranges.isEmpty)
          Text(
            loc.get('noHighConfidencePorts'),
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          )
        else
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: ranges
                .map((r) => _buildPortChip(r, loc, theme))
                .toList(growable: false),
          ),
        if (lowRanges.isNotEmpty) ...[
          const SizedBox(height: 4),
          Theme(
            data: theme.copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 6),
              initiallyExpanded: false,
              title: Text(
                loc.get('lowConfidencePortsAdvanced'),
                style: TextStyle(
                  fontSize: 12,
                  color: scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: lowRanges
                        .map((r) => _buildPortChip(r, loc, theme))
                        .toList(growable: false),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildPortChip(
    DisplayPortRange range,
    Localization loc,
    ThemeData theme,
  ) {
    final scheme = theme.colorScheme;
    final confidenceColor = range.confidence == 'high'
        ? Colors.green
        : range.confidence == 'medium'
        ? Colors.orange
        : Colors.grey;
    final confidenceText = loc.get('confidence_${range.confidence}');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: confidenceColor.withAlpha(120)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (range.isNew) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
              margin: const EdgeInsets.only(right: 6),
              decoration: BoxDecoration(
                color: scheme.primary.withAlpha(40),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                loc.get('newPortBadge'),
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  color: scheme.primary,
                ),
              ),
            ),
          ],
          Text(
            range.label,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontWeight: FontWeight.w600,
              fontSize: 12,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            '· $confidenceText',
            style: TextStyle(fontSize: 11, color: confidenceColor),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(Localization loc, ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48),
      child: Center(
        child: Column(
          children: [
            Icon(
              Icons.sports_esports_outlined,
              size: 64,
              color: theme.colorScheme.onSurfaceVariant.withAlpha(120),
            ),
            const SizedBox(height: 16),
            Text(
              loc.get('no_games_yet'),
              style: theme.textTheme.titleMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w700,
                fontFamily: 'Microsoft YaHei UI',
                fontFamilyFallback: const [
                  'Microsoft YaHei',
                  'Segoe UI',
                  'Arial',
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              loc.get('no_games_yet_desc'),
              style: TextStyle(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
                fontFamily: 'Microsoft YaHei UI',
                fontFamilyFallback: const [
                  'Microsoft YaHei',
                  'Segoe UI',
                  'Arial',
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              loc.get('drag_exe_here'),
              style: TextStyle(
                fontSize: 13,
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
                fontFamily: 'Microsoft YaHei UI',
                fontFamilyFallback: const [
                  'Microsoft YaHei',
                  'Segoe UI',
                  'Arial',
                ],
              ),
            ),
            const SizedBox(height: 20),
            OutlinedButton.icon(
              onPressed: _openAddGame,
              icon: const Icon(Icons.add),
              label: Text(
                loc.get('add_game'),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // 鈹€鈹€ game card 鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€

  Widget _buildGameCard(
    GameProfileDto game,
    Localization loc,
    ThemeData theme,
  ) {
    final scheme = theme.colorScheme;
    final expanded = _expandedGameIds.contains(game.gameId);

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        children: [
          ListTile(
            leading: Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: scheme.primaryContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(Icons.sports_esports),
            ),
            title: Text(
              game.displayName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  game.executablePath,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontFamily: 'monospace',
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 2),
                Wrap(
                  spacing: 6,
                  runSpacing: 2,
                  children: [
                    if (game.confirmedTcpPorts.isNotEmpty)
                      _tag('TCP: ${game.confirmedTcpPorts.join(', ')}', scheme),
                    if (game.confirmedUdpPorts.isNotEmpty)
                      _tag('UDP: ${game.confirmedUdpPorts.join(', ')}', scheme),
                    if (game.candidatePorts.isNotEmpty)
                      _tag('Candidates: ${game.candidatePorts.length}', scheme),
                  ],
                ),
              ],
            ),
            trailing: IconButton(
              tooltip: expanded ? 'Collapse' : 'Expand',
              icon: Icon(expanded ? Icons.expand_less : Icons.expand_more),
              onPressed: () => setState(() {
                if (expanded) {
                  _expandedGameIds.remove(game.gameId);
                } else {
                  _expandedGameIds.add(game.gameId);
                }
              }),
            ),
            onTap: () => setState(() {
              if (expanded) {
                _expandedGameIds.remove(game.gameId);
              } else {
                _expandedGameIds.add(game.gameId);
              }
            }),
          ),
          if (expanded) _buildExpandedSection(game, loc, theme),
        ],
      ),
    );
  }

  Widget _tag(String label, ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(label, style: const TextStyle(fontSize: 10)),
    );
  }

  Widget _buildExpandedSection(
    GameProfileDto game,
    Localization loc,
    ThemeData theme,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Divider(),
          // staged scan section
          const SizedBox(height: 8),
          Text(
            loc.get('scanGameNetworkPorts'),
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          _buildTwoStepScanControls(
            keyPrefix: 'scan_${game.gameId}',
            snapshots: _snapshotsByGame[game.gameId] ?? const [],
            isScanning: _scanningByGame[game.gameId] == true,
            onLaunch: () => _scanStagedPort(game, kLaunchStage),
            onRoom: () => _scanStagedPort(game, kRoomStage),
            loc: loc,
            theme: theme,
          ),
          _buildStagePortsDisplay(
            _snapshotsByGame[game.gameId] ?? const [],
            loc,
            theme,
          ),
          const SizedBox(height: 12),
          // suggestion generation trigger (requires both two-step scans)
          Builder(
            builder: (context) {
              final snapshots = _snapshotsByGame[game.gameId] ?? const [];
              final canGenerate = canGenerateTwoStepSuggestion(snapshots);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      FilledButton.icon(
                        key: Key('generate_suggestion_${game.gameId}'),
                        onPressed:
                            !canGenerate ||
                                (_suggestingByGame[game.gameId] == true)
                            ? null
                            : () => _generateSuggestion(game),
                        icon: const Icon(Icons.psychology, size: 18),
                        label: Text(loc.get('generateProfileSuggestion')),
                      ),
                    ],
                  ),
                  if (!canGenerate) ...[
                    const SizedBox(height: 6),
                    Text(
                      loc.get('completeBothScansFirst'),
                      style: TextStyle(
                        fontSize: 12,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
          const SizedBox(height: 12),
          // recommendation card
          if (_suggestionsByGame[game.gameId] != null) ...[
            _buildRecommendationCard(
              game,
              _suggestionsByGame[game.gameId]!,
              loc,
              theme,
            ),
            const SizedBox(height: 12),
          ],
          // candidates
          if (game.candidatePorts.isNotEmpty) ...[
            Text(loc.get('port_candidates'), style: theme.textTheme.titleSmall),
            const SizedBox(height: 6),
            ...game.candidatePorts.map((c) {
              final key = _candidateKey(c);
              final confidenceColor = c.confidence == 'high'
                  ? Colors.green
                  : c.confidence == 'medium'
                  ? Colors.orange
                  : Colors.grey;
              return CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: _selectedCandidateKeys.contains(key),
                onChanged: (v) => setState(() {
                  if (v == true) {
                    _selectedCandidateKeys.add(key);
                  } else {
                    _selectedCandidateKeys.remove(key);
                  }
                }),
                title: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: c.protocol == 'tcp'
                            ? Colors.blue.withAlpha(30)
                            : Colors.purple.withAlpha(30),
                        borderRadius: BorderRadius.circular(3),
                      ),
                      child: Text(
                        c.protocol.toUpperCase(),
                        style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      ':${c.port}',
                      style: const TextStyle(fontFamily: 'monospace'),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 0,
                      ),
                      decoration: BoxDecoration(
                        color: confidenceColor.withAlpha(30),
                        borderRadius: BorderRadius.circular(3),
                      ),
                      child: Text(
                        '${loc.get('confidence_${c.confidence}')} (${c.confidence})',
                        style: TextStyle(fontSize: 10, color: confidenceColor),
                      ),
                    ),
                  ],
                ),
                subtitle: Text(
                  c.reason,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11),
                ),
              );
            }),
            const SizedBox(height: 10),
            FilledButton.icon(
              onPressed: () => _confirmSelected(game.gameId),
              icon: const Icon(Icons.check, size: 18),
              label: Text(loc.get('save_ports')),
            ),
          ] else
            Text(
              loc.get('no_candidates'),
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
          const SizedBox(height: 12),
          // delete
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => _deleteGame(game.gameId, game.displayName),
              icon: const Icon(
                Icons.delete_outline,
                size: 18,
                color: Colors.red,
              ),
              label: Text(
                loc.get('delete_game'),
                style: const TextStyle(color: Colors.red),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // 鈹€鈹€ actions 鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€

  Future<void> _openAddGame([String? executablePath]) async {
    final game = await showDialog<GameProfileDto>(
      context: context,
      builder: (_) => AddGameForm(
        client: widget.client,
        initialExecutablePath: executablePath,
      ),
    );
    if (game != null) _refresh();
  }

  void _handlePageDrop(DropDoneDetails details) {
    setState(() => _draggingExecutable = false);
    final draft = _draftFromDroppedFiles(details.files);
    if (draft == null) {
      setState(() => _error = Localization().get('invalid_exe_path'));
      return;
    }
    setState(() => _error = null);
    _openAddGame(draft.executablePath);
  }

  Future<void> _confirmSelected(String gameId) async {
    final tcp = <int>[];
    final udp = <int>[];
    for (final key in _selectedCandidateKeys) {
      final parts = key.split(':');
      final proto = parts[0];
      final port = int.tryParse(parts[1]) ?? 0;
      if (proto == 'tcp') {
        tcp.add(port);
      } else {
        udp.add(port);
      }
    }
    if (tcp.isEmpty && udp.isEmpty) return;
    try {
      await widget.client.confirmGamePorts(
        gameId,
        tcpPorts: tcp,
        udpPorts: udp,
      );
      _selectedCandidateKeys.clear();
    } catch (e) {
      setState(() => _error = e.toString());
    }
    _refresh();
  }

  Future<void> _deleteGame(String gameId, String name) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${Localization().get('delete_game')}: $name'),
        content: Text('${Localization().get('delete_game')} "$name"?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(Localization().get('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(Localization().get('delete_game')),
          ),
        ],
      ),
    );
    if (ok == true) {
      try {
        await widget.client.deleteGame(gameId);
        setState(() {
          _games = _games.where((game) => game.gameId != gameId).toList();
          _expandedGameIds.remove(gameId);
          _snapshotsByGame.remove(gameId);
          _suggestionsByGame.remove(gameId);
          _scanningByGame.remove(gameId);
          _suggestingByGame.remove(gameId);
          _selectedCandidateKeys.clear();
          _error = null;
        });
        await _refresh();
      } catch (e) {
        if (e is BackendError && e.code == 'GAME_NOT_FOUND') {
          setState(() {
            _games = _games.where((game) => game.gameId != gameId).toList();
            _expandedGameIds.remove(gameId);
            _snapshotsByGame.remove(gameId);
            _suggestionsByGame.remove(gameId);
            _scanningByGame.remove(gameId);
            _suggestingByGame.remove(gameId);
            _selectedCandidateKeys.clear();
            _error = null;
          });
          await _refresh();
          return;
        }
        setState(() => _error = e.toString());
      }
    }
  }

  Widget _buildRecommendationCard(
    GameProfileDto game,
    ProfileSuggestionDto suggestion,
    Localization loc,
    ThemeData theme,
  ) {
    final scheme = theme.colorScheme;
    final hasSafePorts = _canApplySuggestion(suggestion);
    final primaryWarning = _localizedPrimaryWarning(suggestion, loc);
    final bestPort = selectBestCandidatePort(suggestion);

    // Prepare advanced info lists
    final snapshots = _snapshotsByGame[game.gameId] ?? [];
    final latestSnapshot = snapshots.isNotEmpty ? snapshots.last : null;
    final steamAppId =
        suggestion.diagnostics['steam_appid']?.toString() ??
        latestSnapshot?.steamAppid ??
        '';
    final detectedPlatform = suggestion.platform;
    final processTree = latestSnapshot?.processTree ?? [];
    final observedTcpPorts =
        snapshots
            .expand((s) => s.observations)
            .where((o) => o.protocol == 'tcp')
            .map((o) => o.localPort)
            .toSet()
            .toList()
          ..sort();
    final observedUdpPorts =
        snapshots
            .expand((s) => s.observations)
            .where((o) => o.protocol == 'udp')
            .map((o) => o.localPort)
            .toSet()
            .toList()
          ..sort();
    final ignoredNoiseCount = snapshots
        .expand((s) => s.observations)
        .where((o) => o.confidence == 'ignored')
        .length;
    final matchedSteamPresets =
        suggestion.diagnostics['matched_steam_presets'] as List? ?? [];
    final steamP2pSuspicion =
        suggestion.diagnostics['steam_p2p_suspicion']?.toString() ?? 'none';
    final sdrSuspicion =
        suggestion.diagnostics['sdr_suspicion']?.toString() ?? 'none';

    return Card(
      key: Key('suggestion_card_${game.gameId}'),
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.recommend, color: scheme.primary),
                const SizedBox(width: 8),
                Text(
                  loc.get('profileRecommendation'),
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (suggestion.gameName != null && suggestion.gameName!.isNotEmpty)
              _buildCardRow('Game', suggestion.gameName!),
            _buildCardRow(
              loc.get('detectedPlatform'),
              suggestion.platform.toUpperCase(),
            ),
            _buildCardRow(
              loc.get('recommendedMode'),
              _getRecommendedModeLabel(suggestion.recommendedMode, loc),
            ),
            _buildCardRow(
              loc.get('confidence'),
              loc.get('confidence_${suggestion.confidence}'),
            ),
            if (bestPort != null) ...[
              const SizedBox(height: 8),
              _buildRecommendedPortLine(suggestion, bestPort, loc, theme),
              const SizedBox(height: 8),
              _buildBestPortShortcut(
                bestPort,
                loc,
                theme,
                onPressed: widget.onUsePortInRoomConnection == null
                    ? null
                    : () => _useBestPortInRoomConnection(
                        suggestion: suggestion,
                        source: 'saved_game_scan',
                        gameName: game.displayName,
                        executablePath: game.executablePath,
                      ),
              ),
            ],
            if (primaryWarning != null) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.amber.shade50,
                  border: Border.all(color: Colors.amber.shade200),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.warning_amber_rounded,
                      color: Colors.orange,
                      size: 18,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        primaryWarning,
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.black87,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),
            Row(
              children: [
                FilledButton.icon(
                  key: Key('apply_suggestion_btn_${game.gameId}'),
                  onPressed: hasSafePorts
                      ? () => _applySuggestion(game, suggestion)
                      : null,
                  icon: const Icon(Icons.check),
                  label: Text(loc.get('applyRecommendedProfile')),
                ),
              ],
            ),
            const Divider(height: 24),
            ExpansionTile(
              key: Key('advanced_diagnostics_tile_${game.gameId}'),
              initiallyExpanded: false,
              title: Text(
                loc.get('advancedDiagnostics'),
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
              children: [
                _buildAdvancedRow(
                  'Steam AppID',
                  steamAppId.isEmpty ? '(none)' : steamAppId,
                ),
                _buildAdvancedRow(
                  loc.get('detectedPlatform'),
                  detectedPlatform,
                ),
                _buildAdvancedRow(
                  loc.get('processTree'),
                  processTree.isEmpty
                      ? '(empty)'
                      : processTree
                            .map((p) => '${p.pid}: ${p.name} (${p.exe})')
                            .join('\n'),
                ),
                _buildAdvancedRow(
                  loc.get('observedTcpPorts'),
                  observedTcpPorts.isEmpty
                      ? '(none)'
                      : observedTcpPorts.join(', '),
                ),
                _buildAdvancedRow(
                  loc.get('observedUdpPorts'),
                  observedUdpPorts.isEmpty
                      ? '(none)'
                      : observedUdpPorts.join(', '),
                ),
                _buildAdvancedRow(
                  loc.get('ignoredNoise'),
                  ignoredNoiseCount.toString(),
                ),
                _buildAdvancedRow(
                  loc.get('matchedSteamPresets'),
                  matchedSteamPresets.isEmpty
                      ? '(none)'
                      : matchedSteamPresets.join(', '),
                ),
                _buildAdvancedRow(
                  loc.get('steamP2pSuspicion'),
                  steamP2pSuspicion,
                ),
                _buildAdvancedRow(loc.get('sdrSuspicion'), sdrSuspicion),
                _buildAdvancedRow(
                  loc.get('candidateRules'),
                  suggestion.candidateRules.isEmpty
                      ? '(none)'
                      : suggestion.candidateRules
                            .map(
                              (r) =>
                                  '${r.protocol.toUpperCase()} :${r.localPort} -> :${r.targetPort} (${r.confidence})',
                            )
                            .join('\n'),
                ),
                _buildAdvancedRow(
                  loc.get('generatedProfileJson'),
                  const JsonEncoder.withIndent(
                    '  ',
                  ).convert(suggestion.toJson()),
                  maxValueHeight: 280,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDirectRecommendationCard(
    RunningGameCandidateDto candidate,
    ProfileSuggestionDto suggestion,
    Localization loc,
    ThemeData theme,
  ) {
    final scheme = theme.colorScheme;
    final primaryWarning = _localizedPrimaryWarning(suggestion, loc);
    final bestPort = selectBestCandidatePort(suggestion);
    return Card(
      key: Key(
        'direct_suggestion_card_${_runningCandidateWidgetKey(candidate)}',
      ),
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.recommend, color: scheme.primary, size: 18),
                const SizedBox(width: 8),
                Text(
                  loc.get('profileRecommendation'),
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (suggestion.gameName != null && suggestion.gameName!.isNotEmpty)
              _buildCardRow('Game', suggestion.gameName!),
            _buildCardRow(
              loc.get('detectedPlatform'),
              suggestion.platform.toUpperCase(),
            ),
            _buildCardRow(
              loc.get('recommendedMode'),
              _getRecommendedModeLabel(suggestion.recommendedMode, loc),
            ),
            _buildCardRow(
              loc.get('confidence'),
              loc.get('confidence_${suggestion.confidence}'),
            ),
            if (bestPort != null) ...[
              const SizedBox(height: 8),
              _buildRecommendedPortLine(suggestion, bestPort, loc, theme),
              const SizedBox(height: 8),
              _buildBestPortShortcut(
                bestPort,
                loc,
                theme,
                onPressed: widget.onUsePortInRoomConnection == null
                    ? null
                    : () => _useBestPortInRoomConnection(
                        suggestion: suggestion,
                        source: 'running_game_direct_scan',
                        gameName: _candidateTitle(candidate),
                        executablePath: candidate.exe,
                      ),
              ),
            ],
            if (primaryWarning != null) ...[
              const SizedBox(height: 8),
              Text(
                primaryWarning,
                style: TextStyle(fontSize: 12, color: theme.colorScheme.error),
              ),
            ],
            const Divider(height: 20),
            _buildAdvancedRow(
              loc.get('candidateRules'),
              suggestion.candidateRules.isEmpty
                  ? '(none)'
                  : suggestion.candidateRules
                        .map(
                          (r) =>
                              '${r.protocol.toUpperCase()} :${r.localPort} -> :${r.targetPort} (${r.confidence})',
                        )
                        .join('\n'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRecommendedPortLine(
    ProfileSuggestionDto suggestion,
    BestCandidatePort best,
    Localization loc,
    ThemeData theme,
  ) {
    final tied = hasTiedTopCandidates(suggestion);
    if (tied) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.checklist_rtl, size: 18, color: theme.colorScheme.primary),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              loc.get('multipleHighConfidencePorts'),
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      );
    }
    return Text(
      '${loc.get('recommendedPort')}: ${best.displayProtocol} ${best.port}',
      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
    );
  }

  Widget _buildBestPortShortcut(
    BestCandidatePort best,
    Localization loc,
    ThemeData theme, {
    required VoidCallback? onPressed,
  }) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Wrap(
        spacing: 10,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            '${loc.get('bestCandidatePort')}: ${best.displayProtocol} ${best.port}',
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          OutlinedButton.icon(
            key: const Key('use_port_in_room_connection'),
            onPressed: onPressed,
            icon: const Icon(Icons.meeting_room_outlined),
            label: Text(loc.get('usePortInRoomConnection')),
          ),
        ],
      ),
    );
  }

  Widget _buildCardRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(
            width: 140,
            child: Text(
              label,
              style: const TextStyle(fontWeight: FontWeight.w500),
            ),
          ),
          Expanded(child: Text(value)),
        ],
      ),
    );
  }

  Widget _buildAdvancedRow(
    String label,
    String value, {
    double? maxValueHeight,
  }) {
    final valueText = SelectableText(
      value,
      style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 160,
            child: Text(
              label,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
            ),
          ),
          Expanded(
            child: maxValueHeight == null
                ? valueText
                : ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: maxValueHeight),
                    child: SingleChildScrollView(child: valueText),
                  ),
          ),
        ],
      ),
    );
  }
}

// 鈹€鈹€ Add Game Form 鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€

ExecutablePathDraft? _draftFromDroppedFiles(List<dynamic> files) {
  for (final file in files) {
    Object? path;
    try {
      path = file.path;
    } catch (_) {
      path = null;
    }
    if (path is! String) {
      continue;
    }
    final normalized = normalizeDroppedExecutablePath(path);
    if (normalized == null) {
      continue;
    }
    final draft = executablePathDraftFromPath(normalized);
    if (draft != null) {
      return draft;
    }
  }
  return null;
}

class AddGameForm extends StatefulWidget {
  const AddGameForm({
    super.key,
    required this.client,
    this.initialExecutablePath,
  });

  final BackendClient client;
  final String? initialExecutablePath;

  @override
  State<AddGameForm> createState() => _AddGameFormState();
}

class _AddGameFormState extends State<AddGameForm> {
  final _nameCtrl = TextEditingController();
  final _pathCtrl = TextEditingController();
  final _workDirCtrl = TextEditingController();
  final _argsCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  bool _busy = false;
  String? _error;
  String? _lastAutoName;
  String? _lastAutoWorkDir;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialExecutablePath;
    if (initial != null) {
      final draft = executablePathDraftFromPath(initial);
      if (draft != null) {
        _fillFromExecutableDraft(draft);
      }
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _pathCtrl.dispose();
    _workDirCtrl.dispose();
    _argsCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  void _applyExecutablePath({bool showErrors = false}) {
    final path = cleanExecutablePathInput(_pathCtrl.text);
    if (path.isEmpty) {
      return;
    }
    final draft = executablePathDraftFromPath(path);
    if (draft == null) {
      if (showErrors) {
        setState(() => _error = Localization().get('invalid_exe_path'));
      }
      return;
    }

    setState(() {
      _fillFromExecutableDraft(draft);
      _error = null;
    });
  }

  void _fillFromExecutableDraft(ExecutablePathDraft draft) {
    if (_pathCtrl.text != draft.executablePath) {
      _pathCtrl.text = draft.executablePath;
      _pathCtrl.selection = TextSelection.collapsed(
        offset: draft.executablePath.length,
      );
    }
    if (_nameCtrl.text.trim().isEmpty || _nameCtrl.text == _lastAutoName) {
      _nameCtrl.text = draft.displayName;
      _lastAutoName = draft.displayName;
    }
    if (_workDirCtrl.text.trim().isEmpty ||
        _workDirCtrl.text == _lastAutoWorkDir) {
      _workDirCtrl.text = draft.workingDirectory;
      _lastAutoWorkDir = draft.workingDirectory;
    }
  }

  void _handleDialogDrop(DropDoneDetails details) {
    final draft = _draftFromDroppedFiles(details.files);
    if (draft == null) {
      setState(() => _error = Localization().get('invalid_exe_path'));
      return;
    }
    setState(() {
      _fillFromExecutableDraft(draft);
      _error = null;
    });
  }

  Future<void> _create() async {
    _applyExecutablePath(showErrors: true);
    final executablePath = cleanExecutablePathInput(_pathCtrl.text);
    if (_nameCtrl.text.trim().isEmpty || executablePath.isEmpty) return;
    if (!isExeExecutablePath(executablePath)) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final game = await widget.client.createGame(
        displayName: _nameCtrl.text.trim(),
        executablePath: executablePath,
        workingDirectory: _workDirCtrl.text.trim().isEmpty
            ? null
            : _workDirCtrl.text.trim(),
        launchArgs: _argsCtrl.text.trim().isEmpty
            ? null
            : _argsCtrl.text.trim().split(RegExp(r'\s+')),
        notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
      );
      if (mounted) Navigator.of(context).pop(game);
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    final dialogBody = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 580),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      loc.get('add_game'),
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                  ),
                  IconButton(
                    tooltip: loc.get('close'),
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _nameCtrl,
                decoration: InputDecoration(
                  labelText: loc.get('game_name'),
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _pathCtrl,
                onChanged: (_) => _applyExecutablePath(),
                decoration: InputDecoration(
                  labelText: loc.get('executable_path'),
                  hintText: r'C:\Games\MyGame\MyGame.exe',
                  helperText: loc.get('manual_exe_path'),
                  border: const OutlineInputBorder(),
                  suffixIcon: TextButton(
                    onPressed: () => _applyExecutablePath(showErrors: true),
                    child: Text(loc.get('apply_exe_path')),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                loc.get('exe_path_autofill_note'),
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _workDirCtrl,
                decoration: InputDecoration(
                  labelText: loc.get('working_directory'),
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _argsCtrl,
                decoration: InputDecoration(
                  labelText: loc.get('launch_args'),
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _notesCtrl,
                maxLines: 2,
                decoration: InputDecoration(
                  labelText: loc.get('notes'),
                  border: const OutlineInputBorder(),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                _MessageBanner(message: _error!, isError: true),
              ],
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _busy ? null : () => Navigator.of(context).pop(),
                    child: Text(loc.get('cancel')),
                  ),
                  const SizedBox(width: 12),
                  FilledButton.icon(
                    onPressed: _busy ? null : _create,
                    icon: const Icon(Icons.add),
                    label: Text(
                      loc.get('add_game'),
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    return Dialog(
      child: disableDesktopDropForTesting
          ? dialogBody
          : DropTarget(onDragDone: _handleDialogDrop, child: dialogBody),
    );
  }
}

// 鈹€鈹€ shared widgets 鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€鈹€

class _MessageBanner extends StatelessWidget {
  const _MessageBanner({required this.message, this.isError = false});
  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isError
            ? scheme.errorContainer.withAlpha(120)
            : scheme.primaryContainer.withAlpha(120),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(
            isError ? Icons.error_outline : Icons.info_outline,
            size: 18,
            color: isError ? scheme.error : scheme.primary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 13,
                color: isError
                    ? scheme.onErrorContainer
                    : scheme.onPrimaryContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
