# -*- coding: utf-8 -*-
"""Tests for backend.server — HTTP endpoints with fake sessions.

Starts a real ThreadingHTTPServer on 127.0.0.1:0 in a background thread.
"""
from __future__ import annotations

import http.client
import json
import os
import socket
import sys
import threading
import time
import tempfile
import unittest
from dataclasses import replace
from pathlib import Path

# Ensure backend is importable
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from backend.lan_discovery import LanPeer
from backend.game_profiles import GameProfileStore
from backend.nic_detector import (
    BroadcastCandidates,
    CommandResult as NicCommandResult,
    DefaultRouteInfo,
    FakeCommandRunner as NicFakeCommandRunner,
    ObservedAdapterState,
    ObservedNetworkState,
    SecondaryIpv4Entry,
)
from backend.nic_applier import NicApplier
from backend.nic_coexistence import CoexistenceEnabler
from backend.nic_restorer import ManagedRestorer
from backend.process_port_detector import (
    PortObservation,
    ProcessPortCandidate,
    ProcessPortDetectionError,
    ProcessInfo,
    ProcessPortScanResult,
    ScanSnapshot,
)
from backend.running_game_detector import RunningGameCandidate
from backend.server import make_server
from secondary_ip_manager import AdapterBindDecision, SecondaryIpRecommendation, SecondaryIpStatus


def _request(method: str, path: str, body=None, host="127.0.0.1", port=0):
    """Send an HTTP request and return (status, parsed_body)."""
    conn = http.client.HTTPConnection(host, port, timeout=5)
    encoded = None
    if body is not None:
        encoded = json.dumps(body).encode("utf-8")
    conn.request(method, path, body=encoded, headers={
        "Content-Type": "application/json",
    })
    resp = conn.getresponse()
    raw = resp.read()
    conn.close()
    try:
        data = json.loads(raw) if raw else {}
    except json.JSONDecodeError:
        data = {"_raw": raw.decode("utf-8", errors="replace")}
    return resp.status, data


def _json_contains_key(data, key):
    if isinstance(data, dict):
        if key in data:
            return True
        return any(_json_contains_key(value, key) for value in data.values())
    if isinstance(data, list):
        return any(_json_contains_key(value, key) for value in data)
    return False


def _alice_participant():
    return {"player_id": "p_alice000001", "player_name": "Alice", "is_host": True}


def _bob_participant():
    return {"player_id": "p_bob00000002", "player_name": "Bob", "is_host": False}


class HTTPTestBase(unittest.TestCase):
    """Base class that starts/stops a backend server on a random port."""

    @classmethod
    def setUpClass(cls):
        cls._server = make_server(host="127.0.0.1", port=0, quiet=True)
        cls._port = cls._server.server_address[1]
        cls._thread = threading.Thread(target=cls._server.serve_forever, daemon=True)
        cls._thread.start()

    @classmethod
    def tearDownClass(cls):
        cls._server.shutdown()
        cls._thread.join(timeout=2)

    @property
    def port(self):
        return self._port

    def req(self, method, path, body=None):
        if (
            method == "POST"
            and path == "/sessions/create"
            and isinstance(body, dict)
            and not body.pop("__omit_game_server_port", False)
            and "game_server_port" not in body
            and "server_host" in body
            and "player_name" in body
        ):
            body = dict(body)
            body["game_server_port"] = 27015
        return _request(method, path, body=body, port=self.port)


class TestHealthEndpoint(HTTPTestBase):
    def test_health_returns_200(self):
        status, data = self.req("GET", "/health")
        self.assertEqual(status, 200)

    def test_health_mode_is_fake(self):
        _, data = self.req("GET", "/health")
        self.assertEqual(data["mode"], "fake")

    def test_health_backend_field(self):
        _, data = self.req("GET", "/health")
        self.assertEqual(data["backend"], "s2pass")

    def test_health_version(self):
        _, data = self.req("GET", "/health")
        self.assertEqual(data["version"], "0.6.0")

    def test_health_uptime(self):
        _, data = self.req("GET", "/health")
        self.assertIn("uptime_seconds", data)
        self.assertGreaterEqual(data["uptime_seconds"], 0)

    def test_health_exposes_backend_admin_state(self):
        _, data = self.req("GET", "/health")
        self.assertIn("backend_admin", data)
        self.assertFalse(data["backend_admin"])


class _FakeProcessPortDetector:
    def __init__(self):
        self.calls = []
        self.scan_snapshot_calls = []

    def scan_pid(self, pid):
        self.calls.append(pid)
        if pid == 99999:
            raise ProcessPortDetectionError(
                "INVALID_PID",
                "No running process found for PID 99999",
            )
        return ProcessPortScanResult(
            pid=pid,
            candidates=[
                ProcessPortCandidate(
                    pid=pid,
                    protocol="tcp",
                    local_address="0.0.0.0",
                    local_port=27015,
                    state="Listen",
                    confidence="high",
                    reason="TCP LISTEN on 0.0.0.0:27015",
                ),
                ProcessPortCandidate(
                    pid=pid,
                    protocol="udp",
                    local_address="0.0.0.0",
                    local_port=27016,
                    confidence="high",
                    reason="UDP bound 0.0.0.0:27016",
                ),
            ],
        )

    def scan_snapshot(
        self,
        target_pid=None,
        target_exe=None,
        stage="manual",
        platform_hint=None,
    ):
        self.scan_snapshot_calls.append({
            "target_pid": target_pid,
            "target_exe": target_exe,
            "stage": stage,
            "platform_hint": platform_hint,
        })
        return ScanSnapshot(
            stage=stage,
            timestamp_ms=123456789,
            target_pid=target_pid,
            target_exe=target_exe,
            detected_platform=platform_hint,
            steam_appid="221040" if platform_hint == "steam" else None,
            process_tree=[
                ProcessInfo(
                    pid=target_pid or 12345,
                    ppid=1000,
                    name="BH6.exe",
                    exe=target_exe,
                ),
            ],
            observations=[
                PortObservation(
                    protocol="udp",
                    local_address="0.0.0.0",
                    local_port=4380,
                    pid=target_pid,
                    process_name="BH6.exe",
                    process_role="target_game",
                    confidence="high",
                    reasons=["fake snapshot"],
                ),
            ],
            summary={"total_observations": 1},
        )


class _FakeRunningGameDetector:
    def __init__(self):
        self.calls = 0

    def detect_running_games(self):
        self.calls += 1
        return [
            RunningGameCandidate(
                pid=12345,
                ppid=1000,
                process_name="BH6.exe",
                exe=r"D:\SteamLibrary\steamapps\common\Resident Evil 6\BH6.exe",
                platform="steam",
                steam_appid="221040",
                display_name="Resident Evil 6",
                install_dir="Resident Evil 6",
                confidence="high",
                reasons=[
                    "process executable is under Steam library",
                    "matched appmanifest installdir",
                    "process is currently running",
                ],
            )
        ]


def _snapshot_dict(
    *,
    stage="in_game",
    protocol="udp",
    port=4380,
    confidence="high",
    role="target_game",
    process_name="BH6.exe",
):
    return ScanSnapshot(
        stage=stage,
        timestamp_ms=123456789,
        target_pid=12345,
        target_exe="C:\\Games\\Resident Evil 6\\BH6.exe",
        detected_platform="steam",
        steam_appid="221040",
        process_tree=[
            ProcessInfo(
                pid=12345,
                ppid=1000,
                name="BH6.exe",
                exe="C:\\Games\\Resident Evil 6\\BH6.exe",
            ),
        ],
        observations=[
            PortObservation(
                protocol=protocol,
                local_address="0.0.0.0",
                local_port=port,
                pid=12345,
                process_name=process_name,
                process_role=role,
                confidence=confidence,
                reasons=["fabricated HTTP test observation"],
            ),
        ],
        summary={"total_observations": 1},
    ).to_dict()


