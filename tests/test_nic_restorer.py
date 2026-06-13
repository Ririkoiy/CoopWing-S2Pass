# -*- coding: utf-8 -*-
"""Tests for backend.nic_restorer — v0.5-C3 managed remove / current-session restore.

Never touches the real machine: observed states, command runner, and managed
markers are all fakes.
"""
from __future__ import annotations

import json
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from backend.nic_restorer import (
    CMD_REMOVE_SECONDARY,
    CMD_REVERT_COEXISTENCE,
    ManagedRestorer,
    RestoreManagedRequest,
    STATUS_FAILED,
    STATUS_NEEDS_ADMIN,
    STATUS_NOTHING,
    STATUS_NOT_MANAGED,
    STATUS_PARTIAL,
    STATUS_REMOVED_SECONDARY,
    STATUS_RESTORED,
)
from backend.nic_detector import (
    BroadcastCandidates,
    CommandResult,
    DefaultRouteInfo,
    FakeCommandRunner,
    ObservedAdapterState,
    ObservedNetworkState,
    SecondaryIpv4Entry,
)


GUID = "{C01E8C92-65C4-4FFB-BAF3-C13771556E09}"
MANAGED_IP = "192.168.5.240"
IFACE = 19


def _sec(ip, skip=True):
    return SecondaryIpv4Entry(
        ip_address=ip, prefix_length=24, skip_as_source=skip, source="ActiveStore"
    )


def _adapter(*, coexistence="enabled", secondaries=None, primary="192.168.5.9",
             primary_prefix=24, dhcp=True, interface_index=IFACE):
    return ObservedAdapterState(
        adapter_guid=GUID,
        adapter_alias="以太网",
        interface_index=interface_index,
        adapter_description="Realtek Ethernet",
        status="Up",
        dhcp_enabled=dhcp,
        primary_ipv4=primary,
        primary_prefix_length=primary_prefix,
        existing_secondary_ipv4=list(secondaries or []),
        default_route=DefaultRouteInfo(
            gateway="192.168.5.1",
            interface_index=interface_index,
            metric=20,
            route_digest="0.0.0.0/0|if=19|gw=192.168.5.1|metric=20",
        ),
        dhcpstaticipcoexistence_state=coexistence,
        broadcast_candidates=BroadcastCandidates(
            limited_broadcast="255.255.255.255",
            directed_broadcast="192.168.5.255",
            network_address="192.168.5.0",
        ),
    )


def _state(adapter=None):
    return ObservedNetworkState(
        adapters=[adapter if adapter is not None else _adapter()],
        observed_at=10.0,
        diagnostics=["fixture"],
    )


class _SeqObserver:
    def __init__(self, states):
        self._states = list(states)
        self.calls = 0

    def __call__(self):
        self.calls += 1
        if len(self._states) == 1:
            return self._states[0]
        return self._states.pop(0)


def _ok_runner():
    runner = FakeCommandRunner()
    runner.set("Remove-NetIPAddress", CommandResult(0, "ok", ""))
    runner.set("dhcpstaticipcoexistence=disabled", CommandResult(0, "ok", ""))
    return runner


def _secondary_marker(ip=MANAGED_IP, idx=IFACE, guid=GUID):
    return {
        "ip_address": ip,
        "prefix_length": 24,
        "skip_as_source": True,
        "interface_index": idx,
        "adapter_guid": guid,
        "policy_store": "ActiveStore",
    }


def _coexistence_marker(idx=IFACE, guid=GUID):
    return {
        "coexistence_changed_by_us": True,
        "coexistence_revert_to": "disabled",
        "command_scope": "per_interface",
        "adapter_guid": guid,
        "interface_index": idx,
    }


class _Markers:
    """Mutable holder mimicking applier/enabler marker accessors."""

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


def _restorer(observer, runner, markers, has_permission=lambda: True):
    return ManagedRestorer(
        observe=observer,
        runner=runner,
        get_secondary_marker=markers.get_secondary,
        clear_secondary_marker=markers.clear_secondary,
        get_coexistence_marker=markers.get_coexistence,
        clear_coexistence_marker=markers.clear_coexistence,
        has_permission=has_permission,
    )


def _request(**overrides):
    base = dict(selected_adapter_guid=GUID, explicit_confirmation=True)
    base.update(overrides)
    return RestoreManagedRequest(**base)


def _no_forbidden(runner):
    forbidden = (
        "New-NetIPAddress",
        "Set-NetIPAddress",
        "Set-NetIPInterface",
        "New-NetRoute",
        "Remove-NetRoute",
        "set global",
        "-Dhcp",
    )
    for args, _t in runner.calls:
        flat = " ".join(args)
        for token in forbidden:
            assert token not in flat, f"forbidden token {token!r} in {flat!r}"


