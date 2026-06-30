# -*- coding: utf-8 -*-
"""Profile suggester — pure backend logic (v0.6-M3).

Takes M1 ScanSnapshot observations (+ optional M2 Steam evidence / curated
profiles) and produces a NON-AUTHORITATIVE forwarding suggestion.

Hard boundaries:
  - Pure logic.  No scanning, no HTTP, no file persistence, no UI.
  - No protocol / session-state changes; constructs NO protocol JSON.
  - Reads curated profile data via steam_profiles only (no side effects).
  - Never auto-applies a profile: ``apply_requires_confirmation`` is always True.
  - Does NOT claim Steam P2P / SDR games can always be converted to LAN /
    server-port forwarding.  Warnings use "may" / "likely", never "will".
"""

from __future__ import annotations

import dataclasses
from typing import Any, Optional

from backend.process_port_detector import PortObservation, ScanSnapshot
from backend.steam_profiles import (
    SteamPortPreset,
    match_steam_port,
    get_curated_game_profile,
    parse_port_spec,
)


# ═══════════════════════════════════════════════════════════════════════════
# Stage groupings
# ═══════════════════════════════════════════════════════════════════════════

_MULTIPLAYER_STAGES: frozenset[str] = frozenset(
    {"multiplayer_menu", "room_created", "room_joined", "in_game"}
)
_ACTIVE_STAGES: frozenset[str] = frozenset(
    {"room_created", "room_joined", "in_game"}
)

_GAME_ROLES: frozenset[str] = frozenset({"target_game", "child_process"})
_STEAM_ROLES: frozenset[str] = frozenset({"steam_client", "steam_helper"})

_CONFIDENCE_RANK = {"low": 0, "medium": 1, "high": 2}


def _max_confidence(a: str, b: str) -> str:
    return a if _CONFIDENCE_RANK.get(a, -1) >= _CONFIDENCE_RANK.get(b, -1) else b


# ═══════════════════════════════════════════════════════════════════════════
# Models
# ═══════════════════════════════════════════════════════════════════════════

@dataclasses.dataclass
class CandidateRule:
    # "tcp_forward" | "udp_forward" | "udp_broadcast_forward" | "bundle"
    type: str
    protocol: str          # "tcp" | "udp"
    local_port: int
    target_port: int
    confidence: str        # "high" | "medium" | "low"
    reasons: list[str] = dataclasses.field(default_factory=list)
    # None | "observed" | "curated_profile" | "steam_preset"
    source: Optional[str] = None

    def to_dict(self) -> dict[str, Any]:
        return {
            "type": self.type,
            "protocol": self.protocol,
            "local_port": self.local_port,
            "target_port": self.target_port,
            "confidence": self.confidence,
            "reasons": list(self.reasons),
            "source": self.source,
        }


@dataclasses.dataclass
class ProfileSuggestion:
    game_name: Optional[str]
    platform: str                       # "steam" | "unknown"
    # tcp_only | udp_only | bundle | steam_profile | not_recommended
    recommended_mode: str
    confidence: str                     # "high" | "medium" | "low" | "none"
    warnings: list[str] = dataclasses.field(default_factory=list)
    candidate_rules: list[CandidateRule] = dataclasses.field(default_factory=list)
    diagnostics: dict[str, Any] = dataclasses.field(default_factory=dict)
    apply_requires_confirmation: bool = True

    def to_dict(self) -> dict[str, Any]:
        return {
            "game_name": self.game_name,
            "platform": self.platform,
            "recommended_mode": self.recommended_mode,
            "confidence": self.confidence,
            "warnings": list(self.warnings),
            "candidate_rules": [rule.to_dict() for rule in self.candidate_rules],
            "diagnostics": dict(self.diagnostics),
            "apply_requires_confirmation": self.apply_requires_confirmation,
        }


# ═══════════════════════════════════════════════════════════════════════════
# Internal observation aggregate
# ═══════════════════════════════════════════════════════════════════════════