class TestProcessPortEndpoint(unittest.TestCase):
    def setUp(self):
        self.profile_tmp = tempfile.TemporaryDirectory()
        self.detector = _FakeProcessPortDetector()
        self.running_game_detector = _FakeRunningGameDetector()
        self.server = make_server(
            host="127.0.0.1",
            port=0,
            quiet=True,
            process_port_detector=self.detector,
            running_game_detector=self.running_game_detector,
        )
        self.server.RequestHandlerClass.game_profiles = GameProfileStore(
            Path(self.profile_tmp.name) / "game_profiles.json"
        )
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(
            target=self.server.serve_forever,
            daemon=True,
        )
        self.thread.start()

    def tearDown(self):
        self.server.shutdown()
        self.thread.join(timeout=2)
        self.server.server_close()
        self.profile_tmp.cleanup()

    def req(self, method, path, body=None):
        return _request(method, path, body=body, port=self.port)

    def test_scan_returns_structured_candidates(self):
        status, data = self.req("POST", "/process-ports/scan", {"pid": 12345})

        self.assertEqual(status, 200)
        self.assertEqual(self.detector.calls, [12345])
        self.assertEqual(data["pid"], 12345)
        self.assertEqual(len(data["candidates"]), 2)
        self.assertEqual(data["candidates"][0]["protocol"], "tcp")
        self.assertEqual(data["candidates"][0]["local_port"], 27015)
        self.assertEqual(data["candidates"][1]["protocol"], "udp")
        self.assertTrue(data["candidates"][1]["reason"])

    def test_invalid_pid_returns_clean_error(self):
        status, data = self.req("POST", "/process-ports/scan", {"pid": 0})

        self.assertEqual(status, 400)
        self.assertEqual(data["error"]["code"], "INVALID_PID")

    def test_missing_process_returns_clean_error(self):
        status, data = self.req("POST", "/process-ports/scan", {"pid": 99999})

        self.assertEqual(status, 400)
        self.assertEqual(data["error"]["code"], "INVALID_PID")

    def test_get_is_not_allowed(self):
        status, data = self.req("GET", "/process-ports/scan")

        self.assertEqual(status, 405)
        self.assertEqual(data["error"]["code"], "METHOD_NOT_ALLOWED")

    def test_process_ports_scan_snapshot_returns_snapshot(self):
        body = {
            "target_pid": 12345,
            "target_exe": "C:\\Games\\Resident Evil 6\\BH6.exe",
            "stage": "room_created",
            "platform_hint": "steam",
        }
        status, data = self.req("POST", "/process-ports/scan-snapshot", body)

        self.assertEqual(status, 200)
        self.assertEqual(self.detector.scan_snapshot_calls, [body])
        self.assertEqual(data["stage"], "room_created")
        self.assertEqual(data["target_pid"], 12345)
        self.assertEqual(data["target_exe"], body["target_exe"])
        self.assertEqual(data["detected_platform"], "steam")
        self.assertEqual(data["steam_appid"], "221040")
        self.assertEqual(data["observations"][0]["local_port"], 4380)

    def test_process_ports_scan_snapshot_rejects_invalid_stage(self):
        status, data = self.req(
            "POST",
            "/process-ports/scan-snapshot",
            {"stage": "bad_stage"},
        )

        self.assertEqual(status, 400)
        self.assertEqual(data["error"]["code"], "INVALID_REQUEST")
        self.assertEqual(self.detector.scan_snapshot_calls, [])

    def test_process_ports_scan_snapshot_rejects_invalid_target_pid(self):
        for bad_pid in (0, -1, "12345"):
            status, data = self.req(
                "POST",
                "/process-ports/scan-snapshot",
                {"target_pid": bad_pid},
            )

            self.assertEqual(status, 400)
            self.assertEqual(data["error"]["code"], "INVALID_REQUEST")
        self.assertEqual(self.detector.scan_snapshot_calls, [])

    def test_process_ports_scan_legacy_endpoint_shape_unchanged(self):
        status, data = self.req("POST", "/process-ports/scan", {"pid": 12345})

        self.assertEqual(status, 200)
        self.assertEqual(set(data.keys()), {"pid", "candidates"})
        self.assertNotIn("stage", data)
        self.assertNotIn("observations", data)
        self.assertNotIn("apply_requires_confirmation", data)

    def test_suggest_profile_returns_candidate_rules(self):
        status, data = self.req(
            "POST",
            "/process-ports/suggest-profile",
            {
                "snapshots": [_snapshot_dict(port=27015, protocol="tcp")],
                "platform_hint": "steam",
                "steam_appid": "221040",
                "game_name": "Resident Evil 6",
            },
        )

        self.assertEqual(status, 200)
        self.assertTrue(data["candidate_rules"])
        self.assertEqual(data["candidate_rules"][0]["type"], "tcp_forward")
        self.assertEqual(data["candidate_rules"][0]["local_port"], 27015)

    def test_suggest_profile_response_has_apply_requires_confirmation_true(self):
        status, data = self.req(
            "POST",
            "/process-ports/suggest-profile",
            {"snapshots": [_snapshot_dict()]},
        )

        self.assertEqual(status, 200)
        self.assertIs(data["apply_requires_confirmation"], True)

    def test_suggest_profile_rejects_malformed_snapshots(self):
        cases = [
            {"snapshots": "not-a-list"},
            {"snapshots": ["not-an-object"]},
            {"snapshots": [{"stage": "in_game"}]},
            {"snapshots": [_snapshot_dict()], "game_name": 221040},
        ]
        for body in cases:
            status, data = self.req(
                "POST",
                "/process-ports/suggest-profile",
                body,
            )

            self.assertEqual(status, 400)
            self.assertEqual(data["error"]["code"], "INVALID_REQUEST")

    def test_suggest_profile_does_not_persist_or_apply(self):
        before_status, before_data = self.req("GET", "/api/games")
        status, data = self.req(
            "POST",
            "/process-ports/suggest-profile",
            {
                "snapshots": [],
                "game_name": "Resident Evil 6",
            },
        )
        after_status, after_data = self.req("GET", "/api/games")

        self.assertEqual(before_status, 200)
        self.assertEqual(status, 200)
        self.assertEqual(after_status, 200)
        self.assertEqual(before_data, {"games": []})
        self.assertEqual(after_data, {"games": []})
        self.assertIs(data["apply_requires_confirmation"], True)

    def test_suggest_profile_steam_re6_warning_present(self):
        status, data = self.req(
            "POST",
            "/process-ports/suggest-profile",
            {
                "snapshots": [],
                "platform_hint": "steam",
                "steam_appid": "221040",
                "game_name": "Resident Evil 6",
            },
        )

        self.assertEqual(status, 200)
        self.assertEqual(data["platform"], "steam")
        self.assertTrue(any("Steam" in warning for warning in data["warnings"]))
        self.assertTrue(any("P2P" in warning for warning in data["warnings"]))

    def test_running_games_api_returns_candidates(self):
        status, data = self.req("GET", "/process-ports/running-games")

        self.assertEqual(status, 200)
        self.assertEqual(self.running_game_detector.calls, 1)
        self.assertEqual(set(data.keys()), {"games"})
        self.assertEqual(len(data["games"]), 1)
        game = data["games"][0]
        self.assertEqual(game["pid"], 12345)
        self.assertEqual(game["platform"], "steam")
        self.assertEqual(game["steam_appid"], "221040")
        self.assertEqual(game["display_name"], "Resident Evil 6")
        self.assertEqual(game["confidence"], "high")
        self.assertIn("process is currently running", game["reasons"])

    def test_running_games_api_does_not_persist_or_apply(self):
        before_status, before_data = self.req("GET", "/api/games")
        status, data = self.req("GET", "/process-ports/running-games")
        after_status, after_data = self.req("GET", "/api/games")

        self.assertEqual(before_status, 200)
        self.assertEqual(status, 200)
        self.assertEqual(after_status, 200)
        self.assertEqual(before_data, {"games": []})
        self.assertEqual(after_data, {"games": []})
        self.assertEqual(len(data["games"]), 1)

    def test_backend_delete_game_removes_profile_from_store(self):
        create_status, created = self.req(
            "POST",
            "/api/games",
            {
                "display_name": "wallpaper64",
                "executable_path": "D:\\Steam\\steamapps\\common\\wallpaper_engine\\wallpaper64.exe",
            },
        )

        delete_status, delete_data = self.req(
            "DELETE",
            f"/api/games/{created['game_id']}",
        )
        get_status, get_data = self.req("GET", f"/api/games/{created['game_id']}")
        list_status, list_data = self.req("GET", "/api/games")

        self.assertEqual(create_status, 201)
        self.assertEqual(delete_status, 200)
        self.assertEqual(delete_data["deleted"], True)
        self.assertEqual(get_status, 404)
        self.assertEqual(get_data["error"]["code"], "GAME_NOT_FOUND")
        self.assertEqual(list_status, 200)
        self.assertEqual(list_data, {"games": []})

    def test_backend_delete_missing_game_returns_game_not_found(self):
        status, data = self.req("DELETE", "/api/games/missing-game")

        self.assertEqual(status, 404)
        self.assertEqual(data["error"]["code"], "GAME_NOT_FOUND")

    def test_backend_game_action_routes_accept_game_id(self):
        status, data = self.req(
            "POST",
            "/api/games/missing-game/scan-ports",
            {"stage": "manual"},
        )

        self.assertEqual(status, 404)
        self.assertEqual(data["error"]["code"], "GAME_NOT_FOUND")


class TestBackendRunnerMode(unittest.TestCase):
    def test_make_server_default_runner_mode_is_fake(self):
        server = make_server(host="127.0.0.1", port=0, quiet=True)
        try:
            self.assertEqual(server._manager.runner_mode, "fake")
        finally:
            server.server_close()

    def test_make_server_real_core_mode_selects_real_core(self):
        from backend.core_session_runner import CoreSessionRunner

        server = make_server(
            host="127.0.0.1",
            port=0,
            quiet=True,
            runner_mode="real_core",
        )
        try:
            self.assertEqual(server._manager.runner_mode, "real_core")
            self.assertIsInstance(server._manager._runner_factory(), CoreSessionRunner)
        finally:
            server.server_close()

    def test_make_server_invalid_runner_mode_fails_clearly(self):
        with self.assertRaises(ValueError) as ctx:
            make_server(
                host="127.0.0.1",
                port=0,
                quiet=True,
                runner_mode="definitely_wrong",
            )

        self.assertIn("Invalid backend runner mode", str(ctx.exception))


class _FakeLanDiscovery:
    instances = []
    fail_start = False

    def __init__(self, config):
        self.config = config
        self.peer_id = "ld_fakeapi0001"
        self.peers = []
        self.started = False
        self.start_count = 0
        self.stop_count = 0
        self.get_peers_count = 0
        self.__class__.instances.append(self)

    def start(self):
        self.start_count += 1
        if self.fail_start:
            raise OSError("port already in use")
        self.started = True

    def stop(self):
        self.stop_count += 1
        self.started = False
        self.peers = []

    def get_peers(self):
        self.get_peers_count += 1
        return list(self.peers)


class LanDiscoveryHTTPTestBase(unittest.TestCase):
    """LAN discovery HTTP tests with a fake discovery engine."""

    def setUp(self):
        _FakeLanDiscovery.instances = []
        _FakeLanDiscovery.fail_start = False
        self._server = make_server(
            host="127.0.0.1",
            port=0,
            quiet=True,
            lan_discovery_factory=_FakeLanDiscovery,
        )
        self._port = self._server.server_address[1]
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)
        self._thread.start()

    def tearDown(self):
        self._server.shutdown()
        self._thread.join(timeout=2)
        self._server.server_close()

    def req(self, method, path, body=None):
        return _request(method, path, body=body, port=self._port)

    @property
    def fake(self):
        return _FakeLanDiscovery.instances[0]


class _FakeSecondaryIpManager:
    def __init__(self, decision):
        self.decision = decision
        self.calls = []

    def has_ip_mutation_permission(self):
        return bool(getattr(self.decision, "backend_admin", False))

    def choose_adapter_bind_host(
        self,
        requested_ip,
        default_bind_host="127.0.0.1",
        interface_hint=None,
        prefix_length=None,
    ):
        self.calls.append((
            requested_ip,
            default_bind_host,
            interface_hint,
            prefix_length,
        ))
        return self.decision

    def recommend_secondary_ip(self):
        return SecondaryIpRecommendation(
            available=True,
            backend_admin=self.has_ip_mutation_permission(),
            interface_index=18,
            interface_alias="Ethernet",
            interface_description="Intel Ethernet",
            interface_ip="192.168.5.42",
            prefix_length=24,
            recommended_ip="192.168.5.233",
        )

    def startup_cleanup_stale_leases(self):
        return self._cleanup_result()

    def auto_allocate_on_admin_startup(self):
        return SecondaryIpStatus(
            allocated=False,
            backend_admin=self.has_ip_mutation_permission(),
            source="auto",
        )

    def release_allocated_secondary_ip(self):
        return self._cleanup_result()

    def get_secondary_ip_status(self):
        return SecondaryIpStatus(
            allocated=False,
            backend_admin=self.has_ip_mutation_permission(),
        )

    @staticmethod
    def _cleanup_result():
        from secondary_ip_manager import CleanupResult
        return CleanupResult(items=[], ok=True)


class SecondaryIpHTTPTestBase(unittest.TestCase):
    def setUp(self):
        self.secondary = _FakeSecondaryIpManager(
            AdapterBindDecision(
                bind_host="127.0.0.1",
                secondary_ip_enabled=False,
                fallback_used=True,
                warning=(
                    "failed to add secondary IP: verification failed after "
                    "New-NetIPAddress: 192.168.5.233 is not present on "
                    "interface 18 (Ethernet)"
                ),
            )
        )
        self._server = make_server(
            host="127.0.0.1",
            port=0,
            quiet=True,
            secondary_ip_manager=self.secondary,
        )
        self._port = self._server.server_address[1]
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)
        self._thread.start()

    def tearDown(self):
        self._server.shutdown()
        self._thread.join(timeout=2)
        self._server.server_close()

    def req(self, method, path, body=None):
        return _request(method, path, body=body, port=self._port)


