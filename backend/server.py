# -*- coding: utf-8 -*-
"""S2Pass Backend — stdlib HTTP server.

Binds 127.0.0.1 only. Exposes relay smoke session control endpoints.
Does not import network_core or adapters.

Manual real-core backend mode:
  S2PASS_BACKEND_RUNNER=real_core python -m backend.server
"""
from __future__ import annotations

import json
import os
import socket
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Tuple
from urllib.parse import urlparse

from backend.game_profiles import (
    ConfirmPortsRequest,
    CreateGameRequest,
    GameProfileStore,
)
from backend.advertised_address import AdvertisedAddressBuilder
from backend.lan_discovery import LanDiscovery, LanDiscoveryConfig
from backend.models import (
    BackendError,
    LanDiscoveryPeersResponse,
    LanDiscoveryStatusResponse,
    LanPeerDto,
)
from backend.nic_detector import (
    NicDetector,
    ObservedNetworkState,
    SubprocessCommandRunner as NicSubprocessCommandRunner,
)
from backend.nic_planner import PlanRequest, plan as plan_nic_changes
from backend.nic_applier import (
    AddSecondaryIpRequest,
    NicApplier,
    default_mutation_runner as nic_default_mutation_runner,
)
from backend.nic_coexistence import (
    CoexistenceEnabler,
    EnableCoexistenceRequest,
    default_mutation_runner as coexistence_default_mutation_runner,
    default_permission_checker as coexistence_default_permission_checker,
)
from backend.nic_restorer import (
    ManagedRestorer,
    RestoreManagedRequest,
    default_mutation_runner as restorer_default_mutation_runner,
)
from backend.nic_mutation_guard import NicMutationGuard
from backend.nic_socket_smoke import NicSocketSmoke, SocketSmokeRequest
from backend.process_port_detector import (
    PortObservation,
    ProcessInfo,
    ProcessPortDetectionError,
    ProcessPortDetector,
    ScanSnapshot,
    SubprocessCommandRunner as ProcessPortSubprocessCommandRunner,
)
from backend.profile_suggester import suggest_profile
from backend.running_game_detector import RunningGameDetector
from backend.steam_detector import SteamDetector
from backend.session_manager import SessionManager
from secondary_ip_manager import (
    InMemoryLeaseStore,
    JsonLeaseStore,
    SecondaryIpManager,
    SecondaryIpSystem,
    SubprocessCommandRunner,
    WindowsSecondaryIpSystem,
)

_START_TIME = time.time()
_VERSION = "0.6.0"
_UNMANAGED_SECONDARY_REASON = (
    "secondary_ip_present_without_current_session_marker"
)
_UNMANAGED_COEXISTENCE_REASON = (
    "dhcpstaticipcoexistence_enabled_without_current_session_marker"
)
_SCAN_SNAPSHOT_STAGES = frozenset({
    "before_launch",
    "after_launch",
    "main_menu",
    "multiplayer_menu",
    "room_created",
    "room_joined",
    "in_game",
    "manual",
})


