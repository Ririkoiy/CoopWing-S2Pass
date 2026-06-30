# -*- coding: utf-8 -*-
"""Process TCP/UDP port detection via PowerShell — testable command runner.

v0.3-J: Uses Get-NetTCPConnection / Get-NetUDPEndpoint for local process
port enumeration.  No packet capture, no admin, no third-party deps.
Tests inject FakeCommandRunner — no real commands run in tests.
"""

from __future__ import annotations

import dataclasses
import json as _json
import subprocess
from typing import Any, Optional


# ═══════════════════════════════════════════════════════════════════════════
# Command runner (mirrors secondary_ip_manager pattern)
# ═══════════════════════════════════════════════════════════════════════════

@dataclasses.dataclass(frozen=True)
class CommandResult:
    returncode: int
    stdout: str
    stderr: str


class CommandRunner:
    def run(self, args: list[str], timeout: float = 10.0) -> CommandResult:
        raise NotImplementedError


class SubprocessCommandRunner(CommandRunner):
    def run(self, args: list[str], timeout: float = 10.0) -> CommandResult:
        completed = subprocess.run(
            args, capture_output=True, text=True, timeout=timeout, shell=False,
        )
        return CommandResult(completed.returncode, completed.stdout or "", completed.stderr or "")


class FakeCommandRunner(CommandRunner):
    def __init__(self, responses: dict[str, CommandResult] | None = None) -> None:
        self.responses: dict[str, CommandResult] = dict(responses or {})
        self.calls: list[tuple[list[str], float]] = []

    def set(self, keyword: str, result: CommandResult) -> None:
        self.responses[keyword] = result

    def run(self, args: list[str], timeout: float = 10.0) -> CommandResult:
        self.calls.append((list(args), timeout))
        flat = " ".join(args)
        for keyword, result in self.responses.items():
            if keyword in flat:
                return result
        raise RuntimeError(f"FakeCommandRunner: no response for {args}")


# ═══════════════════════════════════════════════════════════════════════════
# Data models
# ═══════════════════════════════════════════════════════════════════════════

@dataclasses.dataclass(frozen=True)
class PortCandidate:
    protocol: str          # "tcp" | "udp"
    port: int
    process_id: Optional[int] = None
    process_name: Optional[str] = None
    local_address: Optional[str] = None
    remote_address: Optional[str] = None
    state: Optional[str] = None
    confidence: str = "low"   # "high" | "medium" | "low"
    reason: str = ""
    remote_port: Optional[int] = None

    def to_dict(self) -> dict[str, Any]:
        return {
            "protocol": self.protocol,
            "port": self.port,
            "process_id": self.process_id,
            "process_name": self.process_name,
            "local_address": self.local_address,
            "remote_address": self.remote_address,
            "remote_port": self.remote_port,
            "state": self.state,
            "confidence": self.confidence,
            "reason": self.reason,
        }

    @classmethod
    def from_dict(cls, d: dict[str, Any]) -> "PortCandidate":
        return cls(
            protocol=str(d.get("protocol", "")),
            port=int(d.get("port", 0)),
            process_id=d.get("process_id") if d.get("process_id") is not None else None,
            process_name=str(d.get("process_name", "")) if d.get("process_name") else None,
            local_address=str(d.get("local_address", "")) if d.get("local_address") else None,
            remote_address=str(d.get("remote_address", "")) if d.get("remote_address") else None,
            state=str(d.get("state", "")) if d.get("state") else None,
            confidence=str(d.get("confidence", "low")),
            reason=str(d.get("reason", "")),
            remote_port=int(d["remote_port"]) if d.get("remote_port") is not None else None,
        )


@dataclasses.dataclass(frozen=True)
class ScanResult:
    candidates: list[PortCandidate]
    stage: str
    scanned_at: float
    process_name: Optional[str] = None
    process_id: Optional[int] = None

    def to_dict(self) -> dict[str, Any]:
        return {
            "candidates": [c.to_dict() for c in self.candidates],
            "stage": self.stage,
            "scanned_at": self.scanned_at,
            "process_name": self.process_name,
            "process_id": self.process_id,
        }


@dataclasses.dataclass(frozen=True)
class ProcessPortCandidate:
    pid: int
    protocol: str
    local_address: str
    local_port: int
    remote_address: Optional[str] = None
    remote_port: Optional[int] = None
    state: Optional[str] = None
    confidence: str = "low"
    reason: str = ""

    def to_dict(self) -> dict[str, Any]:
        result: dict[str, Any] = {
            "pid": self.pid,
            "protocol": self.protocol,
            "local_address": self.local_address,
            "local_port": self.local_port,
            "confidence": self.confidence,
            "reason": self.reason,
        }
        if self.remote_address is not None:
            result["remote_address"] = self.remote_address
        if self.remote_port is not None:
            result["remote_port"] = self.remote_port
        if self.state is not None:
            result["state"] = self.state
        return result