# ───────────────────────── no-op / blocked ─────────────────────────────────


class TestNoMutationPaths(unittest.TestCase):
    def test_no_marker_nothing_to_restore(self):
        runner = _ok_runner()
        markers = _Markers()
        result = _restorer(_SeqObserver([_state()]), runner, markers).restore_managed(
            _request()
        )
        self.assertEqual(result.status, STATUS_NOTHING)
        self.assertFalse(result.mutation_attempted)
        self.assertEqual(runner.calls, [])

    def test_enabled_coexistence_without_marker_is_not_restored(self):
        runner = _ok_runner()
        markers = _Markers()
        adapter = _adapter(coexistence="enabled")
        result = _restorer(
            _SeqObserver([_state(adapter)]),
            runner,
            markers,
        ).restore_managed(_request())

        self.assertEqual(result.status, STATUS_NOTHING)
        self.assertFalse(result.mutation_attempted)
        self.assertEqual(runner.calls, [])

    def test_permission_false_needs_admin(self):
        runner = _ok_runner()
        markers = _Markers(secondary=_secondary_marker())
        result = _restorer(
            _SeqObserver([_state(_adapter(secondaries=[_sec(MANAGED_IP)]))]),
            runner,
            markers,
            has_permission=lambda: False,
        ).restore_managed(_request())
        self.assertEqual(result.status, STATUS_NEEDS_ADMIN)
        self.assertFalse(result.mutation_attempted)
        self.assertEqual(runner.calls, [])
        # marker not cleared
        self.assertIsNotNone(markers.secondary)

    def test_adapter_missing_hard_block(self):
        runner = _ok_runner()
        markers = _Markers(secondary=_secondary_marker())
        result = _restorer(_SeqObserver([_state()]), runner, markers).restore_managed(
            _request(selected_adapter_guid="{NOPE}")
        )
        self.assertEqual(result.status, STATUS_FAILED)
        self.assertIn("selected_adapter_not_found", result.blocked_reasons)
        self.assertEqual(runner.calls, [])

    def test_missing_guid_hard_block(self):
        runner = _ok_runner()
        markers = _Markers(secondary=_secondary_marker())
        result = _restorer(_SeqObserver([_state()]), runner, markers).restore_managed(
            _request(selected_adapter_guid=None)
        )
        self.assertEqual(result.status, STATUS_FAILED)
        self.assertIn("selected_adapter_guid_missing", result.blocked_reasons)
        self.assertEqual(runner.calls, [])

    def test_missing_confirmation_hard_block(self):
        runner = _ok_runner()
        markers = _Markers(secondary=_secondary_marker())
        result = _restorer(
            _SeqObserver([_state(_adapter(secondaries=[_sec(MANAGED_IP)]))]),
            runner,
            markers,
        ).restore_managed(_request(explicit_confirmation=False))
        self.assertEqual(result.status, STATUS_FAILED)
        self.assertIn("explicit_confirmation_required", result.blocked_reasons)
        self.assertEqual(runner.calls, [])

    def test_marker_guid_mismatch_not_managed(self):
        runner = _ok_runner()
        markers = _Markers(secondary=_secondary_marker(guid="{OTHER}"))
        result = _restorer(
            _SeqObserver([_state(_adapter(secondaries=[_sec(MANAGED_IP)]))]),
            runner,
            markers,
        ).restore_managed(_request())
        self.assertEqual(result.status, STATUS_NOT_MANAGED)
        self.assertEqual(runner.calls, [])
        self.assertIsNotNone(markers.secondary)

    def test_marker_interface_mismatch_not_managed(self):
        runner = _ok_runner()
        markers = _Markers(secondary=_secondary_marker(idx=99))
        result = _restorer(
            _SeqObserver([_state(_adapter(secondaries=[_sec(MANAGED_IP)]))]),
            runner,
            markers,
        ).restore_managed(_request())
        self.assertEqual(result.status, STATUS_NOT_MANAGED)
        self.assertEqual(runner.calls, [])


# ───────────────────────── managed secondary removal ───────────────────────