def _make_error_dict(code: str, message: str, details: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
    d: Dict[str, Any] = {"code": code, "message": message}
    if details is not None:
        d["details"] = details
    return d


def _default_instance_name() -> str:
    name = socket.gethostname().strip()
    return name or "Co-opWinG"


def _unmanaged_secondary_candidates(
    state: ObservedNetworkState,
    managed_secondary: Optional[Dict[str, Any]],
) -> List[Dict[str, Any]]:
    """Return observed Secondary IPs not covered by the current-session marker."""
    marker_guid = None
    marker_ip = None
    if managed_secondary is not None:
        guid = managed_secondary.get("adapter_guid")
        ip_address = managed_secondary.get("ip_address")
        marker_guid = guid if isinstance(guid, str) and guid else None
        marker_ip = (
            ip_address
            if isinstance(ip_address, str) and ip_address
            else None
        )

    candidates = []
    for adapter in state.adapters:
        for secondary in adapter.existing_secondary_ipv4:
            marker_matches = (
                marker_guid is not None
                and marker_ip is not None
                and adapter.adapter_guid == marker_guid
                and secondary.ip_address == marker_ip
            )
            if marker_matches:
                continue
            candidates.append({
                "adapter_guid": adapter.adapter_guid,
                "interface_index": adapter.interface_index,
                "interface_alias": adapter.adapter_alias,
                "ip_address": secondary.ip_address,
                "prefix_length": secondary.prefix_length,
                "skip_as_source": secondary.skip_as_source,
                "reason": _UNMANAGED_SECONDARY_REASON,
            })
    return candidates


def _unmanaged_coexistence_candidates(
    state: ObservedNetworkState,
    managed_coexistence: Optional[Dict[str, Any]],
) -> List[Dict[str, Any]]:
    """Return enabled coexistence settings without an exact session marker."""
    marker_guid = None
    marker_index = None
    if managed_coexistence is not None:
        guid = managed_coexistence.get("adapter_guid")
        interface_index = managed_coexistence.get("interface_index")
        marker_guid = guid if isinstance(guid, str) and guid else None
        marker_index = (
            interface_index
            if isinstance(interface_index, int)
            and not isinstance(interface_index, bool)
            else None
        )

    candidates = []
    for adapter in state.adapters:
        if adapter.dhcpstaticipcoexistence_state != "enabled":
            continue
        marker_matches = (
            marker_guid is not None
            and marker_index is not None
            and adapter.adapter_guid == marker_guid
            and adapter.interface_index == marker_index
        )
        if marker_matches:
            continue
        candidates.append({
            "adapter_guid": adapter.adapter_guid,
            "interface_index": adapter.interface_index,
            "interface_alias": adapter.adapter_alias,
            "state": adapter.dhcpstaticipcoexistence_state,
            "reason": _UNMANAGED_COEXISTENCE_REASON,
        })
    return candidates


class _NoopSecondaryIpSystem(SecondaryIpSystem):
    def has_ip_mutation_permission(self) -> bool:
        return False

    def list_interfaces(self):
        return []

    def list_interface_ipv4(self, interface_index: int):
        return []


def _default_secondary_ip_manager(runner_mode: Optional[str]) -> SecondaryIpManager:
    mode = str(runner_mode or "").strip().lower()
    if mode == "real_core" and sys.platform == "win32":
        base = os.environ.get("LOCALAPPDATA", os.path.expanduser("~"))
        lease_path = Path(base) / "Co-opWinG" / "secondary_ip_leases.json"
        return SecondaryIpManager(
            WindowsSecondaryIpSystem(SubprocessCommandRunner()),
            JsonLeaseStore(lease_path),
        )
    return SecondaryIpManager(_NoopSecondaryIpSystem(), InMemoryLeaseStore())


class _LanDiscoveryService:
    """HTTP-facing lifecycle wrapper for one LanDiscovery instance."""

    def __init__(
        self,
        config: LanDiscoveryConfig,
        discovery_factory: Callable[[LanDiscoveryConfig], Any] = LanDiscovery,
    ) -> None:
        self._config = config
        self._discovery = discovery_factory(config)
        self._running = False
        self._lock = threading.RLock()

    def status(self) -> LanDiscoveryStatusResponse:
        with self._lock:
            running = self._running
            peer_id = self._discovery.peer_id if running else None
            peer_count = len(self._discovery.get_peers()) if running else 0
            return LanDiscoveryStatusResponse(
                running=running,
                peer_id=peer_id,
                instance_name=self._config.instance_name,
                service_port=self._config.service_port,
                broadcast_port=self._config.broadcast_port,
                peer_count=peer_count,
            )

    def start(self) -> LanDiscoveryStatusResponse:
        with self._lock:
            if self._running:
                return self.status()
            try:
                self._discovery.start()
            except Exception:
                self._running = False
                try:
                    self._discovery.stop()
                except Exception:
                    pass
                raise
            self._running = True
            return self.status()

    def stop(self) -> LanDiscoveryStatusResponse:
        with self._lock:
            if self._running:
                self._discovery.stop()
                self._running = False
            return self.status()

    def peers(self) -> LanDiscoveryPeersResponse:
        with self._lock:
            if not self._running:
                return LanDiscoveryPeersResponse(running=False, peers=[])
            now = time.monotonic()
            peers = [
                LanPeerDto(
                    peer_id=peer.peer_id,
                    name=peer.name,
                    host=peer.host,
                    port=peer.port,
                    version=peer.version,
                    last_seen_age_seconds=max(0.0, now - peer.last_seen),
                )
                for peer in self._discovery.get_peers()
            ]
            return LanDiscoveryPeersResponse(running=True, peers=peers)


class _BackendHandler(BaseHTTPRequestHandler):
    """Request handler — one instance per request (stdlib threading model)."""

    # set by the server factory
    manager: SessionManager = None  # type: ignore[assignment]
    lan_discovery: _LanDiscoveryService = None  # type: ignore[assignment]
    game_profiles: GameProfileStore = None  # type: ignore[assignment]
    process_port_detector: ProcessPortDetector = None  # type: ignore[assignment]
    running_game_detector: RunningGameDetector = None  # type: ignore[assignment]
    nic_detector: NicDetector = None  # type: ignore[assignment]
    nic_applier: NicApplier = None  # type: ignore[assignment]
    nic_coexistence_enabler: CoexistenceEnabler = None  # type: ignore[assignment]
    nic_restorer: ManagedRestorer = None  # type: ignore[assignment]
    nic_socket_smoke: NicSocketSmoke = None  # type: ignore[assignment]
    managed_secondary_marker: Callable[[], Optional[Dict[str, Any]]] = (
        lambda: None
    )
    managed_coexistence_marker: Callable[[], Optional[Dict[str, Any]]] = (
        lambda: None
    )

    # suppress stderr logging of every request in tests
    quiet: bool = False

    def log_message(self, fmt: str, *args: Any) -> None:
        if not self.quiet:
            super().log_message(fmt, *args)

    # ------------------------------------------------------------------
    # routing
    # ------------------------------------------------------------------

    def _route(self) -> Tuple[str, Optional[str]]:
        """Return (endpoint_key, session_id_or_None)."""
        parsed = urlparse(self.path)
        path = parsed.path.rstrip("/") or "/"
        parts = [p for p in path.split("/") if p]

        if self.command == "GET" and path == "/health":
            return ("health", None)
        if path == "/api/lan-discovery/status":
            if self.command == "GET":
                return ("lan_discovery_status", None)
            return ("method_not_allowed", None)
        if path == "/api/lan-discovery/start":
            if self.command == "POST":
                return ("lan_discovery_start", None)
            return ("method_not_allowed", None)
        if path == "/api/lan-discovery/stop":
            if self.command == "POST":
                return ("lan_discovery_stop", None)
            return ("method_not_allowed", None)
        if path == "/api/lan-discovery/peers":
            if self.command == "GET":
                return ("lan_discovery_peers", None)
            return ("method_not_allowed", None)
        if path == "/api/secondary-ip/recommendation":
            if self.command == "GET":
                return ("secondary_ip_recommendation", None)
            return ("method_not_allowed", None)
        if path == "/api/secondary-ip/release":
            if self.command == "POST":
                return ("secondary_ip_release", None)
            return ("method_not_allowed", None)
        if path == "/api/secondary-ip/status":
            if self.command == "GET":
                return ("secondary_ip_status", None)
            return ("method_not_allowed", None)
        if path == "/process-ports/scan":
            if self.command == "POST":
                return ("process_ports_scan", None)
            return ("method_not_allowed", None)
        if path == "/process-ports/scan-snapshot":
            if self.command == "POST":
                return ("process_ports_scan_snapshot", None)
            return ("method_not_allowed", None)
        if path == "/process-ports/suggest-profile":
            if self.command == "POST":
                return ("process_ports_suggest_profile", None)
            return ("method_not_allowed", None)
        if path == "/process-ports/running-games":
            if self.command == "GET":
                return ("process_ports_running_games", None)
            return ("method_not_allowed", None)
        if path == "/api/nic/observed-state":
            if self.command == "GET":
                return ("nic_observed_state", None)
            return ("method_not_allowed", None)
        if path == "/api/nic/managed-state":
            if self.command == "GET":
                return ("nic_managed_state", None)
            return ("method_not_allowed", None)
        if path == "/api/nic/dry-run":
            if self.command == "POST":
                return ("nic_dry_run", None)
            return ("method_not_allowed", None)
        if path == "/api/nic/add-secondary-ip":
            if self.command == "POST":
                return ("nic_add_secondary_ip", None)
            return ("method_not_allowed", None)
        if path == "/api/nic/enable-coexistence":
            if self.command == "POST":
                return ("nic_enable_coexistence", None)
            return ("method_not_allowed", None)
        if path == "/api/nic/restore-managed":
            if self.command == "POST":
                return ("nic_restore_managed", None)
            return ("method_not_allowed", None)
        if path == "/api/nic/socket-smoke":
            if self.command == "POST":
                return ("nic_socket_smoke", None)
            return ("method_not_allowed", None)
        if self.command == "POST" and path == "/sessions/create":
            return ("create", None)
        if self.command == "POST" and path == "/sessions/join":
            return ("join", None)
        if self.command == "GET" and path == "/sessions":
            return ("list", None)
        if len(parts) == 3 and parts[0] == "sessions" and parts[2] == "status":
            if self.command == "GET":
                return ("status", parts[1])
            return ("method_not_allowed", None)
        if len(parts) == 3 and parts[0] == "sessions" and parts[2] == "stop":
            if self.command == "POST":
                return ("stop", parts[1])
            return ("method_not_allowed", None)
        if len(parts) == 3 and parts[0] == "sessions" and parts[2] == "logs":
            if self.command == "GET":
                return ("logs", parts[1])
            return ("method_not_allowed", None)
        if len(parts) >= 2 and parts[0] == "sessions":
            return ("not_found", None)

        # game profiles endpoints
        if path == "/api/games" or path == "/api/games/":
            if self.command == "GET":
                return ("games_list", None)
            if self.command == "POST":
                return ("games_create", None)
            return ("method_not_allowed", None)
        if len(parts) >= 2 and parts[0] == "api" and parts[1] == "games":
            if len(parts) == 3:
                game_id = parts[2]
                if self.command == "GET":
                    return ("games_get", game_id)
                if self.command == "DELETE":
                    return ("games_delete", game_id)
                return ("method_not_allowed", None)
            if len(parts) == 4:
                game_id = parts[2]
                action = parts[3]
                if self.command == "POST":
                    if action == "scan-ports":
                        return ("games_scan_ports", game_id)
                    if action == "confirm-ports":
                        return ("games_confirm_ports", game_id)
                return ("method_not_allowed", None)
            return ("not_found", None)

        return ("not_found", None)

    # ------------------------------------------------------------------
    # dispatch
    # ------------------------------------------------------------------

    def do_GET(self) -> None:
        key, sid = self._route()
        if key == "health":
            self._handle_health()
        elif key == "lan_discovery_status":
            self._handle_lan_discovery_status()
        elif key == "lan_discovery_peers":
            self._handle_lan_discovery_peers()
        elif key == "secondary_ip_recommendation":
            self._handle_secondary_ip_recommendation()
        elif key == "secondary_ip_release":
            self._handle_secondary_ip_release()
        elif key == "secondary_ip_status":
            self._handle_secondary_ip_status()
        elif key == "nic_observed_state":
            self._handle_nic_observed_state()
        elif key == "nic_managed_state":
            self._handle_nic_managed_state()
        elif key == "status":
            self._handle_status(sid)
        elif key == "logs":
            self._handle_logs(sid)
        elif key == "list":
            self._handle_list()
        elif key == "process_ports_running_games":
            self._handle_process_ports_running_games()
        elif key == "games_list":
            self._handle_games_list()
        elif key == "games_get":
            self._handle_games_get(sid)
        elif key == "method_not_allowed":
            self._send_error(405, "METHOD_NOT_ALLOWED", "Method not allowed")
        else:
            self._send_error(404, "NOT_FOUND", "Not found")

    def do_POST(self) -> None:
        key, sid = self._route()
        if key == "create":
            self._handle_create()
        elif key == "lan_discovery_start":
            self._handle_lan_discovery_start()
        elif key == "lan_discovery_stop":
            self._handle_lan_discovery_stop()
        elif key == "join":
            self._handle_join()
        elif key == "stop":
            self._handle_stop(sid)
        elif key == "games_create":
            self._handle_games_create()
        elif key == "games_scan_ports":
            self._handle_games_scan_ports(sid)
        elif key == "games_confirm_ports":
            self._handle_games_confirm_ports(sid)
        elif key == "secondary_ip_release":
            self._handle_secondary_ip_release()
        elif key == "process_ports_scan":
            self._handle_process_ports_scan()
        elif key == "process_ports_scan_snapshot":
            self._handle_process_ports_scan_snapshot()
        elif key == "process_ports_suggest_profile":
            self._handle_process_ports_suggest_profile()
        elif key == "nic_dry_run":
            self._handle_nic_dry_run()
        elif key == "nic_add_secondary_ip":
            self._handle_nic_add_secondary_ip()
        elif key == "nic_enable_coexistence":
            self._handle_nic_enable_coexistence()
        elif key == "nic_restore_managed":
            self._handle_nic_restore_managed()
        elif key == "nic_socket_smoke":
            self._handle_nic_socket_smoke()
        elif key == "method_not_allowed":
            self._send_error(405, "METHOD_NOT_ALLOWED", "Method not allowed")
        else:
            self._send_error(404, "NOT_FOUND", "Not found")

    def do_DELETE(self) -> None:
        key, sid = self._route()
        if key == "games_delete":
            self._handle_games_delete(sid)
        elif key == "method_not_allowed":
            self._send_error(405, "METHOD_NOT_ALLOWED", "Method not allowed")
        else:
            self._send_error(404, "NOT_FOUND", "Not found")

    def do_PUT(self) -> None:
        self._send_error(405, "METHOD_NOT_ALLOWED", "Method not allowed")

    def do_PATCH(self) -> None:
        self._send_error(405, "METHOD_NOT_ALLOWED", "Method not allowed")

    # ------------------------------------------------------------------
    # endpoint handlers
    # ------------------------------------------------------------------

    def _handle_health(self) -> None:
        self._send_json(200, {
            "status": "ok",
            "version": _VERSION,
            "uptime_seconds": round(time.time() - _START_TIME, 1),
            "backend": "s2pass",
            "mode": self.manager.runner_mode,
            "backend_admin": self.manager.backend_has_ip_mutation_permission(),
        })

    def _handle_lan_discovery_status(self) -> None:
        self._send_json(200, self.lan_discovery.status().to_dict())

    def _handle_lan_discovery_start(self) -> None:
        try:
            status = self.lan_discovery.start()
        except OSError as exc:
            self._send_error(
                503,
                "LAN_DISCOVERY_START_FAILED",
                "LAN discovery failed to start",
                {"reason": str(exc)},
            )
            return
        except Exception as exc:
            self._send_error(
                500,
                "LAN_DISCOVERY_START_FAILED",
                "LAN discovery failed to start",
                {"reason": str(exc)},
            )
            return
        self._send_json(200, status.to_dict())

    def _handle_lan_discovery_stop(self) -> None:
        self._send_json(200, self.lan_discovery.stop().to_dict())

    def _handle_lan_discovery_peers(self) -> None:
        self._send_json(200, self.lan_discovery.peers().to_dict())

    def _handle_secondary_ip_recommendation(self) -> None:
        self._send_json(200, self.manager.secondary_ip_recommendation())

    def _handle_secondary_ip_release(self) -> None:
        self._send_json(200, self.manager.release_secondary_ip())

    def _handle_secondary_ip_status(self) -> None:
        self._send_json(200, self.manager.secondary_ip_status())

    def _handle_process_ports_scan(self) -> None:
        body = self._read_body()
        if body is None:
            return
        pid = body.get("pid")
        if type(pid) is not int or pid <= 0:
            self._send_error(
                400,
                "INVALID_PID",
                "PID must be a positive integer",
                {"field": "pid"},
            )
            return
        try:
            result = self.process_port_detector.scan_pid(pid)
        except ProcessPortDetectionError as exc:
            status = 400 if exc.code == "INVALID_PID" else 500
            self._send_error(status, exc.code, exc.message, {"pid": pid})
            return
        self._send_json(200, result.to_dict())

    def _handle_process_ports_scan_snapshot(self) -> None:
        body = self._read_body()
        if body is None:
            return

        target_pid = body.get("target_pid")
        if target_pid is not None and (type(target_pid) is not int or target_pid <= 0):
            self._send_error(
                400,
                "INVALID_REQUEST",
                "target_pid must be a positive integer",
                {"field": "target_pid"},
            )
            return

        target_exe = body.get("target_exe")
        if target_exe is not None and not isinstance(target_exe, str):
            self._send_error(
                400,
                "INVALID_REQUEST",
                "target_exe must be a string",
                {"field": "target_exe"},
            )
            return

        stage = body.get("stage", "manual")
        if not isinstance(stage, str) or stage not in _SCAN_SNAPSHOT_STAGES:
            self._send_error(
                400,
                "INVALID_REQUEST",
                "stage must be a supported scan snapshot stage",
                {"field": "stage", "allowed": sorted(_SCAN_SNAPSHOT_STAGES)},
            )
            return

        platform_hint = body.get("platform_hint")
        if platform_hint is not None and not isinstance(platform_hint, str):
            self._send_error(
                400,
                "INVALID_REQUEST",
                "platform_hint must be a string",
                {"field": "platform_hint"},
            )
            return

        try:
            snapshot = self.process_port_detector.scan_snapshot(
                target_pid=target_pid,
                target_exe=target_exe,
                stage=stage,
                platform_hint=platform_hint,
            )
        except ProcessPortDetectionError as exc:
            self._send_error(
                400,
                exc.code if exc.code.startswith("INVALID_") else "SCAN_FAILED",
                exc.message,
                {"target_pid": target_pid, "stage": stage},
            )
            return
        except Exception as exc:
            self._send_error(
                500,
                "SCAN_FAILED",
                f"Port scan snapshot failed: {exc}",
            )
            return
        self._send_json(200, snapshot.to_dict())

    def _handle_process_ports_suggest_profile(self) -> None:
        body = self._read_body()
        if body is None:
            return

        snapshots_raw = body.get("snapshots")
        if not isinstance(snapshots_raw, list):
            self._send_error(
                400,
                "INVALID_REQUEST",
                "snapshots must be a list",
                {"field": "snapshots"},
            )
            return

        curated_profile = body.get("curated_profile")
        if curated_profile is not None and not isinstance(curated_profile, dict):
            self._send_error(
                400,
                "INVALID_REQUEST",
                "curated_profile must be an object",
                {"field": "curated_profile"},
            )
            return

        try:
            snapshots = [
                self._parse_scan_snapshot_dict(raw, index)
                for index, raw in enumerate(snapshots_raw)
            ]
            suggestion = suggest_profile(
                snapshots,
                platform_hint=self._optional_body_str(body, "platform_hint"),
                steam_appid=self._optional_body_str(body, "steam_appid"),
                game_name=self._optional_body_str(body, "game_name"),
                curated_profile=curated_profile,
            )
        except BackendError as exc:
            self._send_error(400, exc.code, exc.message, exc.details)
            return
        except (TypeError, ValueError) as exc:
            self._send_error(
                400,
                "INVALID_REQUEST",
                "Malformed scan snapshot",
                {"reason": str(exc)},
            )
            return

        data = suggestion.to_dict()
        data["apply_requires_confirmation"] = True
        self._send_json(200, data)

    def _handle_process_ports_running_games(self) -> None:
        try:
            candidates = self.running_game_detector.detect_running_games()
        except Exception:
            candidates = []
        self._send_json(
            200,
            {"games": [candidate.to_dict() for candidate in candidates]},
        )

    def _observe_nic_state(self) -> ObservedNetworkState:
        try:
            state = self.nic_detector.observe()
            if not isinstance(state, ObservedNetworkState):
                raise TypeError("NIC detector returned an unsupported payload")
            return state
        except Exception as exc:
            reason = f"NIC detector failed: {exc}"
            return ObservedNetworkState(
                observed_at=time.time(),
                last_error=reason,
                diagnostics=[reason],
            )

    @staticmethod
    def _infer_default_adapter_guid(
        state: ObservedNetworkState,
    ) -> Optional[str]:
        candidates = [
            adapter.adapter_guid
            for adapter in state.adapters
            if adapter.adapter_guid
            and adapter.primary_ipv4
            and adapter.default_route is not None
            and adapter.status.casefold() == "up"
        ]
        return candidates[0] if len(candidates) == 1 else None

    def _handle_nic_observed_state(self) -> None:
        state = self._observe_nic_state()
        payload = state.to_dict()
        payload["selected_adapter_guid"] = self._infer_default_adapter_guid(state)
        payload["unmanaged_secondary_candidates"] = (
            _unmanaged_secondary_candidates(
                state,
                self.managed_secondary_marker(),
            )
        )
        payload["unmanaged_coexistence_candidates"] = (
            _unmanaged_coexistence_candidates(
                state,
                self.managed_coexistence_marker(),
            )
        )
        self._send_json(200, payload)

    def _handle_nic_managed_state(self) -> None:
        secondary = self.managed_secondary_marker()
        coexistence = self.managed_coexistence_marker()
        self._send_json(200, {
            "schema_version": "0.5-C4b",
            "managed_secondary": (
                dict(secondary) if secondary is not None else None
            ),
            "managed_coexistence": (
                dict(coexistence) if coexistence is not None else None
            ),
            "commands_executed": [],
        })

    def _handle_nic_dry_run(self) -> None:
        body = self._read_body()
        if body is None:
            return
        state = self._observe_nic_state()
        request = PlanRequest(
            selected_adapter_guid=(
                body.get("selected_adapter_guid")
                if isinstance(body.get("selected_adapter_guid"), str)
                else None
            ),
            candidate_secondary_ipv4=(
                body.get("candidate_secondary_ipv4")
                if isinstance(body.get("candidate_secondary_ipv4"), str)
                else None
            ),
            candidate_prefix_length=body.get("candidate_prefix_length"),
            cross_subnet_override_enabled=(
                body.get("cross_subnet_override_enabled") is True
            ),
        )
        result = plan_nic_changes(state, request)
        payload = result.to_dict()
        dry_run = result.dry_run_plan.to_dict()
        payload.update({
            "managed_state_preview": dry_run["managed_state_preview"],
            "restore_preview": dry_run["restore_preview"],
            "warnings": dry_run["warnings"],
            "errors": dry_run["errors"],
            "blocked_reasons": dry_run["blocked_reasons"],
            "blocked_optional_changes": dry_run["blocked_optional_changes"],
            "will_not_do": dry_run["will_not_do"],
            "risk_level": dry_run["risk_level"],
            "requires_admin": dry_run["requires_admin"],
            "requires_explicit_confirmation": (
                dry_run["requires_explicit_confirmation"]
            ),
            "observed_at": state.observed_at,
            "diagnostics": list(state.diagnostics),
            "last_error": state.last_error,
        })
        self._send_json(200, payload)

    def _handle_nic_add_secondary_ip(self) -> None:
        body = self._read_body()
        if body is None:
            return
        request = AddSecondaryIpRequest(
            selected_adapter_guid=(
                body.get("selected_adapter_guid")
                if isinstance(body.get("selected_adapter_guid"), str)
                else None
            ),
            candidate_secondary_ipv4=(
                body.get("candidate_secondary_ipv4")
                if isinstance(body.get("candidate_secondary_ipv4"), str)
                else None
            ),
            candidate_prefix_length=body.get("candidate_prefix_length"),
            explicit_confirmation=(body.get("explicit_confirmation") is True),
            confirmation_text=(
                body.get("confirmation_text")
                if isinstance(body.get("confirmation_text"), str)
                else None
            ),
            cross_subnet_override_enabled=(
                body.get("cross_subnet_override_enabled") is True
            ),
            dry_run_plan_id=(
                body.get("dry_run_plan_id")
                if isinstance(body.get("dry_run_plan_id"), str)
                else None
            ),
        )
        result = self.nic_applier.add_secondary_ip(request)
        self._send_json(200, result.to_dict())

    def _handle_nic_enable_coexistence(self) -> None:
        body = self._read_body()
        if body is None:
            return
        request = EnableCoexistenceRequest(
            selected_adapter_guid=(
                body.get("selected_adapter_guid")
                if isinstance(body.get("selected_adapter_guid"), str)
                else None
            ),
            explicit_confirmation=(body.get("explicit_confirmation") is True),
            confirmation_text=(
                body.get("confirmation_text")
                if isinstance(body.get("confirmation_text"), str)
                else None
            ),
            expected_interface_index=(
                body.get("expected_interface_index")
                if isinstance(body.get("expected_interface_index"), int)
                and not isinstance(body.get("expected_interface_index"), bool)
                else None
            ),
            expected_current_state=(
                body.get("expected_current_state")
                if isinstance(body.get("expected_current_state"), str)
                else None
            ),
        )
        result = self.nic_coexistence_enabler.enable(request)
        self._send_json(200, result.to_dict())

    def _handle_nic_restore_managed(self) -> None:
        body = self._read_body()
        if body is None:
            return
        request = RestoreManagedRequest(
            selected_adapter_guid=(
                body.get("selected_adapter_guid")
                if isinstance(body.get("selected_adapter_guid"), str)
                else None
            ),
            explicit_confirmation=(body.get("explicit_confirmation") is True),
            confirmation_text=(
                body.get("confirmation_text")
                if isinstance(body.get("confirmation_text"), str)
                else None
            ),
            expected_interface_index=(
                body.get("expected_interface_index")
                if isinstance(body.get("expected_interface_index"), int)
                and not isinstance(body.get("expected_interface_index"), bool)
                else None
            ),
            expected_managed_ip=(
                body.get("expected_managed_ip")
                if isinstance(body.get("expected_managed_ip"), str)
                else None
            ),
            restore_coexistence_if_managed=(
                body.get("restore_coexistence_if_managed") is not False
            ),
        )
        result = self.nic_restorer.restore_managed(request)
        self._send_json(200, result.to_dict())

    def _handle_nic_socket_smoke(self) -> None:
        body = self._read_body()
        if body is None:
            return
        request = SocketSmokeRequest(
            selected_adapter_guid=(
                body.get("selected_adapter_guid")
                if isinstance(body.get("selected_adapter_guid"), str)
                else None
            ),
            host=body.get("host") if isinstance(body.get("host"), str) else None,
            port=body.get("port", 0),
            tcp=body.get("tcp") is not False,
            udp=body.get("udp") is not False,
            broadcast=body.get("broadcast") is True,
            allow_broadcast_send=body.get("allow_broadcast_send") is True,
            expected_interface_index=(
                body.get("expected_interface_index")
                if isinstance(body.get("expected_interface_index"), int)
                and not isinstance(body.get("expected_interface_index"), bool)
                else None
            ),
        )
        result = self.nic_socket_smoke.run(request)
        self._send_json(200, result.to_dict())

    def _handle_create(self) -> None:
        body = self._read_body()
        if body is None:
            return
        try:
            info = self.manager.create_session(body)
        except BackendError as exc:
            self._send_error(400, exc.code, exc.message, exc.details)
            return
        self._send_json(201, info.to_dict())

    def _handle_join(self) -> None:
        body = self._read_body()
        if body is None:
            return
        try:
            info = self.manager.join_session(body)
        except BackendError as exc:
            self._send_error(400, exc.code, exc.message, exc.details)
            return
        self._send_json(201, info.to_dict())

    def _handle_status(self, session_id: Optional[str]) -> None:
        if session_id is None:
            self._send_error(404, "NOT_FOUND", "Not found")
            return
        try:
            info = self.manager.get_session(session_id)
        except BackendError as exc:
            status = 404 if exc.code == "SESSION_NOT_FOUND" else 500
            self._send_error(status, exc.code, exc.message, exc.details)
            return
        self._send_json(200, info.to_dict())

    def _handle_stop(self, session_id: Optional[str]) -> None:
        if session_id is None:
            self._send_error(404, "NOT_FOUND", "Not found")
            return
        try:
            info = self.manager.stop_session(session_id)
        except BackendError as exc:
            status = 404 if exc.code == "SESSION_NOT_FOUND" else 409
            self._send_error(status, exc.code, exc.message, exc.details)
            return
        self._send_json(200, info.to_dict())

    def _handle_list(self) -> None:
        sessions = self.manager.list_sessions()
        self._send_json(200, {
            "sessions": [s.to_dict() for s in sessions],
        })

    def _handle_logs(self, session_id: Optional[str]) -> None:
        if session_id is None:
            self._send_error(404, "NOT_FOUND", "Not found")
            return
        try:
            events = self.manager.get_logs(session_id)
        except BackendError as exc:
            status = 404 if exc.code == "SESSION_NOT_FOUND" else 500
            self._send_error(status, exc.code, exc.message, exc.details)
            return
        self._send_json(200, {
            "session_id": session_id,
            "events": [e.to_dict() for e in events],
        })

    # ------------------------------------------------------------------
    # games endpoints
    # ------------------------------------------------------------------

    def _handle_games_list(self) -> None:
        profiles = self.game_profiles.list()
        self._send_json(200, {
            "games": [p.to_dict() for p in profiles],
        })

    def _handle_games_create(self) -> None:
        body = self._read_body()
        if body is None:
            return
        display_name = body.get("display_name")
        executable_path = body.get("executable_path")
        if not isinstance(display_name, str) or not display_name.strip():
            self._send_error(400, "INVALID_REQUEST", "display_name is required")
            return
        if not isinstance(executable_path, str) or not executable_path.strip():
            self._send_error(400, "INVALID_REQUEST", "executable_path is required")
            return
        request = CreateGameRequest(
            display_name=display_name.strip(),
            executable_path=executable_path.strip(),
            working_directory=body.get("working_directory") if isinstance(body.get("working_directory"), str) else None,
            launch_args=body.get("launch_args") if isinstance(body.get("launch_args"), list) else None,
            notes=body.get("notes") if isinstance(body.get("notes"), str) else None,
        )
        profile = self.game_profiles.create(request)
        self._send_json(201, profile.to_dict())

    def _handle_games_get(self, game_id: Optional[str]) -> None:
        if game_id is None:
            self._send_error(404, "NOT_FOUND", "Not found")
            return
        profile = self.game_profiles.get(game_id)
        if profile is None:
            self._send_error(404, "GAME_NOT_FOUND", "Game profile not found")
            return
        self._send_json(200, profile.to_dict())

    def _handle_games_delete(self, game_id: Optional[str]) -> None:
        if game_id is None:
            self._send_error(404, "NOT_FOUND", "Not found")
            return
        deleted = self.game_profiles.delete(game_id)
        if not deleted:
            self._send_error(404, "GAME_NOT_FOUND", "Game profile not found")
            return
        self._send_json(200, {"deleted": True, "game_id": game_id})

    def _handle_games_scan_ports(self, game_id: Optional[str]) -> None:
        if game_id is None:
            self._send_error(404, "NOT_FOUND", "Not found")
            return
        profile = self.game_profiles.get(game_id)
        if profile is None:
            self._send_error(404, "GAME_NOT_FOUND", "Game profile not found")
            return
        body = self._read_body()
        if body is None:
            return
        stage = str(body.get("stage", "manual"))
        process_id = body.get("process_id") if body.get("process_id") is not None else None
        include_low = bool(body.get("include_low_confidence", False))
        try:
            runner = SubprocessCommandRunner()
            detector = ProcessPortDetector(runner)
            result = detector.scan(
                process_name=Path(profile.executable_path).stem if profile.executable_path else None,
                process_id=process_id,
                stage=stage,
                include_low_confidence=include_low,
            )
        except Exception as exc:
            self._send_error(500, "SCAN_FAILED", f"Port scan failed: {exc}")
            return
        self.game_profiles.update_candidates(game_id, result.candidates)
        self._send_json(200, result.to_dict())

    def _handle_games_confirm_ports(self, game_id: Optional[str]) -> None:
        if game_id is None:
            self._send_error(404, "NOT_FOUND", "Not found")
            return
        profile = self.game_profiles.get(game_id)
        if profile is None:
            self._send_error(404, "GAME_NOT_FOUND", "Game profile not found")
            return
        body = self._read_body()
        if body is None:
            return
        request = ConfirmPortsRequest(
            tcp_ports=[int(p) for p in body.get("tcp_ports", []) if isinstance(p, (int, float))],
            udp_ports=[int(p) for p in body.get("udp_ports", []) if isinstance(p, (int, float))],
        )
        updated = self.game_profiles.confirm_ports(game_id, request)
        if updated is None:
            self._send_error(500, "CONFIRM_FAILED", "Failed to confirm ports")
            return
        self._send_json(200, updated.to_dict())

    # ------------------------------------------------------------------
    # helpers
    # ------------------------------------------------------------------

    @staticmethod
    def _optional_body_str(body: Dict[str, Any], field: str) -> Optional[str]:
        value = body.get(field)
        if value is None:
            return None
        if not isinstance(value, str):
            raise BackendError(
                code="INVALID_REQUEST",
                message=f"{field} must be a string",
                details={"field": field},
            )
        return value

    @staticmethod
    def _required_snapshot_int(
        raw: Dict[str, Any],
        field: str,
        snapshot_index: int,
    ) -> int:
        value = raw.get(field)
        if type(value) is not int:
            raise BackendError(
                code="INVALID_REQUEST",
                message=f"snapshots[{snapshot_index}].{field} must be an integer",
                details={"field": f"snapshots[{snapshot_index}].{field}"},
            )
        return value

    @staticmethod
    def _optional_snapshot_int(
        raw: Dict[str, Any],
        field: str,
        snapshot_index: int,
    ) -> Optional[int]:
        value = raw.get(field)
        if value is None:
            return None
        if type(value) is not int:
            raise BackendError(
                code="INVALID_REQUEST",
                message=f"snapshots[{snapshot_index}].{field} must be an integer",
                details={"field": f"snapshots[{snapshot_index}].{field}"},
            )
        return value

    @staticmethod
    def _optional_snapshot_str(
        raw: Dict[str, Any],
        field: str,
        snapshot_index: int,
    ) -> Optional[str]:
        value = raw.get(field)
        if value is None:
            return None
        if not isinstance(value, str):
            raise BackendError(
                code="INVALID_REQUEST",
                message=f"snapshots[{snapshot_index}].{field} must be a string",
                details={"field": f"snapshots[{snapshot_index}].{field}"},
            )
        return value

    @staticmethod
    def _snapshot_str_list(
        value: Any,
        field: str,
        snapshot_index: int,
    ) -> List[str]:
        if value is None:
            return []
        if not isinstance(value, list):
            raise BackendError(
                code="INVALID_REQUEST",
                message=f"snapshots[{snapshot_index}].{field} must be a list",
                details={"field": f"snapshots[{snapshot_index}].{field}"},
            )
        return [str(item) for item in value]

    @classmethod
    def _parse_process_info_dict(
        cls,
        raw: Any,
        snapshot_index: int,
        item_index: int,
    ) -> ProcessInfo:
        if not isinstance(raw, dict):
            raise BackendError(
                code="INVALID_REQUEST",
                message=(
                    f"snapshots[{snapshot_index}].process_tree[{item_index}] "
                    "must be an object"
                ),
                details={
                    "field": (
                        f"snapshots[{snapshot_index}].process_tree[{item_index}]"
                    )
                },
            )
        field_prefix = f"snapshots[{snapshot_index}].process_tree[{item_index}]"
        pid = raw.get("pid")
        if type(pid) is not int:
            raise BackendError(
                code="INVALID_REQUEST",
                message=f"{field_prefix}.pid must be an integer",
                details={"field": f"{field_prefix}.pid"},
            )
        ppid = raw.get("ppid")
        if ppid is not None and type(ppid) is not int:
            raise BackendError(
                code="INVALID_REQUEST",
                message=f"{field_prefix}.ppid must be an integer",
                details={"field": f"{field_prefix}.ppid"},
            )
        name = raw.get("name", "")
        if not isinstance(name, str):
            raise BackendError(
                code="INVALID_REQUEST",
                message=f"{field_prefix}.name must be a string",
                details={"field": f"{field_prefix}.name"},
            )
        return ProcessInfo(
            pid=pid,
            ppid=ppid,
            name=name,
            exe=cls._nullable_dict_str(raw, "exe", f"{field_prefix}.exe"),
            command_line=cls._nullable_dict_str(
                raw,
                "command_line",
                f"{field_prefix}.command_line",
            ),
        )

    @classmethod
    def _parse_port_observation_dict(
        cls,
        raw: Any,
        snapshot_index: int,
        item_index: int,
    ) -> PortObservation:
        if not isinstance(raw, dict):
            raise BackendError(
                code="INVALID_REQUEST",
                message=(
                    f"snapshots[{snapshot_index}].observations[{item_index}] "
                    "must be an object"
                ),
                details={
                    "field": (
                        f"snapshots[{snapshot_index}].observations[{item_index}]"
                    )
                },
            )
        field_prefix = f"snapshots[{snapshot_index}].observations[{item_index}]"
        protocol = raw.get("protocol")
        if not isinstance(protocol, str) or protocol not in ("tcp", "udp"):
            raise BackendError(
                code="INVALID_REQUEST",
                message=f"{field_prefix}.protocol must be tcp or udp",
                details={"field": f"{field_prefix}.protocol"},
            )
        local_address = raw.get("local_address")
        if not isinstance(local_address, str):
            raise BackendError(
                code="INVALID_REQUEST",
                message=f"{field_prefix}.local_address must be a string",
                details={"field": f"{field_prefix}.local_address"},
            )
        local_port = raw.get("local_port")
        if type(local_port) is not int:
            raise BackendError(
                code="INVALID_REQUEST",
                message=f"{field_prefix}.local_port must be an integer",
                details={"field": f"{field_prefix}.local_port"},
            )
        pid = raw.get("pid")
        if pid is not None and type(pid) is not int:
            raise BackendError(
                code="INVALID_REQUEST",
                message=f"{field_prefix}.pid must be an integer",
                details={"field": f"{field_prefix}.pid"},
            )
        return PortObservation(
            protocol=protocol,
            local_address=local_address,
            local_port=local_port,
            remote_address=cls._nullable_dict_str(
                raw,
                "remote_address",
                f"{field_prefix}.remote_address",
            ),
            remote_port=cls._nullable_dict_int(
                raw,
                "remote_port",
                f"{field_prefix}.remote_port",
            ),
            state=cls._nullable_dict_str(raw, "state", f"{field_prefix}.state"),
            pid=pid,
            process_name=cls._nullable_dict_str(
                raw,
                "process_name",
                f"{field_prefix}.process_name",
            ),
            process_role=cls._dict_str_with_default(
                raw,
                "process_role",
                "unknown",
                f"{field_prefix}.process_role",
            ),
            confidence=cls._dict_str_with_default(
                raw,
                "confidence",
                "low",
                f"{field_prefix}.confidence",
            ),
            reasons=cls._snapshot_str_list(
                raw.get("reasons", []),
                f"observations[{item_index}].reasons",
                snapshot_index,
            ),
        )

    @classmethod
    def _parse_scan_snapshot_dict(
        cls,
        raw: Any,
        snapshot_index: int,
    ) -> ScanSnapshot:
        if not isinstance(raw, dict):
            raise BackendError(
                code="INVALID_REQUEST",
                message=f"snapshots[{snapshot_index}] must be an object",
                details={"field": f"snapshots[{snapshot_index}]"},
            )
        stage = raw.get("stage")
        if not isinstance(stage, str):
            raise BackendError(
                code="INVALID_REQUEST",
                message=f"snapshots[{snapshot_index}].stage must be a string",
                details={"field": f"snapshots[{snapshot_index}].stage"},
            )
        process_tree_raw = raw.get("process_tree", [])
        if not isinstance(process_tree_raw, list):
            raise BackendError(
                code="INVALID_REQUEST",
                message=f"snapshots[{snapshot_index}].process_tree must be a list",
                details={"field": f"snapshots[{snapshot_index}].process_tree"},
            )
        observations_raw = raw.get("observations", [])
        if not isinstance(observations_raw, list):
            raise BackendError(
                code="INVALID_REQUEST",
                message=f"snapshots[{snapshot_index}].observations must be a list",
                details={"field": f"snapshots[{snapshot_index}].observations"},
            )
        summary = raw.get("summary", {})
        if not isinstance(summary, dict):
            raise BackendError(
                code="INVALID_REQUEST",
                message=f"snapshots[{snapshot_index}].summary must be an object",
                details={"field": f"snapshots[{snapshot_index}].summary"},
            )
        return ScanSnapshot(
            stage=stage,
            timestamp_ms=cls._required_snapshot_int(
                raw,
                "timestamp_ms",
                snapshot_index,
            ),
            target_pid=cls._optional_snapshot_int(
                raw,
                "target_pid",
                snapshot_index,
            ),
            target_exe=cls._optional_snapshot_str(
                raw,
                "target_exe",
                snapshot_index,
            ),
            detected_platform=cls._optional_snapshot_str(
                raw,
                "detected_platform",
                snapshot_index,
            ),
            steam_appid=cls._optional_snapshot_str(
                raw,
                "steam_appid",
                snapshot_index,
            ),
            process_tree=[
                cls._parse_process_info_dict(item, snapshot_index, item_index)
                for item_index, item in enumerate(process_tree_raw)
            ],
            observations=[
                cls._parse_port_observation_dict(item, snapshot_index, item_index)
                for item_index, item in enumerate(observations_raw)
            ],
            summary=dict(summary),
        )

    @staticmethod
    def _nullable_dict_str(raw: Dict[str, Any], field: str, label: str) -> Optional[str]:
        value = raw.get(field)
        if value is None:
            return None
        if not isinstance(value, str):
            raise BackendError(
                code="INVALID_REQUEST",
                message=f"{label} must be a string",
                details={"field": label},
            )
        return value

    @staticmethod
    def _nullable_dict_int(raw: Dict[str, Any], field: str, label: str) -> Optional[int]:
        value = raw.get(field)
        if value is None:
            return None
        if type(value) is not int:
            raise BackendError(
                code="INVALID_REQUEST",
                message=f"{label} must be an integer",
                details={"field": label},
            )
        return value

    @staticmethod
    def _dict_str_with_default(
        raw: Dict[str, Any],
        field: str,
        default: str,
        label: str,
    ) -> str:
        value = raw.get(field, default)
        if not isinstance(value, str):
            raise BackendError(
                code="INVALID_REQUEST",
                message=f"{label} must be a string",
                details={"field": label},
            )
        return value

    def _read_body(self) -> Optional[Dict[str, Any]]:
        content_length = int(self.headers.get("Content-Length", 0))
        if content_length == 0:
            self._send_error(400, "INVALID_REQUEST", "Empty request body")
            return None
        try:
            raw = self.rfile.read(content_length)
            body = json.loads(raw)
        except (json.JSONDecodeError, UnicodeDecodeError):
            self._send_error(400, "INVALID_REQUEST", "Invalid JSON in request body")
            return None
        if not isinstance(body, dict):
            self._send_error(400, "INVALID_REQUEST", "Request body must be a JSON object")
            return None
        return body

    def _send_json(self, status: int, data: Dict[str, Any]) -> None:
        try:
            body = json.dumps(data, ensure_ascii=False, separators=(",", ":"))
            encoded = body.encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(encoded)))
            self.end_headers()
            self.wfile.write(encoded)
        except (ConnectionAbortedError, BrokenPipeError, ConnectionResetError):
            pass

    def _send_error(
        self,
        status: int,
        code: str,
        message: str,
        details: Optional[Dict[str, Any]] = None,
    ) -> None:
        self._send_json(status, {"error": _make_error_dict(code, message, details)})