class TestLanDiscoveryHttpEndpoints(LanDiscoveryHTTPTestBase):
    def test_status_initial_state_is_stopped(self):
        status, data = self.req("GET", "/api/lan-discovery/status")

        self.assertEqual(status, 200)
        self.assertFalse(data["running"])
        self.assertIsNone(data["peer_id"])
        self.assertEqual(data["peer_count"], 0)
        self.assertIn("instance_name", data)
        self.assertIsInstance(data["service_port"], int)
        self.assertEqual(data["broadcast_port"], 21521)

    def test_start_is_idempotent_and_reuses_single_discovery_instance(self):
        first_status, first_data = self.req("POST", "/api/lan-discovery/start")
        second_status, second_data = self.req("POST", "/api/lan-discovery/start")

        self.assertEqual(first_status, 200)
        self.assertEqual(second_status, 200)
        self.assertTrue(first_data["running"])
        self.assertTrue(second_data["running"])
        self.assertEqual(first_data["peer_id"], "ld_fakeapi0001")
        self.assertEqual(second_data["peer_id"], "ld_fakeapi0001")
        self.assertEqual(len(_FakeLanDiscovery.instances), 1)
        self.assertEqual(self.fake.start_count, 1)

    def test_peers_returns_snapshot_with_age_not_raw_last_seen(self):
        self.req("POST", "/api/lan-discovery/start")
        self.fake.peers = [
            LanPeer(
                peer_id="ld_peer0000001",
                name="PeerBox",
                host="192.168.5.44",
                port=21520,
                version="0.3-A1",
                last_seen=time.monotonic() - 2.0,
            ),
        ]

        status, data = self.req("GET", "/api/lan-discovery/peers")

        self.assertEqual(status, 200)
        self.assertTrue(data["running"])
        self.assertEqual(len(data["peers"]), 1)
        peer = data["peers"][0]
        self.assertEqual(peer["peer_id"], "ld_peer0000001")
        self.assertEqual(peer["name"], "PeerBox")
        self.assertEqual(peer["host"], "192.168.5.44")
        self.assertEqual(peer["port"], 21520)
        self.assertEqual(peer["version"], "0.3-A1")
        self.assertIsInstance(peer["last_seen_age_seconds"], (int, float))
        self.assertGreaterEqual(peer["last_seen_age_seconds"], 0.0)
        self.assertNotIn("last_seen", peer)

    def test_peers_when_stopped_returns_empty_without_starting(self):
        status, data = self.req("GET", "/api/lan-discovery/peers")

        self.assertEqual(status, 200)
        self.assertFalse(data["running"])
        self.assertEqual(data["peers"], [])
        self.assertEqual(self.fake.start_count, 0)

    def test_stop_is_idempotent_before_and_after_start(self):
        first_status, first_data = self.req("POST", "/api/lan-discovery/stop")
        self.req("POST", "/api/lan-discovery/start")
        second_status, second_data = self.req("POST", "/api/lan-discovery/stop")
        third_status, third_data = self.req("POST", "/api/lan-discovery/stop")

        self.assertEqual(first_status, 200)
        self.assertEqual(second_status, 200)
        self.assertEqual(third_status, 200)
        self.assertFalse(first_data["running"])
        self.assertFalse(second_data["running"])
        self.assertFalse(third_data["running"])
        self.assertEqual(self.fake.stop_count, 1)

    def test_start_failure_returns_error_and_rolls_back_status(self):
        _FakeLanDiscovery.fail_start = True

        status, data = self.req("POST", "/api/lan-discovery/start")
        status_after, data_after = self.req("GET", "/api/lan-discovery/status")

        self.assertEqual(status, 503)
        self.assertEqual(data["error"]["code"], "LAN_DISCOVERY_START_FAILED")
        self.assertIn("port already in use", data["error"]["details"]["reason"])
        self.assertEqual(status_after, 200)
        self.assertFalse(data_after["running"])
        self.assertIsNone(data_after["peer_id"])
        self.assertEqual(data_after["peer_count"], 0)

    def test_lan_discovery_responses_do_not_expose_core_protocol_fields(self):
        self.req("POST", "/api/lan-discovery/start")
        self.fake.peers = [
            LanPeer(
                peer_id="ld_peer0000002",
                name="PeerBox",
                host="192.168.5.45",
                port=21520,
                version="0.3-A1",
            ),
        ]

        _, status_data = self.req("GET", "/api/lan-discovery/status")
        _, peers_data = self.req("GET", "/api/lan-discovery/peers")

        forbidden_keys = {
            "room_id", "player_id", "relay_token", "relay_ip", "relay_port",
        }
        forbidden_values = {
            "CREATE_ROOM", "JOIN_ROOM", "RELAY_ENABLED",
        }
        for data in (status_data, peers_data):
            for key in forbidden_keys:
                self.assertFalse(
                    _json_contains_key(data, key),
                    f"LAN discovery API must not expose core protocol field: {key}",
                )
            encoded = json.dumps(data)
            for value in forbidden_values:
                self.assertNotIn(value, encoded)

    def test_create_session_does_not_stop_lan_discovery_or_hide_peers(self):
        self.req("POST", "/api/lan-discovery/start")
        self.fake.peers = [
            LanPeer(
                peer_id="ld_peer0000003",
                name="PeerBox",
                host="192.168.5.46",
                port=21520,
                version="0.3-A1",
            ),
        ]

        status, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
            "game_server_port": 27015,
        })
        status_after, discovery = self.req("GET", "/api/lan-discovery/status")
        peers_status, peers = self.req("GET", "/api/lan-discovery/peers")

        self.assertEqual(status, 201)
        self.assertEqual(status_after, 200)
        self.assertEqual(peers_status, 200)
        self.assertTrue(discovery["running"])
        self.assertTrue(peers["running"])
        self.assertEqual(peers["peers"][0]["peer_id"], "ld_peer0000003")
        self.assertEqual(self.fake.stop_count, 0)

    def test_join_session_does_not_stop_lan_discovery(self):
        self.req("POST", "/api/lan-discovery/start")

        status, _ = self.req("POST", "/sessions/join", {
            "server_host": "192.168.1.10",
            "room_id": "ABC234",
            "player_name": "JoinerB",
        })
        status_after, discovery = self.req("GET", "/api/lan-discovery/status")

        self.assertEqual(status, 201)
        self.assertEqual(status_after, 200)
        self.assertTrue(discovery["running"])
        self.assertEqual(self.fake.stop_count, 0)


class TestSecondaryIpHttpDetails(SecondaryIpHTTPTestBase):
    def test_recommendation_endpoint_returns_default_interface_and_ip(self):
        status, data = self.req("GET", "/api/secondary-ip/recommendation")

        self.assertEqual(status, 200)
        self.assertTrue(data["available"])
        self.assertFalse(data["backend_admin"])
        self.assertEqual(data["interface_index"], 18)
        self.assertEqual(data["interface_alias"], "Ethernet")
        self.assertEqual(data["interface_ip"], "192.168.5.42")
        self.assertEqual(data["prefix_length"], 24)
        self.assertEqual(data["recommended_ip"], "192.168.5.233")

    def test_release_endpoint_returns_ok(self):
        status, data = self.req("POST", "/api/secondary-ip/release")
        self.assertEqual(status, 200)
        self.assertTrue(data["ok"])
        self.assertIsInstance(data["items"], list)

    def test_status_endpoint_returns_snapshot(self):
        status, data = self.req("GET", "/api/secondary-ip/status")
        self.assertEqual(status, 200)
        self.assertIn("allocated", data)
        self.assertIn("backend_admin", data)
        self.assertIn("bind_mode", data)
        self.assertIn("source", data)
        self.assertIn("last_error", data)

    def test_create_legacy_secondary_request_does_not_mutate_or_claim_ownership(self):
        status, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
            "game_server_port": 27015,
            "adapter_config": {
                "enabled": True,
                "bind_host": "127.0.0.1",
                "target_host": "127.0.0.1",
                "target_port": 27015,
                "secondary_ip_request": {
                    "ip_address": "192.168.5.233",
                    "interface_hint": "18",
                    "prefix_length": 24,
                },
            },
        })

        self.assertEqual(status, 201)
        self.assertFalse(data["secondary_ip_enabled"])
        self.assertFalse(data["secondary_ip_fallback_used"])
        self.assertIsNone(data["secondary_ip_warning"])
        self.assertFalse(data["backend_admin"])
        self.assertEqual(data["adapter_bind_mode"], "loopback")
        self.assertIsNone(data["secondary_ip_bind_address"])
        self.assertEqual(self.secondary.calls, [])
        self.assertEqual(data["advertised_address"]["source"], "localhost")
        self.assertFalse(_json_contains_key(data, "relay_token"))


class TestCreateSessionEndpoint(HTTPTestBase):
    def test_create_returns_201(self):
        status, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
        })
        self.assertEqual(status, 201)

    def test_create_has_room_id(self):
        _, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
        })
        self.assertIsNotNone(data["room_id"])
        self.assertEqual(len(data["room_id"]), 6)

    def test_create_response_status_and_room_created_share_room_id(self):
        _, created = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
        })

        _, status_data = self.req(
            "GET",
            f"/sessions/{created['session_id']}/status",
        )
        _, logs_data = self.req(
            "GET",
            f"/sessions/{created['session_id']}/logs",
        )
        room_created = [
            event for event in logs_data["events"]
            if event["type"] == "room_created"
        ][0]

        self.assertEqual(created["room_id"], status_data["room_id"])
        self.assertEqual(created["room_id"], room_created["data"]["room_id"])

    def test_create_role_is_create(self):
        _, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
        })
        self.assertEqual(data["role"], "create")

    def test_create_status_is_running(self):
        _, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
        })
        self.assertEqual(data["status"], "running")

    def test_create_defaults_force_relay_true(self):
        _, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
        })
        self.assertTrue(data["force_relay"])

    def test_create_accepts_force_relay_false(self):
        _, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
            "force_relay": False,
        })
        self.assertFalse(data["force_relay"])

    def test_create_session_id_format(self):
        _, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
        })
        self.assertTrue(data["session_id"].startswith("s_"))

    def test_create_missing_required_fields_returns_400(self):
        status, data = self.req("POST", "/sessions/create", {
            "player_name": "NoHost",
        })
        self.assertEqual(status, 400)
        self.assertIn("error", data)
        self.assertEqual(data["error"]["code"], "INVALID_REQUEST")

    def test_create_missing_game_server_port_keeps_udp_preview_compat(self):
        status, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
            "__omit_game_server_port": True,
        })
        self.assertEqual(status, 201)
        self.assertNotIn("game_server_port", data)

    def test_create_invalid_server_port_returns_400(self):
        status, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "X",
            "server_port": -1,
        })
        self.assertEqual(status, 400)
        self.assertEqual(data["error"]["code"], "INVALID_REQUEST")

    def test_create_without_adapter_config_omits_adapter_status(self):
        status, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
        })
        self.assertEqual(status, 201)
        self.assertNotIn("adapter_status", data)

    def test_create_with_valid_adapter_config_returns_success(self):
        status, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
            "adapter_config": {
                "enabled": True,
                "adapter_type": "local_udp_bridge",
                "bind_host": "127.0.0.1",
                "bind_port": 40100,
                "target_host": "127.0.0.1",
                "target_port": 27015,
            },
        })
        self.assertEqual(status, 201)
        self.assertEqual(data["adapter_status"]["status"], "stopped")
        self.assertEqual(data["adapter_status"]["adapter_type"], "local_udp_bridge")

    def test_create_status_requires_managed_marker_for_secondary_source(self):
        status, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
            "adapter_config": {
                "enabled": True,
                "target_host": "127.0.0.1",
                "target_port": 27015,
                "secondary_ip_request": {"ip_address": "192.168.1.250"},
            },
        })

        self.assertEqual(status, 201)
        self.assertFalse(data["secondary_ip_enabled"])
        self.assertFalse(data["secondary_ip_fallback_used"])
        self.assertIsNone(data["secondary_ip_warning"])
        self.assertFalse(data["backend_admin"])
        self.assertEqual(data["adapter_bind_mode"], "loopback")
        self.assertEqual(data["advertised_address"]["source"], "localhost")
        self.assertNotIn("relay_token", data)

    def test_create_udp_adapter_config_is_not_tcp_forward(self):
        status, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
            "game_server_port": 27015,
            "force_relay": True,
            "adapter_config": {
                "enabled": True,
                "adapter_type": "local_udp_bridge",
                "bind_host": "127.0.0.1",
                "bind_port": 0,
                "target_host": "127.0.0.1",
                "target_port": 27015,
            },
        })
        self.assertEqual(status, 201)
        self.assertEqual(data["adapter_status"]["adapter_type"], "local_udp_bridge")
        self.assertNotEqual(data["adapter_status"]["adapter_type"], "tcp_forward")
        self.assertTrue(data["force_relay"])

    def test_create_adapter_target_mismatch_returns_400_with_reason(self):
        status, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
            "game_server_port": 27015,
            "adapter_config": {
                "enabled": True,
                "adapter_type": "local_udp_bridge",
                "bind_host": "127.0.0.1",
                "bind_port": 0,
                "target_host": "127.0.0.1",
                "target_port": 27016,
            },
        })
        self.assertEqual(status, 400)
        self.assertEqual(data["error"]["code"], "INVALID_REQUEST")
        self.assertEqual(data["error"]["details"]["field"], "adapter_config.target_port")
        self.assertEqual(data["error"]["details"]["game_server_port"], 27015)
        self.assertEqual(data["error"]["details"]["target_port"], 27016)

    def test_create_with_tcp_forward_adapter_config_returns_success(self):
        status, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
            "game_server_port": 25565,
            "adapter_config": {
                "enabled": True,
                "adapter_type": "tcp_forward",
                "bind_host": "127.0.0.1",
                "bind_port": 0,
                "target_host": "127.0.0.1",
                "target_port": 25565,
            },
        })
        self.assertEqual(status, 201)
        self.assertEqual(data["adapter_status"]["adapter_type"], "tcp_forward")
        self.assertGreater(data["adapter_status"]["bind_port"], 0)
        self.assertEqual(data["adapter_status"]["target_port"], 25565)

    def test_create_with_bundle_starts_and_stops_tcp_udp_rules(self):
        status, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
            "game_server_port": 27015,
            "adapter_config": {
                "enabled": True,
                "adapter_type": "bundle",
                "bind_host": "127.0.0.1",
                "bind_port": 0,
                "target_host": "127.0.0.1",
                "target_port": 27015,
            },
        })
        self.assertEqual(status, 201)
        self.assertEqual(data["status"], "running")
        self.assertEqual(data["adapter_status"]["status"], "ready")
        self.assertEqual(data["adapter_status"]["adapter_type"], "bundle")
        self.assertGreater(data["adapter_status"]["bind_port"], 0)
        self.assertEqual(
            len(data["adapter_status"]["payload_diagnostics"]["started_rule_ids"]),
            3,
        )
        self.assertEqual(
            data["adapter_status"]["payload_diagnostics"]["included_rule_kinds"],
            [
                "tcp_relay",
                "udp_raw_bridge",
                "udp_broadcast_forward",
            ],
        )
        diagnostics = data["adapter_status"]["payload_diagnostics"]
        self.assertEqual(diagnostics["shared_local_game_port"], 27015)
        self.assertEqual(
            diagnostics["local_game_connection"],
            {
                "host": "127.0.0.1",
                "port": 27015,
                "tcp_available": True,
                "udp_available": True,
            },
        )
        self.assertEqual(
            [rule["kind"] for rule in diagnostics["rules"]],
            ["tcp_relay", "udp_raw_bridge", "udp_broadcast_forward"],
        )
        self.assertNotEqual(
            data["adapter_status"]["payload_diagnostics"][
                "udp_broadcast_bind_port"
            ],
            data["adapter_status"]["bind_port"],
        )

        stop_status, stopped = self.req(
            "POST",
            f"/sessions/{data['session_id']}/stop",
        )
        self.assertEqual(stop_status, 200)
        self.assertEqual(stopped["status"], "stopped")
        self.assertEqual(stopped["adapter_status"]["status"], "stopped")

    def test_create_bundle_without_target_port_returns_400(self):
        status, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
            "adapter_config": {
                "enabled": True,
                "adapter_type": "bundle",
                "bind_port": 0,
            },
        })

        self.assertEqual(status, 400)
        self.assertEqual(data["error"]["code"], "INVALID_REQUEST")
        self.assertEqual(
            data["error"]["details"]["field"],
            "adapter_config.target_port",
        )

    def test_create_bundle_target_port_zero_returns_400(self):
        status, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
            "adapter_config": {
                "enabled": True,
                "adapter_type": "bundle",
                "bind_port": 0,
                "target_port": 0,
            },
        })

        self.assertEqual(status, 400)
        self.assertEqual(data["error"]["code"], "INVALID_REQUEST")
        self.assertEqual(data["error"]["details"]["field"], "adapter_config.target_port")
        self.assertEqual(data["error"]["details"]["target_port"], 0)

    def test_create_with_invalid_adapter_config_returns_400(self):
        status, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
            "adapter_config": {"enabled": "yes"},
        })
        self.assertEqual(status, 400)
        self.assertEqual(data["error"]["code"], "INVALID_REQUEST")

    def test_create_with_unknown_adapter_type_returns_400(self):
        status, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
            "adapter_config": {"adapter_type": "not_supported"},
        })
        self.assertEqual(status, 400)
        self.assertEqual(data["error"]["code"], "INVALID_REQUEST")

    def test_create_with_invalid_adapter_port_returns_400(self):
        status, data = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
            "adapter_config": {"target_port": -1},
        })
        self.assertEqual(status, 400)
        self.assertEqual(data["error"]["code"], "INVALID_REQUEST")


