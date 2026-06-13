# -*- coding: utf-8 -*-
"""Tests for backend.nic_applier — v0.5-C2 Advanced manual Add Secondary IP.

These tests never touch the real machine. Observed states are fakes and the
mutation command runner is a FakeCommandRunner.
"""
from __future__ import annotations

import json
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from backend.nic_applier import (
    CMD_ADD,
    CMD_ROLLBACK,
    AddSecondaryIpRequest,
    NicApplier,
    STATUS_ADDED,
    STATUS_FAILED,
    STATUS_NEEDS_ADMIN,
    STATUS_REJECTED,
    build_add_command,
    build_rollback_command,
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


GUID = "{AAAA1111-0000-0000-0000-000000000001}"


def _adapter(
    *,
    primary_ipv4="192.168.5.42",
    primary_prefix_length=24,
    dhcp_enabled=False,
    coexistence="enabled",
    secondaries=None,
    interface_index=12,
):
    return ObservedAdapterState(
        adapter_guid=GUID,
        adapter_alias="Ethernet",
        interface_index=interface_index,
        adapter_description="Test Ethernet",
        status="Up",
        dhcp_enabled=dhcp_enabled,
        primary_ipv4=primary_ipv4,
        primary_prefix_length=primary_prefix_length,
        existing_secondary_ipv4=list(secondaries or []),
        default_route=DefaultRouteInfo(
            gateway="192.168.5.1",
            interface_index=interface_index,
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


def _state(adapter=None):
    return ObservedNetworkState(
        adapters=[adapter if adapter is not None else _adapter()],
        observed_at=1234.5,
        diagnostics=["fixture"],
    )


class _SeqObserver:
    """Returns observed states from a queue; repeats last when exhausted."""

    def __init__(self, states):
        self._states = list(states)
        self.calls = 0

    def __call__(self):
        self.calls += 1
        if not self._states:
            raise AssertionError("observer called with no states left")
        if len(self._states) == 1:
            return self._states[0]
        return self._states.pop(0)


def _ok_runner():
    runner = FakeCommandRunner()
    runner.set("New-NetIPAddress", CommandResult(0, "ok", ""))
    runner.set("Remove-NetIPAddress", CommandResult(0, "removed", ""))
    return runner


def _added_secondary(ip="192.168.5.240", skip=True):
    return SecondaryIpv4Entry(
        ip_address=ip, prefix_length=24, skip_as_source=skip, source="ActiveStore"
    )


def _request(**overrides):
    base = dict(
        selected_adapter_guid=GUID,
        candidate_secondary_ipv4="192.168.5.240",
        candidate_prefix_length=24,
        explicit_confirmation=True,
        cross_subnet_override_enabled=False,
    )
    base.update(overrides)
    return AddSecondaryIpRequest(**base)


def _no_mutation_tokens(runner):
    """Assert forbidden mutation verbs never appear in any executed command."""
    forbidden = (
        "New-NetRoute",
        "Remove-NetRoute",
        "Set-Net",
        "Set-NetIPInterface",
        "Set-NetIPAddress",
        "netsh",
        "-Dhcp",
        "Set-NetAdapter",
    )
    for args, _timeout in runner.calls:
        flat = " ".join(args)
        for token in forbidden:
            assert token not in flat, f"forbidden token {token!r} in {flat!r}"


# ───────────────────────── rejection (pre-mutation) ────────────────────────


class TestAddRejections(unittest.TestCase):
    def test_rejects_without_explicit_confirmation(self):
        runner = _ok_runner()
        applier = NicApplier(observe=_SeqObserver([_state()]), runner=runner)
        result = applier.add_secondary_ip(_request(explicit_confirmation=False))
        self.assertEqual(result.status, STATUS_REJECTED)
        self.assertIn("explicit_confirmation_required", result.blocked_reasons)
        self.assertFalse(result.mutation_attempted)
        self.assertEqual(runner.calls, [])

    def test_rejects_missing_adapter_guid(self):
        runner = _ok_runner()
        applier = NicApplier(observe=_SeqObserver([_state()]), runner=runner)
        result = applier.add_secondary_ip(_request(selected_adapter_guid=None))
        self.assertEqual(result.status, STATUS_REJECTED)
        self.assertIn("selected_adapter_guid_missing", result.blocked_reasons)
        self.assertFalse(result.mutation_attempted)
        self.assertEqual(runner.calls, [])

    def test_rejects_cross_subnet_override_request(self):
        runner = _ok_runner()
        applier = NicApplier(observe=_SeqObserver([_state()]), runner=runner)
        result = applier.add_secondary_ip(
            _request(cross_subnet_override_enabled=True)
        )
        self.assertEqual(result.status, STATUS_REJECTED)
        self.assertIn(
            "cross_subnet_override_not_supported_in_c2", result.blocked_reasons
        )
        self.assertEqual(runner.calls, [])

    def test_rejects_cross_subnet_candidate(self):
        runner = _ok_runner()
        applier = NicApplier(observe=_SeqObserver([_state()]), runner=runner)
        result = applier.add_secondary_ip(
            _request(candidate_secondary_ipv4="10.20.30.40")
        )
        self.assertEqual(result.status, STATUS_REJECTED)
        self.assertIn("cross_subnet_locked", result.blocked_reasons)
        self.assertFalse(result.mutation_attempted)
        self.assertEqual(runner.calls, [])

    def test_rejects_adapter_not_found(self):
        runner = _ok_runner()
        applier = NicApplier(observe=_SeqObserver([_state()]), runner=runner)
        result = applier.add_secondary_ip(
            _request(selected_adapter_guid="{NOT-AN-ADAPTER}")
        )
        self.assertEqual(result.status, STATUS_REJECTED)
        self.assertIn("selected_adapter_not_found", result.blocked_reasons)
        self.assertEqual(runner.calls, [])

    def test_rejects_existing_secondary_ip(self):
        adapter = _adapter(secondaries=[_added_secondary("192.168.5.240")])
        runner = _ok_runner()
        applier = NicApplier(
            observe=_SeqObserver([_state(adapter)]), runner=runner
        )
        result = applier.add_secondary_ip(_request())
        self.assertEqual(result.status, STATUS_REJECTED)
        self.assertIn(
            "candidate_already_exists_as_secondary", result.blocked_reasons
        )
        self.assertEqual(runner.calls, [])

    def test_rejects_primary_conflict(self):
        runner = _ok_runner()
        applier = NicApplier(observe=_SeqObserver([_state()]), runner=runner)
        result = applier.add_secondary_ip(
            _request(candidate_secondary_ipv4="192.168.5.42")
        )
        self.assertEqual(result.status, STATUS_REJECTED)
        self.assertIn(
            "candidate_conflicts_with_primary_ipv4", result.blocked_reasons
        )
        self.assertEqual(runner.calls, [])

    def test_rejects_when_coexistence_change_required(self):
        # DHCP enabled + coexistence disabled => would_enable_coexistence
        adapter = _adapter(dhcp_enabled=True, coexistence="disabled")
        runner = _ok_runner()
        applier = NicApplier(
            observe=_SeqObserver([_state(adapter)]), runner=runner
        )
        result = applier.add_secondary_ip(_request())
        self.assertEqual(result.status, STATUS_REJECTED)
        self.assertIn(
            "coexistence_change_required_but_not_supported_in_c2",
            result.blocked_reasons,
        )
        self.assertEqual(runner.calls, [])

    def test_rejects_when_coexistence_unknown(self):
        adapter = _adapter(dhcp_enabled=True, coexistence="unknown")
        runner = _ok_runner()
        applier = NicApplier(
            observe=_SeqObserver([_state(adapter)]), runner=runner
        )
        result = applier.add_secondary_ip(_request())
        self.assertEqual(result.status, STATUS_REJECTED)
        self.assertIn(
            "coexistence_state_unknown_not_supported_in_c2",
            result.blocked_reasons,
        )
        self.assertEqual(runner.calls, [])


# ───────────────────────── needs_admin ─────────────────────────────────────


class TestNeedsAdmin(unittest.TestCase):
    def test_no_permission_returns_needs_admin_without_mutation(self):
        runner = _ok_runner()
        applier = NicApplier(
            observe=_SeqObserver([_state()]),
            runner=runner,
            has_permission=lambda: False,
        )
        result = applier.add_secondary_ip(_request())
        self.assertEqual(result.status, STATUS_NEEDS_ADMIN)
        self.assertTrue(result.needs_admin)
        self.assertFalse(result.mutation_attempted)
        self.assertEqual(runner.calls, [])

    def test_permission_probe_raising_degrades_to_needs_admin(self):
        runner = _ok_runner()

        def _boom():
            raise RuntimeError("probe failed")

        applier = NicApplier(
            observe=_SeqObserver([_state()]),
            runner=runner,
            has_permission=_boom,
        )
        result = applier.add_secondary_ip(_request())
        self.assertEqual(result.status, STATUS_NEEDS_ADMIN)
        self.assertTrue(result.needs_admin)
        self.assertFalse(result.mutation_attempted)
        self.assertEqual(result.commands_executed, [])
        self.assertEqual(runner.calls, [])

    def test_permission_true_proceeds_to_mutation(self):
        runner = _ok_runner()
        pre = _state()
        post = _state(_adapter(secondaries=[_added_secondary("192.168.5.240", skip=True)]))
        applier = NicApplier(
            observe=_SeqObserver([pre, post]),
            runner=runner,
            has_permission=lambda: True,
        )
        result = applier.add_secondary_ip(_request())
        self.assertEqual(result.status, STATUS_ADDED)
        self.assertTrue(result.mutation_attempted)
        self.assertEqual(result.commands_executed, [CMD_ADD])
        self.assertEqual(len(runner.calls), 1)


# ───────────────────────── success ─────────────────────────────────────────


class TestAddSuccess(unittest.TestCase):
    def setUp(self):
        self.pre = _state()  # no candidate yet
        self.post = _state(
            _adapter(secondaries=[_added_secondary("192.168.5.240", skip=True)])
        )

    def test_success_calls_only_allowed_add_command(self):
        runner = _ok_runner()
        applier = NicApplier(
            observe=_SeqObserver([self.pre, self.post]),
            runner=runner,
            has_permission=lambda: True,
        )
        result = applier.add_secondary_ip(_request())
        self.assertEqual(result.status, STATUS_ADDED)
        self.assertEqual(result.commands_executed, [CMD_ADD])
        self.assertFalse(result.rollback_attempted)
        # exactly one mutation command, and it was New-NetIPAddress
        self.assertEqual(len(runner.calls), 1)
        add_args = runner.calls[0][0]
        self.assertIn("New-NetIPAddress", add_args)
        self.assertIn("-SkipAsSource", add_args)
        self.assertIn("$true", add_args)
        self.assertIn("-PolicyStore", add_args)
        self.assertIn("ActiveStore", add_args)
        _no_mutation_tokens(runner)

    def test_success_verifies_post_state_includes_candidate(self):
        runner = _ok_runner()
        applier = NicApplier(
            observe=_SeqObserver([self.pre, self.post]),
            runner=runner,
            has_permission=lambda: True,
        )
        result = applier.add_secondary_ip(_request())
        self.assertTrue(result.candidate_present)
        self.assertIsNotNone(result.post_state)
        ips = {
            e["ip_address"]
            for e in result.post_state["existing_secondary_ipv4"]
        }
        self.assertIn("192.168.5.240", ips)

    def test_success_verifies_skip_as_source_true(self):
        runner = _ok_runner()
        applier = NicApplier(
            observe=_SeqObserver([self.pre, self.post]),
            runner=runner,
            has_permission=lambda: True,
        )
        result = applier.add_secondary_ip(_request())
        self.assertTrue(result.skip_as_source_verified)

    def test_success_verifies_primary_unchanged(self):
        runner = _ok_runner()
        applier = NicApplier(
            observe=_SeqObserver([self.pre, self.post]),
            runner=runner,
            has_permission=lambda: True,
        )
        result = applier.add_secondary_ip(_request())
        self.assertTrue(result.primary_ipv4_unchanged)
        self.assertTrue(result.primary_prefix_unchanged)

    def test_success_verifies_dhcp_unchanged(self):
        runner = _ok_runner()
        applier = NicApplier(
            observe=_SeqObserver([self.pre, self.post]),
            runner=runner,
            has_permission=lambda: True,
        )
        result = applier.add_secondary_ip(_request())
        self.assertTrue(result.dhcp_unchanged)

    def test_success_verifies_default_route_unchanged(self):
        runner = _ok_runner()
        applier = NicApplier(
            observe=_SeqObserver([self.pre, self.post]),
            runner=runner,
            has_permission=lambda: True,
        )
        result = applier.add_secondary_ip(_request())
        self.assertTrue(result.default_route_unchanged)
        self.assertTrue(result.adapter_identity_unchanged)
        self.assertTrue(result.coexistence_unchanged)

    def test_success_includes_managed_marker_and_restore_note(self):
        runner = _ok_runner()
        applier = NicApplier(
            observe=_SeqObserver([self.pre, self.post]),
            runner=runner,
            has_permission=lambda: True,
        )
        result = applier.add_secondary_ip(_request())
        self.assertIsNotNone(result.managed_state_marker)
        self.assertEqual(
            result.managed_state_marker["ip_address"], "192.168.5.240"
        )
        self.assertIn("restore is not implemented", result.restore_not_implemented_note)

    def test_success_preserves_existing_user_secondary(self):
        user_secondary = _added_secondary("192.168.5.99", skip=True)
        pre = _state(_adapter(secondaries=[user_secondary]))
        post = _state(
            _adapter(
                secondaries=[
                    user_secondary,
                    _added_secondary("192.168.5.240", skip=True),
                ]
            )
        )
        runner = _ok_runner()
        applier = NicApplier(
            observe=_SeqObserver([pre, post]),
            runner=runner,
            has_permission=lambda: True,
        )
        result = applier.add_secondary_ip(_request())
        self.assertEqual(result.status, STATUS_ADDED)
        self.assertTrue(result.existing_secondary_preserved)

    def test_result_is_json_serializable(self):
        runner = _ok_runner()
        applier = NicApplier(
            observe=_SeqObserver([self.pre, self.post]),
            runner=runner,
            has_permission=lambda: True,
        )
        result = applier.add_secondary_ip(_request())
        # must not raise
        json.dumps(result.to_dict())


# ───────────────────────── post-check failure + rollback ───────────────────


class TestPostCheckFailureRollback(unittest.TestCase):
    def test_primary_changed_triggers_rollback(self):
        pre = _state()
        # post: primary IPv4 changed (must trigger rollback), candidate present
        bad_post = _state(
            _adapter(
                primary_ipv4="192.168.5.7",
                secondaries=[_added_secondary("192.168.5.240", skip=True)],
            )
        )
        # rollback-verify observe: candidate gone
        rollback_state = _state(_adapter(primary_ipv4="192.168.5.7"))
        runner = _ok_runner()
        applier = NicApplier(
            observe=_SeqObserver([pre, bad_post, rollback_state]),
            runner=runner,
            has_permission=lambda: True,
        )
        result = applier.add_secondary_ip(_request())
        self.assertEqual(result.status, STATUS_FAILED)
        self.assertTrue(result.rollback_attempted)
        self.assertTrue(result.rollback_succeeded)
        self.assertEqual(result.commands_executed, [CMD_ADD, CMD_ROLLBACK])
        self.assertIn("primary_ipv4_changed", result.last_error)
        _no_mutation_tokens(runner)

    def test_skip_as_source_false_triggers_rollback(self):
        pre = _state()
        bad_post = _state(
            _adapter(secondaries=[_added_secondary("192.168.5.240", skip=False)])
        )
        rollback_state = _state(_adapter())
        runner = _ok_runner()
        applier = NicApplier(
            observe=_SeqObserver([pre, bad_post, rollback_state]),
            runner=runner,
            has_permission=lambda: True,
        )
        result = applier.add_secondary_ip(_request())
        self.assertEqual(result.status, STATUS_FAILED)
        self.assertTrue(result.rollback_attempted)
        self.assertTrue(result.rollback_succeeded)

    def test_rollback_failure_is_reported_without_broad_restore(self):
        pre = _state()
        bad_post = _state(
            _adapter(
                primary_ipv4="192.168.5.7",
                secondaries=[_added_secondary("192.168.5.240", skip=True)],
            )
        )
        # rollback-verify observe: candidate STILL present -> rollback failed
        rollback_state = _state(
            _adapter(
                primary_ipv4="192.168.5.7",
                secondaries=[_added_secondary("192.168.5.240", skip=True)],
            )
        )
        runner = FakeCommandRunner()
        runner.set("New-NetIPAddress", CommandResult(0, "ok", ""))
        runner.set(
            "Remove-NetIPAddress", CommandResult(1, "", "remove failed")
        )
        applier = NicApplier(
            observe=_SeqObserver([pre, bad_post, rollback_state]),
            runner=runner,
            has_permission=lambda: True,
        )
        result = applier.add_secondary_ip(_request())
        self.assertEqual(result.status, STATUS_FAILED)
        self.assertTrue(result.rollback_attempted)
        self.assertFalse(result.rollback_succeeded)
        self.assertTrue(result.errors)
        self.assertTrue(any("rollback_failed" in e for e in result.errors))
        # only add + the single targeted rollback command were attempted
        self.assertEqual(result.commands_executed, [CMD_ADD, CMD_ROLLBACK])
        # rollback targeted ONLY the just-added IP
        rollback_args = runner.calls[-1][0]
        self.assertIn("Remove-NetIPAddress", rollback_args)
        self.assertIn("192.168.5.240", rollback_args)
        _no_mutation_tokens(runner)


# ───────────────────────── add command failure ─────────────────────────────


class TestAddCommandFailure(unittest.TestCase):
    def test_clean_add_failure_no_rollback(self):
        pre = _state()
        # post still has no candidate -> nothing was mutated
        post = _state()
        runner = FakeCommandRunner()
        runner.set("New-NetIPAddress", CommandResult(1, "", "boom"))
        applier = NicApplier(
            observe=_SeqObserver([pre, post]),
            runner=runner,
            has_permission=lambda: True,
        )
        result = applier.add_secondary_ip(_request())
        self.assertEqual(result.status, STATUS_FAILED)
        self.assertFalse(result.rollback_attempted)
        self.assertEqual(result.commands_executed, [CMD_ADD])
        self.assertIn("add_command_failed", result.last_error)
        _no_mutation_tokens(runner)


# ───────────────────────── command template safety ─────────────────────────


class TestCommandTemplates(unittest.TestCase):
    def test_add_command_is_fixed_argv_with_validated_values(self):
        cmd = build_add_command(12, "192.168.5.240", 24)
        self.assertEqual(cmd[0], "powershell")
        self.assertIn("New-NetIPAddress", cmd)
        self.assertIn("-InterfaceIndex", cmd)
        self.assertIn("12", cmd)
        self.assertIn("-IPAddress", cmd)
        self.assertIn("192.168.5.240", cmd)
        self.assertIn("-SkipAsSource", cmd)
        self.assertIn("$true", cmd)
        self.assertIn("ActiveStore", cmd)
        # no route / Set / DHCP mutation tokens
        flat = " ".join(cmd)
        for token in ("New-NetRoute", "Remove-NetRoute", "Set-Net", "netsh"):
            self.assertNotIn(token, flat)

    def test_rollback_command_targets_single_ip(self):
        cmd = build_rollback_command(12, "192.168.5.240")
        self.assertIn("Remove-NetIPAddress", cmd)
        self.assertIn("192.168.5.240", cmd)
        self.assertIn("ActiveStore", cmd)
        flat = " ".join(cmd)
        for token in ("New-NetRoute", "Remove-NetRoute", "Set-Net", "netsh"):
            self.assertNotIn(token, flat)


if __name__ == "__main__":
    unittest.main()