# ------------------------------------------------------------------
# server factory
# ------------------------------------------------------------------

def make_server(
    host: str = "127.0.0.1",
    port: int = 21520,
    quiet: bool = False,
    runner_mode: Optional[str] = None,
    lan_discovery_factory: Optional[Callable[[LanDiscoveryConfig], Any]] = None,
    secondary_ip_manager: Optional[Any] = None,
    process_port_detector: Optional[ProcessPortDetector] = None,
    running_game_detector: Optional[RunningGameDetector] = None,
    nic_detector: Optional[NicDetector] = None,
    nic_applier: Optional[NicApplier] = None,
    nic_coexistence_enabler: Optional[CoexistenceEnabler] = None,
    nic_restorer: Optional[ManagedRestorer] = None,
    nic_socket_smoke: Optional[NicSocketSmoke] = None,
) -> ThreadingHTTPServer:
    """Create a ThreadingHTTPServer bound to *host*:*port*.

    If *host* is not 127.0.0.1, raises ValueError.
    """
    if host not in ("127.0.0.1", "localhost"):
        raise ValueError(
            f"Backend must bind to 127.0.0.1 only. "
            f"Binding to 0.0.0.0 or external interfaces is not allowed. "
            f"Requested host: {host}"
        )

    class _ConfiguredHandler(_BackendHandler):
        pass

    _ConfiguredHandler.quiet = quiet
    _ConfiguredHandler.game_profiles = GameProfileStore()
    _ConfiguredHandler.process_port_detector = (
        process_port_detector
        or ProcessPortDetector(ProcessPortSubprocessCommandRunner())
    )
    _ConfiguredHandler.running_game_detector = (
        running_game_detector
        or RunningGameDetector(
            command_runner=ProcessPortSubprocessCommandRunner(),
            steam_detector=SteamDetector(),
        )
    )
    _ConfiguredHandler.nic_detector = (
        nic_detector or NicDetector(NicSubprocessCommandRunner())
    )
    _nic_detector_obj = _ConfiguredHandler.nic_detector
    _nic_mutation_guard = NicMutationGuard()
    _nic_applier_obj = nic_applier or NicApplier(
        observe=_nic_detector_obj.observe,
        runner=nic_default_mutation_runner(),
        # NIC mutation permission depends on actual process elevation, not on
        # the secondary-IP subsystem / backend runner mode. Use the same real
        # elevated-administrator token check as the coexistence enabler so an
        # elevated backend is correctly accepted (fixes a needs_admin false
        # negative for C2 Add).
        has_permission=coexistence_default_permission_checker(),
        mutation_guard=_nic_mutation_guard,
    )
    _nic_applier_obj.bind_mutation_guard(_nic_mutation_guard)
    _ConfiguredHandler.nic_applier = _nic_applier_obj
    _nic_enabler_obj = nic_coexistence_enabler or CoexistenceEnabler(
        observe=_nic_detector_obj.observe,
        runner=coexistence_default_mutation_runner(),
        # NIC mutation permission depends on actual process elevation, not
        # on the secondary-IP subsystem / backend runner mode. Use a real
        # elevated-administrator token check so an elevated backend is
        # correctly accepted (fixes a needs_admin false negative).
        has_permission=coexistence_default_permission_checker(),
        mutation_guard=_nic_mutation_guard,
    )
    _nic_enabler_obj.bind_mutation_guard(_nic_mutation_guard)
    _ConfiguredHandler.nic_coexistence_enabler = _nic_enabler_obj
    _ConfiguredHandler.managed_secondary_marker = (
        _nic_applier_obj.managed_secondary_marker
    )
    _ConfiguredHandler.managed_coexistence_marker = (
        _nic_enabler_obj.managed_coexistence_marker
    )
    _nic_restorer_obj = nic_restorer or ManagedRestorer(
        observe=_nic_detector_obj.observe,
        runner=restorer_default_mutation_runner(),
        # Read/clear only the CURRENT-SESSION managed markers from the C2 Add
        # applier and the C2.6 coexistence enabler; never infer ownership from
        # observed state.
        get_secondary_marker=_nic_applier_obj.managed_secondary_marker,
        clear_secondary_marker=_nic_applier_obj.clear_managed_secondary_marker,
        get_coexistence_marker=_nic_enabler_obj.managed_coexistence_marker,
        clear_coexistence_marker=_nic_enabler_obj.clear_managed_coexistence_marker,
        has_permission=coexistence_default_permission_checker(),
        mutation_guard=_nic_mutation_guard,
    )
    _nic_restorer_obj.bind_mutation_guard(_nic_mutation_guard)
    _ConfiguredHandler.nic_restorer = _nic_restorer_obj
    _nic_socket_smoke_obj = nic_socket_smoke or NicSocketSmoke(
        observe=_nic_detector_obj.observe,
    )
    _ConfiguredHandler.nic_socket_smoke = _nic_socket_smoke_obj

    effective_runner_mode = runner_mode
    if effective_runner_mode is None:
        effective_runner_mode = os.environ.get("S2PASS_BACKEND_RUNNER", "fake")
    advertised_address_builder = AdvertisedAddressBuilder(
        observe=_nic_detector_obj.observe,
        get_managed_secondary_marker=(
            _nic_applier_obj.managed_secondary_marker
        ),
        socket_smoke=_nic_socket_smoke_obj,
        mutation_guard=_nic_mutation_guard,
    )
    manager = SessionManager(
        runner_mode=runner_mode,
        secondary_ip_manager=secondary_ip_manager
        or _default_secondary_ip_manager(effective_runner_mode),
        advertised_address_builder=advertised_address_builder,
    )
    _ConfiguredHandler.manager = manager

    server = ThreadingHTTPServer((host, port), _ConfiguredHandler)
    actual_port = int(server.server_address[1])
    lan_config = LanDiscoveryConfig(
        service_port=actual_port,
        instance_name=_default_instance_name(),
    )
    lan_service = _LanDiscoveryService(
        lan_config,
        discovery_factory=lan_discovery_factory or LanDiscovery,
    )
    _ConfiguredHandler.lan_discovery = lan_service
    server._manager = manager  # keep reference so tests can access
    server._lan_discovery = lan_service  # keep reference so tests can access
    return server


