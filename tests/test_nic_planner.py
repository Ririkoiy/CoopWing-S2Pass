# -*- coding: utf-8 -*-
"""Tests for backend.nic_planner — pure, mock-data, no real NIC mutation.

These tests never touch the real machine and never execute commands. They
build synthetic ``observed_state`` objects and assert the dry-run planning
behavior, validation, conflict detection, coexistence / SkipAsSource policy,
managed-only restore preview shape, and the read-only invariants.
"""

import json as _json
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from backend.nic_detector import (
    BroadcastCandidates,
    DefaultRouteInfo,
    ObservedAdapterState,
    ObservedNetworkState,
    SecondaryIpv4Entry,
    compute_directed_broadcast,
    compute_network_address,
)
from backend.nic_planner import (
    DryRunPlan,
    NicSnapshot,
    PlanRequest,
    PlanResult,
    RISK_BLOCKED,
    RISK_HIGH,
    RISK_MEDIUM,
    SCHEMA_VERSION,
    build_dry_run_plan,
    build_snapshot,
    plan,
)


GUID_ETH = "{AAAA1111-0000-0000-0000-000000000001}"
GUID_WIFI = "{BBBB2222-0000-0000-0000-000000000002}"


def _adapter(
    *,
    guid=GUID_ETH,
    alias="Ethernet",
    interface_index=12,
    status="Up",
    dhcp_enabled=True,
    primary_ipv4="192.168.1.50",
    primary_prefix_length=24,
    secondaries=None,
    coexistence="disabled",
    default_route=None,
    field_errors=None,
):
    bc = BroadcastCandidates(
        limited_broadcast="255.255.255.255",
        directed_broadcast=(
            compute_directed_broadcast(primary_ipv4, primary_prefix_length)
            if primary_ipv4 and primary_prefix_length is not None
            else None
        ),
        network_address=(
            compute_network_address(primary_ipv4, primary_prefix_length)
            if primary_ipv4 and primary_prefix_length is not None
            else None
        ),
    )
    return ObservedAdapterState(
        adapter_guid=guid,
        adapter_alias=alias,
        interface_index=interface_index,
        adapter_description="Test Adapter",
        status=status,
        dhcp_enabled=dhcp_enabled,
        primary_ipv4=primary_ipv4,
        primary_prefix_length=primary_prefix_length,
        existing_secondary_ipv4=list(secondaries or []),
        default_route=default_route,
        dhcpstaticipcoexistence_state=coexistence,
        broadcast_candidates=bc,
        field_errors=dict(field_errors or {}),
    )


def _state(*adapters, observed_at=1234.5, diagnostics=None, last_error=None):
    return ObservedNetworkState(
        adapters=list(adapters),
        observed_at=observed_at,
        last_error=last_error,
        diagnostics=list(diagnostics or []),
    )


def _req(**kwargs):
    base = dict(
        selected_adapter_guid=GUID_ETH,
        candidate_secondary_ipv4="192.168.1.233",
        candidate_prefix_length=24,
    )
    base.update(kwargs)
    return PlanRequest(**base)


# ═══════════════════════════════════════════════════════════════════════════
# Valid same-subnet plan
# ═══════════════════════════════════════════════════════════════════════════

class TestValidSameSubnet(unittest.TestCase):
    def test_same_subnet_produces_valid_plan(self):
        p = build_dry_run_plan(_state(_adapter()), _req())
        self.assertTrue(p.is_valid_candidate)
        self.assertTrue(p.is_same_subnet)
        self.assertFalse(p.cross_subnet_locked)
        self.assertTrue(p.will_modify_nic)
        self.assertTrue(p.will_add_secondary_ip)
        self.assertEqual(p.blocked_reasons, [])
        self.assertEqual(p.risk_level, RISK_MEDIUM)
        self.assertTrue(p.requires_explicit_confirmation)

    def test_requires_admin_for_valid_plan(self):
        p = build_dry_run_plan(_state(_adapter()), _req())
        self.assertTrue(p.requires_admin)

    def test_will_set_skip_as_source_always_true(self):
        p = build_dry_run_plan(_state(_adapter()), _req())
        self.assertTrue(p.will_set_skip_as_source)
        add = [c for c in p.planned_changes if c.kind == "add_secondary_ip"]
        self.assertEqual(len(add), 1)
        self.assertIs(add[0].params["skip_as_source"], True)

    def test_planned_change_is_managed(self):
        p = build_dry_run_plan(_state(_adapter()), _req())
        add = [c for c in p.planned_changes if c.kind == "add_secondary_ip"][0]
        self.assertTrue(add.managed)


# ═══════════════════════════════════════════════════════════════════════════
# Cross-subnet policy
# ═══════════════════════════════════════════════════════════════════════════