class TestJoinSessionEndpoint(HTTPTestBase):
    def test_join_returns_201(self):
        status, data = self.req("POST", "/sessions/join", {
            "server_host": "192.168.1.10",
            "room_id": "ABC234",
            "player_name": "JoinerB",
        })
        self.assertEqual(status, 201)

    def test_join_role_is_join(self):
        _, data = self.req("POST", "/sessions/join", {
            "server_host": "192.168.1.10",
            "room_id": "ABC234",
            "player_name": "JoinerB",
        })
        self.assertEqual(data["role"], "join")

    def test_join_preserves_room_id(self):
        _, data = self.req("POST", "/sessions/join", {
            "server_host": "192.168.1.10",
            "room_id": "XYZ789",
            "player_name": "JoinerB",
        })
        self.assertEqual(data["room_id"], "XYZ789")

    def test_join_missing_room_id_returns_400(self):
        status, data = self.req("POST", "/sessions/join", {
            "server_host": "192.168.1.10",
            "player_name": "JoinerB",
        })
        self.assertEqual(status, 400)
        self.assertEqual(data["error"]["code"], "INVALID_REQUEST")

    def test_join_default_game_server(self):
        _, data = self.req("POST", "/sessions/join", {
            "server_host": "192.168.1.10",
            "room_id": "ABC234",
            "player_name": "JoinerB",
        })
        self.assertEqual(data["game_server_host"], "127.0.0.1")
        self.assertNotIn("game_server_port", data)

    def test_join_defaults_force_relay_true(self):
        _, data = self.req("POST", "/sessions/join", {
            "server_host": "192.168.1.10",
            "room_id": "ABC234",
            "player_name": "JoinerB",
        })
        self.assertTrue(data["force_relay"])

    def test_join_accepts_force_relay_false(self):
        _, data = self.req("POST", "/sessions/join", {
            "server_host": "192.168.1.10",
            "room_id": "ABC234",
            "player_name": "JoinerB",
            "force_relay": False,
        })
        self.assertFalse(data["force_relay"])

    def test_join_invalid_game_server_port_returns_400(self):
        status, data = self.req("POST", "/sessions/join", {
            "server_host": "192.168.1.10",
            "room_id": "ABC234",
            "player_name": "X",
            "game_server_port": 0,
        })
        self.assertEqual(status, 400)
        self.assertEqual(data["error"]["code"], "INVALID_REQUEST")

    def test_join_without_adapter_config_auto_derives_bundle_status(self):
        status, data = self.req("POST", "/sessions/join", {
            "server_host": "192.168.1.10",
            "room_id": "ABC234",
            "player_name": "JoinerB",
        })
        self.assertEqual(status, 201)
        self.assertIn("adapter_status", data)

    def test_join_udp_only_without_target_port_returns_400(self):
        status, data = self.req("POST", "/sessions/join", {
            "server_host": "192.168.1.10",
            "room_id": "ABC234",
            "player_name": "JoinerB",
            "adapter_config": {
                "enabled": True,
                "adapter_type": "local_udp_bridge",
                "bind_port": 0,
            },
        })

        self.assertEqual(status, 400)
        self.assertEqual(data["error"]["code"], "INVALID_REQUEST")
        self.assertIn("UDP Only Join requires", data["error"]["message"])
        self.assertNotIn("room", data["error"]["message"].lower())
        self.assertEqual(data["error"]["details"]["field"], "adapter_config.target_port")
        self.assertEqual(data["error"]["details"]["adapter_type"], "local_udp_bridge")
        self.assertIsNone(data["error"]["details"]["target_port"])
        self.assertFalse(_json_contains_key(data, "adapter_status"))
        self.assertFalse(_json_contains_key(data, "relay_token"))

    def test_join_bundle_without_game_server_port_starts_local_rules(self):
        request = {
            "server_host": "192.168.1.10",
            "room_id": "RN4Y78",
            "player_name": "JoinerB",
            "adapter_config": {
                "enabled": True,
                "adapter_type": "bundle",
                "bind_host": "127.0.0.1",
                "bind_port": 0,
                "target_host": "127.0.0.1",
                "target_port": 0,
            },
        }
        status, data = self.req("POST", "/sessions/join", request)

        self.assertEqual(status, 201)
        self.assertNotIn("game_server_port", data)
        self.assertEqual(request["adapter_config"]["target_port"], 0)
        self.assertEqual(data["status"], "running")
        adapter_status = data["adapter_status"]
        diagnostics = adapter_status["payload_diagnostics"]
        self.assertEqual(adapter_status["status"], "ready")
        self.assertEqual(adapter_status["adapter_type"], "bundle")
        self.assertEqual(adapter_status["target_port"], 0)
        self.assertGreater(adapter_status["bind_port"], 0)
        self.assertEqual(
            diagnostics["included_rule_kinds"],
            [
                "tcp_relay",
                "udp_raw_bridge",
                "udp_broadcast_forward",
            ],
        )
        self.assertEqual(
            diagnostics["local_game_connection"]["host"],
            "127.0.0.1",
        )
        self.assertEqual(
            diagnostics["local_game_connection"]["port"],
            adapter_status["bind_port"],
        )
        self.assertTrue(diagnostics["local_game_connection"]["tcp_available"])
        self.assertTrue(diagnostics["local_game_connection"]["udp_available"])
        self.assertEqual(
            [rule["kind"] for rule in diagnostics["rules"]],
            ["tcp_relay", "udp_raw_bridge", "udp_broadcast_forward"],
        )
        self.assertNotEqual(
            diagnostics["udp_broadcast_bind_port"],
            adapter_status["bind_port"],
        )
        self.assertEqual(
            diagnostics["rules"][1]["local_bind_port"],
            adapter_status["bind_port"],
        )
        self.assertEqual(
            diagnostics["discovery_helper_connection"]["port"],
            diagnostics["udp_broadcast_bind_port"],
        )
        self.assertFalse(diagnostics["broadcast_only_forwarding"])
        self.assertFalse(_json_contains_key(data, "relay_token"))

    def test_create_and_join_use_same_local_game_connection_shape(self):
        _, created = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "CreatorA",
            "game_server_port": 27015,
            "adapter_config": {
                "enabled": True,
                "adapter_type": "bundle",
                "bind_host": "127.0.0.1",
                "bind_port": 0,
                "target_host": "127.0.0.1",
                "target_port": 27015,
            },
        })
        _, joined = self.req("POST", "/sessions/join", {
            "server_host": "192.168.1.10",
            "room_id": "RN4Y78",
            "player_name": "JoinerB",
        })

        for data in (created, joined):
            connection = data["adapter_status"]["payload_diagnostics"][
                "local_game_connection"
            ]
            self.assertEqual(set(connection), {
                "host",
                "port",
                "tcp_available",
                "udp_available",
            })
            self.assertEqual(connection["host"], "127.0.0.1")
            self.assertIsInstance(connection["port"], int)
            self.assertGreater(connection["port"], 0)


class TestStatusEndpoint(HTTPTestBase):
    def test_status_returns_200(self):
        _, created = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "Alice",
        })
        status, data = self.req("GET", f"/sessions/{created['session_id']}/status")
        self.assertEqual(status, 200)
        self.assertEqual(data["session_id"], created["session_id"])

    def test_status_unknown_session_returns_404(self):
        status, data = self.req("GET", "/sessions/s_nonexistent/status")
        self.assertEqual(status, 404)
        self.assertEqual(data["error"]["code"], "SESSION_NOT_FOUND")

    def test_status_omits_adapter_status_when_unconfigured(self):
        _, created = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "Alice",
        })
        _, data = self.req("GET", f"/sessions/{created['session_id']}/status")
        self.assertNotIn("adapter_status", data)

    def test_status_includes_disabled_adapter_status_when_configured_disabled(self):
        _, created = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "Alice",
            "adapter_config": {
                "enabled": False,
            },
        })
        status, data = self.req("GET", f"/sessions/{created['session_id']}/status")
        self.assertEqual(status, 200)
        self.assertEqual(data["adapter_status"], {
            "enabled": False,
            "status": "disabled",
        })

    def test_status_includes_passive_enabled_adapter_status(self):
        _, created = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "Alice",
            "adapter_config": {
                "enabled": True,
                "adapter_type": "local_udp_bridge",
                "bind_port": 40100,
                "target_port": 27015,
            },
        })
        status, data = self.req("GET", f"/sessions/{created['session_id']}/status")
        self.assertEqual(status, 200)
        self.assertEqual(data["adapter_status"]["status"], "stopped")
        self.assertEqual(data["adapter_status"]["bind_port"], 40100)
        self.assertEqual(data["adapter_status"]["target_port"], 27015)

    def test_status_does_not_expose_relay_token(self):
        _, created = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "Alice",
            "adapter_config": {
                "enabled": True,
                "target_port": 27015,
            },
        })
        _, data = self.req("GET", f"/sessions/{created['session_id']}/status")
        self.assertEqual(data["adapter_status"]["adapter_type"], "bundle")
        self.assertFalse(_json_contains_key(data, "relay_token"))

    def test_v1_status_response_includes_compatible_room_defaults(self):
        _, created = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "Alice",
        })

        status, data = self.req("GET", f"/sessions/{created['session_id']}/status")

        self.assertEqual(status, 200)
        self.assertIsNone(data["protocol_version"])
        self.assertIsNone(data["max_players"])
        self.assertIsNone(data["participant_count"])
        self.assertEqual(data["participants"], [])
        self.assertIsNone(data["host_player_id"])
        self.assertFalse(data["room_ready"])
        self.assertFalse(data["room_closed"])
        self.assertTrue(data["relay_ready"])
        self.assertFalse(data["relay_token_available"])
        self.assertIsNone(data["relay_target_host"])
        self.assertIsNone(data["relay_target_port"])

    def test_v2_status_response_includes_participants_and_relay_target(self):
        _, created = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "Alice",
        })
        manager = getattr(self._server, "_manager")
        manager._emit_event(created["session_id"], "room_updated", "Room updated", {
            "room_id": created["room_id"],
            "event": "participant_joined",
            "participant_count": 2,
            "max_players": 4,
            "host_player_id": "p_alice000001",
            "participants": [_alice_participant(), _bob_participant()],
            "server_time": 1716192000.0,
        })
        manager._emit_event(created["session_id"], "relay_ready", "Relay path ready", {
            "room_id": created["room_id"],
            "relay_token_available": True,
            "relay_target_host": "203.0.113.10",
            "relay_target_port": 9001,
        })
        manager._emit_event(created["session_id"], "peer_updated", "Peer endpoint updated", {
            "room_id": created["room_id"],
            "peer_endpoint": {
                "host": "198.51.100.44",
                "port": 42001,
                "source": "session_diagnostics",
            },
        })

        status, data = self.req("GET", f"/sessions/{created['session_id']}/status")

        self.assertEqual(status, 200)
        self.assertEqual(data["protocol_version"], 2)
        self.assertEqual(data["max_players"], 4)
        self.assertEqual(data["participant_count"], 2)
        self.assertEqual(data["participants"], [_alice_participant(), _bob_participant()])
        self.assertEqual(data["host_player_id"], "p_alice000001")
        self.assertEqual(data["last_room_event"], "participant_joined")
        self.assertTrue(data["relay_ready"])
        self.assertTrue(data["relay_token_available"])
        self.assertEqual(data["relay_target_host"], "203.0.113.10")
        self.assertEqual(data["relay_target_port"], 9001)
        self.assertEqual(data["peer_endpoint_host"], "198.51.100.44")
        self.assertEqual(data["peer_endpoint_port"], 42001)
        self.assertEqual(data["peer_endpoint_source"], "session_diagnostics")
        self.assertNotEqual(data["peer_endpoint_host"], data["relay_target_host"])
        self.assertFalse(_json_contains_key(data, "relay_token"))

    def test_status_room_closed_after_room_closed_event(self):
        _, created = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "Alice",
        })
        manager = getattr(self._server, "_manager")

        manager._emit_event(created["session_id"], "room_closed", "Room closed", {
            "room_id": created["room_id"],
        })
        status, data = self.req("GET", f"/sessions/{created['session_id']}/status")

        self.assertEqual(status, 200)
        self.assertTrue(data["room_closed"])
        self.assertEqual(data["status"], "closed")


