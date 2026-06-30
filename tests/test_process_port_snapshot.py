# -*- coding: utf-8 -*-
"""Tests for ProcessPortDetector.scan_snapshot() — FakeCommandRunner only.

v0.6-M1: additive snapshot path.  These tests never run real PowerShell or
netstat; all command output is injected via FakeCommandRunner.
"""

import json as _json
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from backend.process_port_detector import (
    CommandResult,
    FakeCommandRunner,
    PortObservation,
    ProcessInfo,
    ProcessPortDetectionError,
    ProcessPortDetector,
    ProcessPortScanResult,
    ScanSnapshot,
)


def _ok(stdout: str = "") -> CommandResult:
    return CommandResult(0, stdout, "")


def _err(rc: int = 1, stderr: str = "access denied") -> CommandResult:
    return CommandResult(rc, "", stderr)


# ── Sample PowerShell payloads ──────────────────────────────────────────────

_TCP_TARGET_GAME = _json.dumps([{
    "local_address": "0.0.0.0",
    "local_port": 27015,
    "remote_address": "0.0.0.0",
    "remote_port": 0,
    "state": "Listen",
    "process_id": 12345,
    "process_name": "game",
}])

_TCP_TARGET_AND_NOISE = _json.dumps([
    {
        "local_address": "0.0.0.0",
        "local_port": 27015,
        "remote_address": "0.0.0.0",
        "remote_port": 0,
        "state": "Listen",
        "process_id": 12345,
        "process_name": "game",
    },
    {
        "local_address": "0.0.0.0",
        "local_port": 443,
        "remote_address": "0.0.0.0",
        "remote_port": 0,
        "state": "Listen",
        "process_id": 8888,
        "process_name": "webthing",
    },
])

_TCP_CHILD = _json.dumps([{
    "local_address": "0.0.0.0",
    "local_port": 27016,
    "remote_address": "0.0.0.0",
    "remote_port": 0,
    "state": "Listen",
    "process_id": 23456,
    "process_name": "child_helper",
}])

_UDP_GAME = _json.dumps([{
    "local_address": "0.0.0.0",
    "local_port": 27015,
    "process_id": 12345,
    "process_name": "game",
}])

_TCP_STEAM = _json.dumps([
    {
        "local_address": "0.0.0.0", "local_port": 27036,
        "remote_address": "0.0.0.0", "remote_port": 0,
        "state": "Listen", "process_id": 5555, "process_name": "Steam",
    },
    {
        "local_address": "0.0.0.0", "local_port": 27060,
        "remote_address": "0.0.0.0", "remote_port": 0,
        "state": "Listen", "process_id": 5556, "process_name": "steamwebhelper",
    },
])

_TCP_NOISE = _json.dumps([{
    "local_address": "0.0.0.0",
    "local_port": 443,
    "remote_address": "0.0.0.0",
    "remote_port": 0,
    "state": "Listen",
    "process_id": 8888,
    "process_name": "webthing",
}])

_PROCESS_TREE_TARGET = _json.dumps([
    {"ProcessId": 12345, "ParentProcessId": 1000, "Name": "game.exe",
     "ExecutablePath": "C:\\Games\\game.exe", "CommandLine": "game.exe"},
])

_PROCESS_TREE_WITH_CHILD = _json.dumps([
    {"ProcessId": 12345, "ParentProcessId": 1000, "Name": "game.exe",
     "ExecutablePath": "C:\\Games\\game.exe", "CommandLine": "game.exe"},
    {"ProcessId": 23456, "ParentProcessId": 12345, "Name": "child_helper.exe",
     "ExecutablePath": "C:\\Games\\child_helper.exe", "CommandLine": "child_helper.exe"},
])

_NETSTAT_TCP = """\
Active Connections

  Proto  Local Address          Foreign Address        State           PID
  TCP    0.0.0.0:27015          0.0.0.0:0              LISTENING       12345
  TCP    [::1]:27016            [::1]:51000            ESTABLISHED     12345
"""