@dataclasses.dataclass(frozen=True)
class ProcessPortScanResult:
    pid: int
    candidates: list[ProcessPortCandidate]

    def to_dict(self) -> dict[str, Any]:
        return {
            "pid": self.pid,
            "candidates": [candidate.to_dict() for candidate in self.candidates],
        }


class ProcessPortDetectionError(RuntimeError):
    def __init__(self, code: str, message: str) -> None:
        super().__init__(message)
        self.code = code
        self.message = message


# ═══════════════════════════════════════════════════════════════════════════
# Snapshot models (v0.6-M1, additive — used only by scan_snapshot())
# ═══════════════════════════════════════════════════════════════════════════

@dataclasses.dataclass(frozen=True)
class ProcessInfo:
    pid: int
    ppid: Optional[int] = None
    name: str = ""
    exe: Optional[str] = None
    command_line: Optional[str] = None

    def to_dict(self) -> dict[str, Any]:
        return {
            "pid": self.pid,
            "ppid": self.ppid,
            "name": self.name,
            "exe": self.exe,
            "command_line": self.command_line,
        }


@dataclasses.dataclass(frozen=True)
class PortObservation:
    protocol: str                       # "tcp" | "udp"
    local_address: str
    local_port: int
    remote_address: Optional[str] = None
    remote_port: Optional[int] = None
    state: Optional[str] = None
    pid: Optional[int] = None
    process_name: Optional[str] = None
    # "target_game" | "child_process" | "steam_client" | "steam_helper"
    #   | "system" | "unknown"
    process_role: str = "unknown"
    # "high" | "medium" | "low" | "ignored"
    confidence: str = "low"
    reasons: list[str] = dataclasses.field(default_factory=list)

    def to_dict(self) -> dict[str, Any]:
        return {
            "protocol": self.protocol,
            "local_address": self.local_address,
            "local_port": self.local_port,
            "remote_address": self.remote_address,
            "remote_port": self.remote_port,
            "state": self.state,
            "pid": self.pid,
            "process_name": self.process_name,
            "process_role": self.process_role,
            "confidence": self.confidence,
            "reasons": list(self.reasons),
        }


@dataclasses.dataclass(frozen=True)
class ScanSnapshot:
    stage: str
    timestamp_ms: int
    target_pid: Optional[int] = None
    target_exe: Optional[str] = None
    detected_platform: Optional[str] = None
    steam_appid: Optional[str] = None
    process_tree: list[ProcessInfo] = dataclasses.field(default_factory=list)
    observations: list[PortObservation] = dataclasses.field(default_factory=list)
    summary: dict[str, Any] = dataclasses.field(default_factory=dict)

    def to_dict(self) -> dict[str, Any]:
        return {
            "stage": self.stage,
            "timestamp_ms": self.timestamp_ms,
            "target_pid": self.target_pid,
            "target_exe": self.target_exe,
            "detected_platform": self.detected_platform,
            "steam_appid": self.steam_appid,
            "process_tree": [p.to_dict() for p in self.process_tree],
            "observations": [o.to_dict() for o in self.observations],
            "summary": dict(self.summary),
        }


# ═══════════════════════════════════════════════════════════════════════════
# Noise filter keywords
# ═══════════════════════════════════════════════════════════════════════════

_NOISE_PROCESS_NAMES: tuple[str, ...] = (
    "steam", "steamwebhelper", "steamservice",
    "discord", "discordcanary", "discordptb",
    "chrome", "msedge", "firefox", "brave", "opera",
    "msedgewebview2", "explorer", "svchost", "lsass",
    "csrss", "smss", "wininit", "services", "winlogon",
    "system", "idle", "registry", "spoolsv", "dwm",
    "taskhostw", "sihost", "runtimebroker", "searchindexer",
    "yourphone", "phoneexperiencehost", "textinputhost",
    "onedrive", "sharex", "obs64", "obs", "slack",
    "teams", "spotify", "spotifyhelper",
)

_NOISE_PORT_RANGES: tuple[tuple[int, int], ...] = (
    (80, 80), (443, 443), (8080, 8080), (8443, 8443),
)

_NOISE_STATES: tuple[str, ...] = (
    "TimeWait", "CloseWait", "Close", "SynSent",
)


def _is_noise_process(name: str) -> bool:
    lowered = name.lower()
    return any(kw in lowered for kw in _NOISE_PROCESS_NAMES)