class TestStopEndpoint(HTTPTestBase):
    def test_stop_returns_200(self):
        _, created = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "Alice",
        })
        status, data = self.req("POST", f"/sessions/{created['session_id']}/stop")
        self.assertEqual(status, 200)
        self.assertEqual(data["status"], "stopped")

    def test_double_stop_returns_200_with_stopped_status(self):
        _, created = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "Alice",
        })
        self.req("POST", f"/sessions/{created['session_id']}/stop")
        status, data = self.req("POST", f"/sessions/{created['session_id']}/stop")
        self.assertEqual(status, 200)
        self.assertEqual(data["status"], "stopped")

    def test_stop_failed_known_session_returns_200_with_failed_status(self):
        _, created = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "Alice",
        })
        manager = getattr(self._server, "_manager")
        info = manager.get_session(created["session_id"])
        info.status = "failed"

        status, data = self.req("POST", f"/sessions/{created['session_id']}/stop")

        self.assertEqual(status, 200)
        self.assertEqual(data["status"], "failed")

    def test_stop_join_session_returns_stopped_without_room_closed_event(self):
        _, joined = self.req("POST", "/sessions/join", {
            "server_host": "192.168.1.10",
            "room_id": "ABC234",
            "player_name": "Bob",
        })

        status, data = self.req("POST", f"/sessions/{joined['session_id']}/stop")
        _, logs = self.req("GET", f"/sessions/{joined['session_id']}/logs")
        types = [event["type"] for event in logs["events"]]

        self.assertEqual(status, 200)
        self.assertEqual(data["role"], "join")
        self.assertEqual(data["status"], "stopped")
        self.assertNotIn("room_closed", types)
        self.assertFalse(data["room_closed"])

    def test_stop_unknown_session_returns_404(self):
        status, data = self.req("POST", "/sessions/s_missing/stop")

        self.assertEqual(status, 404)
        self.assertEqual(data["error"]["code"], "SESSION_NOT_FOUND")


class TestListSessionsEndpoint(HTTPTestBase):
    def test_list_returns_created_sessions(self):
        _, c = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "Alice",
        })
        _, j = self.req("POST", "/sessions/join", {
            "server_host": "192.168.1.10",
            "room_id": "ABC234",
            "player_name": "Bob",
        })
        status, data = self.req("GET", "/sessions")
        self.assertEqual(status, 200)
        ids = {s["session_id"] for s in data["sessions"]}
        self.assertIn(c["session_id"], ids)
        self.assertIn(j["session_id"], ids)


class TestLogsEndpoint(HTTPTestBase):
    def test_logs_returns_200(self):
        _, created = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "Alice",
        })
        status, data = self.req("GET", f"/sessions/{created['session_id']}/logs")
        self.assertEqual(status, 200)
        self.assertEqual(data["session_id"], created["session_id"])

    def test_logs_response_includes_events_array(self):
        _, created = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "Alice",
        })
        _, data = self.req("GET", f"/sessions/{created['session_id']}/logs")
        self.assertIn("events", data)
        self.assertIsInstance(data["events"], list)
        self.assertGreater(len(data["events"]), 0)

    def test_create_logs_include_room_created(self):
        _, created = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "Alice",
        })
        _, data = self.req("GET", f"/sessions/{created['session_id']}/logs")
        types = [e["type"] for e in data["events"]]
        self.assertIn("room_created", types)

    def test_session_starting_log_does_not_expose_room_id(self):
        _, created = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "Alice",
        })
        _, data = self.req("GET", f"/sessions/{created['session_id']}/logs")
        session_starting = [
            event for event in data["events"]
            if event["type"] == "session_starting"
        ][0]

        self.assertNotIn("room_id", session_starting["data"])

    def test_join_logs_include_room_joined(self):
        _, created = self.req("POST", "/sessions/join", {
            "server_host": "192.168.1.10",
            "room_id": "ABC234",
            "player_name": "Bob",
        })
        _, data = self.req("GET", f"/sessions/{created['session_id']}/logs")
        types = [e["type"] for e in data["events"]]
        self.assertIn("room_joined", types)

    def test_stop_then_logs_include_session_stopped(self):
        _, created = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "Alice",
        })
        self.req("POST", f"/sessions/{created['session_id']}/stop")
        _, data = self.req("GET", f"/sessions/{created['session_id']}/logs")
        types = [e["type"] for e in data["events"]]
        self.assertIn("session_stopped", types)

    def test_logs_unknown_session_returns_404(self):
        status, data = self.req("GET", "/sessions/s_missing/logs")
        self.assertEqual(status, 404)
        self.assertEqual(data["error"]["code"], "SESSION_NOT_FOUND")

    def test_logs_do_not_expose_relay_token(self):
        _, created = self.req("POST", "/sessions/create", {
            "server_host": "192.168.1.10",
            "player_name": "Alice",
            "adapter_config": {
                "enabled": True,
                "target_port": 27015,
            },
        })
        _, data = self.req("GET", f"/sessions/{created['session_id']}/logs")
        self.assertFalse(_json_contains_key(data, "relay_token"))

    def test_logs_post_returns_405(self):
        status, data = self.req("POST", "/sessions/s_test/logs")
        self.assertEqual(status, 405)
        self.assertEqual(data["error"]["code"], "METHOD_NOT_ALLOWED")


class TestErrorHandling(HTTPTestBase):
    def test_invalid_json_returns_400(self):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        conn.request("POST", "/sessions/create", body=b"not json",
                     headers={"Content-Type": "application/json"})
        resp = conn.getresponse()
        raw = resp.read()
        conn.close()
        self.assertEqual(resp.status, 400)
        data = json.loads(raw)
        self.assertEqual(data["error"]["code"], "INVALID_REQUEST")

    def test_unknown_route_returns_404(self):
        status, data = self.req("GET", "/nonexistent")
        self.assertEqual(status, 404)

    def test_unknown_sub_route_returns_404(self):
        status, data = self.req("GET", "/sessions/s_test/nonexistent")
        self.assertEqual(status, 404)

    def test_method_not_allowed_on_status(self):
        status, data = self.req("POST", "/sessions/s_test/status")
        self.assertEqual(status, 405)
        self.assertEqual(data["error"]["code"], "METHOD_NOT_ALLOWED")

    def test_method_not_allowed_on_stop_get(self):
        status, data = self.req("GET", "/sessions/s_test/stop")
        self.assertEqual(status, 405)


class TestContentType(HTTPTestBase):
    def test_response_has_json_content_type(self):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        conn.request("GET", "/health")
        resp = conn.getresponse()
        resp.read()
        ct = resp.getheader("Content-Type", "")
        conn.close()
        self.assertIn("application/json", ct)


NIC_GUID = "{AAAA1111-0000-0000-0000-000000000001}"


def _nic_observed_state(coexistence_state="disabled"):
    return ObservedNetworkState(
        adapters=[
            ObservedAdapterState(
                adapter_guid=NIC_GUID,
                adapter_alias="Ethernet",
                interface_index=12,
                adapter_description="Test Ethernet",
                status="Up",
                dhcp_enabled=True,
                primary_ipv4="192.168.5.42",
                primary_prefix_length=24,
                existing_secondary_ipv4=[
                    SecondaryIpv4Entry(
                        ip_address="192.168.5.99",
                        prefix_length=24,
                        skip_as_source=True,
                        source="ActiveStore",
                    ),
                ],
                default_route=DefaultRouteInfo(
                    gateway="192.168.5.1",
                    interface_index=12,
                    metric=25,
                    route_digest=(
                        "0.0.0.0/0|if=12|gw=192.168.5.1|metric=25"
                    ),
                ),
                dhcpstaticipcoexistence_state=coexistence_state,
                broadcast_candidates=BroadcastCandidates(
                    limited_broadcast="255.255.255.255",
                    directed_broadcast="192.168.5.255",
                    network_address="192.168.5.0",
                ),
            ),
        ],
        observed_at=1234.5,
        diagnostics=["read-only fixture"],
    )


class _FakeNicDetector:
    def __init__(self, state=None, error=None):
        self.state = state or _nic_observed_state()
        self.error = error
        self.calls = []

    def observe(self):
        self.calls.append("observe")
        if self.error is not None:
            raise self.error
        return self.state


