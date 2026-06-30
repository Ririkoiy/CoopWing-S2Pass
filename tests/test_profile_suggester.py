# -*- coding: utf-8 -*-
"""Tests for backend.profile_suggester — pure logic, no scanning/HTTP/Steam.

Observations are built directly from M1 ScanSnapshot / PortObservation.
No real PowerShell/netstat, no real Steam install, no network access.
"""

import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from backend.process_port_detector import PortObservation, ScanSnapshot
from backend.profile_suggester import (
    CandidateRule,
    ProfileSuggester,
    ProfileSuggestion,
    suggest_profile,
)
from backend.steam_profiles import (
    expand_port_specs,
    parse_port_spec,
    port_matches_spec,
)


def _obs(
    protocol,
    local_port,
    *,
    role="unknown",
    state=None,
    confidence="low",
    process_name=None,
    remote_port=None,
) -> PortObservation:
    return PortObservation(
        protocol=protocol,
        local_address="0.0.0.0",
        local_port=local_port,
        remote_port=remote_port,
        state=state,
        pid=1000,
        process_name=process_name,
        process_role=role,
        confidence=confidence,
        reasons=[],
    )


def _snap(stage, observations, *, detected_platform=None) -> ScanSnapshot:
    return ScanSnapshot(
        stage=stage,
        timestamp_ms=0,
        detected_platform=detected_platform,
        observations=list(observations),
    )


def _rules_for(suggestion: ProfileSuggestion, protocol, port):
    return [
        r for r in suggestion.candidate_rules
        if r.protocol == protocol and r.local_port == port
    ]


class TestHighConfidence(unittest.TestCase):
    def test_tcp_listen_game_process_high_confidence(self) -> None:
        snap = _snap("in_game", [
            _obs("tcp", 27015, role="target_game", state="Listen", confidence="high"),
        ])
        suggestion = suggest_profile([snap])
        rules = _rules_for(suggestion, "tcp", 27015)
        self.assertEqual(len(rules), 1)
        self.assertEqual(rules[0].confidence, "high")
        self.assertEqual(rules[0].type, "tcp_forward")
        self.assertEqual(rules[0].source, "observed")
        self.assertEqual(suggestion.recommended_mode, "tcp_only")

    def test_udp_bound_game_process_high_confidence(self) -> None:
        snap = _snap("in_game", [
            _obs("udp", 47584, role="target_game", confidence="high"),
        ])
        suggestion = suggest_profile([snap])
        rules = _rules_for(suggestion, "udp", 47584)
        self.assertEqual(len(rules), 1)
        self.assertEqual(rules[0].confidence, "high")
        self.assertEqual(rules[0].type, "udp_forward")
        self.assertEqual(suggestion.recommended_mode, "udp_only")

    def test_bundle_when_high_tcp_and_udp(self) -> None:
        snap = _snap("in_game", [
            _obs("tcp", 27015, role="target_game", state="Listen", confidence="high"),
            _obs("udp", 47584, role="target_game", confidence="high"),
        ])
        suggestion = suggest_profile([snap])
        self.assertEqual(suggestion.recommended_mode, "bundle")
        self.assertEqual(suggestion.confidence, "high")


class TestMediumLowIgnored(unittest.TestCase):
    def test_steam_p2p_ports_medium_confidence(self) -> None:
        snap = _snap("in_game", [
            _obs("udp", 4380, role="unknown", process_name="game"),
        ])
        suggestion = suggest_profile([snap], platform_hint="steam")
        rules = _rules_for(suggestion, "udp", 4380)
        self.assertEqual(len(rules), 1)
        self.assertEqual(rules[0].confidence, "medium")
        self.assertEqual(rules[0].source, "steam_preset")
        self.assertTrue(
            any("P2P" in reason for reason in rules[0].reasons)
        )

    def test_steamwebhelper_https_ignored(self) -> None:
        snap = _snap("in_game", [
            _obs("tcp", 443, role="steam_helper", state="Established",
                 confidence="ignored", process_name="steamwebhelper"),
        ])
        suggestion = suggest_profile([snap])
        self.assertEqual(_rules_for(suggestion, "tcp", 443), [])
        self.assertEqual(suggestion.diagnostics["ignored_noise_count"], 1)
        self.assertEqual(suggestion.recommended_mode, "not_recommended")


