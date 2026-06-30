# -*- coding: utf-8 -*-
"""Data-driven Steam port presets and curated game-profile loading.

v0.6-M2: Steam detector foundation — DATA layer.

This module intentionally holds only data + tolerant loaders.  Detection logic
lives in steam_detector.py.  steam_detector may import these helpers, but the
preset/curated data MUST stay separated from detection behavior.

stdlib only.  No network, no Steam login, no Web API, no process injection.
"""

from __future__ import annotations

import dataclasses
import json as _json
from pathlib import Path
from typing import Any, Optional


# ═══════════════════════════════════════════════════════════════════════════
# Common Steam port presets (heuristic hints — NOT authoritative)
# ═══════════════════════════════════════════════════════════════════════════

@dataclasses.dataclass(frozen=True)
class SteamPortPreset:
    protocol: str          # "tcp" | "udp"
    port_low: int
    port_high: int
    label: str
    confidence: str        # "high" | "medium" | "low"
    reason: str

    def contains(self, protocol: str, port: int) -> bool:
        return (
            protocol == self.protocol
            and self.port_low <= port <= self.port_high
        )

    def to_dict(self) -> dict[str, Any]:
        return {
            "protocol": self.protocol,
            "port_low": self.port_low,
            "port_high": self.port_high,
            "label": self.label,
            "confidence": self.confidence,
            "reason": self.reason,
        }


# Raw preset data.  Declarative table; "kind" selects how `ports` is read:
#   "range"    -> ports is (low, high) inclusive
#   "discrete" -> ports is a tuple of individual port numbers
#   (kind, protocol, ports, label, confidence, reason)
_STEAM_PORT_PRESET_DATA: tuple[tuple[str, str, Any, str, str, str], ...] = (
    ("range", "udp", (27000, 27250), "steam_game_udp", "medium",
     "Steam game traffic range"),
    ("discrete", "udp", (3478, 4379, 4380), "steam_p2p_nat", "medium",
     "Steam P2P/NAT traversal candidate"),
    ("range", "udp", (27031, 27036), "steam_remote_play_udp", "low",
     "Steam Remote Play related; usually not game LAN forwarding"),
    ("discrete", "tcp", (27036, 27037), "steam_remote_play_tcp", "low",
     "Steam Remote Play / Steam client related unless game-specific evidence exists"),
)


def _build_presets() -> list[SteamPortPreset]:
    presets: list[SteamPortPreset] = []
    for kind, protocol, ports, label, confidence, reason in _STEAM_PORT_PRESET_DATA:
        if kind == "range":
            presets.append(
                SteamPortPreset(protocol, ports[0], ports[1], label, confidence, reason)
            )
        else:  # discrete -> one single-port preset per port
            for port in ports:
                presets.append(
                    SteamPortPreset(protocol, port, port, label, confidence, reason)
                )
    return presets


_STEAM_PORT_PRESETS: tuple[SteamPortPreset, ...] = tuple(_build_presets())


def get_steam_port_presets() -> list[SteamPortPreset]:
    """Return the list of common Steam port presets (copy-safe tuple unpack)."""
    return list(_STEAM_PORT_PRESETS)


def match_steam_port(protocol: str, port: int) -> list[SteamPortPreset]:
    """Return all presets whose range contains (protocol, port)."""
    normalized = (protocol or "").lower()
    return [p for p in _STEAM_PORT_PRESETS if p.contains(normalized, port)]


# ═══════════════════════════════════════════════════════════════════════════
# Curated Steam game profiles (small, hand-maintained)
# ═══════════════════════════════════════════════════════════════════════════

def _default_curated_path() -> Path:
    return Path(__file__).resolve().parent / "data" / "steam_game_profiles.json"


def load_curated_game_profiles(path: Optional[Path] = None) -> dict[str, dict[str, Any]]:
    """Load curated Steam game profiles from JSON.

    Tolerant: a missing or malformed file yields an empty dict rather than
    raising.  The bundled file ships with a small curated set only.
    """
    target = Path(path) if path is not None else _default_curated_path()
    if not target.exists():
        return {}
    try:
        text = target.read_text(encoding="utf-8")
    except OSError:
        return {}
    try:
        raw = _json.loads(text)
    except _json.JSONDecodeError:
        return {}
    if not isinstance(raw, dict):
        return {}
    return {
        str(name): dict(profile)
        for name, profile in raw.items()
        if isinstance(profile, dict)
    }


def get_curated_game_profile(
    name: str,
    path: Optional[Path] = None,
) -> Optional[dict[str, Any]]:
    """Return a single curated profile by exact name, or None."""
    return load_curated_game_profiles(path).get(name)


# ═══════════════════════════════════════════════════════════════════════════
# Port-spec parsing (shared — curated profiles store ports as ints or
# "low-high" range strings, e.g. 4380 or "27000-27031")
# ═══════════════════════════════════════════════════════════════════════════

def parse_port_spec(spec: "int | str") -> tuple[int, int]:
    """Parse a port spec into an inclusive ``(low, high)`` tuple.

    Accepts an ``int`` (single port) or a ``str`` that is either ``"4380"`` or
    ``"27000-27031"``.  Raises ``ValueError`` on unparseable input.
    """
    if isinstance(spec, bool):  # guard: bool is an int subclass
        raise ValueError(f"invalid port spec: {spec!r}")
    if isinstance(spec, int):
        return (spec, spec)
    text = str(spec).strip()
    if "-" in text:
        low_text, _, high_text = text.partition("-")
        low, high = int(low_text), int(high_text)
        if low > high:
            low, high = high, low
        return (low, high)
    value = int(text)
    return (value, value)


def port_matches_spec(port: int, spec: "int | str") -> bool:
    """Return True if ``port`` falls within the (possibly range) ``spec``."""
    try:
        low, high = parse_port_spec(spec)
    except (TypeError, ValueError):
        return False
    return low <= port <= high


def expand_port_specs(
    specs: "list[int | str]",
    max_expand: int = 1024,
) -> list[int]:
    """Expand a list of port specs into sorted, de-duplicated ports.

    Ranges wider than ``max_expand`` contribute only their low endpoint to
    avoid exploding huge ranges.
    """
    ports: set[int] = set()
    for spec in specs:
        try:
            low, high = parse_port_spec(spec)
        except (TypeError, ValueError):
            continue
        if high - low + 1 > max_expand:
            ports.add(low)
            continue
        ports.update(range(low, high + 1))
    return sorted(ports)