class TestSecondaryRemoval(unittest.TestCase):
    def test_remove_managed_secondary_success(self):
        runner = _ok_runner()
        markers = _Markers(secondary=_secondary_marker())
        pre = _state(_adapter(secondaries=[_sec(MANAGED_IP)]))
        post = _state(_adapter(secondaries=[]))
        result = _restorer(_SeqObserver([pre, post]), runner, markers).restore_managed(
            _request()
        )
        self.assertEqual(result.status, STATUS_REMOVED_SECONDARY)
        self.assertTrue(result.ok)
        self.assertTrue(result.secondary_remove_attempted)
        self.assertTrue(result.secondary_removed)
        self.assertTrue(result.managed_secondary_absent)
        self.assertEqual(result.commands_executed, [CMD_REMOVE_SECONDARY])
        # marker cleared after verified
        self.assertIsNone(markers.secondary)
        self.assertEqual(len(runner.calls), 1)
        self.assertIn("Remove-NetIPAddress", runner.calls[0][0])
        self.assertIn("ActiveStore", runner.calls[0][0])
        _no_forbidden(runner)

    def test_remove_verifies_primary_dhcp_route_unchanged(self):
        runner = _ok_runner()
        markers = _Markers(secondary=_secondary_marker())
        pre = _state(_adapter(secondaries=[_sec(MANAGED_IP)]))
        post = _state(_adapter(secondaries=[]))
        result = _restorer(_SeqObserver([pre, post]), runner, markers).restore_managed(
            _request()
        )
        self.assertTrue(result.primary_ipv4_unchanged)
        self.assertTrue(result.primary_prefix_unchanged)
        self.assertTrue(result.dhcp_unchanged)
        self.assertTrue(result.default_route_unchanged)
        self.assertTrue(result.adapter_identity_unchanged)

    def test_remove_preserves_user_existing_secondaries(self):
        user = _sec("192.168.5.50")
        runner = _ok_runner()
        markers = _Markers(secondary=_secondary_marker())
        pre = _state(_adapter(secondaries=[user, _sec(MANAGED_IP)]))
        post = _state(_adapter(secondaries=[user]))
        result = _restorer(_SeqObserver([pre, post]), runner, markers).restore_managed(
            _request()
        )
        self.assertEqual(result.status, STATUS_REMOVED_SECONDARY)
        self.assertTrue(result.user_existing_secondary_preserved)

    def test_already_absent_clears_marker_without_mutation(self):
        runner = _ok_runner()
        markers = _Markers(secondary=_secondary_marker())
        pre = _state(_adapter(secondaries=[]))  # managed IP not present
        result = _restorer(_SeqObserver([pre]), runner, markers).restore_managed(
            _request()
        )
        self.assertEqual(result.status, STATUS_REMOVED_SECONDARY)
        self.assertTrue(result.secondary_removed)
        self.assertFalse(result.secondary_remove_attempted)
        self.assertIn("managed_secondary_already_absent", result.warnings)
        self.assertEqual(runner.calls, [])
        self.assertIsNone(markers.secondary)

    def test_remove_command_failure_keeps_marker(self):
        runner = FakeCommandRunner()
        runner.set("Remove-NetIPAddress", CommandResult(1, "", "denied"))
        markers = _Markers(secondary=_secondary_marker())
        pre = _state(_adapter(secondaries=[_sec(MANAGED_IP)]))
        post = _state(_adapter(secondaries=[_sec(MANAGED_IP)]))  # still present
        result = _restorer(_SeqObserver([pre, post]), runner, markers).restore_managed(
            _request()
        )
        self.assertEqual(result.status, STATUS_FAILED)
        self.assertFalse(result.secondary_removed)
        self.assertIsNotNone(result.last_error)
        self.assertIsNotNone(markers.secondary)  # marker kept

    def test_remove_post_check_failure_keeps_marker(self):
        # command rc==0 but IP still present in post -> post-check failure
        runner = _ok_runner()
        markers = _Markers(secondary=_secondary_marker())
        pre = _state(_adapter(secondaries=[_sec(MANAGED_IP)]))
        post = _state(_adapter(secondaries=[_sec(MANAGED_IP)]))
        result = _restorer(_SeqObserver([pre, post]), runner, markers).restore_managed(
            _request()
        )
        self.assertEqual(result.status, STATUS_FAILED)
        self.assertFalse(result.secondary_removed)
        self.assertIsNotNone(markers.secondary)


# ───────────────────────── coexistence revert ──────────────────────────────