def _is_noise_port(port: int) -> bool:
    return any(lo <= port <= hi for lo, hi in _NOISE_PORT_RANGES)


# ═══════════════════════════════════════════════════════════════════════════
# Snapshot-only classification tables (v0.6-M1, additive)
#
# These tables are used exclusively by scan_snapshot() / PortObservation and
# DO NOT affect the legacy scan() / scan_pid() high/medium/low behavior.
# ═══════════════════════════════════════════════════════════════════════════

_SUPPORTED_SNAPSHOT_STAGES: tuple[str, ...] = (
    "before_launch",
    "after_launch",
    "main_menu",
    "multiplayer_menu",
    "room_created",
    "room_joined",
    "in_game",
    "manual",
)

# M1: Steam processes are classified by process NAME only.
# No Steam library parsing, no AppID inference, no steam_detector.py.
_STEAM_CLIENT_PROCESS_NAMES: tuple[str, ...] = ("steam", "steamservice")
_STEAM_HELPER_PROCESS_NAMES: tuple[str, ...] = ("steamwebhelper", "gameoverlayui")

_BROWSER_PROCESS_NAMES: tuple[str, ...] = (
    "chrome", "msedge", "firefox", "brave", "opera", "msedgewebview2",
)

_SYSTEM_PROCESS_NAMES: tuple[str, ...] = (
    "svchost", "lsass", "csrss", "smss", "wininit", "services",
    "winlogon", "system", "idle", "registry", "spoolsv", "dwm",
    "taskhostw", "sihost", "runtimebroker", "searchindexer",
)

_IGNORED_TCP_PORTS: tuple[int, ...] = (80, 443)
_IGNORED_UDP_PORTS: tuple[int, ...] = (53, 123)


def _normalize_proc_name(name: Optional[str]) -> str:
    if not name:
        return ""
    normalized = str(name).strip().lower()
    if normalized.endswith(".exe"):
        normalized = normalized[:-4]
    return normalized


def _exe_matches(target_exe: Optional[str], process_name: Optional[str]) -> bool:
    if not target_exe or not process_name:
        return False
    base = target_exe.replace("\\", "/").rsplit("/", 1)[-1]
    return _normalize_proc_name(base) == _normalize_proc_name(process_name)


# ═══════════════════════════════════════════════════════════════════════════
# Detector
# ═══════════════════════════════════════════════════════════════════════════