class TestCrossSubnet(unittest.TestCase):
    def test_cross_subnet_blocked_by_default(self):
        p = build_dry_run_plan(
            _state(_adapter()),
            _req(candidate_secondary_ipv4="10.9.9.9", candidate_prefix_length=24),
        )
        self.assertFalse(p.is_same_subnet)
        self.assertTrue(p.cross_subnet_locked)
        self.assertFalse(p.will_modify_nic)
        self.assertIn("cross_subnet_locked", p.blocked_reasons)
        self.assertEqual(p.risk_level, RISK_BLOCKED)

    def test_cross_subnet_override_high_risk(self):
        p = build_dry_run_plan(
            _state(_adapter()),
            _req(
                candidate_secondary_ipv4="10.9.9.9",
                candidate_prefix_length=24,
                cross_subnet_override_enabled=True,
            ),
        )
        self.assertFalse(p.is_same_subnet)
        self.assertFalse(p.cross_subnet_locked)
        self.assertTrue(p.will_add_secondary_ip)
        self.assertEqual(p.risk_level, RISK_HIGH)
        self.assertTrue(p.requires_explicit_confirmation)
        self.assertTrue(any("HIGH RISK" in w for w in p.warnings))


# ═══════════════════════════════════════════════════════════════════════════
# Conflicts and unsuitable addresses
# ═══════════════════════════════════════════════════════════════════════════

class TestConflictsAndAddresses(unittest.TestCase):
    def test_conflict_with_primary(self):
        p = build_dry_run_plan(
            _state(_adapter()),
            _req(candidate_secondary_ipv4="192.168.1.50"),
        )
        self.assertIn("candidate_conflicts_with_primary_ipv4", p.blocked_reasons)
        self.assertFalse(p.will_modify_nic)

    def test_conflict_with_existing_secondary(self):
        adapter = _adapter(secondaries=[
            SecondaryIpv4Entry("192.168.1.233", 24, True, "ActiveStore"),
        ])
        p = build_dry_run_plan(_state(adapter), _req(candidate_secondary_ipv4="192.168.1.233"))
        self.assertIn("candidate_already_exists_as_secondary", p.blocked_reasons)
        self.assertFalse(p.will_add_secondary_ip)

    def test_existing_secondary_wrong_skip_not_taken_over(self):
        adapter = _adapter(secondaries=[
            SecondaryIpv4Entry("192.168.1.233", 24, False, "ActiveStore"),
        ])
        p = build_dry_run_plan(_state(adapter), _req(candidate_secondary_ipv4="192.168.1.233"))
        self.assertIn("candidate_already_exists_as_secondary", p.blocked_reasons)
        self.assertFalse(p.will_add_secondary_ip)
        self.assertEqual(p.planned_changes, [])
        self.assertTrue(any("SkipAsSource" in w for w in p.warnings))

    def test_network_address_blocked(self):
        p = build_dry_run_plan(
            _state(_adapter()),
            _req(candidate_secondary_ipv4="192.168.1.0", candidate_prefix_length=24),
        )
        self.assertIn("candidate_is_network_address", p.blocked_reasons)
        self.assertFalse(p.will_modify_nic)

    def test_directed_broadcast_blocked(self):
        p = build_dry_run_plan(
            _state(_adapter()),
            _req(candidate_secondary_ipv4="192.168.1.255", candidate_prefix_length=24),
        )
        self.assertIn("candidate_is_directed_broadcast", p.blocked_reasons)
        self.assertFalse(p.will_modify_nic)

    def test_loopback_blocked(self):
        p = build_dry_run_plan(
            _state(_adapter()),
            _req(candidate_secondary_ipv4="127.0.0.5"),
        )
        self.assertIn("candidate_is_loopback", p.blocked_reasons)

    def test_multicast_blocked(self):
        p = build_dry_run_plan(
            _state(_adapter()),
            _req(candidate_secondary_ipv4="224.0.0.5"),
        )
        self.assertIn("candidate_is_multicast", p.blocked_reasons)

    def test_unspecified_blocked(self):
        p = build_dry_run_plan(
            _state(_adapter()),
            _req(candidate_secondary_ipv4="0.0.0.0"),
        )
        self.assertIn("candidate_is_unspecified", p.blocked_reasons)

    def test_invalid_ipv4_blocked(self):
        p = build_dry_run_plan(
            _state(_adapter()),
            _req(candidate_secondary_ipv4="not-an-ip"),
        )
        self.assertIn("candidate_invalid_ipv4", p.blocked_reasons)
        self.assertFalse(p.is_valid_candidate)


# ═══════════════════════════════════════════════════════════════════════════
# Coexistence planning
# ═══════════════════════════════════════════════════════════════════════════