_NETSTAT_UDP = """\
Active Connections

  Proto  Local Address          Foreign Address        PID
  UDP    0.0.0.0:27015          *:*                    12345
  UDP    [::]:27016             *:*                    12345
"""


def _detector(responses: dict[str, CommandResult] | None = None) -> ProcessPortDetector:
    defaults = {
        "Get-NetTCPConnection": _ok("[]"),
        "Get-NetUDPEndpoint": _ok("[]"),
        "Win32_Process": _ok("[]"),
        "Get-Process": _ok(_json.dumps({"Id": 12345, "ProcessName": "game"})),
    }
    if responses:
        defaults.update(responses)
    return ProcessPortDetector(FakeCommandRunner(defaults))


class _RaisingRunner(FakeCommandRunner):
    def __init__(
        self,
        responses: dict[str, CommandResult],
        keyword: str,
        error: Exception,
    ) -> None:
        super().__init__(responses)
        self.keyword = keyword
        self.error = error

    def run(self, args: list[str], timeout: float = 10.0) -> CommandResult:
        flat = " ".join(args)
        if self.keyword in flat:
            self.calls.append((list(args), timeout))
            raise self.error
        return super().run(args, timeout)


class TestSnapshotValidation(unittest.TestCase):
    def test_scan_snapshot_validates_stage(self) -> None:
        detector = _detector()
        with self.assertRaises(ProcessPortDetectionError) as ctx:
            detector.scan_snapshot(stage="not_a_stage")
        self.assertEqual(ctx.exception.code, "INVALID_STAGE")

    def test_scan_snapshot_validates_target_pid(self) -> None:
        detector = _detector()
        for bad in (0, -1, "5"):
            with self.assertRaises(ProcessPortDetectionError) as ctx:
                detector.scan_snapshot(target_pid=bad)  # type: ignore[arg-type]
            self.assertEqual(ctx.exception.code, "INVALID_PID")


class TestSnapshotParsing(unittest.TestCase):
    def test_scan_snapshot_parse_powershell_tcp_observation(self) -> None:
        detector = _detector({
            "Get-NetTCPConnection": _ok(_TCP_TARGET_GAME),
            "Win32_Process": _ok(_PROCESS_TREE_TARGET),
        })
        snapshot = detector.scan_snapshot(target_pid=12345, stage="in_game")
        self.assertIsInstance(snapshot, ScanSnapshot)
        tcp = [o for o in snapshot.observations if o.protocol == "tcp"]
        self.assertEqual(len(tcp), 1)
        self.assertEqual(tcp[0].local_port, 27015)
        self.assertEqual(tcp[0].state, "Listen")
        self.assertEqual(tcp[0].process_role, "target_game")
        self.assertEqual(tcp[0].confidence, "high")

    def test_scan_snapshot_parse_powershell_udp_observation(self) -> None:
        detector = _detector({
            "Get-NetUDPEndpoint": _ok(_UDP_GAME),
            "Win32_Process": _ok(_PROCESS_TREE_TARGET),
        })
        snapshot = detector.scan_snapshot(target_pid=12345)
        udp = [o for o in snapshot.observations if o.protocol == "udp"]
        self.assertEqual(len(udp), 1)
        self.assertEqual(udp[0].local_port, 27015)
        self.assertEqual(udp[0].process_role, "target_game")
        self.assertEqual(udp[0].confidence, "high")

    def test_scan_snapshot_netstat_tcp_fallback_observation(self) -> None:
        detector = _detector({
            "Get-NetTCPConnection": _err(),
            "netstat -ano -p tcp": _ok(_NETSTAT_TCP),
        })
        snapshot = detector.scan_snapshot(stage="manual")
        tcp = [o for o in snapshot.observations if o.protocol == "tcp"]
        ports = sorted(o.local_port for o in tcp)
        self.assertEqual(ports, [27015, 27016])
        listen = [o for o in tcp if o.local_port == 27015][0]
        self.assertEqual(listen.state, "Listen")

    def test_scan_snapshot_netstat_udp_fallback_observation(self) -> None:
        detector = _detector({
            "Get-NetUDPEndpoint": _err(),
            "netstat -ano -p udp": _ok(_NETSTAT_UDP),
        })
        snapshot = detector.scan_snapshot(stage="manual")
        udp = [o for o in snapshot.observations if o.protocol == "udp"]
        self.assertEqual(sorted(o.local_port for o in udp), [27015, 27016])