class TestNicSafetyEndpoints(unittest.TestCase):
    def setUp(self):
        self.detector = _FakeNicDetector()
        self.applier = NicApplier(
            observe=self.detector.observe,
            runner=NicFakeCommandRunner(),
            has_permission=lambda: False,
        )
        self.enabler = CoexistenceEnabler(
            observe=self.detector.observe,
            runner=NicFakeCommandRunner(),
            has_permission=lambda: False,
        )
        self.server = make_server(
            host="127.0.0.1",
            port=0,
            quiet=True,
            nic_detector=self.detector,
            nic_applier=self.applier,
            nic_coexistence_enabler=self.enabler,
        )
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(
            target=self.server.serve_forever,
            daemon=True,
        )
        self.thread.start()

    def tearDown(self):
        self.server.shutdown()
        self.thread.join(timeout=2)
        self.server.server_close()

    def req(self, method, path, body=None):
        return _request(method, path, body=body, port=self.port)

    def test_observed_state_returns_detector_payload(self):
        status, data = self.req("GET", "/api/nic/observed-state")

        self.assertEqual(status, 200)
        self.assertEqual(data["selected_adapter_guid"], NIC_GUID)
        self.assertEqual(data["observed_at"], 1234.5)
        self.assertEqual(data["diagnostics"], ["read-only fixture"])
        self.assertEqual(len(data["adapters"]), 1)
        adapter = data["adapters"][0]
        self.assertEqual(adapter["adapter_guid"], NIC_GUID)
        self.assertEqual(adapter["primary_ipv4"], "192.168.5.42")
        self.assertEqual(
            adapter["existing_secondary_ipv4"][0]["skip_as_source"],
            True,
        )
        self.assertEqual(
            adapter["default_route"]["route_digest"],
            "0.0.0.0/0|if=12|gw=192.168.5.1|metric=25",
        )
        self.assertEqual(
            adapter["broadcast_candidates"]["directed_broadcast"],
            "192.168.5.255",
        )

    def test_observed_secondary_without_marker_is_unmanaged_candidate(self):
        status, data = self.req("GET", "/api/nic/observed-state")

        self.assertEqual(status, 200)
        self.assertEqual(len(data["unmanaged_secondary_candidates"]), 1)
        candidate = data["unmanaged_secondary_candidates"][0]
        self.assertEqual(candidate["adapter_guid"], NIC_GUID)
        self.assertEqual(candidate["interface_index"], 12)
        self.assertEqual(candidate["interface_alias"], "Ethernet")
        self.assertEqual(candidate["ip_address"], "192.168.5.99")
        self.assertEqual(candidate["prefix_length"], 24)
        self.assertIs(candidate["skip_as_source"], True)
        self.assertEqual(
            candidate["reason"],
            "secondary_ip_present_without_current_session_marker",
        )
        self.assertIsNone(self.applier.managed_secondary_marker())

    def test_matching_current_session_marker_is_excluded(self):
        self.applier._managed_marker = {
            "adapter_guid": NIC_GUID,
            "interface_index": 12,
            "ip_address": "192.168.5.99",
            "prefix_length": 24,
            "skip_as_source": True,
            "policy_store": "ActiveStore",
        }

        status, data = self.req("GET", "/api/nic/observed-state")

        self.assertEqual(status, 200)
        self.assertEqual(data["unmanaged_secondary_candidates"], [])

    def test_multiple_secondaries_exclude_only_exact_managed_match(self):
        state = _nic_observed_state()
        adapter = replace(
            state.adapters[0],
            existing_secondary_ipv4=[
                SecondaryIpv4Entry("192.168.5.99", 24, True, "ActiveStore"),
                SecondaryIpv4Entry("192.168.5.100", 24, False, "ActiveStore"),
                SecondaryIpv4Entry("192.168.5.101", 24, True, "ActiveStore"),
            ],
        )
        self.detector.state = replace(state, adapters=[adapter])
        self.applier._managed_marker = {
            "adapter_guid": NIC_GUID,
            "interface_index": 12,
            "ip_address": "192.168.5.100",
            "prefix_length": 24,
            "skip_as_source": True,
            "policy_store": "ActiveStore",
        }

        status, data = self.req("GET", "/api/nic/observed-state")

        self.assertEqual(status, 200)
        self.assertEqual(
            [
                candidate["ip_address"]
                for candidate in data["unmanaged_secondary_candidates"]
            ],
            ["192.168.5.99", "192.168.5.101"],
        )

    def test_skip_as_source_true_does_not_create_managed_ownership(self):
        status, observed = self.req("GET", "/api/nic/observed-state")
        managed_status, managed = self.req("GET", "/api/nic/managed-state")

        self.assertEqual(status, 200)
        self.assertIs(
            observed["unmanaged_secondary_candidates"][0]["skip_as_source"],
            True,
        )
        self.assertEqual(managed_status, 200)
        self.assertIsNone(managed["managed_secondary"])
        self.assertIsNone(self.applier.managed_secondary_marker())

    def test_enabled_coexistence_without_marker_is_unmanaged_candidate(self):
        self.detector.state = _nic_observed_state("enabled")

        status, data = self.req("GET", "/api/nic/observed-state")

        self.assertEqual(status, 200)
        self.assertEqual(len(data["unmanaged_coexistence_candidates"]), 1)
        candidate = data["unmanaged_coexistence_candidates"][0]
        self.assertEqual(candidate["adapter_guid"], NIC_GUID)
        self.assertEqual(candidate["interface_index"], 12)
        self.assertEqual(candidate["interface_alias"], "Ethernet")
        self.assertEqual(candidate["state"], "enabled")
        self.assertEqual(
            candidate["reason"],
            "dhcpstaticipcoexistence_enabled_without_current_session_marker",
        )
        self.assertIsNone(self.enabler.managed_coexistence_marker())

    def test_matching_managed_coexistence_marker_is_excluded(self):
        self.detector.state = _nic_observed_state("enabled")
        self.enabler._managed_marker = {
            "adapter_guid": NIC_GUID,
            "interface_index": 12,
            "coexistence_changed_by_us": True,
            "coexistence_revert_to": "disabled",
            "command_scope": "per_interface",
        }

        status, data = self.req("GET", "/api/nic/observed-state")

        self.assertEqual(status, 200)
        self.assertEqual(data["unmanaged_coexistence_candidates"], [])

    def test_disabled_coexistence_is_not_an_unmanaged_candidate(self):
        status, data = self.req("GET", "/api/nic/observed-state")

        self.assertEqual(status, 200)
        self.assertEqual(data["unmanaged_coexistence_candidates"], [])

    def test_multiple_adapters_list_only_enabled_without_exact_marker(self):
        state = _nic_observed_state("enabled")
        matching = state.adapters[0]
        unmanaged = replace(
            matching,
            adapter_guid="{BBBB2222-0000-0000-0000-000000000002}",
            adapter_alias="Wi-Fi",
            interface_index=22,
            existing_secondary_ipv4=[],
        )
        disabled = replace(
            matching,
            adapter_guid="{CCCC3333-0000-0000-0000-000000000003}",
            adapter_alias="USB Ethernet",
            interface_index=33,
            existing_secondary_ipv4=[],
            dhcpstaticipcoexistence_state="disabled",
        )
        self.detector.state = replace(
            state,
            adapters=[matching, unmanaged, disabled],
        )
        self.enabler._managed_marker = {
            "adapter_guid": NIC_GUID,
            "interface_index": 12,
            "coexistence_changed_by_us": True,
            "coexistence_revert_to": "disabled",
            "command_scope": "per_interface",
        }

        status, data = self.req("GET", "/api/nic/observed-state")

        self.assertEqual(status, 200)
        self.assertEqual(
            data["unmanaged_coexistence_candidates"],
            [{
                "adapter_guid": unmanaged.adapter_guid,
                "interface_index": 22,
                "interface_alias": "Wi-Fi",
                "state": "enabled",
                "reason": (
                    "dhcpstaticipcoexistence_enabled_without_"
                    "current_session_marker"
                ),
            }],
        )

    def test_observed_secondary_does_not_populate_managed_state(self):
        status, data = self.req("GET", "/api/nic/managed-state")

        self.assertEqual(status, 200)
        self.assertEqual(data["schema_version"], "0.5-C4b")
        self.assertIsNone(data["managed_secondary"])
        self.assertIsNone(data["managed_coexistence"])
        self.assertEqual(data["commands_executed"], [])

    def test_managed_state_is_read_only(self):
        status, _ = self.req("POST", "/api/nic/managed-state", {})
        self.assertEqual(status, 405)
        self.assertEqual(self.detector.calls, [])

    def test_detector_failure_returns_degraded_payload(self):
        self.detector.error = RuntimeError("query unavailable")

        status, data = self.req("GET", "/api/nic/observed-state")

        self.assertEqual(status, 200)
        self.assertEqual(data["adapters"], [])
        self.assertIsNone(data["selected_adapter_guid"])
        self.assertIn("query unavailable", data["last_error"])
        self.assertTrue(data["diagnostics"])

    def test_dry_run_returns_planner_payload(self):
        status, data = self.req(
            "POST",
            "/api/nic/dry-run",
            {
                "selected_adapter_guid": NIC_GUID,
                "candidate_secondary_ipv4": "192.168.5.233",
                "candidate_prefix_length": 24,
            },
        )

        self.assertEqual(status, 200)
        self.assertEqual(data["snapshot"]["adapter_guid"], NIC_GUID)
        self.assertTrue(data["dry_run_plan"]["is_valid_candidate"])
        self.assertEqual(data["risk_level"], "medium")
        self.assertTrue(data["requires_admin"])
        self.assertTrue(data["requires_explicit_confirmation"])
        self.assertEqual(
            data["managed_state_preview"],
            data["dry_run_plan"]["managed_state_preview"],
        )
        self.assertEqual(
            data["restore_preview"],
            data["dry_run_plan"]["restore_preview"],
        )
        self.assertIn("will_not_modify_default_route", data["will_not_do"])

    def test_coexistence_unknown_is_an_optional_block_only(self):
        self.detector.state = _nic_observed_state("unknown")

        status, data = self.req(
            "POST",
            "/api/nic/dry-run",
            {
                "selected_adapter_guid": NIC_GUID,
                "candidate_secondary_ipv4": "192.168.5.233",
            },
        )

        self.assertEqual(status, 200)
        self.assertTrue(data["dry_run_plan"]["is_valid_candidate"])
        self.assertTrue(data["dry_run_plan"]["will_add_secondary_ip"])
        self.assertNotIn(
            "coexistence_state_unknown_modification_blocked",
            data["blocked_reasons"],
        )
        self.assertEqual(
            data["blocked_optional_changes"],
            ["coexistence_state_unknown_modification_blocked"],
        )
        self.assertEqual(
            data["blocked_optional_changes"],
            data["dry_run_plan"]["blocked_optional_changes"],
        )
        self.assertIn(
            "dhcpstaticipcoexistence state unknown; will not plan to modify it",
            data["warnings"],
        )

    def test_invalid_adapter_guid_returns_blocked_plan(self):
        status, data = self.req(
            "POST",
            "/api/nic/dry-run",
            {
                "selected_adapter_guid": "{NOT-AN-ADAPTER}",
                "candidate_secondary_ipv4": "192.168.5.233",
            },
        )

        self.assertEqual(status, 200)
        self.assertIsNone(data["snapshot"])
        self.assertEqual(data["risk_level"], "blocked")
        self.assertIn("selected_adapter_not_found", data["blocked_reasons"])
        self.assertFalse(data["requires_admin"])
        self.assertFalse(data["dry_run_plan"]["will_modify_nic"])

    def test_cross_subnet_is_blocked_by_default(self):
        status, data = self.req(
            "POST",
            "/api/nic/dry-run",
            {
                "selected_adapter_guid": NIC_GUID,
                "candidate_secondary_ipv4": "10.20.30.40",
            },
        )

        self.assertEqual(status, 200)
        self.assertEqual(data["risk_level"], "blocked")
        self.assertIn("cross_subnet_locked", data["blocked_reasons"])
        self.assertEqual(data["blocked_optional_changes"], [])
        self.assertTrue(data["dry_run_plan"]["cross_subnet_locked"])
        self.assertFalse(data["dry_run_plan"]["will_modify_nic"])

    def test_route_only_observes_and_does_not_touch_sessions_or_admin(self):
        manager = self.server._manager
        sessions_before = [item.to_dict() for item in manager.list_sessions()]
        manager.backend_has_ip_mutation_permission = lambda: self.fail(
            "NIC preview route must not request admin/elevation state"
        )
        manager.create_session = lambda _body: self.fail(
            "NIC preview route must not enter the session/protocol path"
        )

        status, data = self.req(
            "POST",
            "/api/nic/dry-run",
            {
                "selected_adapter_guid": NIC_GUID,
                "candidate_secondary_ipv4": "192.168.5.233",
            },
        )

        self.assertEqual(status, 200)
        self.assertEqual(self.detector.calls, ["observe"])
        self.assertEqual(
            [item.to_dict() for item in manager.list_sessions()],
            sessions_before,
        )
        self.assertTrue(data["dry_run_plan"]["planned_changes"])


class _FakeAddObserver:
    """Returns NIC observed states in sequence; repeats last when exhausted."""

    def __init__(self, states):
        self._states = list(states)
        self.calls = 0

    def __call__(self):
        self.calls += 1
        if len(self._states) == 1:
            return self._states[0]
        return self._states.pop(0)


def _add_adapter(*, secondaries=None, dhcp_enabled=False, coexistence="enabled"):
    return ObservedAdapterState(
        adapter_guid=NIC_GUID,
        adapter_alias="Ethernet",
        interface_index=12,
        adapter_description="Test Ethernet",
        status="Up",
        dhcp_enabled=dhcp_enabled,
        primary_ipv4="192.168.5.42",
        primary_prefix_length=24,
        existing_secondary_ipv4=list(secondaries or []),
        default_route=DefaultRouteInfo(
            gateway="192.168.5.1",
            interface_index=12,
            metric=25,
            route_digest="0.0.0.0/0|if=12|gw=192.168.5.1|metric=25",
        ),
        dhcpstaticipcoexistence_state=coexistence,
        broadcast_candidates=BroadcastCandidates(
            limited_broadcast="255.255.255.255",
            directed_broadcast="192.168.5.255",
            network_address="192.168.5.0",
        ),
    )


def _add_state(adapter=None):
    return ObservedNetworkState(
        adapters=[adapter if adapter is not None else _add_adapter()],
        observed_at=1234.5,
        diagnostics=["fixture"],
    )


