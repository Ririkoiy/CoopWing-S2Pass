# -*- coding: utf-8 -*-
"""Conservative, filesystem-based Steam detection.

v0.6-M2: Steam detector foundation.

Scope / safety boundaries (hard):
  - stdlib only.
  - Filesystem inspection only (libraryfolders.vdf + appmanifest_*.acf).
  - NO Steam login, NO Steam Web API, NO authentication, NO bypass logic.
  - NO process injection, NO process-memory reading.
  - NO VAC / anti-cheat interaction.
  - NO game launching.

Everything is tolerant: a missing Steam install, missing files, or malformed
VDF/ACF yields a graceful (possibly empty) result and never raises.
"""

from __future__ import annotations

import dataclasses
import os
import re
from typing import Any, Optional

# Reuse M1 Steam process-name classification tables to avoid drift.
from backend.process_port_detector import (
    _STEAM_CLIENT_PROCESS_NAMES,
    _STEAM_HELPER_PROCESS_NAMES,
    _normalize_proc_name,
)


# ═══════════════════════════════════════════════════════════════════════════
# Data models
# ═══════════════════════════════════════════════════════════════════════════

@dataclasses.dataclass(frozen=True)
class SteamLibrary:
    path: str
    steamapps_path: str

    def to_dict(self) -> dict[str, Any]:
        return {"path": self.path, "steamapps_path": self.steamapps_path}


@dataclasses.dataclass(frozen=True)
class SteamAppManifest:
    appid: str
    name: Optional[str]
    installdir: Optional[str]
    manifest_path: str

    def to_dict(self) -> dict[str, Any]:
        return {
            "appid": self.appid,
            "name": self.name,
            "installdir": self.installdir,
            "manifest_path": self.manifest_path,
        }


@dataclasses.dataclass(frozen=True)
class SteamDetectionResult:
    steam_root: Optional[str] = None
    libraries: list[SteamLibrary] = dataclasses.field(default_factory=list)
    appid: Optional[str] = None
    app_name: Optional[str] = None
    install_dir: Optional[str] = None
    matched_manifest: Optional[str] = None
    warnings: list[str] = dataclasses.field(default_factory=list)

    def to_dict(self) -> dict[str, Any]:
        return {
            "steam_root": self.steam_root,
            "libraries": [lib.to_dict() for lib in self.libraries],
            "appid": self.appid,
            "app_name": self.app_name,
            "install_dir": self.install_dir,
            "matched_manifest": self.matched_manifest,
            "warnings": list(self.warnings),
        }


# ═══════════════════════════════════════════════════════════════════════════
# Minimal, tolerant VDF/ACF helpers
# ═══════════════════════════════════════════════════════════════════════════

def _read_text(path: str) -> Optional[str]:
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as handle:
            return handle.read()
    except OSError:
        return None


def _unescape_vdf_value(value: str) -> str:
    # Steam VDF doubles backslashes; collapse them.  Single-backslash input is
    # left unchanged (the replace is a no-op then).
    return value.replace("\\\\", "\\")


def _extract_first_value(text: str, key: str) -> Optional[str]:
    """Return the first quoted value following the quoted `key`."""
    pattern = re.compile(r'"' + re.escape(key) + r'"\s+"([^"]*)"')
    match = pattern.search(text)
    if match is None:
        return None
    return _unescape_vdf_value(match.group(1))


def _extract_all_values(text: str, key: str) -> list[str]:
    """Return every quoted value following each quoted occurrence of `key`."""
    pattern = re.compile(r'"' + re.escape(key) + r'"\s+"([^"]*)"')
    return [_unescape_vdf_value(m.group(1)) for m in pattern.finditer(text)]


# ═══════════════════════════════════════════════════════════════════════════
# Detector
# ═══════════════════════════════════════════════════════════════════════════