class TestSnapshotRoles(unittest.TestCase):
    def test_process_tree_marks_target_game(self) -> None:
        detector = _detector({
            "Get-NetTCPConnection": _ok(_TCP_TARGET_GAME),
            "Win32_Process": _ok(_PROCESS_TREE_TARGET),
        })
        snapshot = detector.scan_snapshot(target_pid=12345)
        self.assertEqual(len(snapshot.process_tree), 1)
        self.assertIsInstance(snapshot.process_tree[0], ProcessInfo)
        target = [o for o in snapshot.observations if o.pid == 12345][0]
        self.assertEqual(target.process_role, "target_game")

    def test_process_tree_marks_child_process(self) -> None:
        detector = _detector({
            "Get-NetTCPConnection": _ok(_TCP_CHILD),
            "Win32_Process": _ok(_PROCESS_TREE_WITH_CHILD),
        })
        snapshot = detector.scan_snapshot(target_pid=12345)
        child = [o for o in snapshot.observations if o.pid == 23456][0]
        self.assertEqual(child.process_role, "child_process")
        self.assertEqual(child.confidence, "medium")

    def test_steam_processes_are_classified(self) -> None:
        detector = _detector({"Get-NetTCPConnection": _ok(_TCP_STEAM)})
        snapshot = detector.scan_snapshot(stage="main_menu")
        roles = {o.pid: o.process_role for o in snapshot.observations}
        self.assertEqual(roles[5555], "steam_client")
        self.assertEqual(roles[5556], "steam_helper")
        self.assertEqual(snapshot.detected_platform, "steam")