@dataclasses.dataclass
class _PortAggregate:
    protocol: str
    port: int
    roles: set[str] = dataclasses.field(default_factory=set)
    stages: set[str] = dataclasses.field(default_factory=set)
    states: set[str] = dataclasses.field(default_factory=set)
    process_names: set[str] = dataclasses.field(default_factory=set)
    snapshot_count: int = 0
    has_remote_endpoint: bool = False


# ═══════════════════════════════════════════════════════════════════════════
# Public entry points
# ═══════════════════════════════════════════════════════════════════════════

def suggest_profile(
    snapshots: list[ScanSnapshot],
    platform_hint: Optional[str] = None,
    steam_appid: Optional[str] = None,
    game_name: Optional[str] = None,
    curated_profile: Optional[dict] = None,
) -> ProfileSuggestion:
    snapshots = list(snapshots or [])

    # Resolve curated profile (explicit dict wins; else look up by name).
    matched_curated_name: Optional[str] = None
    if curated_profile is None and game_name:
        loaded = get_curated_game_profile(game_name)
        if loaded is not None:
            curated_profile = loaded
            matched_curated_name = game_name
    elif curated_profile is not None and game_name:
        matched_curated_name = game_name

    # Aggregate non-ignored observations; count ignored noise separately.
    aggregates, ignored_noise_count = _aggregate(snapshots)

    platform = _detect_platform(
        snapshots, aggregates, platform_hint, steam_appid, curated_profile
    )

    # Build observed candidates keyed by (type, protocol, local_port, target_port).
    rules: dict[tuple[str, str, int, int], CandidateRule] = {}
    matched_steam_presets: set[str] = set()

    for agg in aggregates.values():
        presets = match_steam_port(agg.protocol, agg.port)
        for preset in presets:
            matched_steam_presets.add(preset.label)
        confidence, reasons, source = _classify_observed(agg, platform, presets)
        _merge_rule(rules, _make_rule(agg.protocol, agg.port, confidence, reasons, source))

    # Curated profile candidates (capped at medium unless merged with observed).
    if curated_profile is not None:
        for rule in _curated_candidates(curated_profile):
            _merge_rule(rules, rule)

    candidate_rules = sorted(
        rules.values(),
        key=lambda r: (
            -_CONFIDENCE_RANK.get(r.confidence, -1),
            r.protocol,
            r.local_port,
        ),
    )

    diagnostics = _build_diagnostics(
        aggregates,
        platform,
        candidate_rules,
        ignored_noise_count,
        matched_curated_name,
        sorted(matched_steam_presets),
    )

    recommended_mode, confidence, warnings = _decide_mode(
        candidate_rules, platform, curated_profile
    )

    return ProfileSuggestion(
        game_name=game_name,
        platform=platform,
        recommended_mode=recommended_mode,
        confidence=confidence,
        warnings=warnings,
        candidate_rules=candidate_rules,
        diagnostics=diagnostics,
        apply_requires_confirmation=True,
    )


class ProfileSuggester:
    """Thin OO wrapper for project-style consistency."""

    def suggest(
        self,
        snapshots: list[ScanSnapshot],
        platform_hint: Optional[str] = None,
        steam_appid: Optional[str] = None,
        game_name: Optional[str] = None,
        curated_profile: Optional[dict] = None,
    ) -> ProfileSuggestion:
        return suggest_profile(
            snapshots,
            platform_hint=platform_hint,
            steam_appid=steam_appid,
            game_name=game_name,
            curated_profile=curated_profile,
        )


# ═══════════════════════════════════════════════════════════════════════════
# Aggregation
# ═══════════════════════════════════════════════════════════════════════════