class TestCoexistenceRevert(unittest.TestCase):
    def test_coexistence_marker_absent_not_reverted(self):
        runner = _ok_runner()
        markers = _Markers(secondary=_secondary_marker())  # no coex marker
        pre = _state(_adapter(coexistence="enabled", secondaries=[_sec(MANAGED_IP)]))
        post = _state(_adapter(coexistence="enabled", secondaries=[]))
        result = _restorer(_SeqObserver([pre, post]), runner, markers).restore_managed(
            _request()
        )
        self.assertEqual(result.status, STATUS_REMOVED_SECONDARY)
        self.assertFalse(result.coexistence_revert_attempted)
        self.assertIn("coexistence_not_managed", result.warnings)
        # only the remove command ran
        self.assertEqual(result.commands_executed, [CMD_REMOVE_SECONDARY])

    def test_coexistence_marker_present_uses_per_interface_disable(self):
        runner = _ok_runner()
        markers = _Markers(
            secondary=_secondary_marker(), coexistence=_coexistence_marker()
        )
        pre = _state(_adapter(coexistence="enabled", secondaries=[_sec(MANAGED_IP)]))
        after_remove = _state(_adapter(coexistence="enabled", secondaries=[]))
        coex_base = _state(_adapter(coexistence="enabled", secondaries=[]))
        coex_post = _state(_adapter(coexistence="disabled", secondaries=[]))
        result = _restorer(
            _SeqObserver([pre, after_remove, coex_base, coex_post]),
            runner,
            markers,
        ).restore_managed(_request())
        self.assertEqual(result.status, STATUS_RESTORED)
        self.assertTrue(result.secondary_removed)
        self.assertTrue(result.coexistence_revert_attempted)
        self.assertTrue(result.coexistence_reverted)
        self.assertTrue(result.coexistence_expected_state_verified)
        self.assertEqual(
            result.commands_executed, [CMD_REMOVE_SECONDARY, CMD_REVERT_COEXISTENCE]
        )
        revert_args = runner.calls[-1][0]
        self.assertIn("set", revert_args)
        self.assertIn("interface", revert_args)
        self.assertIn("dhcpstaticipcoexistence=disabled", revert_args)
        self.assertIn("store=active", revert_args)
        self.assertIsNone(markers.coexistence)
        _no_forbidden(runner)

    def test_coexistence_revert_failure_reports_partial(self):
        runner = FakeCommandRunner()
        runner.set("Remove-NetIPAddress", CommandResult(0, "ok", ""))
        runner.set("dhcpstaticipcoexistence=disabled", CommandResult(1, "", "fail"))
        markers = _Markers(
            secondary=_secondary_marker(), coexistence=_coexistence_marker()
        )
        pre = _state(_adapter(coexistence="enabled", secondaries=[_sec(MANAGED_IP)]))
        after_remove = _state(_adapter(coexistence="enabled", secondaries=[]))
        coex_base = _state(_adapter(coexistence="enabled", secondaries=[]))
        coex_post = _state(_adapter(coexistence="enabled", secondaries=[]))  # still on
        result = _restorer(
            _SeqObserver([pre, after_remove, coex_base, coex_post]),
            runner,
            markers,
        ).restore_managed(_request())
        self.assertEqual(result.status, STATUS_PARTIAL)
        self.assertTrue(result.secondary_removed)
        self.assertFalse(result.coexistence_reverted)
        self.assertIsNone(markers.secondary)  # secondary still cleared
        self.assertIsNotNone(markers.coexistence)  # coex marker kept

    def test_coexistence_only_marker_reverts(self):
        runner = _ok_runner()
        markers = _Markers(coexistence=_coexistence_marker())  # no secondary marker
        pre = _state(_adapter(coexistence="enabled", secondaries=[]))
        coex_post = _state(_adapter(coexistence="disabled", secondaries=[]))
        result = _restorer(
            _SeqObserver([pre, pre, coex_post]), runner, markers
        ).restore_managed(_request())
        self.assertEqual(result.status, STATUS_RESTORED)
        self.assertTrue(result.coexistence_reverted)
        self.assertEqual(result.commands_executed, [CMD_REVERT_COEXISTENCE])
        self.assertIsNone(markers.coexistence)


# ───────────────────────── serialization ───────────────────────────────────


class TestSerialization(unittest.TestCase):
    def test_result_json_serializable(self):
        runner = _ok_runner()
        markers = _Markers(secondary=_secondary_marker())
        pre = _state(_adapter(secondaries=[_sec(MANAGED_IP)]))
        post = _state(_adapter(secondaries=[]))
        result = _restorer(_SeqObserver([pre, post]), runner, markers).restore_managed(
            _request()
        )
        json.dumps(result.to_dict())
        self.assertFalse(result.rollback_attempted)
        self.assertIn("will_not_perform_snapshot_full_rollback", result.will_not_do)


if __name__ == "__main__":
    unittest.main()