class TestNicAddSecondaryIpEndpoint(unittest.TestCase):
    """v0.5-C2 POST /api/nic/add-secondary-ip controlled Add flow."""

    def _make(self, observer, runner, has_permission=lambda: True):
        applier = NicApplier(
            observe=observer, runner=runner, has_permission=has_permission
        )
        server = make_server(
            host="127.0.0.1", port=0, quiet=True, nic_applier=applier
        )
        port = server.server_address[1]
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(lambda: thread.join(timeout=2))
        self.addCleanup(server.shutdown)
        return port

    def _ok_runner(self):
        runner = NicFakeCommandRunner()
        runner.set("New-NetIPAddress", NicCommandResult(0, "ok", ""))
        runner.set("Remove-NetIPAddress", NicCommandResult(0, "removed", ""))
        return runner

    def _added(self, ip="192.168.5.240", skip=True):
        return SecondaryIpv4Entry(
            ip_address=ip,
            prefix_length=24,
            skip_as_source=skip,
            source="ActiveStore",
        )

    def _body(self, **overrides):
        body = {
            "selected_adapter_guid": NIC_GUID,
            "candidate_secondary_ipv4": "192.168.5.240",
            "candidate_prefix_length": 24,
            "explicit_confirmation": True,
            "cross_subnet_override_enabled": False,
        }
        body.update(overrides)
        return body

    def test_add_rejected_without_confirmation(self):
        runner = self._ok_runner()
        port = self._make(_FakeAddObserver([_add_state()]), runner)
        status, data = _request(
            "POST",
            "/api/nic/add-secondary-ip",
            body=self._body(explicit_confirmation=False),
            port=port,
        )
        self.assertEqual(status, 200)
        self.assertEqual(data["status"], "add_rejected")
        self.assertIn("explicit_confirmation_required", data["blocked_reasons"])
        self.assertFalse(data["mutation_attempted"])
        self.assertEqual(runner.calls, [])

    def test_add_rejected_cross_subnet(self):
        runner = self._ok_runner()
        port = self._make(_FakeAddObserver([_add_state()]), runner)
        status, data = _request(
            "POST",
            "/api/nic/add-secondary-ip",
            body=self._body(candidate_secondary_ipv4="10.20.30.40"),
            port=port,
        )
        self.assertEqual(status, 200)
        self.assertEqual(data["status"], "add_rejected")
        self.assertIn("cross_subnet_locked", data["blocked_reasons"])
        self.assertEqual(runner.calls, [])

    def test_add_needs_admin_without_permission(self):
        runner = self._ok_runner()
        port = self._make(
            _FakeAddObserver([_add_state()]), runner, has_permission=lambda: False
        )
        status, data = _request(
            "POST", "/api/nic/add-secondary-ip", body=self._body(), port=port
        )
        self.assertEqual(status, 200)
        self.assertEqual(data["status"], "needs_admin")
        self.assertTrue(data["needs_admin"])
        self.assertFalse(data["mutation_attempted"])
        self.assertEqual(runner.calls, [])

    def test_add_success_post_state_and_skip_as_source(self):
        runner = self._ok_runner()
        pre = _add_state()
        post = _add_state(_add_adapter(secondaries=[self._added(skip=True)]))
        port = self._make(_FakeAddObserver([pre, post]), runner)
        status, data = _request(
            "POST", "/api/nic/add-secondary-ip", body=self._body(), port=port
        )
        self.assertEqual(status, 200)
        self.assertEqual(data["status"], "added")
        self.assertTrue(data["ok"])
        self.assertTrue(data["candidate_present"])
        self.assertTrue(data["skip_as_source_verified"])
        self.assertTrue(data["primary_ipv4_unchanged"])
        self.assertTrue(data["dhcp_unchanged"])
        self.assertTrue(data["default_route_unchanged"])
        self.assertEqual(data["commands_executed"], ["add_secondary_ip"])
        self.assertIsNotNone(data["managed_state_marker"])
        # exactly one mutation command, New-NetIPAddress with SkipAsSource
        self.assertEqual(len(runner.calls), 1)
        self.assertIn("New-NetIPAddress", runner.calls[0][0])
        self.assertIn("$true", runner.calls[0][0])

        observed_status, observed = _request(
            "GET", "/api/nic/observed-state", port=port
        )
        self.assertEqual(observed_status, 200)
        self.assertIn("adapters", observed)

        managed_status, managed = _request(
            "GET", "/api/nic/managed-state", port=port
        )
        self.assertEqual(managed_status, 200)
        self.assertEqual(
            managed["managed_secondary"]["ip_address"],
            "192.168.5.240",
        )
        self.assertEqual(managed["managed_secondary"]["adapter_guid"], NIC_GUID)
        self.assertEqual(managed["managed_secondary"]["interface_index"], 12)
        self.assertEqual(managed["commands_executed"], [])
        self.assertEqual(len(runner.calls), 1)

    def test_add_post_check_failure_triggers_rollback(self):
        runner = self._ok_runner()
        pre = _add_state()
        bad_post = ObservedNetworkState(
            adapters=[
                ObservedAdapterState(
                    adapter_guid=NIC_GUID,
                    adapter_alias="Ethernet",
                    interface_index=12,
                    status="Up",
                    dhcp_enabled=False,
                    primary_ipv4="192.168.5.7",  # primary changed -> fail
                    primary_prefix_length=24,
                    existing_secondary_ipv4=[self._added(skip=True)],
                    default_route=DefaultRouteInfo(
                        route_digest="0.0.0.0/0|if=12|gw=192.168.5.1|metric=25",
                    ),
                    dhcpstaticipcoexistence_state="enabled",
                ),
            ],
            observed_at=1.0,
        )
        rollback_state = _add_state(_add_adapter())  # candidate gone
        port = self._make(
            _FakeAddObserver([pre, bad_post, rollback_state]), runner
        )
        status, data = _request(
            "POST", "/api/nic/add-secondary-ip", body=self._body(), port=port
        )
        self.assertEqual(status, 200)
        self.assertEqual(data["status"], "add_failed")
        self.assertTrue(data["rollback_attempted"])
        self.assertTrue(data["rollback_succeeded"])
        self.assertEqual(
            data["commands_executed"],
            ["add_secondary_ip", "rollback_remove_secondary_ip"],
        )

    def test_no_forbidden_mutation_commands_are_issued(self):
        runner = self._ok_runner()
        pre = _add_state()
        post = _add_state(_add_adapter(secondaries=[self._added(skip=True)]))
        port = self._make(_FakeAddObserver([pre, post]), runner)
        _request(
            "POST", "/api/nic/add-secondary-ip", body=self._body(), port=port
        )
        forbidden = (
            "New-NetRoute",
            "Remove-NetRoute",
            "Set-Net",
            "netsh",
            "-Dhcp",
        )
        for args, _timeout in runner.calls:
            flat = " ".join(args)
            for token in forbidden:
                self.assertNotIn(token, flat)

    def test_add_secondary_ip_get_is_method_not_allowed(self):
        runner = self._ok_runner()
        port = self._make(_FakeAddObserver([_add_state()]), runner)
        status, data = _request(
            "GET", "/api/nic/add-secondary-ip", port=port
        )
        self.assertEqual(status, 405)

    def test_default_server_wires_elevation_permission_checker(self):
        # The default-constructed Add applier AND coexistence enabler must use
        # the real Windows elevated-admin checker, not the secondary-IP
        # subsystem permission (which is Noop/False in fake mode).
        from backend.nic_coexistence import has_windows_admin_rights

        server = make_server(host="127.0.0.1", port=0, quiet=True)
        try:
            handler = server.RequestHandlerClass
            self.assertIs(
                handler.nic_applier._has_permission, has_windows_admin_rights
            )
            self.assertIs(
                handler.nic_coexistence_enabler._has_permission,
                has_windows_admin_rights,
            )
        finally:
            server.server_close()


class TestNicEnableCoexistenceEndpoint(unittest.TestCase):
    """v0.5-C2.6 POST /api/nic/enable-coexistence controlled enable flow."""

    def _make(self, observer, runner, has_permission=lambda: True):
        enabler = CoexistenceEnabler(
            observe=observer, runner=runner, has_permission=has_permission
        )
        server = make_server(
            host="127.0.0.1", port=0, quiet=True,
            nic_coexistence_enabler=enabler,
        )
        port = server.server_address[1]
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(lambda: thread.join(timeout=2))
        self.addCleanup(server.shutdown)
        return port

    def _ok_runner(self):
        runner = NicFakeCommandRunner()
        runner.set("dhcpstaticipcoexistence=enabled", NicCommandResult(0, "ok", ""))
        runner.set("dhcpstaticipcoexistence=disabled", NicCommandResult(0, "ok", ""))
        return runner

    def _coex_adapter(self, coexistence="disabled"):
        return ObservedAdapterState(
            adapter_guid=NIC_GUID,
            adapter_alias="Ethernet",
            interface_index=12,
            status="Up",
            dhcp_enabled=True,
            primary_ipv4="192.168.5.42",
            primary_prefix_length=24,
            existing_secondary_ipv4=[],
            default_route=DefaultRouteInfo(
                route_digest="0.0.0.0/0|if=12|gw=192.168.5.1|metric=25",
            ),
            dhcpstaticipcoexistence_state=coexistence,
        )

    def _coex_state(self, coexistence="disabled"):
        return ObservedNetworkState(
            adapters=[self._coex_adapter(coexistence)], observed_at=1.0
        )

    def _body(self, **overrides):
        body = {
            "selected_adapter_guid": NIC_GUID,
            "explicit_confirmation": True,
        }
        body.update(overrides)
        return body

    def test_success_enable(self):
        runner = self._ok_runner()
        pre = self._coex_state("disabled")
        post = self._coex_state("enabled")
        port = self._make(_FakeAddObserver([pre, post]), runner)
        status, data = _request(
            "POST", "/api/nic/enable-coexistence", body=self._body(), port=port
        )
        self.assertEqual(status, 200)
        self.assertEqual(data["status"], "enabled")
        self.assertTrue(data["ok"])
        self.assertTrue(data["changed"])
        self.assertEqual(data["command_scope"], "per_interface")
        self.assertTrue(data["coexistence_enabled"])
        self.assertTrue(data["primary_ipv4_unchanged"])
        self.assertEqual(data["commands_executed"], ["enable_coexistence"])
        self.assertIsNotNone(data["managed_state_marker"])

    def test_already_enabled_no_op(self):
        runner = self._ok_runner()
        port = self._make(_FakeAddObserver([self._coex_state("enabled")]), runner)
        status, data = _request(
            "POST", "/api/nic/enable-coexistence", body=self._body(), port=port
        )
        self.assertEqual(status, 200)
        self.assertEqual(data["status"], "already_enabled")
        self.assertFalse(data["changed"])
        self.assertEqual(runner.calls, [])

    def test_reject_unknown_state(self):
        runner = self._ok_runner()
        port = self._make(_FakeAddObserver([self._coex_state("unknown")]), runner)
        status, data = _request(
            "POST", "/api/nic/enable-coexistence", body=self._body(), port=port
        )
        self.assertEqual(status, 200)
        self.assertEqual(data["status"], "enable_rejected")
        self.assertIn("coexistence_state_unknown", data["blocked_reasons"])
        self.assertEqual(runner.calls, [])

    def test_reject_without_confirmation(self):
        runner = self._ok_runner()
        port = self._make(_FakeAddObserver([self._coex_state("disabled")]), runner)
        status, data = _request(
            "POST", "/api/nic/enable-coexistence",
            body=self._body(explicit_confirmation=False), port=port,
        )
        self.assertEqual(status, 200)
        self.assertEqual(data["status"], "enable_rejected")
        self.assertIn("explicit_confirmation_required", data["blocked_reasons"])
        self.assertEqual(runner.calls, [])

    def test_needs_admin(self):
        runner = self._ok_runner()
        port = self._make(
            _FakeAddObserver([self._coex_state("disabled")]),
            runner, has_permission=lambda: False,
        )
        status, data = _request(
            "POST", "/api/nic/enable-coexistence", body=self._body(), port=port
        )
        self.assertEqual(status, 200)
        self.assertEqual(data["status"], "needs_admin")
        self.assertTrue(data["needs_admin"])
        self.assertEqual(runner.calls, [])

    def test_post_check_failure_triggers_rollback(self):
        runner = self._ok_runner()
        pre = self._coex_state("disabled")
        bad_post = ObservedNetworkState(
            adapters=[
                ObservedAdapterState(
                    adapter_guid=NIC_GUID,
                    adapter_alias="Ethernet",
                    interface_index=12,
                    status="Up",
                    dhcp_enabled=True,
                    primary_ipv4="192.168.5.99",  # changed -> fail
                    primary_prefix_length=24,
                    existing_secondary_ipv4=[],
                    default_route=DefaultRouteInfo(
                        route_digest="0.0.0.0/0|if=12|gw=192.168.5.1|metric=25",
                    ),
                    dhcpstaticipcoexistence_state="enabled",
                ),
            ],
            observed_at=2.0,
        )
        rollback_state = self._coex_state("disabled")
        port = self._make(
            _FakeAddObserver([pre, bad_post, rollback_state]), runner
        )
        status, data = _request(
            "POST", "/api/nic/enable-coexistence", body=self._body(), port=port
        )
        self.assertEqual(status, 200)
        self.assertEqual(data["status"], "enable_failed")
        self.assertTrue(data["rollback_attempted"])
        self.assertTrue(data["rollback_succeeded"])
        self.assertEqual(
            data["commands_executed"], ["enable_coexistence", "rollback_disable_coexistence"]
        )

    def test_no_forbidden_mutation_commands(self):
        runner = self._ok_runner()
        pre = self._coex_state("disabled")
        post = self._coex_state("enabled")
        port = self._make(_FakeAddObserver([pre, post]), runner)
        _request(
            "POST", "/api/nic/enable-coexistence", body=self._body(), port=port
        )
        for args, _t in runner.calls:
            flat = " ".join(args)
            for token in (
                "New-NetIPAddress", "Remove-NetIPAddress", "Set-Net",
                "New-NetRoute", "Remove-NetRoute", "set global",
            ):
                self.assertNotIn(token, flat)

    def test_get_is_method_not_allowed(self):
        runner = self._ok_runner()
        port = self._make(_FakeAddObserver([self._coex_state()]), runner)
        status, data = _request("GET", "/api/nic/enable-coexistence", port=port)
        self.assertEqual(status, 405)


