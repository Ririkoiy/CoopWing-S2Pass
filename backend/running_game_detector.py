# -*- coding: utf-8 -*-
"""Running game process detection via process enumeration and Steam manifests.

Additive v0.6 helper. This module only enumerates processes and reads Steam
filesystem metadata; it does not launch, inject, authenticate, or inspect
process memory.
"""

from __future__ import annotations

import dataclasses
import json
import os
from typing import Any, Optional

from backend.process_port_detector import (
    CommandRunner,
    SubprocessCommandRunner,
    _BROWSER_PROCESS_NAMES,
    _STEAM_CLIENT_PROCESS_NAMES,
    _STEAM_HELPER_PROCESS_NAMES,
    _SYSTEM_PROCESS_NAMES,
    _normalize_proc_name,
)
from backend.steam_detector import SteamDetectionResult, SteamDetector

_STEAM_UTILITY_APPIDS = {"431960"}
_STEAM_UTILITY_PROCESS_NAMES = {
    "wallpaper32",
    "wallpaper64",
    "wallpaper",
    "webwallpaper32",
    "webwallpaper64",
    "ui32",
    "ui64",
}


@dataclasses.dataclass(frozen=True)
class RunningGameCandidate:
    pid: int
    ppid: Optional[int]
    process_name: str
    exe: str
    platform: str
    steam_appid: Optional[str]
    display_name: Optional[str]
    install_dir: Optional[str]
    confidence: str
    reasons: list[str] = dataclasses.field(default_factory=list)

    def to_dict(self) -> dict[str, Any]:
        return {
            "pid": self.pid,
            "ppid": self.ppid,
            "process_name": self.process_name,
            "exe": self.exe,
            "platform": self.platform,
            "steam_appid": self.steam_appid,
            "display_name": self.display_name,
            "install_dir": self.install_dir,
            "confidence": self.confidence,
            "reasons": list(self.reasons),
        }


@dataclasses.dataclass(frozen=True)
class _ProcessRow:
    pid: int
    ppid: Optional[int]
    name: str
    exe: str
    command_line: Optional[str] = None