def main() -> None:
    host = "127.0.0.1"
    port = 21520
    parent_pid: Optional[int] = None

    # minimal CLI arg parsing
    args = sys.argv[1:]
    i = 0
    while i < len(args):
        if args[i] == "--host" and i + 1 < len(args):
            host = args[i + 1]
            i += 2
        elif args[i] == "--port" and i + 1 < len(args):
            port = int(args[i + 1])
            i += 2
        elif args[i] == "--parent-pid" and i + 1 < len(args):
            parent_pid = int(args[i + 1])
            i += 2
        else:
            print(
                "Usage: python -m backend.server "
                "[--host 127.0.0.1] [--port 21520] [--parent-pid PID]"
            )
            sys.exit(1)

    if host not in ("127.0.0.1", "localhost"):
        print(f"Error: backend must bind to 127.0.0.1 only. Requested: {host}")
        sys.exit(1)

    try:
        server = make_server(host=host, port=port, quiet=False)
    except (RuntimeError, ValueError) as exc:
        print(f"Error: {exc}")
        sys.exit(1)
    manager = getattr(server, "_manager", None)
    runner_mode = getattr(manager, "runner_mode", "unknown")
    print(f"S2Pass Backend ({runner_mode} mode) listening on {host}:{port}")

    if manager is not None and runner_mode == "real_core":
        print(
            "[secondary-ip] startup mutation is disabled; "
            "use NIC Safety for explicit manual actions"
        )

    if parent_pid is not None:
        _start_parent_monitor(parent_pid, server)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nShutting down.")
    finally:
        if manager is not None:
            try:
                manager.shutdown_secondary_ip()
            except Exception:
                pass
        server.shutdown()


def _start_parent_monitor(parent_pid: int, server: ThreadingHTTPServer) -> None:
    """Stop the packaged backend when its owning UI process exits."""
    if parent_pid <= 0 or parent_pid == os.getpid():
        return

    def monitor() -> None:
        if sys.platform == "win32":
            _wait_for_windows_process_exit(parent_pid)
        else:
            while True:
                try:
                    os.kill(parent_pid, 0)
                except OSError:
                    break
                time.sleep(1.0)
        server.shutdown()

    threading.Thread(target=monitor, name="parent-pid-monitor", daemon=True).start()


def _wait_for_windows_process_exit(parent_pid: int) -> None:
    import ctypes

    synchronize = 0x00100000
    infinite = 0xFFFFFFFF
    kernel32 = ctypes.windll.kernel32
    handle = kernel32.OpenProcess(synchronize, False, parent_pid)
    if not handle:
        return
    try:
        kernel32.WaitForSingleObject(handle, infinite)
    finally:
        kernel32.CloseHandle(handle)


if __name__ == "__main__":
    main()