class TestCuratedProfiles(unittest.TestCase):
    def test_re6_profile_matches_steam_profile(self) -> None:
        suggestion = suggest_profile([], game_name="Resident Evil 6")
        self.assertEqual(suggestion.platform, "steam")
        self.assertEqual(suggestion.recommended_mode, "steam_profile")
        self.assertEqual(
            suggestion.diagnostics["matched_curated_profile"], "Resident Evil 6"
        )
        self.assertTrue(suggestion.warnings)
        self.assertTrue(
            any(r.source == "curated_profile" for r in suggestion.candidate_rules)
        )
        # 4380 is a curated UDP candidate for RE6.
        self.assertTrue(_rules_for(suggestion, "udp", 4380))

    def test_ck3_profile_prefers_47584(self) -> None:
        suggestion = suggest_profile([], game_name="Crusader Kings III")
        preferred = _rules_for(suggestion, "udp", 47584)
        fallback = _rules_for(suggestion, "udp", 47585)
        self.assertEqual(len(preferred), 1)
        self.assertEqual(preferred[0].confidence, "medium")
        self.assertEqual(preferred[0].source, "curated_profile")
        self.assertEqual(len(fallback), 1)
        self.assertEqual(fallback[0].confidence, "low")

    def test_curated_profile_does_not_exceed_medium_unless_observed(self) -> None:
        # Pure curated (no snapshots): every curated rule capped at medium.
        suggestion = suggest_profile([], game_name="Crusader Kings III")
        curated_rules = [
            r for r in suggestion.candidate_rules if r.source == "curated_profile"
        ]
        self.assertTrue(curated_rules)
        for rule in curated_rules:
            self.assertIn(rule.confidence, ("medium", "low"))

        # Observed game-owned port at the same number -> may exceed to high.
        snap = _snap("in_game", [
            _obs("udp", 47584, role="target_game", confidence="high"),
        ])
        observed = suggest_profile([snap], game_name="Crusader Kings III")
        merged = _rules_for(observed, "udp", 47584)
        self.assertEqual(len(merged), 1)
        self.assertEqual(merged[0].confidence, "high")


class TestNoCandidates(unittest.TestCase):
    def test_no_candidates_returns_not_recommended(self) -> None:
        suggestion = suggest_profile([])
        self.assertEqual(suggestion.candidate_rules, [])
        self.assertEqual(suggestion.recommended_mode, "not_recommended")
        self.assertEqual(suggestion.confidence, "none")
        self.assertTrue(suggestion.warnings)


class TestApplyConfirmation(unittest.TestCase):
    def test_apply_requires_confirmation_always_true(self) -> None:
        scenarios = [
            suggest_profile([]),
            suggest_profile([_snap("in_game", [
                _obs("tcp", 27015, role="target_game", state="Listen"),
            ])]),
            suggest_profile([], game_name="Resident Evil 6"),
            ProfileSuggester().suggest([], game_name="Crusader Kings III"),
        ]
        for suggestion in scenarios:
            self.assertTrue(suggestion.apply_requires_confirmation)
            self.assertTrue(suggestion.to_dict()["apply_requires_confirmation"])


class TestPortSpecHelpers(unittest.TestCase):
    def test_port_range_matching(self) -> None:
        self.assertEqual(parse_port_spec(4380), (4380, 4380))
        self.assertEqual(parse_port_spec("4380"), (4380, 4380))
        self.assertEqual(parse_port_spec("27000-27031"), (27000, 27031))
        # reversed range normalizes
        self.assertEqual(parse_port_spec("27031-27000"), (27000, 27031))

        self.assertTrue(port_matches_spec(27015, "27000-27031"))
        self.assertFalse(port_matches_spec(27040, "27000-27031"))
        self.assertTrue(port_matches_spec(4380, 4380))
        self.assertFalse(port_matches_spec(4381, 4380))
        self.assertFalse(port_matches_spec(1, "bad-spec"))

        expanded = expand_port_specs([4380, "27036-27037"])
        self.assertEqual(expanded, [4380, 27036, 27037])
        # huge range collapses to its low endpoint
        self.assertEqual(expand_port_specs(["1-100000"], max_expand=10), [1])


if __name__ == "__main__":
    unittest.main()