class ProcessPortDetector:
    """Scans local TCP/UDP ports associated with a process via PowerShell.

    Inject FakeCommandRunner for tests.  Real scanning uses SubprocessCommandRunner.
    """

    def __init__(self, runner: CommandRunner, timeout: float = 10.0) -> None:
        self._runner = runner
        self._timeout = timeout

    def scan(
        self,
        *,
        process_name: Optional[str] = None,
        process_id: Optional[int] = None,
        stage: str = "manual",
        include_low_confidence: bool = False,
    ) -> ScanResult:
        import time as _time
        scanned_at = _time.time()

        tcp_rows = self._fetch_tcp(process_id)
        udp_rows = self._fetch_udp(process_id)

        candidates: list[PortCandidate] = []
        for row in tcp_rows:
            if process_id is not None and row.get("process_id") != process_id:
                continue
            row_process_name = str(row.get("process_name") or "")
            if process_name is not None:
                if row_process_name and row_process_name.lower() != process_name.lower():
                    continue
                if not row_process_name:
                    row = {**row, "process_name": process_name}
            try:
                candidate = self._classify_tcp(row)
            except Exception:
                continue
            if candidate.confidence != "low" or include_low_confidence:
                candidates.append(candidate)

        for row in udp_rows:
            if process_id is not None and row.get("process_id") != process_id:
                continue
            row_process_name = str(row.get("process_name") or "")
            if process_name is not None:
                if row_process_name and row_process_name.lower() != process_name.lower():
                    continue
                if not row_process_name:
                    row = {**row, "process_name": process_name}
            try:
                candidate = self._classify_udp(row)
            except Exception:
                continue
            if candidate.confidence != "low" or include_low_confidence:
                candidates.append(candidate)

        candidates.sort(key=lambda c: ({"high": 0, "medium": 1, "low": 2}[c.confidence], c.protocol, c.port))

        return ScanResult(
            candidates=candidates,
            stage=stage,
            scanned_at=scanned_at,
            process_name=process_name,
            process_id=process_id,
        )

    def scan_pid(self, pid: int) -> ProcessPortScanResult:
        if type(pid) is not int or pid <= 0:
            raise ProcessPortDetectionError(
                "INVALID_PID",
                "PID must be a positive integer",
            )

        try:
            process_name = self._lookup_process_name(pid)
            result = self.scan(
                process_name=process_name or None,
                process_id=pid,
                include_low_confidence=True,
            )
        except ProcessPortDetectionError:
            raise
        except RuntimeError as exc:
            raise ProcessPortDetectionError(
                "PROCESS_PORT_SCAN_FAILED",
                str(exc),
            ) from exc

        candidates = [
            ProcessPortCandidate(
                pid=pid,
                protocol=candidate.protocol,
                local_address=candidate.local_address or "",
                local_port=candidate.port,
                remote_address=candidate.remote_address,
                remote_port=candidate.remote_port,
                state=candidate.state,
                confidence=candidate.confidence,
                reason=candidate.reason,
            )
            for candidate in result.candidates
        ]
        return ProcessPortScanResult(pid=pid, candidates=candidates)

    # ── Snapshot scanning (v0.6-M1, additive) ───────────────────────────

    def scan_snapshot(
        self,
        target_pid: Optional[int] = None,
        target_exe: Optional[str] = None,
        stage: str = "manual",
        platform_hint: Optional[str] = None,
    ) -> ScanSnapshot:
        """Produce a structured ScanSnapshot of TCP/UDP port observations.

        Additive to the legacy scan() / scan_pid() path.  Reuses the existing
        PowerShell-first TCP/UDP scanning (with netstat fallback) and adds a
        process-tree read, role classification, and noise-aware confidence
        (including the new "ignored" confidence used only on this path).
        """
        import time as _time

        if stage not in _SUPPORTED_SNAPSHOT_STAGES:
            raise ProcessPortDetectionError(
                "INVALID_STAGE",
                f"Unsupported stage: {stage!r}",
            )
        if target_pid is not None and (type(target_pid) is not int or target_pid <= 0):
            raise ProcessPortDetectionError(
                "INVALID_PID",
                "target_pid must be a positive integer",
            )

        timestamp_ms = int(_time.time() * 1000)

        total_start = _time.perf_counter()
        timings_ms: dict[str, int] = {}
        partial_failures: list[str] = []

        step_start = _time.perf_counter()
        process_tree, process_tree_error = self._read_process_tree_result(
            timeout=min(self._timeout, 3.0)
        )
        timings_ms["process_tree"] = int(
            (_time.perf_counter() - step_start) * 1000
        )
        if process_tree_error is not None:
            partial_failures.append(f"process_tree: {process_tree_error}")
        name_by_pid = {p.pid: p.name for p in process_tree}
        closure = self._build_target_closure(process_tree, target_pid)

        resolved_target_exe = target_exe
        if resolved_target_exe is None and target_pid is not None:
            for proc in process_tree:
                if proc.pid == target_pid:
                    resolved_target_exe = proc.exe or proc.name or None
                    break

        pid_filter = target_pid if target_pid is not None and len(closure) <= 1 else None

        step_start = _time.perf_counter()
        try:
            tcp_rows = self._fetch_tcp(pid_filter)
        except Exception as exc:
            tcp_rows = []
            partial_failures.append(f"tcp: {str(exc)[:200]}")
        timings_ms["tcp_fetch"] = int((_time.perf_counter() - step_start) * 1000)

        step_start = _time.perf_counter()
        try:
            udp_rows = self._fetch_udp(pid_filter)
        except Exception as exc:
            udp_rows = []
            partial_failures.append(f"udp: {str(exc)[:200]}")
        timings_ms["udp_fetch"] = int((_time.perf_counter() - step_start) * 1000)

        if target_pid is not None:
            tcp_rows = self._filter_rows_to_pids(tcp_rows, closure)
            udp_rows = self._filter_rows_to_pids(udp_rows, closure)

        observations: list[PortObservation] = []
        step_start = _time.perf_counter()
        for row in tcp_rows:
            try:
                observations.append(
                    self._build_observation(
                        row, "tcp", target_pid, resolved_target_exe, closure, name_by_pid
                    )
                )
            except Exception:
                continue
        for row in udp_rows:
            try:
                observations.append(
                    self._build_observation(
                        row, "udp", target_pid, resolved_target_exe, closure, name_by_pid
                    )
                )
            except Exception:
                continue
        timings_ms["observation_build"] = int(
            (_time.perf_counter() - step_start) * 1000
        )

        detected_platform = self._detect_platform(
            platform_hint, process_tree, observations
        )
        summary = self._build_snapshot_summary(observations)
        timings_ms["total"] = int((_time.perf_counter() - total_start) * 1000)
        summary["timings_ms"] = timings_ms
        summary["target_pid_fast_path"] = target_pid is not None
        if partial_failures:
            summary["partial_failures"] = partial_failures

        return ScanSnapshot(
            stage=stage,
            timestamp_ms=timestamp_ms,
            target_pid=target_pid,
            target_exe=resolved_target_exe,
            detected_platform=detected_platform,
            steam_appid=None,  # M1: never inferred
            process_tree=process_tree,
            observations=observations,
            summary=summary,
        )

    def _read_process_tree(self) -> list[ProcessInfo]:
        tree, _error = self._read_process_tree_result()
        return tree

    def _read_process_tree_result(
        self,
        timeout: Optional[float] = None,
    ) -> tuple[list[ProcessInfo], Optional[str]]:
        """Read the process tree via CIM (Win32_Process).

        Tolerant of single-object JSON, array JSON, empty output, and command
        failure.  On any failure, returns an empty list and lets scanning
        continue (no hard fail).
        """
        script = (
            "Get-CimInstance Win32_Process "
            "| Select-Object ProcessId,ParentProcessId,Name,ExecutablePath,CommandLine "
            "| ConvertTo-Json"
        )
        try:
            rows = self._run_ps(script, "Win32_Process", timeout=timeout)
        except Exception as exc:
            return [], str(exc)[:200]

        tree: list[ProcessInfo] = []
        for row in rows:
            try:
                pid_raw = row.get("ProcessId")
                if pid_raw is None:
                    continue
                pid = int(pid_raw)
                ppid_raw = row.get("ParentProcessId")
                ppid = int(ppid_raw) if ppid_raw is not None else None
                name = str(row.get("Name") or "")
                exe = row.get("ExecutablePath")
                exe = str(exe) if exe else None
                command_line = row.get("CommandLine")
                command_line = str(command_line) if command_line else None
            except (TypeError, ValueError):
                continue
            tree.append(
                ProcessInfo(
                    pid=pid,
                    ppid=ppid,
                    name=name,
                    exe=exe,
                    command_line=command_line,
                )
            )
        return tree, None

    @staticmethod
    def _filter_rows_to_pids(
        rows: list[dict[str, Any]],
        allowed_pids: set[int],
    ) -> list[dict[str, Any]]:
        if not allowed_pids:
            return rows
        filtered: list[dict[str, Any]] = []
        for row in rows:
            try:
                pid = int(row.get("process_id"))
            except (TypeError, ValueError):
                continue
            if pid in allowed_pids:
                filtered.append(row)
        return filtered

    @staticmethod
    def _build_target_closure(
        process_tree: list[ProcessInfo],
        target_pid: Optional[int],
    ) -> set[int]:
        """Return {target_pid} plus all descendant pids from the process tree."""
        if target_pid is None:
            return set()
        children: dict[int, list[int]] = {}
        for proc in process_tree:
            if proc.ppid is not None:
                children.setdefault(proc.ppid, []).append(proc.pid)
        closure = {target_pid}
        stack = [target_pid]
        while stack:
            current = stack.pop()
            for child in children.get(current, []):
                if child not in closure:
                    closure.add(child)
                    stack.append(child)
        return closure

    def _classify_role(
        self,
        pid: Optional[int],
        process_name: Optional[str],
        target_pid: Optional[int],
        target_exe: Optional[str],
        closure: set[int],
    ) -> tuple[str, str]:
        normalized = _normalize_proc_name(process_name)

        if target_pid is not None and pid == target_pid:
            return "target_game", "owning pid matches target_pid"
        if _exe_matches(target_exe, process_name):
            return "target_game", f"process name matches target_exe {target_exe!r}"
        if pid is not None and pid in closure and pid != target_pid:
            return "child_process", "process is a descendant of the target process"
        if normalized in _STEAM_HELPER_PROCESS_NAMES:
            return "steam_helper", f"{process_name} is a Steam helper process"
        if normalized in _STEAM_CLIENT_PROCESS_NAMES:
            return "steam_client", f"{process_name} is a Steam client process"
        if normalized in _SYSTEM_PROCESS_NAMES:
            return "system", f"{process_name} is a known system process"
        if pid is None:
            return "system", "no owning process (system-like)"
        return "unknown", "unclassified process"

    @staticmethod
    def _ignored_reason(
        protocol: str,
        local_port: int,
        remote_port: Optional[int],
        process_name: Optional[str],
        role: str,
    ) -> Optional[str]:
        normalized = _normalize_proc_name(process_name)
        if protocol == "tcp" and local_port in _IGNORED_TCP_PORTS:
            return f"ignored: well-known web port {local_port}"
        if protocol == "tcp" and remote_port in _IGNORED_TCP_PORTS:
            return f"ignored: connection to web port {remote_port}"
        if protocol == "udp" and local_port in _IGNORED_UDP_PORTS:
            return f"ignored: well-known service port {local_port}"
        if normalized in _BROWSER_PROCESS_NAMES:
            return f"ignored: browser process {process_name}"
        if "discord" in normalized:
            return "ignored: Discord process"
        if role == "steam_helper":
            return "ignored: Steam web/helper HTTPS noise"
        if role == "system":
            return f"ignored: system/unrelated process {process_name}"
        return None

    def _build_observation(
        self,
        row: dict[str, Any],
        protocol: str,
        target_pid: Optional[int],
        target_exe: Optional[str],
        closure: set[int],
        name_by_pid: dict[int, str],
    ) -> PortObservation:
        local_address = str(row.get("local_address") or "")
        local_port = int(row.get("local_port") or 0)

        pid_raw = row.get("process_id")
        pid = int(pid_raw) if pid_raw is not None else None

        process_name = row.get("process_name")
        if not process_name and pid is not None:
            process_name = name_by_pid.get(pid)
        process_name = str(process_name) if process_name else None

        if protocol == "tcp":
            remote_address = (
                str(row.get("remote_address")) if row.get("remote_address") else None
            )
            remote_port = (
                int(row["remote_port"]) if row.get("remote_port") is not None else None
            )
            state = str(row.get("state")) if row.get("state") else None
        else:
            remote_address = None
            remote_port = None
            state = None

        role, role_reason = self._classify_role(
            pid, process_name, target_pid, target_exe, closure
        )
        reasons = [role_reason]

        ignored = self._ignored_reason(
            protocol, local_port, remote_port, process_name, role
        )
        if ignored is not None:
            confidence = "ignored"
            reasons.append(ignored)
        else:
            confidence = {
                "target_game": "high",
                "child_process": "medium",
            }.get(role, "low")
            if state:
                reasons.append(f"{protocol.upper()} {state} on {local_address}:{local_port}")
            else:
                reasons.append(f"{protocol.upper()} bound {local_address}:{local_port}")

        return PortObservation(
            protocol=protocol,
            local_address=local_address,
            local_port=local_port,
            remote_address=remote_address,
            remote_port=remote_port,
            state=state,
            pid=pid,
            process_name=process_name,
            process_role=role,
            confidence=confidence,
            reasons=reasons,
        )

    @staticmethod
    def _detect_platform(
        platform_hint: Optional[str],
        process_tree: list[ProcessInfo],
        observations: list[PortObservation],
    ) -> Optional[str]:
        if platform_hint and platform_hint.strip().lower() == "steam":
            return "steam"
        steam_names = set(_STEAM_CLIENT_PROCESS_NAMES) | set(_STEAM_HELPER_PROCESS_NAMES)
        for proc in process_tree:
            if _normalize_proc_name(proc.name) in steam_names:
                return "steam"
        for observation in observations:
            if observation.process_role in ("steam_client", "steam_helper"):
                return "steam"
        return "unknown"

    @staticmethod
    def _build_snapshot_summary(
        observations: list[PortObservation],
    ) -> dict[str, Any]:
        counts_by_protocol: dict[str, int] = {}
        counts_by_confidence: dict[str, int] = {}
        counts_by_role: dict[str, int] = {}
        for observation in observations:
            counts_by_protocol[observation.protocol] = (
                counts_by_protocol.get(observation.protocol, 0) + 1
            )
            counts_by_confidence[observation.confidence] = (
                counts_by_confidence.get(observation.confidence, 0) + 1
            )
            counts_by_role[observation.process_role] = (
                counts_by_role.get(observation.process_role, 0) + 1
            )
        return {
            "total_observations": len(observations),
            "counts_by_protocol": counts_by_protocol,
            "counts_by_confidence": counts_by_confidence,
            "counts_by_role": counts_by_role,
        }

    def _lookup_process_name(self, pid: int) -> str:
        script = (
            f"Get-Process -Id {pid} -ErrorAction SilentlyContinue "
            "| Select-Object Id,ProcessName | ConvertTo-Json"
        )
        rows = self._run_ps(script, "Get-Process")
        if not rows:
            raise ProcessPortDetectionError(
                "INVALID_PID",
                f"No running process found for PID {pid}",
            )
        process_name = rows[0].get("ProcessName", rows[0].get("process_name"))
        return str(process_name or "")

    def _fetch_tcp(self, process_id: Optional[int] = None) -> list[dict[str, Any]]:
        owner_filter = (
            f"| Where-Object {{ $_.OwningProcess -eq {process_id} }} "
            if process_id is not None
            else ""
        )
        script = (
            "Get-NetTCPConnection -ErrorAction SilentlyContinue "
            "| Where-Object { "
            "$_.State -eq 'Listen' -or $_.State -eq 'Established' "
            "} "
            f"{owner_filter}"
            "| Select-Object LocalAddress,LocalPort,RemoteAddress,RemotePort,"
            "State,OwningProcess "
            "| ForEach-Object { "
            "$p = Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue; "
            "[PSCustomObject]@{"
            "local_address=$_.LocalAddress;local_port=$_.LocalPort;"
            "remote_address=$_.RemoteAddress;remote_port=$_.RemotePort;"
            "state=$_.State;process_id=$_.OwningProcess;"
            "process_name=if($p){$p.ProcessName}else{$null}"
            "}} | ConvertTo-Json"
        )
        try:
            return self._run_ps(script, "Get-NetTCPConnection")
        except RuntimeError as exc:
            if "failed (rc=" not in str(exc):
                raise
            return self._run_netstat("tcp", process_id, exc)

    def _fetch_udp(self, process_id: Optional[int] = None) -> list[dict[str, Any]]:
        owner_filter = (
            f"| Where-Object {{ $_.OwningProcess -eq {process_id} }} "
            if process_id is not None
            else ""
        )
        script = (
            "Get-NetUDPEndpoint -ErrorAction SilentlyContinue "
            f"{owner_filter}"
            "| Select-Object LocalAddress,LocalPort,OwningProcess "
            "| ForEach-Object { "
            "$p = Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue; "
            "[PSCustomObject]@{"
            "local_address=$_.LocalAddress;local_port=$_.LocalPort;"
            "process_id=$_.OwningProcess;"
            "process_name=if($p){$p.ProcessName}else{$null}"
            "}} | ConvertTo-Json"
        )
        try:
            return self._run_ps(script, "Get-NetUDPEndpoint")
        except RuntimeError as exc:
            if "failed (rc=" not in str(exc):
                raise
            return self._run_netstat("udp", process_id, exc)

    def _run_netstat(
        self,
        protocol: str,
        process_id: Optional[int],
        original_error: RuntimeError,
    ) -> list[dict[str, Any]]:
        result = self._runner.run(
            ["netstat", "-ano", "-p", protocol],
            timeout=self._timeout,
        )
        if result.returncode != 0:
            detail = result.stderr.strip()[:200]
            raise RuntimeError(
                f"{original_error}; netstat {protocol} fallback failed "
                f"(rc={result.returncode}): {detail}"
            ) from original_error
        return self._parse_netstat(result.stdout, protocol, process_id)

    @staticmethod
    def _parse_netstat(
        output: str,
        protocol: str,
        process_id: Optional[int],
    ) -> list[dict[str, Any]]:
        expected_protocol = protocol.upper()
        rows: list[dict[str, Any]] = []
        for line in output.splitlines():
            columns = line.split()
            if not columns or columns[0].upper() != expected_protocol:
                continue

            if expected_protocol == "TCP":
                if len(columns) < 5:
                    continue
                local_endpoint, remote_endpoint, state, pid_text = columns[1:5]
                normalized_state = {
                    "LISTENING": "Listen",
                    "ESTABLISHED": "Established",
                }.get(state.upper())
                if normalized_state is None:
                    continue
            else:
                if len(columns) < 4:
                    continue
                local_endpoint, remote_endpoint, pid_text = columns[1:4]
                normalized_state = None

            try:
                owner_pid = int(pid_text)
                local_address, local_port = ProcessPortDetector._split_endpoint(
                    local_endpoint
                )
            except (TypeError, ValueError):
                continue
            if process_id is not None and owner_pid != process_id:
                continue
            if local_port is None:
                continue

            row: dict[str, Any] = {
                "local_address": local_address,
                "local_port": local_port,
                "process_id": owner_pid,
            }
            if expected_protocol == "TCP":
                remote_address, remote_port = ProcessPortDetector._split_endpoint(
                    remote_endpoint
                )
                row.update({
                    "remote_address": remote_address,
                    "remote_port": remote_port,
                    "state": normalized_state,
                })
            rows.append(row)
        return rows

    @staticmethod
    def _split_endpoint(endpoint: str) -> tuple[str, Optional[int]]:
        address, separator, port_text = endpoint.rpartition(":")
        if not separator or port_text == "*":
            return endpoint.strip("[]"), None
        address = address.strip("[]")
        return address, int(port_text)

    def _run_ps(
        self,
        script: str,
        keyword: str,
        timeout: Optional[float] = None,
    ) -> list[dict[str, Any]]:
        result = self._runner.run(
            ["powershell", "-NoProfile", "-NonInteractive",
             "-ExecutionPolicy", "Bypass", "-Command", script],
            timeout=timeout if timeout is not None else self._timeout,
        )
        if result.returncode != 0:
            raise RuntimeError(
                f"{keyword} failed (rc={result.returncode}): {result.stderr.strip()[:200]}"
            )
        raw = result.stdout.strip()
        if not raw:
            return []
        try:
            parsed = _json.loads(raw)
        except _json.JSONDecodeError as exc:
            raise RuntimeError(f"Failed to parse {keyword} JSON: {exc}") from exc
        if isinstance(parsed, dict):
            return [parsed]
        if isinstance(parsed, list):
            return [row for row in parsed if isinstance(row, dict)]
        return []

    # ── Classification ──────────────────────────────────────────────────

    def _classify_tcp(self, row: dict[str, Any]) -> PortCandidate:
        port = int(row.get("local_port", 0))
        state = str(row.get("state", ""))
        process_name = str(row.get("process_name", "")) if row.get("process_name") else None
        process_id = row.get("process_id") if row.get("process_id") is not None else None
        local_addr = str(row.get("local_address", "")) if row.get("local_address") else None
        remote_addr = str(row.get("remote_address", "")) if row.get("remote_address") else None
        remote_port = (
            int(row["remote_port"])
            if row.get("remote_port") is not None
            else None
        )

        if _is_noise_port(port):
            return PortCandidate("tcp", port, process_id, process_name,
                                local_addr, remote_addr, state, "low",
                                "noise: well-known port", remote_port)

        if state == "Listen":
            if _is_noise_process(process_name or ""):
                return PortCandidate("tcp", port, process_id, process_name,
                                    local_addr, remote_addr, state, "low",
                                    f"noise: {process_name} is not a game",
                                    remote_port)
            if local_addr and local_addr.startswith("127."):
                return PortCandidate("tcp", port, process_id, process_name,
                                    local_addr, remote_addr, state, "medium",
                                    f"TCP LISTEN on loopback, port {port}",
                                    remote_port)
            return PortCandidate("tcp", port, process_id, process_name,
                                local_addr, remote_addr, state, "high",
                                f"TCP LISTEN on {local_addr}:{port}",
                                remote_port)

        if state == "Established":
            if _is_noise_process(process_name or ""):
                return PortCandidate("tcp", port, process_id, process_name,
                                    local_addr, remote_addr, state, "low",
                                    f"noise: {process_name}", remote_port)
            if remote_addr and remote_addr.startswith("127."):
                return PortCandidate("tcp", port, process_id, process_name,
                                    local_addr, remote_addr, state, "medium",
                                    f"TCP ESTABLISHED loopback, port {port}",
                                    remote_port)
            return PortCandidate("tcp", port, process_id, process_name,
                                local_addr, remote_addr, state, "low",
                                f"TCP ESTABLISHED {remote_addr}:{row.get('remote_port', '?')}",
                                remote_port)

        if state in _NOISE_STATES:
            return PortCandidate("tcp", port, process_id, process_name,
                                local_addr, remote_addr, state, "low",
                                f"idle state: {state}", remote_port)

        return PortCandidate("tcp", port, process_id, process_name,
                            local_addr, remote_addr, state, "low",
                            f"state={state}", remote_port)

    def _classify_udp(self, row: dict[str, Any]) -> PortCandidate:
        port = int(row.get("local_port", 0))
        process_name = str(row.get("process_name", "")) if row.get("process_name") else None
        process_id = row.get("process_id") if row.get("process_id") is not None else None
        local_addr = str(row.get("local_address", "")) if row.get("local_address") else None

        if _is_noise_port(port):
            return PortCandidate("udp", port, process_id, process_name,
                                local_addr, None, None, "low", "noise: well-known port")

        if _is_noise_process(process_name or ""):
            return PortCandidate("udp", port, process_id, process_name,
                                local_addr, None, None, "low", f"noise: {process_name}")

        if port < 1024 and process_name is None:
            return PortCandidate("udp", port, process_id, process_name,
                                local_addr, None, None, "low", "system port, unknown process")

        if local_addr and local_addr.startswith("127."):
            return PortCandidate("udp", port, process_id, process_name,
                                local_addr, None, None, "medium",
                                f"UDP bound {local_addr}:{port}")

        return PortCandidate("udp", port, process_id, process_name,
                            local_addr, None, None, "high",
                            f"UDP bound {local_addr}:{port}")