def _aggregate(
    snapshots: list[ScanSnapshot],
) -> tuple[dict[tuple[str, int], _PortAggregate], int]:
    aggregates: dict[tuple[str, int], _PortAggregate] = {}
    ignored_noise_count = 0

    for snapshot in snapshots:
        stage = snapshot.stage
        for obs in snapshot.observations:
            if obs.confidence == "ignored":
                ignored_noise_count += 1
                continue
            key = (obs.protocol, obs.local_port)
            agg = aggregates.get(key)
            if agg is None:
                agg = _PortAggregate(protocol=obs.protocol, port=obs.local_port)
                aggregates[key] = agg
            agg.snapshot_count += 1
            agg.stages.add(stage)
            if obs.process_role:
                agg.roles.add(obs.process_role)
            if obs.state:
                agg.states.add(obs.state)
            if obs.process_name:
                agg.process_names.add(obs.process_name)
            if obs.remote_port is not None or obs.remote_address:
                agg.has_remote_endpoint = True

    return aggregates, ignored_noise_count


def _detect_platform(
    snapshots: list[ScanSnapshot],
    aggregates: dict[tuple[str, int], _PortAggregate],
    platform_hint: Optional[str],
    steam_appid: Optional[str],
    curated_profile: Optional[dict],
) -> str:
    if platform_hint and platform_hint.strip().lower() == "steam":
        return "steam"
    if steam_appid:
        return "steam"
    if curated_profile is not None and str(curated_profile.get("platform", "")).lower() == "steam":
        return "steam"
    for snapshot in snapshots:
        if snapshot.detected_platform == "steam":
            return "steam"
    for agg in aggregates.values():
        if agg.roles & _STEAM_ROLES:
            return "steam"
    return "unknown"


# ═══════════════════════════════════════════════════════════════════════════
# Observed-candidate classification
# ═══════════════════════════════════════════════════════════════════════════

def _classify_observed(
    agg: _PortAggregate,
    platform: str,
    presets: list[SteamPortPreset],
) -> tuple[str, list[str], str]:
    protocol = agg.protocol
    is_tcp = protocol == "tcp"
    is_udp = protocol == "udp"
    is_listen = "Listen" in agg.states
    game_owned = bool(agg.roles & _GAME_ROLES)
    only_steam_owned = bool(agg.roles) and agg.roles <= _STEAM_ROLES

    preset_labels = {p.label for p in presets}
    is_p2p = "steam_p2p_nat" in preset_labels
    is_steam_game_udp = "steam_game_udp" in preset_labels
    is_remote_play = bool(preset_labels & {"steam_remote_play_udp", "steam_remote_play_tcp"})

    # ── HIGH ──
    if "target_game" in agg.roles and is_tcp and is_listen:
        return "high", [f"target_game owns TCP LISTEN port {agg.port}"], "observed"
    if "target_game" in agg.roles and is_udp:
        return "high", [f"target_game owns UDP bound endpoint {agg.port}"], "observed"
    if "child_process" in agg.roles and (agg.stages & _MULTIPLAYER_STAGES):
        if is_tcp and is_listen:
            return ("high",
                    [f"child_process owns TCP LISTEN port {agg.port} during multiplayer"],
                    "observed")
        if is_udp:
            return ("high",
                    [f"child_process owns UDP bound endpoint {agg.port} during multiplayer"],
                    "observed")
    if game_owned and (agg.stages & _ACTIVE_STAGES) and (is_listen or is_udp):
        return ("high",
                [f"game-owned port {agg.port} active during room/in_game stage"],
                "observed")

    # ── MEDIUM ──
    medium_reasons: list[str] = []
    source = "observed"
    if is_udp and is_steam_game_udp and (game_owned or platform == "steam"):
        medium_reasons.append(f"UDP {agg.port} within Steam common game range")
        source = "steam_preset"
    if is_p2p and "steam_helper" not in agg.roles:
        medium_reasons.append(f"UDP {agg.port} is a Steam P2P/NAT traversal candidate")
        source = "steam_preset"
    if agg.stages & _MULTIPLAYER_STAGES:
        medium_reasons.append("observed during multiplayer/room/in_game stage")
    if agg.snapshot_count >= 2 or agg.has_remote_endpoint:
        medium_reasons.append("repeated or persistent observation across snapshots")
    if medium_reasons:
        return "medium", medium_reasons, source

    # ── LOW ──
    low_reasons: list[str] = []
    if only_steam_owned:
        low_reasons.append("owned only by Steam client/helper process")
    if is_udp and is_steam_game_udp and not game_owned:
        low_reasons.append("generic 270xx traffic without game-process ownership")
    if agg.stages == {"after_launch"}:
        low_reasons.append("appears only in after_launch and not later")
    if is_remote_play and not game_owned:
        low_reasons.append("Steam Remote Play port without game-specific evidence")
    if not low_reasons:
        low_reasons.append(f"low-signal observation on {protocol} {agg.port}")
    return "low", low_reasons, source