class TestCoexistence(unittest.TestCase):
    def test_dhcp_enabled_coex_disabled_would_enable(self):
        adapter = _adapter(dhcp_enabled=True, coexistence="disabled")
        p = build_dry_run_plan(_state(adapter), _req())
        self.assertTrue(p.coexistence_may_be_required)
        self.assertTrue(p.would_enable_coexistence)
        self.assertTrue(p.coexistence_changed_by_us_if_applied)
        kinds = [c.kind for c in p.planned_changes]
        self.assertIn("enable_dhcpstaticipcoexistence", kinds)

    def test_coex_unknown_not_modified(self):
        adapter = _adapter(dhcp_enabled=True, coexistence="unknown")
        p = build_dry_run_plan(_state(adapter), _req())
        self.assertTrue(p.is_valid_candidate)
        self.assertTrue(p.is_same_subnet)
        self.assertFalse(p.would_enable_coexistence)
        self.assertFalse(p.coexistence_changed_by_us_if_applied)
        self.assertNotIn(
            "coexistence_state_unknown_modification_blocked", p.blocked_reasons
        )
        self.assertIn(
            "coexistence_state_unknown_modification_blocked",
            p.blocked_optional_changes,
        )
        self.assertIn(
            "dhcpstaticipcoexistence state unknown; will not plan to modify it",
            p.warnings,
        )
        self.assertTrue(p.will_add_secondary_ip)
        self.assertEqual(
            p.to_dict()["blocked_optional_changes"],
            ["coexistence_state_unknown_modification_blocked"],
        )

    def test_coex_enabled_not_claimed(self):
        adapter = _adapter(dhcp_enabled=True, coexistence="enabled")
        p = build_dry_run_plan(_state(adapter), _req())
        self.assertFalse(p.would_enable_coexistence)
        self.assertFalse(p.coexistence_changed_by_us_if_applied)
        kinds = [c.kind for c in p.planned_changes]
        self.assertNotIn("enable_dhcpstaticipcoexistence", kinds)
        self.assertFalse(p.managed_state_preview.coexistence_changed_by_us)

    def test_dhcp_disabled_no_coex_needed(self):
        adapter = _adapter(dhcp_enabled=False, coexistence="disabled")
        p = build_dry_run_plan(_state(adapter), _req())
        self.assertFalse(p.coexistence_may_be_required)
        self.assertFalse(p.would_enable_coexistence)


# ═══════════════════════════════════════════════════════════════════════════
# managed_state_preview / restore_preview
# ═══════════════════════════════════════════════════════════════════════════

class TestManagedAndRestorePreview(unittest.TestCase):
    def test_managed_preview_only_contains_our_changes(self):
        adapter = _adapter(dhcp_enabled=True, coexistence="disabled")
        p = build_dry_run_plan(_state(adapter), _req())
        mp = p.managed_state_preview
        self.assertIsNotNone(mp.managed_secondary_ipv4)
        self.assertEqual(mp.managed_secondary_ipv4["ip_address"], "192.168.1.233")
        self.assertIs(mp.managed_secondary_ipv4["skip_as_source"], True)
        self.assertTrue(mp.coexistence_changed_by_us)
        self.assertEqual(mp.coexistence_revert_to, "disabled")

    def test_restore_preview_excludes_route_primary_dhcp_user_secondary(self):
        p = build_dry_run_plan(_state(_adapter()), _req())
        rp = p.restore_preview
        for excluded in (
            "default_route",
            "primary_ipv4",
            "dhcp_enabled",
            "user_existing_secondary_ipv4",
        ):
            self.assertIn(excluded, rp.explicitly_excludes)

    def test_restore_preview_removes_only_managed_secondary(self):
        adapter = _adapter(dhcp_enabled=True, coexistence="disabled")
        p = build_dry_run_plan(_state(adapter), _req())
        rp = p.restore_preview
        self.assertIsNotNone(rp.would_remove_secondary_ipv4)
        self.assertEqual(rp.would_remove_secondary_ipv4["ip_address"], "192.168.1.233")
        self.assertTrue(rp.would_revert_coexistence)
        self.assertEqual(rp.coexistence_revert_to, "disabled")

    def test_restore_preview_no_coex_revert_when_originally_enabled(self):
        adapter = _adapter(dhcp_enabled=True, coexistence="enabled")
        p = build_dry_run_plan(_state(adapter), _req())
        self.assertFalse(p.restore_preview.would_revert_coexistence)


# ═══════════════════════════════════════════════════════════════════════════
# will_not_do, missing adapter, degradation
# ═══════════════════════════════════════════════════════════════════════════