class TestSnapshotNoise(unittest.TestCase):
    def test_noise_ports_are_ignored_in_snapshot_path(self) -> None:
        detector = _detector({"Get-NetTCPConnection": _ok(_TCP_NOISE)})
        snapshot = detector.scan_snapshot(stage="manual")
        noise = [o for o in snapshot.observations if o.local_port == 443][0]
        self.assertEqual(noise.confidence, "ignored")
        self.assertTrue(any("443" in r or "web port" in r for r in noise.reasons))

    def test_summary_counts_present(self) -> None:
        detector = _detector({
            "Get-NetTCPConnection": _ok(_TCP_TARGET_GAME),
            "Get-NetUDPEndpoint": _ok(_UDP_GAME),
            "Win32_Process": _ok(_PROCESS_TREE_TARGET),
        })
        snapshot = detector.scan_snapshot(target_pid=12345)
        summary = snapshot.summary
        self.assertEqual(summary["total_observations"], 2)
        self.assertIn("counts_by_protocol", summary)
        self.assertIn("counts_by_confidence", summary)
        self.assertIn("counts_by_role", summary)
        self.assertEqual(summary["counts_by_protocol"], {"tcp": 1, "udp": 1})
        self.assertIn("timings_ms", summary)

    def test_scan_snapshot_with_target_pid_does_not_require_process_tree_success(self) -> None:
        responses = {
            "Get-NetTCPConnection": _ok(_TCP_TARGET_GAME),
            "Get-NetUDPEndpoint": _ok("[]"),
            "Get-Process": _ok(_json.dumps({"Id": 12345, "ProcessName": "game"})),
        }
        runner = _RaisingRunner(responses, "Win32_Process", TimeoutError("slow CIM"))
        detector = ProcessPortDetector(runner)

        snapshot = detector.scan_snapshot(target_pid=12345)

        self.assertEqual(snapshot.process_tree, [])
        self.assertEqual(len(snapshot.observations), 1)
        self.assertEqual(snapshot.observations[0].process_role, "target_game")
        self.assertEqual(snapshot.observations[0].confidence, "high")
        self.assertTrue(snapshot.summary["target_pid_fast_path"])
        self.assertIn("partial_failures", snapshot.summary)

    def test_scan_snapshot_process_tree_timeout_returns_partial_snapshot(self) -> None:
        responses = {
            "Get-NetTCPConnection": _ok(_TCP_TARGET_GAME),
            "Get-NetUDPEndpoint": _ok("[]"),
        }
        runner = _RaisingRunner(responses, "Win32_Process", TimeoutError("timeout"))
        detector = ProcessPortDetector(runner)

        snapshot = detector.scan_snapshot(target_pid=12345)

        self.assertEqual(snapshot.summary["total_observations"], 1)
        self.assertEqual(snapshot.observations[0].pid, 12345)
        self.assertTrue(
            any("process_tree" in item for item in snapshot.summary["partial_failures"])
        )

    def test_scan_snapshot_filters_to_target_pid_when_provided(self) -> None:
        detector = _detector({
            "Get-NetTCPConnection": _ok(_TCP_TARGET_AND_NOISE),
            "Win32_Process": _ok(_PROCESS_TREE_TARGET),
        })

        snapshot = detector.scan_snapshot(target_pid=12345)

        self.assertEqual([o.pid for o in snapshot.observations], [12345])
        self.assertEqual([o.local_port for o in snapshot.observations], [27015])

    def test_scan_snapshot_target_pid_classifies_target_without_full_tree(self) -> None:
        responses = {
            "Get-NetTCPConnection": _ok(_TCP_TARGET_GAME),
            "Get-NetUDPEndpoint": _ok("[]"),
        }
        runner = _RaisingRunner(responses, "Win32_Process", RuntimeError("failed"))
        detector = ProcessPortDetector(runner)

        snapshot = detector.scan_snapshot(target_pid=12345)

        observation = snapshot.observations[0]
        self.assertEqual(observation.process_role, "target_game")
        self.assertIn("target_pid", observation.reasons[0])


class TestLegacyBehaviorUnchanged(unittest.TestCase):
    def test_existing_scan_pid_shape_unchanged(self) -> None:
        detector = _detector({
            "Get-NetTCPConnection": _ok(_TCP_TARGET_GAME),
            "Get-NetUDPEndpoint": _ok(_UDP_GAME),
        })
        result = detector.scan_pid(12345)
        self.assertIsInstance(result, ProcessPortScanResult)
        self.assertEqual(result.pid, 12345)
        self.assertEqual(
            [(c.protocol, c.local_port) for c in result.candidates],
            [("tcp", 27015), ("udp", 27015)],
        )
        for candidate in result.candidates:
            self.assertIn(candidate.confidence, ("high", "medium", "low"))
            self.assertNotEqual(candidate.confidence, "ignored")
        payload = result.to_dict()
        self.assertEqual(payload["pid"], 12345)
        self.assertNotIn("process_role", payload["candidates"][0])

    def test_existing_scan_confidence_behavior_unchanged_for_steam_noise(self) -> None:
        steam_noise = _json.dumps([{
            "local_address": "0.0.0.0", "local_port": 27036,
            "remote_address": "0.0.0.0", "remote_port": 0,
            "state": "Listen", "process_id": 5555, "process_name": "Steam",
        }])
        detector = _detector({"Get-NetTCPConnection": _ok(steam_noise)})

        # Default scan() excludes low-confidence steam noise (unchanged).
        result = detector.scan(process_name="Steam")
        self.assertEqual(result.candidates, [])

        # include_low_confidence yields legacy "low", never the new "ignored".
        result_low = detector.scan(process_name="Steam", include_low_confidence=True)
        self.assertEqual(len(result_low.candidates), 1)
        self.assertEqual(result_low.candidates[0].confidence, "low")


if __name__ == "__main__":
    unittest.main()
