# -*- coding: utf-8 -*-
"""Tests for backend.nic_coexistence — v0.5-C2.6 controlled enable coexistence.

Never touches the real machine: observed states are fakes and the mutation
command runner is a FakeCommandRunner.
"""
from __future__ import annotations

import json
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from backend.nic_coexistence import (
    CMD_ENABLE,
    CMD_ROLLBACK,
    CoexistenceEnabler,
    EnableCoexistenceRequest,
    STATUS_ALREADY_ENABLED,
    STATUS_ENABLED,
    STATUS_FAILED,
    STATUS_NEEDS_ADMIN,
    STATUS_REJECTED,
    build_enable_command,
    build_rollback_command,
    default_permission_checker,
    has_windows_admin_rights,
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


def _adapter(*, coexistence="disabled", primary_ipv4="192.168.5.9",
             primary_prefix_length=24, dhcp_enabled=True,
             secondaries=None, interface_index=19):
    return ObservedAdapterState(
        adapter_guid=GUID,
        adapter_alias="以太网",
        interface_index=interface_index,
        adapter_description="Realtek Ethernet",
        status="Up",
        dhcp_enabled=dhcp_enabled,
        primary_ipv4=primary_ipv4,
        primary_prefix_length=primary_prefix_length,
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
    runner.set("dhcpstaticipcoexistence=enabled", CommandResult(0, "ok", ""))
    runner.set("dhcpstaticipcoexistence=disabled", CommandResult(0, "ok", ""))
    return runner


def _secondary(ip="192.168.5.240"):
    return SecondaryIpv4Entry(
        ip_address=ip, prefix_length=24, skip_as_source=True, source="ActiveStore"
    )


def _request(**overrides):
    base = dict(selected_adapter_guid=GUID, explicit_confirmation=True)
    base.update(overrides)
    return EnableCoexistenceRequest(**base)


def _no_forbidden_commands(runner):
    forbidden = (
        "New-NetIPAddress",
        "Remove-NetIPAddress",
        "Set-NetIPAddress",
        "Set-NetIPInterface",
        "Set-NetAdapter",
        "New-NetRoute",
        "Remove-NetRoute",
        "set global",
        "-Dhcp",
    )
    for args, _t in runner.calls:
        flat = " ".join(args)
        for token in forbidden:
            assert token not in flat, f"forbidden token {token!r} in {flat!r}"
        # every mutation command must be the coexistence set-interface command
        assert "set interface" in flat and "dhcpstaticipcoexistence=" in flat, (
            f"unexpected mutation command: {flat!r}"
        )


# ───────────────────────── rejections (no mutation) ────────────────────────


class TestEnableRejections(unittest.TestCase):
    def test_rejects_missing_adapter_guid(self):
        runner = _ok_runner()
        enabler = CoexistenceEnabler(_SeqObserver([_state()]), runner)
        result = enabler.enable(_request(selected_adapter_guid=None))
        self.assertEqual(result.status, STATUS_REJECTED)
        self.assertIn("selected_adapter_guid_missing", result.blocked_reasons)
        self.assertFalse(result.mutation_attempted)
        self.assertEqual(runner.calls, [])

    def test_rejects_adapter_not_found(self):
        runner = _ok_runner()
        enabler = CoexistenceEnabler(_SeqObserver([_state()]), runner)
        result = enabler.enable(_request(selected_adapter_guid="{NOPE}"))
        self.assertEqual(result.status, STATUS_REJECTED)
        self.assertIn("selected_adapter_not_found", result.blocked_reasons)
        self.assertEqual(runner.calls, [])

    def test_rejects_missing_primary_ipv4(self):
        runner = _ok_runner()
        adapter = _adapter(primary_ipv4=None)
        enabler = CoexistenceEnabler(_SeqObserver([_state(adapter)]), runner)
        result = enabler.enable(_request())
        self.assertEqual(result.status, STATUS_REJECTED)
        self.assertIn("primary_ipv4_missing", result.blocked_reasons)
        self.assertEqual(runner.calls, [])

    def test_rejects_unknown_state(self):
        runner = _ok_runner()
        adapter = _adapter(coexistence="unknown")
        enabler = CoexistenceEnabler(_SeqObserver([_state(adapter)]), runner)
        result = enabler.enable(_request())
        self.assertEqual(result.status, STATUS_REJECTED)
        self.assertIn("coexistence_state_unknown", result.blocked_reasons)
        self.assertFalse(result.mutation_attempted)
        self.assertEqual(runner.calls, [])

    def test_disabled_requires_explicit_confirmation(self):
        runner = _ok_runner()
        enabler = CoexistenceEnabler(_SeqObserver([_state()]), runner)
        result = enabler.enable(_request(explicit_confirmation=False))
        self.assertEqual(result.status, STATUS_REJECTED)
        self.assertIn("explicit_confirmation_required", result.blocked_reasons)
        self.assertEqual(runner.calls, [])

    def test_rejects_expected_state_mismatch(self):
        runner = _ok_runner()
        enabler = CoexistenceEnabler(_SeqObserver([_state()]), runner)
        result = enabler.enable(_request(expected_current_state="enabled"))
        self.assertEqual(result.status, STATUS_REJECTED)
        self.assertIn("current_state_mismatch", result.blocked_reasons)
        self.assertEqual(runner.calls, [])

    def test_rejects_expected_interface_mismatch(self):
        runner = _ok_runner()
        enabler = CoexistenceEnabler(_SeqObserver([_state()]), runner)
        result = enabler.enable(_request(expected_interface_index=999))
        self.assertEqual(result.status, STATUS_REJECTED)
        self.assertIn("interface_index_mismatch", result.blocked_reasons)
        self.assertEqual(runner.calls, [])


# ───────────────────────── no-op already enabled ───────────────────────────


class TestAlreadyEnabled(unittest.TestCase):
    def test_enabled_returns_already_enabled_without_mutation(self):
        runner = _ok_runner()
        adapter = _adapter(coexistence="enabled")
        enabler = CoexistenceEnabler(_SeqObserver([_state(adapter)]), runner)
        # even without confirmation it is a safe no-op
        result = enabler.enable(_request(explicit_confirmation=False))
        self.assertEqual(result.status, STATUS_ALREADY_ENABLED)
        self.assertTrue(result.ok)
        self.assertFalse(result.changed)
        self.assertFalse(result.mutation_attempted)
        self.assertEqual(runner.calls, [])


# ───────────────────────── needs_admin ─────────────────────────────────────


class TestNeedsAdmin(unittest.TestCase):
    def test_no_permission_returns_needs_admin_without_mutation(self):
        runner = _ok_runner()
        enabler = CoexistenceEnabler(
            _SeqObserver([_state()]), runner, has_permission=lambda: False
        )
        result = enabler.enable(_request())
        self.assertEqual(result.status, STATUS_NEEDS_ADMIN)
        self.assertTrue(result.needs_admin)
        self.assertFalse(result.mutation_attempted)
        self.assertEqual(runner.calls, [])

    def test_permission_probe_raises_degrades_to_needs_admin(self):
        runner = _ok_runner()

        def _boom():
            raise RuntimeError("probe failed")

        enabler = CoexistenceEnabler(
            _SeqObserver([_state()]), runner, has_permission=_boom
        )
        result = enabler.enable(_request())
        self.assertEqual(result.status, STATUS_NEEDS_ADMIN)
        self.assertTrue(result.needs_admin)
        self.assertFalse(result.mutation_attempted)
        self.assertEqual(runner.calls, [])

    def test_permission_true_allows_mutation(self):
        runner = _ok_runner()
        enabler = CoexistenceEnabler(
            _SeqObserver([
                _state(_adapter(coexistence="disabled")),
                _state(_adapter(coexistence="enabled")),
            ]),
            runner,
            has_permission=lambda: True,
        )
        result = enabler.enable(_request())
        self.assertEqual(result.status, STATUS_ENABLED)
        self.assertTrue(result.mutation_attempted)
        self.assertEqual(result.commands_executed, [CMD_ENABLE])


class TestWindowsAdminDetection(unittest.TestCase):
    def test_non_windows_is_false(self):
        self.assertFalse(
            has_windows_admin_rights(
                platform="linux", token_probe=lambda: True
            )
        )

    def test_elevated_admin_detected_true(self):
        self.assertTrue(
            has_windows_admin_rights(
                platform="win32", token_probe=lambda: True
            )
        )

    def test_non_admin_detected_false(self):
        self.assertFalse(
            has_windows_admin_rights(
                platform="win32",
                token_probe=lambda: False,
                fallback_probe=lambda: False,
            )
        )

    def test_token_probe_failure_falls_back(self):
        def _boom():
            raise OSError("winapi failed")

        self.assertTrue(
            has_windows_admin_rights(
                platform="win32",
                token_probe=_boom,
                fallback_probe=lambda: True,
            )
        )

    def test_all_probes_fail_returns_false_safely(self):
        def _boom():
            raise OSError("winapi failed")

        self.assertFalse(
            has_windows_admin_rights(
                platform="win32", token_probe=_boom, fallback_probe=_boom
            )
        )

    def test_default_permission_checker_is_callable_and_safe(self):
        checker = default_permission_checker()
        # Must return a bool without raising on the current platform.
        self.assertIsInstance(checker(), bool)


# ───────────────────────── success ─────────────────────────────────────────


class TestEnableSuccess(unittest.TestCase):
    def setUp(self):
        self.pre = _state(_adapter(coexistence="disabled"))
        self.post = _state(_adapter(coexistence="enabled"))

    def _enabler(self, runner=None):
        return CoexistenceEnabler(
            _SeqObserver([self.pre, self.post]),
            runner or _ok_runner(),
            has_permission=lambda: True,
        )

    def test_success_runs_only_allowed_enable_command(self):
        runner = _ok_runner()
        result = self._enabler(runner).enable(_request())
        self.assertEqual(result.status, STATUS_ENABLED)
        self.assertTrue(result.ok)
        self.assertTrue(result.changed)
        self.assertEqual(result.commands_executed, [CMD_ENABLE])
        self.assertEqual(len(runner.calls), 1)
        enable_args = runner.calls[0][0]
        self.assertIn("set", enable_args)
        self.assertIn("interface", enable_args)
        self.assertIn("dhcpstaticipcoexistence=enabled", enable_args)
        self.assertIn("store=active", enable_args)
        _no_forbidden_commands(runner)

    def test_command_argv_is_fixed_and_index_only(self):
        cmd = build_enable_command(19)
        self.assertEqual(cmd[:5], ["netsh", "interface", "ipv4", "set", "interface"])
        self.assertIn("interface=19", cmd)
        self.assertIn("dhcpstaticipcoexistence=enabled", cmd)
        # adapter alias (Chinese) must never appear
        self.assertNotIn("以太网", " ".join(cmd))

    def test_success_post_check_coexistence_enabled(self):
        result = self._enabler().enable(_request())
        self.assertTrue(result.coexistence_enabled)
        self.assertEqual(result.coexistence_state, "enabled")

    def test_success_post_check_primary_and_prefix_unchanged(self):
        result = self._enabler().enable(_request())
        self.assertTrue(result.primary_ipv4_unchanged)
        self.assertTrue(result.primary_prefix_unchanged)

    def test_success_post_check_dhcp_unchanged(self):
        result = self._enabler().enable(_request())
        self.assertTrue(result.dhcp_unchanged)

    def test_success_post_check_default_route_unchanged(self):
        result = self._enabler().enable(_request())
        self.assertTrue(result.default_route_unchanged)
        self.assertTrue(result.adapter_identity_unchanged)

    def test_success_post_check_existing_secondary_unchanged(self):
        sec = _secondary("192.168.5.222")
        pre = _state(_adapter(coexistence="disabled", secondaries=[sec]))
        post = _state(_adapter(coexistence="enabled", secondaries=[sec]))
        enabler = CoexistenceEnabler(
            _SeqObserver([pre, post]), _ok_runner(), has_permission=lambda: True
        )
        result = enabler.enable(_request())
        self.assertEqual(result.status, STATUS_ENABLED)
        self.assertTrue(result.existing_secondary_unchanged)

    def test_success_records_managed_marker(self):
        result = self._enabler().enable(_request())
        self.assertIsNotNone(result.managed_state_marker)
        self.assertTrue(result.managed_state_marker["coexistence_changed_by_us"])
        self.assertEqual(
            result.managed_state_marker["coexistence_revert_to"], "disabled"
        )
        self.assertEqual(result.managed_state_marker["command_scope"], "per_interface")
        self.assertIn("Restore is not implemented", result.restore_not_implemented_note)

    def test_result_json_serializable(self):
        result = self._enabler().enable(_request())
        json.dumps(result.to_dict())


# ───────────────────────── post-check failure + rollback ───────────────────


class TestPostCheckFailureRollback(unittest.TestCase):
    def test_primary_changed_triggers_rollback(self):
        pre = _state(_adapter(coexistence="disabled"))
        bad_post = _state(
            _adapter(coexistence="enabled", primary_ipv4="192.168.5.99")
        )
        rollback_state = _state(_adapter(coexistence="disabled"))
        runner = _ok_runner()
        enabler = CoexistenceEnabler(
            _SeqObserver([pre, bad_post, rollback_state]),
            runner,
            has_permission=lambda: True,
        )
        result = enabler.enable(_request())
        self.assertEqual(result.status, STATUS_FAILED)
        self.assertTrue(result.rollback_attempted)
        self.assertTrue(result.rollback_succeeded)
        self.assertEqual(result.commands_executed, [CMD_ENABLE, CMD_ROLLBACK])
        self.assertIn("primary_ipv4_changed", result.last_error)
        _no_forbidden_commands(runner)

    def test_existing_secondary_changed_triggers_rollback(self):
        pre = _state(_adapter(coexistence="disabled", secondaries=[_secondary("192.168.5.5")]))
        bad_post = _state(_adapter(coexistence="enabled", secondaries=[]))
        rollback_state = _state(_adapter(coexistence="disabled", secondaries=[_secondary("192.168.5.5")]))
        runner = _ok_runner()
        enabler = CoexistenceEnabler(
            _SeqObserver([pre, bad_post, rollback_state]),
            runner,
            has_permission=lambda: True,
        )
        result = enabler.enable(_request())
        self.assertEqual(result.status, STATUS_FAILED)
        self.assertTrue(result.rollback_attempted)
        self.assertTrue(result.rollback_succeeded)

    def test_rollback_failure_reported_with_manual_warning(self):
        pre = _state(_adapter(coexistence="disabled"))
        bad_post = _state(_adapter(coexistence="enabled", primary_ipv4="192.168.5.99"))
        # rollback verify: coexistence still enabled -> rollback failed
        rb_state = _state(_adapter(coexistence="enabled", primary_ipv4="192.168.5.99"))
        runner = FakeCommandRunner()
        runner.set("dhcpstaticipcoexistence=enabled", CommandResult(0, "ok", ""))
        runner.set("dhcpstaticipcoexistence=disabled", CommandResult(1, "", "fail"))
        enabler = CoexistenceEnabler(
            _SeqObserver([pre, bad_post, rb_state]),
            runner,
            has_permission=lambda: True,
        )
        result = enabler.enable(_request())
        self.assertEqual(result.status, STATUS_FAILED)
        self.assertTrue(result.rollback_attempted)
        self.assertFalse(result.rollback_succeeded)
        self.assertIsNotNone(result.manual_warning)
        self.assertTrue(any("rollback_failed" in e for e in result.errors))
        self.assertEqual(result.commands_executed, [CMD_ENABLE, CMD_ROLLBACK])
        rollback_args = runner.calls[-1][0]
        self.assertIn("dhcpstaticipcoexistence=disabled", rollback_args)
        _no_forbidden_commands(runner)


# ───────────────────────── enable command failure ──────────────────────────


class TestEnableCommandFailure(unittest.TestCase):
    def test_clean_enable_failure_no_rollback(self):
        pre = _state(_adapter(coexistence="disabled"))
        post = _state(_adapter(coexistence="disabled"))  # unchanged
        runner = FakeCommandRunner()
        runner.set("dhcpstaticipcoexistence=enabled", CommandResult(1, "", "denied"))
        enabler = CoexistenceEnabler(
            _SeqObserver([pre, post]), runner, has_permission=lambda: True
        )
        result = enabler.enable(_request())
        self.assertEqual(result.status, STATUS_FAILED)
        self.assertFalse(result.rollback_attempted)
        self.assertEqual(result.commands_executed, [CMD_ENABLE])
        self.assertIn("enable_command_failed", result.last_error)


# ───────────────────────── command template safety ─────────────────────────


class TestCommandTemplates(unittest.TestCase):
    def test_enable_and_rollback_have_no_forbidden_tokens(self):
        for cmd in (build_enable_command(19), build_rollback_command(19)):
            flat = " ".join(cmd)
            for token in (
                "New-NetIPAddress",
                "Remove-NetIPAddress",
                "Set-NetIPAddress",
                "Set-NetIPInterface",
                "New-NetRoute",
                "Remove-NetRoute",
                "set global",
            ):
                self.assertNotIn(token, flat)
            self.assertIn("set interface", flat)


if __name__ == "__main__":
    unittest.main()