class _RestoreMarkers:
    def __init__(self, secondary=None, coexistence=None):
        self.secondary = secondary
        self.coexistence = coexistence

    def get_secondary(self):
        return dict(self.secondary) if self.secondary else None

    def clear_secondary(self):
        self.secondary = None

    def get_coexistence(self):
        return dict(self.coexistence) if self.coexistence else None

    def clear_coexistence(self):
        self.coexistence = None


class TestNicRestoreManagedEndpoint(unittest.TestCase):
    """v0.5-C3 POST /api/nic/restore-managed managed cleanup flow."""

    def _adapter(self, secondaries=None, coexistence="enabled"):
        return ObservedAdapterState(
            adapter_guid=NIC_GUID,
            adapter_alias="Ethernet",
            interface_index=12,
            status="Up",
            dhcp_enabled=True,
            primary_ipv4="192.168.5.42",
            primary_prefix_length=24,
            existing_secondary_ipv4=list(secondaries or []),
            default_route=DefaultRouteInfo(
                route_digest="0.0.0.0/0|if=12|gw=192.168.5.1|metric=25",
            ),
            dhcpstaticipcoexistence_state=coexistence,
        )

    def _state(self, secondaries=None, coexistence="enabled"):
        return ObservedNetworkState(
            adapters=[self._adapter(secondaries, coexistence)], observed_at=1.0
        )

    def _sec(self, ip="192.168.5.240"):
        return SecondaryIpv4Entry(
            ip_address=ip, prefix_length=24, skip_as_source=True, source="ActiveStore"
        )

    def _secondary_marker(self):
        return {
            "ip_address": "192.168.5.240",
            "prefix_length": 24,
            "skip_as_source": True,
            "interface_index": 12,
            "adapter_guid": NIC_GUID,
            "policy_store": "ActiveStore",
        }

    def _make(self, observer, runner, markers, has_permission=lambda: True):
        restorer = ManagedRestorer(
            observe=observer,
            runner=runner,
            get_secondary_marker=markers.get_secondary,
            clear_secondary_marker=markers.clear_secondary,
            get_coexistence_marker=markers.get_coexistence,
            clear_coexistence_marker=markers.clear_coexistence,
            has_permission=has_permission,
        )
        server = make_server(
            host="127.0.0.1", port=0, quiet=True, nic_restorer=restorer
        )
        port = server.server_address[1]
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(lambda: thread.join(timeout=2))
        self.addCleanup(server.shutdown)
        return port

    def _ok_runner(self):
        runner = NicFakeCommandRunner()
        runner.set("Remove-NetIPAddress", NicCommandResult(0, "ok", ""))
        runner.set("dhcpstaticipcoexistence=disabled", NicCommandResult(0, "ok", ""))
        return runner

    def _body(self, **overrides):
        body = {"selected_adapter_guid": NIC_GUID, "explicit_confirmation": True}
        body.update(overrides)
        return body

    def test_remove_managed_secondary_success(self):
        runner = self._ok_runner()
        markers = _RestoreMarkers(secondary=self._secondary_marker())
        pre = self._state(secondaries=[self._sec()])
        post = self._state(secondaries=[])
        port = self._make(_FakeAddObserver([pre, post]), runner, markers)
        status, data = _request(
            "POST", "/api/nic/restore-managed", body=self._body(), port=port
        )
        self.assertEqual(status, 200)
        self.assertEqual(data["status"], "removed_secondary")
        self.assertTrue(data["ok"])
        self.assertTrue(data["secondary_removed"])
        self.assertTrue(data["managed_secondary_absent"])
        self.assertEqual(data["commands_executed"], ["remove_managed_secondary_ip"])

    def test_no_marker_nothing_to_restore(self):
        runner = self._ok_runner()
        markers = _RestoreMarkers()
        port = self._make(_FakeAddObserver([self._state()]), runner, markers)
        status, data = _request(
            "POST", "/api/nic/restore-managed", body=self._body(), port=port
        )
        self.assertEqual(status, 200)
        self.assertEqual(data["status"], "nothing_to_restore")
        self.assertFalse(data["mutation_attempted"])
        self.assertEqual(runner.calls, [])

    def test_needs_admin(self):
        runner = self._ok_runner()
        markers = _RestoreMarkers(secondary=self._secondary_marker())
        port = self._make(
            _FakeAddObserver([self._state(secondaries=[self._sec()])]),
            runner, markers, has_permission=lambda: False,
        )
        status, data = _request(
            "POST", "/api/nic/restore-managed", body=self._body(), port=port
        )
        self.assertEqual(status, 200)
        self.assertEqual(data["status"], "needs_admin")
        self.assertEqual(runner.calls, [])

    def test_confirmation_missing_blocked(self):
        runner = self._ok_runner()
        markers = _RestoreMarkers(secondary=self._secondary_marker())
        port = self._make(
            _FakeAddObserver([self._state(secondaries=[self._sec()])]),
            runner, markers,
        )
        status, data = _request(
            "POST", "/api/nic/restore-managed",
            body=self._body(explicit_confirmation=False), port=port,
        )
        self.assertEqual(status, 200)
        self.assertEqual(data["status"], "failed")
        self.assertIn("explicit_confirmation_required", data["blocked_reasons"])
        self.assertEqual(runner.calls, [])

    def test_get_is_method_not_allowed(self):
        runner = self._ok_runner()
        markers = _RestoreMarkers()
        port = self._make(_FakeAddObserver([self._state()]), runner, markers)
        status, data = _request("GET", "/api/nic/restore-managed", port=port)
        self.assertEqual(status, 405)


class TestNicSocketSmokeEndpoint(unittest.TestCase):
    """v0.5-C4 POST /api/nic/socket-smoke read-only bind diagnostics."""

    def setUp(self):
        self.detector = _FakeNicDetector()
        self.server = make_server(
            host="127.0.0.1",
            port=0,
            quiet=True,
            nic_detector=self.detector,
        )
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(
            target=self.server.serve_forever,
            daemon=True,
        )
        self.thread.start()

    def tearDown(self):
        self.server.shutdown()
        self.thread.join(timeout=2)
        self.server.server_close()

    def _body(self, **overrides):
        body = {
            "selected_adapter_guid": NIC_GUID,
            "host": "127.0.0.1",
            "port": 0,
            "tcp": True,
            "udp": True,
            "broadcast": False,
            "allow_broadcast_send": False,
            "expected_interface_index": 12,
        }
        body.update(overrides)
        return body

    def test_localhost_success(self):
        status, data = _request(
            "POST",
            "/api/nic/socket-smoke",
            body=self._body(),
            port=self.port,
        )
        self.assertEqual(status, 200)
        self.assertTrue(data["ok"])
        self.assertTrue(data["tcp_bind"]["ok"])
        self.assertTrue(data["udp_bind"]["ok"])

    def test_selected_adapter_missing(self):
        status, data = _request(
            "POST",
            "/api/nic/socket-smoke",
            body=self._body(selected_adapter_guid="{MISSING}"),
            port=self.port,
        )
        self.assertEqual(status, 200)
        self.assertFalse(data["ok"])
        self.assertIn(
            "selected_adapter_not_found",
            {item["code"] for item in data["errors"]},
        )

    def test_bind_failure_is_structured(self):
        held = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.addCleanup(held.close)
        held.bind(("127.0.0.1", 0))
        held.listen(1)
        status, data = _request(
            "POST",
            "/api/nic/socket-smoke",
            body=self._body(port=held.getsockname()[1], udp=False),
            port=self.port,
        )
        self.assertEqual(status, 200)
        self.assertFalse(data["ok"])
        self.assertEqual(data["tcp_bind"]["error_code"], "port_in_use")
        self.assertNotIn("traceback", json.dumps(data).lower())

    def test_no_admin_required(self):
        status, data = _request(
            "POST",
            "/api/nic/socket-smoke",
            body=self._body(tcp=False),
            port=self.port,
        )
        self.assertEqual(status, 200)
        self.assertTrue(data["ok"])
        self.assertNotIn("needs_admin", data)
        self.assertNotIn("requires_admin", data)

    def test_no_mutation_commands_executed(self):
        status, data = _request(
            "POST",
            "/api/nic/socket-smoke",
            body=self._body(broadcast=True),
            port=self.port,
        )
        self.assertEqual(status, 200)
        self.assertEqual(data["commands_executed"], [])
        self.assertEqual(self.detector.calls, ["observe", "observe"])


# ============================================================================
# Static boundary tests
# ============================================================================


class TestStaticBoundaries(unittest.TestCase):
    """Verify backend does not import Core or adapters, and has no protocol JSON."""

    def test_session_manager_does_not_import_network_core(self):
        import backend.session_manager as sm
        self.assertNotIn("network_core", dir(sm),
                         "session_manager must not import network_core")

    def test_session_manager_does_not_import_adapters(self):
        import backend.session_manager as sm
        self.assertNotIn("adapters", dir(sm),
                         "session_manager must not import adapters")

    def test_server_does_not_import_network_core(self):
        import backend.server as srv
        self.assertNotIn("network_core", dir(srv),
                         "server must not import network_core")

    def test_server_does_not_import_adapters(self):
        import backend.server as srv
        self.assertNotIn("adapters", dir(srv),
                         "server must not import adapters")

    def test_server_default_bind_is_loopback(self):
        import inspect
        import backend.server as srv
        src = inspect.getsource(srv.make_server)
        self.assertIn("127.0.0.1", src,
                      "make_server default host must be 127.0.0.1")

    def test_make_server_rejects_zeros(self):
        from backend.server import make_server
        with self.assertRaises(ValueError):
            make_server(host="0.0.0.0", port=0)

    def test_make_server_rejects_external(self):
        from backend.server import make_server
        with self.assertRaises(ValueError):
            make_server(host="192.168.1.1", port=0)

    def test_backend_files_no_protocol_json_strings(self):
        """Backend files must not contain S2Pass protocol JSON construction strings."""
        import glob as _glob
        forbidden = ("CREATE_ROOM", "JOIN_ROOM", "ROOM_CREATED", "ROOM_JOINED",
                     "_build_relay_packet", "_send_udp_to_relay")
        backend_dir = os.path.join(
            os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
            "backend",
        )
        for fname in _glob.glob(os.path.join(backend_dir, "*.py")):
            with open(fname, "r", encoding="utf-8") as fh:
                content = fh.read()
            for term in forbidden:
                self.assertNotIn(
                    term, content,
                    f"{os.path.basename(fname)} must not contain protocol string: {term}"
                )


if __name__ == "__main__":
    unittest.main()