class RunningGameDetector:
    """Detect currently running game candidates from process metadata."""

    def __init__(
        self,
        command_runner: Optional[CommandRunner] = None,
        steam_detector: Optional[SteamDetector] = None,
        timeout: float = 10.0,
    ) -> None:
        self._runner = command_runner or SubprocessCommandRunner()
        self._steam = steam_detector or SteamDetector()
        self._timeout = timeout

    def detect_running_games(self) -> list[RunningGameCandidate]:
        rows = self._enumerate_processes()
        candidates: list[RunningGameCandidate] = []
        seen_exes: set[str] = set()
        for row in rows:
            if self._should_ignore(row):
                continue
            key = os.path.normcase(os.path.normpath(row.exe))
            if key in seen_exes:
                continue
            candidate = self._candidate_from_process(row)
            if candidate is None:
                continue
            seen_exes.add(key)
            candidates.append(candidate)

        order = {"high": 0, "medium": 1, "low": 2}
        candidates.sort(
            key=lambda c: (
                order.get(c.confidence, 9),
                c.display_name or c.process_name,
                c.pid,
            )
        )
        return candidates

    def _enumerate_processes(self) -> list[_ProcessRow]:
        script = (
            "Get-CimInstance Win32_Process -ErrorAction SilentlyContinue "
            "| Select-Object ProcessId,ParentProcessId,Name,ExecutablePath,CommandLine "
            "| ConvertTo-Json"
        )
        try:
            result = self._runner.run(
                [
                    "powershell",
                    "-NoProfile",
                    "-NonInteractive",
                    "-ExecutionPolicy",
                    "Bypass",
                    "-Command",
                    script,
                ],
                timeout=self._timeout,
            )
        except Exception:
            return []
        if result.returncode != 0:
            return []

        raw = result.stdout.strip()
        if not raw:
            return []
        try:
            parsed = json.loads(raw)
        except json.JSONDecodeError:
            return []

        if isinstance(parsed, dict):
            items = [parsed]
        elif isinstance(parsed, list):
            items = [item for item in parsed if isinstance(item, dict)]
        else:
            return []

        rows: list[_ProcessRow] = []
        for item in items:
            row = self._parse_process_row(item)
            if row is not None:
                rows.append(row)
        return rows

    @staticmethod
    def _parse_process_row(raw: dict[str, Any]) -> Optional[_ProcessRow]:
        exe = raw.get("ExecutablePath")
        if not isinstance(exe, str) or not exe.strip():
            return None
        try:
            pid = int(raw.get("ProcessId"))
        except (TypeError, ValueError):
            return None
        if pid <= 0:
            return None
        ppid_raw = raw.get("ParentProcessId")
        try:
            ppid = int(ppid_raw) if ppid_raw is not None else None
        except (TypeError, ValueError):
            ppid = None
        name = raw.get("Name")
        process_name = str(name).strip() if name else os.path.basename(exe)
        command_line = raw.get("CommandLine")
        return _ProcessRow(
            pid=pid,
            ppid=ppid,
            name=process_name,
            exe=exe.strip(),
            command_line=str(command_line) if command_line else None,
        )

    def _should_ignore(self, row: _ProcessRow) -> bool:
        normalized = _normalize_proc_name(row.name)
        ignored_names = (
            set(_STEAM_CLIENT_PROCESS_NAMES)
            | set(_STEAM_HELPER_PROCESS_NAMES)
            | set(_BROWSER_PROCESS_NAMES)
            | set(_SYSTEM_PROCESS_NAMES)
            | {
                "gameoverlayui",
                "steamwebhelper",
                "steamservice",
                "steamerrorreporter",
                "explorer",
                "conhost",
                "powershell",
                "pwsh",
                "cmd",
                "python",
                "pythonw",
                "dart",
                "flutter",
            }
        )
        if normalized in ignored_names:
            return True
        exe = row.exe.strip().lower().replace("/", "\\")
        if not exe.endswith(".exe"):
            return True
        if "\\windows\\" in exe or "\\windowsapps\\" in exe:
            return True
        return False

    def _candidate_from_process(
        self,
        row: _ProcessRow,
    ) -> Optional[RunningGameCandidate]:
        steam_result = self._safe_find_steam_app(row.exe)
        appid_txt = self._read_nearby_steam_appid(row.exe)
        if self._is_steam_utility_app(row, steam_result, appid_txt):
            return None

        if steam_result.appid:
            return RunningGameCandidate(
                pid=row.pid,
                ppid=row.ppid,
                process_name=row.name,
                exe=row.exe,
                platform="steam",
                steam_appid=steam_result.appid,
                display_name=steam_result.app_name,
                install_dir=steam_result.install_dir,
                confidence="high",
                reasons=[
                    "process executable is under Steam library",
                    "matched appmanifest installdir",
                    "process is currently running",
                ],
            )

        if self._is_under_known_steam_common(row.exe, steam_result):
            reasons = [
                "process executable is under Steam library",
                "appmanifest match is uncertain",
                "process is currently running",
            ]
            if appid_txt:
                reasons.insert(1, "steam_appid.txt found near executable")
            return RunningGameCandidate(
                pid=row.pid,
                ppid=row.ppid,
                process_name=row.name,
                exe=row.exe,
                platform="steam",
                steam_appid=appid_txt,
                display_name=None,
                install_dir=steam_result.install_dir,
                confidence="medium",
                reasons=reasons,
            )

        if appid_txt:
            return RunningGameCandidate(
                pid=row.pid,
                ppid=row.ppid,
                process_name=row.name,
                exe=row.exe,
                platform="steam",
                steam_appid=appid_txt,
                display_name=None,
                install_dir=os.path.basename(os.path.dirname(row.exe)) or None,
                confidence="medium",
                reasons=[
                    "steam_appid.txt found near executable",
                    "process is currently running",
                ],
            )

        if self._looks_like_unknown_game(row.exe):
            return RunningGameCandidate(
                pid=row.pid,
                ppid=row.ppid,
                process_name=row.name,
                exe=row.exe,
                platform="unknown",
                steam_appid=None,
                display_name=os.path.splitext(row.name)[0] or None,
                install_dir=os.path.basename(os.path.dirname(row.exe)) or None,
                confidence="low",
                reasons=[
                    "plausible non-system executable path",
                    "process is currently running",
                ],
            )
        return None

    def _safe_find_steam_app(self, exe: str) -> SteamDetectionResult:
        try:
            return self._steam.find_app_by_exe_path(exe)
        except Exception:
            return SteamDetectionResult(warnings=["Steam detection failed"])

    @staticmethod
    def _is_under_known_steam_common(
        exe: str,
        steam_result: SteamDetectionResult,
    ) -> bool:
        norm_exe = os.path.normcase(os.path.normpath(exe))
        for library in steam_result.libraries:
            common = os.path.normcase(
                os.path.normpath(os.path.join(library.steamapps_path, "common"))
            )
            if norm_exe.startswith(common + os.sep):
                return True
        return False

    @staticmethod
    def _read_nearby_steam_appid(exe: str) -> Optional[str]:
        current = os.path.dirname(os.path.abspath(exe))
        for _ in range(4):
            candidate = os.path.join(current, "steam_appid.txt")
            try:
                with open(candidate, "r", encoding="utf-8", errors="replace") as handle:
                    value = handle.read().strip().splitlines()[0].strip()
            except (OSError, IndexError):
                value = ""
            if value.isdigit():
                return value
            parent = os.path.dirname(current)
            if parent == current:
                break
            current = parent
        return None

    @staticmethod
    def _looks_like_unknown_game(exe: str) -> bool:
        normalized = exe.lower().replace("/", "\\")
        if "\\program files\\" in normalized or "\\program files (x86)\\" in normalized:
            return False
        markers = (
            "\\games\\",
            "\\gog games\\",
            "\\epic games\\",
            "\\itch\\",
            "\\steamapps\\common\\",
        )
        return any(marker in normalized for marker in markers)

    @staticmethod
    def _is_steam_utility_app(
        row: _ProcessRow,
        steam_result: SteamDetectionResult,
        appid_txt: Optional[str],
    ) -> bool:
        if steam_result.appid in _STEAM_UTILITY_APPIDS or appid_txt in _STEAM_UTILITY_APPIDS:
            return True
        normalized_name = _normalize_proc_name(row.name)
        if normalized_name in _STEAM_UTILITY_PROCESS_NAMES:
            normalized_exe = row.exe.lower().replace("/", "\\")
            if "\\steamapps\\common\\wallpaper_engine\\" in normalized_exe:
                return True
        app_name = (steam_result.app_name or "").strip().lower()
        return app_name == "wallpaper engine"