class TestGuardsAndDegradation(unittest.TestCase):
    _REQUIRED_WILL_NOT_DO = (
        "will_not_modify_protocol",
        "will_not_modify_gameplay_relay_path",
        "will_not_modify_default_route",
        "will_not_modify_primary_ipv4",
        "will_not_modify_dhcp_enabled_state",
        "will_not_delete_existing_user_secondary_ip",
        "will_not_create_virtual_nic",
        "will_not_auto_execute_nic_mutation",
    )

    def test_will_not_do_contains_all_prohibitions(self):
        p = build_dry_run_plan(_state(_adapter()), _req())
        for item in self._REQUIRED_WILL_NOT_DO:
            self.assertIn(item, p.will_not_do)
        self.assertTrue(
            any("cross_subnet" in w for w in p.will_not_do)
        )

    def test_will_not_do_present_even_when_blocked(self):
        p = build_dry_run_plan(
            _state(_adapter()),
            _req(selected_adapter_guid="{NOPE}"),
        )
        for item in self._REQUIRED_WILL_NOT_DO:
            self.assertIn(item, p.will_not_do)

    def test_missing_adapter_blocked(self):
        p = build_dry_run_plan(_state(_adapter()), _req(selected_adapter_guid="{NOPE}"))
        self.assertIn("selected_adapter_not_found", p.blocked_reasons)
        self.assertFalse(p.will_modify_nic)
        self.assertEqual(p.risk_level, RISK_BLOCKED)

    def test_unknown_primary_degrades_not_crash(self):
        adapter = _adapter(primary_ipv4=None, primary_prefix_length=None)
        p = build_dry_run_plan(_state(adapter), _req())
        self.assertIn("primary_ipv4_or_prefix_unknown", p.blocked_reasons)
        self.assertFalse(p.will_modify_nic)

    def test_missing_candidate_blocked(self):
        p = build_dry_run_plan(_state(_adapter()), _req(candidate_secondary_ipv4=None))
        self.assertIn("candidate_secondary_ipv4_missing", p.blocked_reasons)


# ═══════════════════════════════════════════════════════════════════════════
# Snapshot
# ═══════════════════════════════════════════════════════════════════════════

class TestSnapshot(unittest.TestCase):
    def test_snapshot_records_original_state(self):
        adapter = _adapter(
            secondaries=[SecondaryIpv4Entry("192.168.1.240", 24, True, "ActiveStore")],
            default_route=DefaultRouteInfo("192.168.1.1", 12, 0, "0.0.0.0/0|if=12|gw=192.168.1.1|metric=0"),
            coexistence="disabled",
        )
        snap = build_snapshot(_state(adapter), GUID_ETH)
        self.assertIsInstance(snap, NicSnapshot)
        self.assertEqual(snap.adapter_guid, GUID_ETH)
        self.assertIs(snap.original_dhcp_enabled, True)
        self.assertEqual(snap.original_primary_ipv4, "192.168.1.50")
        self.assertEqual(snap.original_primary_prefix_length, 24)
        self.assertEqual(len(snap.original_secondary_ipv4), 1)
        self.assertEqual(snap.original_dhcpstaticipcoexistence_state, "disabled")
        self.assertIsNotNone(snap.original_default_route_digest)

    def test_snapshot_missing_adapter_returns_none(self):
        self.assertIsNone(build_snapshot(_state(_adapter()), "{NOPE}"))

    def test_snapshot_purpose_marks_not_restore_target(self):
        snap = build_snapshot(_state(_adapter()), GUID_ETH)
        self.assertIn("NOT_a_restore_target", snap.snapshot_purpose)


# ═══════════════════════════════════════════════════════════════════════════
# Serialization + read-only guarantee
# ═══════════════════════════════════════════════════════════════════════════

class TestSerializationAndReadOnly(unittest.TestCase):
    def test_all_models_json_serializable(self):
        adapter = _adapter(dhcp_enabled=True, coexistence="disabled")
        result = plan(_state(adapter), _req())
        self.assertIsInstance(result, PlanResult)
        as_dict = result.to_dict()
        _json.dumps(as_dict)  # must not raise
        self.assertEqual(as_dict["dry_run_plan"]["schema_version"], SCHEMA_VERSION)
        self.assertIsNotNone(as_dict["snapshot"])

    def test_blocked_plan_json_serializable(self):
        p = build_dry_run_plan(_state(_adapter()), _req(selected_adapter_guid="{NOPE}"))
        _json.dumps(p.to_dict())

    def test_planner_module_has_no_mutation_or_command_tokens(self):
        # The planner is pure: it must never reference mutation verbs or command
        # execution primitives.
        here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        with open(os.path.join(here, "backend", "nic_planner.py"), encoding="utf-8") as fh:
            source = fh.read()
        forbidden = (
            "subprocess",
            "Set-Net",
            "New-Net",
            "Remove-Net",
            "netsh set",
            "os.system",
            "Popen",
            "shell=True",
        )
        for token in forbidden:
            self.assertNotIn(token, source, msg=f"planner must not reference {token!r}")


if __name__ == "__main__":
    unittest.main()