class SteamDetector:
    """Filesystem-based Steam detector.

    Inject `steam_root` (or `root_candidates`) for tests; nothing requires a
    real Steam installation.
    """

    def __init__(
        self,
        steam_root: Optional[str] = None,
        root_candidates: Optional[list[str]] = None,
    ) -> None:
        self._explicit_root = steam_root
        self._root_candidates = root_candidates

    # ── Steam root ──────────────────────────────────────────────────────

    def detect_steam_root(self) -> Optional[str]:
        if self._explicit_root is not None:
            return self._explicit_root if self._isdir(self._explicit_root) else None
        candidates = (
            self._root_candidates
            if self._root_candidates is not None
            else self._default_root_candidates()
        )
        for candidate in candidates:
            if candidate and self._isdir(candidate):
                return candidate
        return None

    @staticmethod
    def _isdir(path: str) -> bool:
        try:
            return os.path.isdir(path)
        except OSError:
            return False

    @staticmethod
    def _default_root_candidates() -> list[str]:
        candidates: list[str] = []
        for env_var in ("ProgramFiles(x86)", "ProgramFiles", "ProgramW6432"):
            base = os.environ.get(env_var)
            if base:
                candidates.append(os.path.join(base, "Steam"))
        # Optional registry hint — best-effort, never required.
        try:
            import winreg  # type: ignore

            for hive, key in (
                (winreg.HKEY_CURRENT_USER, r"Software\Valve\Steam"),
                (winreg.HKEY_LOCAL_MACHINE, r"SOFTWARE\WOW6432Node\Valve\Steam"),
            ):
                try:
                    with winreg.OpenKey(hive, key) as handle:
                        value_name = (
                            "SteamPath"
                            if hive == winreg.HKEY_CURRENT_USER
                            else "InstallPath"
                        )
                        value, _ = winreg.QueryValueEx(handle, value_name)
                        if value:
                            candidates.append(str(value))
                except OSError:
                    continue
        except Exception:
            pass
        return candidates

    # ── libraryfolders.vdf ──────────────────────────────────────────────

    def parse_libraryfolders(self, path: str) -> list[SteamLibrary]:
        text = _read_text(path)
        if text is None:
            return []
        libraries: list[SteamLibrary] = []
        seen: set[str] = set()
        for raw_path in _extract_all_values(text, "path"):
            normalized = os.path.normpath(raw_path)
            key = os.path.normcase(normalized)
            if key in seen:
                continue
            seen.add(key)
            libraries.append(
                SteamLibrary(
                    path=normalized,
                    steamapps_path=os.path.join(normalized, "steamapps"),
                )
            )
        return libraries

    # ── appmanifest_*.acf ───────────────────────────────────────────────

    def parse_appmanifest(self, path: str) -> Optional[SteamAppManifest]:
        text = _read_text(path)
        if text is None:
            return None
        appid = _extract_first_value(text, "appid")
        if not appid:
            return None
        return SteamAppManifest(
            appid=appid,
            name=_extract_first_value(text, "name"),
            installdir=_extract_first_value(text, "installdir"),
            manifest_path=path,
        )

    # ── exe -> app resolution ───────────────────────────────────────────

    def find_app_by_exe_path(self, exe_path: str) -> SteamDetectionResult:
        warnings: list[str] = []
        steam_root = self.detect_steam_root()
        if steam_root is None:
            warnings.append("Steam installation not found")
            return SteamDetectionResult(warnings=warnings)

        libraries = self._collect_libraries(steam_root)

        norm_exe = os.path.normcase(os.path.normpath(exe_path))
        for library in libraries:
            common = os.path.normcase(
                os.path.normpath(os.path.join(library.steamapps_path, "common"))
            )
            prefix = common + os.sep
            if not norm_exe.startswith(prefix):
                continue

            segment = norm_exe[len(prefix):].split(os.sep, 1)[0]
            if not segment:
                continue

            manifest = self._find_manifest_by_installdir(
                library.steamapps_path, segment
            )
            if manifest is not None:
                return SteamDetectionResult(
                    steam_root=steam_root,
                    libraries=libraries,
                    appid=manifest.appid,
                    app_name=manifest.name,
                    install_dir=manifest.installdir or segment,
                    matched_manifest=manifest.manifest_path,
                    warnings=warnings,
                )
            warnings.append(
                f"Executable is under a Steam library but no appmanifest "
                f"matched install dir {segment!r}"
            )
            return SteamDetectionResult(
                steam_root=steam_root,
                libraries=libraries,
                install_dir=segment,
                warnings=warnings,
            )

        warnings.append("Executable path is not under any Steam library common folder")
        return SteamDetectionResult(
            steam_root=steam_root,
            libraries=libraries,
            warnings=warnings,
        )

    def _collect_libraries(self, steam_root: str) -> list[SteamLibrary]:
        libraryfolders = os.path.join(steam_root, "steamapps", "libraryfolders.vdf")
        libraries = self.parse_libraryfolders(libraryfolders)
        root_key = os.path.normcase(os.path.normpath(steam_root))
        if root_key not in {os.path.normcase(lib.path) for lib in libraries}:
            libraries.insert(
                0,
                SteamLibrary(
                    path=os.path.normpath(steam_root),
                    steamapps_path=os.path.join(steam_root, "steamapps"),
                ),
            )
        return libraries

    def _find_manifest_by_installdir(
        self,
        steamapps_path: str,
        install_dir: str,
    ) -> Optional[SteamAppManifest]:
        try:
            entries = os.listdir(steamapps_path)
        except OSError:
            return None
        target = os.path.normcase(install_dir)
        for entry in entries:
            lowered = entry.lower()
            if not (lowered.startswith("appmanifest_") and lowered.endswith(".acf")):
                continue
            manifest = self.parse_appmanifest(os.path.join(steamapps_path, entry))
            if manifest is None or not manifest.installdir:
                continue
            if os.path.normcase(manifest.installdir) == target:
                return manifest
        return None

    # ── process classification ──────────────────────────────────────────

    def classify_steam_process(self, process_name: str) -> Optional[str]:
        """Classify a process by NAME only (M2 stays name-based).

        Returns "steam_helper", "steam_client", or None.
        """
        normalized = _normalize_proc_name(process_name)
        if normalized in _STEAM_HELPER_PROCESS_NAMES:
            return "steam_helper"
        if normalized in _STEAM_CLIENT_PROCESS_NAMES:
            return "steam_client"
        return None