def _make_rule(
    protocol: str,
    port: int,
    confidence: str,
    reasons: list[str],
    source: str,
) -> CandidateRule:
    rule_type = "tcp_forward" if protocol == "tcp" else "udp_forward"
    return CandidateRule(
        type=rule_type,
        protocol=protocol,
        local_port=port,
        target_port=port,
        confidence=confidence,
        reasons=list(reasons),
        source=source,
    )


def _merge_rule(
    rules: dict[tuple[str, str, int, int], CandidateRule],
    new_rule: CandidateRule,
) -> None:
    key = (new_rule.type, new_rule.protocol, new_rule.local_port, new_rule.target_port)
    existing = rules.get(key)
    if existing is None:
        rules[key] = new_rule
        return
    # Merge: keep highest confidence, union reasons, preserve source info.
    existing.confidence = _max_confidence(existing.confidence, new_rule.confidence)
    for reason in new_rule.reasons:
        if reason not in existing.reasons:
            existing.reasons.append(reason)
    if new_rule.source and new_rule.source != existing.source:
        # Prefer "observed" as the primary source; note the other in reasons.
        if existing.source == "observed" or new_rule.source != "observed":
            existing.reasons.append(f"also from source: {new_rule.source}")
        else:
            existing.reasons.append(f"also from source: {existing.source}")
            existing.source = new_rule.source


# ═══════════════════════════════════════════════════════════════════════════
# Curated-profile candidates
# ═══════════════════════════════════════════════════════════════════════════

# (profile key, protocol, confidence, reason-fragment)
_CURATED_CANDIDATE_KEYS: tuple[tuple[str, str, str, str], ...] = (
    ("candidate_tcp", "tcp", "medium", "curated candidate TCP"),
    ("candidate_udp", "udp", "medium", "curated candidate UDP"),
    ("preferred_udp", "udp", "medium", "curated preferred UDP"),
    ("fallback_udp", "udp", "low", "curated fallback/runtime UDP"),
)


def _curated_candidates(profile: dict) -> list[CandidateRule]:
    rules: list[CandidateRule] = []
    for key, protocol, confidence, label in _CURATED_CANDIDATE_KEYS:
        specs = profile.get(key)
        if not isinstance(specs, list):
            continue
        for spec in specs:
            try:
                low, high = parse_port_spec(spec)
            except (TypeError, ValueError):
                continue
            reason = (
                f"{label} {low}" if low == high
                else f"{label} range {low}-{high} (using {low})"
            )
            rules.append(
                CandidateRule(
                    type="tcp_forward" if protocol == "tcp" else "udp_forward",
                    protocol=protocol,
                    local_port=low,
                    target_port=low,
                    confidence=confidence,
                    reasons=[reason],
                    source="curated_profile",
                )
            )
    return rules


# ═══════════════════════════════════════════════════════════════════════════
# Diagnostics + suspicion heuristics
# ═══════════════════════════════════════════════════════════════════════════

def _build_diagnostics(
    aggregates: dict[tuple[str, int], _PortAggregate],
    platform: str,
    candidate_rules: list[CandidateRule],
    ignored_noise_count: int,
    matched_curated_name: Optional[str],
    matched_steam_presets: list[str],
) -> dict[str, Any]:
    observed_game_owned: list[dict[str, Any]] = []
    observed_steam_owned: list[dict[str, Any]] = []
    for agg in aggregates.values():
        entry = {"protocol": agg.protocol, "port": agg.port}
        if agg.roles & _GAME_ROLES:
            observed_game_owned.append(entry)
        if agg.roles & _STEAM_ROLES:
            observed_steam_owned.append(entry)

    has_game_owned_serverlike = any(
        (agg.roles & _GAME_ROLES) and ("Listen" in agg.states or agg.protocol == "udp")
        for agg in aggregates.values()
    )
    steam_udp_active_mp = any(
        agg.protocol == "udp"
        and (agg.stages & _MULTIPLAYER_STAGES)
        and bool(match_steam_port("udp", agg.port))
        for agg in aggregates.values()
    )
    game_270xx = any(
        agg.protocol == "udp" and (agg.roles & _GAME_ROLES)
        and bool(match_steam_port("udp", agg.port))
        for agg in aggregates.values()
    )
    steam_270xx = any(
        agg.protocol == "udp" and (agg.roles & _STEAM_ROLES)
        and bool(match_steam_port("udp", agg.port))
        for agg in aggregates.values()
    )

    if platform != "steam":
        p2p_suspicion = "none"
        sdr_suspicion = "none"
    elif not has_game_owned_serverlike and steam_udp_active_mp:
        p2p_suspicion = "high"
        sdr_suspicion = "high"
    elif game_270xx and steam_270xx:
        p2p_suspicion = "medium"
        sdr_suspicion = "medium"
    elif has_game_owned_serverlike:
        p2p_suspicion = "low"
        sdr_suspicion = "low"
    else:
        p2p_suspicion = "low"
        sdr_suspicion = "low"

    return {
        "steam_p2p_suspicion": p2p_suspicion,
        "sdr_suspicion": sdr_suspicion,
        "observed_game_owned_ports": observed_game_owned,
        "observed_steam_owned_ports": observed_steam_owned,
        "ignored_noise_count": ignored_noise_count,
        "matched_curated_profile": matched_curated_name,
        "matched_steam_presets": matched_steam_presets,
    }


# ═══════════════════════════════════════════════════════════════════════════
# Recommended-mode decision
# ═══════════════════════════════════════════════════════════════════════════

_STEAM_PROFILE_WARNING = (
    "Steam platform detected with only medium/low candidates. Steamworks P2P / "
    "SDR traffic may not be convertible into LAN or server-port forwarding."
)
_NOT_RECOMMENDED_WARNING = (
    "No useful game-owned listening/bound port was found; a forwarding profile "
    "cannot be recommended from the current observations."
)


def _decide_mode(
    candidate_rules: list[CandidateRule],
    platform: str,
    curated_profile: Optional[dict],
) -> tuple[str, str, list[str]]:
    warnings: list[str] = []

    high_tcp = any(r.confidence == "high" and r.protocol == "tcp" for r in candidate_rules)
    high_udp = any(r.confidence == "high" and r.protocol == "udp" for r in candidate_rules)

    if high_tcp and high_udp:
        return "bundle", "high", warnings
    if high_udp:
        return "udp_only", "high", warnings
    if high_tcp:
        return "tcp_only", "high", warnings

    if not candidate_rules:
        warnings.append(_NOT_RECOMMENDED_WARNING)
        return "not_recommended", "none", warnings

    best = "low"
    for rule in candidate_rules:
        best = _max_confidence(best, rule.confidence)

    if platform == "steam":
        warnings.append(_STEAM_PROFILE_WARNING)
        if curated_profile is not None:
            for warning in curated_profile.get("warnings", []) or []:
                warnings.append(str(warning))
        confidence = "medium" if best == "medium" else "low"
        return "steam_profile", confidence, warnings

    protocols = {r.protocol for r in candidate_rules}
    if "tcp" in protocols and "udp" in protocols:
        return "bundle", best, warnings
    if "udp" in protocols:
        return "udp_only", best, warnings
    return "tcp_only", best, warnings
