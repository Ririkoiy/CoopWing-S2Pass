# -*- coding: utf-8 -*-
"""Tests for backend.nic_detector — all mock-based (FakeCommandRunner).

These tests never touch real network state. They assert read-only behavior:
no Set-* / New-* / Remove-* / netsh set commands are ever issued, fields
degrade to unknown/null/empty on missing data, and local pure computation
(network address, directed broadcast, same-subnet) is correct.
"""

import json as _json
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from backend.nic_detector import (
    BroadcastCandidates,
    CommandResult,
    DefaultRouteInfo,
    FakeCommandRunner,
    NicDetector,
    ObservedAdapterState,
    ObservedNetworkState,
    SecondaryIpv4Entry,
    _parse_coexistence_detail,
    compute_directed_broadcast,
    compute_network_address,
    decode_command_output,
    is_same_subnet,
)


# ── mock command output fixtures ────────────────────────────────────────────

_ADAPTERS_TWO = _json.dumps([
    {
        "adapter_alias": "Ethernet",
        "interface_index": 12,
        "adapter_description": "Intel(R) Ethernet Connection",
        "status": "Up",
        "adapter_guid": "{AAAA1111-0000-0000-0000-000000000001}",
    },
    {
        "adapter_alias": "Wi-Fi",
        "interface_index": 18,
        "adapter_description": "Intel(R) Wireless-AC",
        "status": "Disconnected",
        "adapter_guid": "{BBBB2222-0000-0000-0000-000000000002}",
    },
])

_ADAPTERS_SINGLE = _json.dumps({
    "adapter_alias": "Ethernet",
    "interface_index": 12,
    "adapter_description": "Intel(R) Ethernet Connection",
    "status": "Up",
    "adapter_guid": "{AAAA1111-0000-0000-0000-000000000001}",
})

# Two adapters: index 12 has a primary + a secondary (SkipAsSource), index 18 one IP.
_IPADDRS_MULTI = _json.dumps([
    {
        "interface_index": 12,
        "ip_address": "192.168.1.50",
        "prefix_length": 24,
        "skip_as_source": False,
        "address_state": "Preferred",
        "source": "ActiveStore",
    },
    {
        "interface_index": 12,
        "ip_address": "192.168.1.233",
        "prefix_length": 24,
        "skip_as_source": True,
        "address_state": "Preferred",
        "source": "ActiveStore",
    },
    {
        "interface_index": 18,
        "ip_address": "10.0.0.5",
        "prefix_length": 8,
        "skip_as_source": False,
        "address_state": "Preferred",
        "source": "ActiveStore",
    },
])

_IPINTERFACES = _json.dumps([
    {"interface_index": 12, "dhcp": "Enabled"},
    {"interface_index": 18, "dhcp": "Disabled"},
])

_DEFAULT_ROUTES = _json.dumps([
    {
        "interface_index": 12,
        "gateway": "192.168.1.1",
        "route_metric": 0,
        "interface_metric": 25,
    },
])

_NETSH_GLOBAL_ENABLED = (
    "Querying active state...\r\n\r\n"
    "General Global Parameters\r\n"
    "----------------------------------------------------------------------\r\n"
    "Default Minimum Receive Window Size : 65535\r\n"
    "DHCP Static IP Coexistence          : enabled\r\n"
)

_NETSH_GLOBAL_DISABLED = (
    "General Global Parameters\r\n"
    "DHCP Static IP Coexistence          : disabled\r\n"
)

_NETSH_GLOBAL_NO_COEX = (
    "General Global Parameters\r\n"
    "Default Minimum Receive Window Size : 65535\r\n"
)

# ── per-interface netsh fixtures (preferred coexistence source) ──────────────

_NETSH_IFACE_EN_ENABLED = (
    "Interface Ethernet Parameters\r\n"
    "----------------------------------------------\r\n"
    "IfIndex                            : 12\r\n"
    "Forwarding                         : disabled\r\n"
    "DHCP/Static IP Coexistence         : enabled\r\n"
)

_NETSH_IFACE_EN_DISABLED = (
    "Interface Ethernet Parameters\r\n"
    "IfIndex                            : 12\r\n"
    "DHCP/Static IP Coexistence         : disabled\r\n"
)

# Real Simplified-Chinese output captured read-only from the dev machine
# (`netsh interface ipv4 show interface 19`). The value token stays English.
_NETSH_IFACE_CN_DISABLED = (
    "\r\n接口 以太网 参数\r\n"
    "----------------------------------------------\r\n"
    "IfLuid                             : ethernet_32769\r\n"
    "IfIndex                            : 12\r\n"
    "状态                              : connected\r\n"
    "基于 RA 的 DNS 配置(RFC 6106)     : disabled\r\n"
    "DHCP/静态 IP 共存         : disabled\r\n"
)

# Hypothetical fully-localized value the parser cannot interpret.
_NETSH_IFACE_CN_LOCALIZED_VALUE = (
    "接口 以太网 参数\r\n"
    "DHCP/静态 IP 共存         ： 某种未知状态\r\n"
)


def _iface_runner(iface_stdout, global_stdout=_NETSH_GLOBAL_NO_COEX):
    """Full runner that also answers the per-interface coexistence query.

    The per-interface response is keyed on ``show interface 12`` so only the
    Ethernet adapter (index 12) resolves it; index 18 falls back to global.
    """
    runner = _full_runner()
    runner.set("show global", _ok(global_stdout))
    runner.set("show interface 12", _ok(iface_stdout))
    return runner


def _ok(stdout: str = "") -> CommandResult:
    return CommandResult(0, stdout, "")


def _err(rc: int = 1, stderr: str = "boom") -> CommandResult:
    return CommandResult(rc, "", stderr)


def _full_runner() -> FakeCommandRunner:
    runner = FakeCommandRunner()
    runner.set("Get-NetAdapter", _ok(_ADAPTERS_TWO))
    runner.set("Get-NetIPAddress", _ok(_IPADDRS_MULTI))
    runner.set("Get-NetIPInterface", _ok(_IPINTERFACES))
    runner.set("Get-NetRoute", _ok(_DEFAULT_ROUTES))
    runner.set("show global", _ok(_NETSH_GLOBAL_ENABLED))
    return runner


# ═══════════════════════════════════════════════════════════════════════════
# Pure computation
# ═══════════════════════════════════════════════════════════════════════════

class TestPureComputation(unittest.TestCase):
    def test_network_address(self):
        self.assertEqual(compute_network_address("192.168.1.50", 24), "192.168.1.0")
        self.assertEqual(compute_network_address("10.1.2.3", 8), "10.0.0.0")
        self.assertEqual(compute_network_address("172.16.5.9", 20), "172.16.0.0")

    def test_directed_broadcast(self):
        self.assertEqual(compute_directed_broadcast("192.168.1.50", 24), "192.168.1.255")
        self.assertEqual(compute_directed_broadcast("10.0.0.5", 8), "10.255.255.255")
        self.assertEqual(compute_directed_broadcast("172.16.5.9", 20), "172.16.15.255")

    def test_network_and_broadcast_invalid_returns_none(self):
        self.assertIsNone(compute_network_address("not-an-ip", 24))
        self.assertIsNone(compute_directed_broadcast("192.168.1.1", 99))
        self.assertIsNone(compute_network_address("192.168.1.1", -1))

    def test_same_subnet(self):
        self.assertTrue(is_same_subnet("192.168.1.200", "192.168.1.50", 24))
        self.assertFalse(is_same_subnet("192.168.2.200", "192.168.1.50", 24))
        self.assertFalse(is_same_subnet("garbage", "192.168.1.50", 24))


# ═══════════════════════════════════════════════════════════════════════════
# Multi-NIC parsing
# ═══════════════════════════════════════════════════════════════════════════

class TestMultiNicParsing(unittest.TestCase):
    def test_parses_two_adapters(self):
        state = NicDetector(_full_runner()).observe()
        self.assertIsInstance(state, ObservedNetworkState)
        self.assertEqual(len(state.adapters), 2)
        guids = {a.adapter_guid for a in state.adapters}
        self.assertIn("{AAAA1111-0000-0000-0000-000000000001}", guids)
        self.assertIn("{BBBB2222-0000-0000-0000-000000000002}", guids)

    def test_adapter_identity_fields(self):
        state = NicDetector(_full_runner()).observe()
        eth = _by_index(state, 12)
        self.assertEqual(eth.adapter_alias, "Ethernet")
        self.assertEqual(eth.interface_index, 12)
        self.assertEqual(eth.adapter_description, "Intel(R) Ethernet Connection")
        self.assertEqual(eth.status, "Up")

    def test_single_adapter_object_not_list(self):
        runner = _full_runner()
        runner.set("Get-NetAdapter", _ok(_ADAPTERS_SINGLE))
        state = NicDetector(runner).observe()
        self.assertEqual(len(state.adapters), 1)
        self.assertEqual(state.adapters[0].interface_index, 12)


# ═══════════════════════════════════════════════════════════════════════════
# IPv4 parsing: primary, secondary, SkipAsSource, multi-IP
# ═══════════════════════════════════════════════════════════════════════════

class TestIpv4Parsing(unittest.TestCase):
    def test_primary_ipv4(self):
        state = NicDetector(_full_runner()).observe()
        eth = _by_index(state, 12)
        self.assertEqual(eth.primary_ipv4, "192.168.1.50")
        self.assertEqual(eth.primary_prefix_length, 24)

    def test_secondary_ipv4_and_skip_as_source(self):
        state = NicDetector(_full_runner()).observe()
        eth = _by_index(state, 12)
        self.assertEqual(len(eth.existing_secondary_ipv4), 1)
        secondary = eth.existing_secondary_ipv4[0]
        self.assertEqual(secondary.ip_address, "192.168.1.233")
        self.assertEqual(secondary.prefix_length, 24)
        self.assertIs(secondary.skip_as_source, True)
        self.assertEqual(secondary.source, "ActiveStore")

    def test_primary_not_skip_as_source(self):
        # Even though the SkipAsSource address sorts later, primary must be the
        # non-SkipAsSource address.
        state = NicDetector(_full_runner()).observe()
        eth = _by_index(state, 12)
        self.assertEqual(eth.primary_ipv4, "192.168.1.50")

    def test_single_ip_adapter_has_no_secondary(self):
        state = NicDetector(_full_runner()).observe()
        wifi = _by_index(state, 18)
        self.assertEqual(wifi.primary_ipv4, "10.0.0.5")
        self.assertEqual(wifi.existing_secondary_ipv4, [])


# ═══════════════════════════════════════════════════════════════════════════
# DHCP, default route, coexistence
# ═══════════════════════════════════════════════════════════════════════════

class TestDhcpRouteCoexistence(unittest.TestCase):
    def test_dhcp_enabled_and_disabled(self):
        state = NicDetector(_full_runner()).observe()
        self.assertIs(_by_index(state, 12).dhcp_enabled, True)
        self.assertIs(_by_index(state, 18).dhcp_enabled, False)

    def test_default_route(self):
        state = NicDetector(_full_runner()).observe()
        eth = _by_index(state, 12)
        self.assertIsInstance(eth.default_route, DefaultRouteInfo)
        self.assertEqual(eth.default_route.gateway, "192.168.1.1")
        self.assertEqual(eth.default_route.interface_index, 12)
        self.assertEqual(eth.default_route.metric, 0)
        self.assertIsNotNone(eth.default_route.route_digest)

    def test_adapter_without_default_route_is_none(self):
        state = NicDetector(_full_runner()).observe()
        self.assertIsNone(_by_index(state, 18).default_route)

    def test_coexistence_enabled(self):
        state = NicDetector(_full_runner()).observe()
        self.assertEqual(
            _by_index(state, 12).dhcpstaticipcoexistence_state, "enabled"
        )

    def test_coexistence_disabled(self):
        runner = _full_runner()
        runner.set("show global", _ok(_NETSH_GLOBAL_DISABLED))
        state = NicDetector(runner).observe()
        self.assertEqual(
            _by_index(state, 12).dhcpstaticipcoexistence_state, "disabled"
        )

    def test_coexistence_unknown_when_absent(self):
        runner = _full_runner()
        runner.set("show global", _ok(_NETSH_GLOBAL_NO_COEX))
        state = NicDetector(runner).observe()
        self.assertEqual(
            _by_index(state, 12).dhcpstaticipcoexistence_state, "unknown"
        )

    def test_coexistence_unknown_when_netsh_fails(self):
        runner = _full_runner()
        runner.set("show global", _err())
        state = NicDetector(runner).observe()
        self.assertEqual(
            _by_index(state, 12).dhcpstaticipcoexistence_state, "unknown"
        )
        self.assertTrue(
            any("dhcpstaticipcoexistence" in d for d in state.diagnostics)
        )


# ═══════════════════════════════════════════════════════════════════════════
# C2.5: per-interface + localized coexistence detection
# ═══════════════════════════════════════════════════════════════════════════

class TestParseCoexistenceDetail(unittest.TestCase):
    def test_parses_english_enabled(self):
        self.assertEqual(
            _parse_coexistence_detail(_NETSH_IFACE_EN_ENABLED), ("enabled", None)
        )

    def test_parses_english_disabled(self):
        self.assertEqual(
            _parse_coexistence_detail(_NETSH_IFACE_EN_DISABLED),
            ("disabled", None),
        )

    def test_parses_chinese_disabled(self):
        self.assertEqual(
            _parse_coexistence_detail(_NETSH_IFACE_CN_DISABLED),
            ("disabled", None),
        )

    def test_label_absent_returns_unknown_reason(self):
        state, reason = _parse_coexistence_detail(_NETSH_GLOBAL_NO_COEX)
        self.assertEqual(state, "unknown")
        self.assertEqual(reason, "coexistence_label_not_found")

    def test_localized_value_unrecognized(self):
        state, reason = _parse_coexistence_detail(_NETSH_IFACE_CN_LOCALIZED_VALUE)
        self.assertEqual(state, "unknown")
        self.assertEqual(reason, "coexistence_value_unrecognized")


class TestPerInterfaceCoexistence(unittest.TestCase):
    def test_per_interface_english_enabled(self):
        state = NicDetector(_iface_runner(_NETSH_IFACE_EN_ENABLED)).observe()
        self.assertEqual(
            _by_index(state, 12).dhcpstaticipcoexistence_state, "enabled"
        )

    def test_per_interface_english_disabled(self):
        state = NicDetector(_iface_runner(_NETSH_IFACE_EN_DISABLED)).observe()
        self.assertEqual(
            _by_index(state, 12).dhcpstaticipcoexistence_state, "disabled"
        )

    def test_per_interface_chinese_disabled(self):
        # Global output omits coexistence entirely (localized machine).
        state = NicDetector(_iface_runner(_NETSH_IFACE_CN_DISABLED)).observe()
        self.assertEqual(
            _by_index(state, 12).dhcpstaticipcoexistence_state, "disabled"
        )

    def test_per_interface_preferred_over_global(self):
        # Per-interface=disabled, global=enabled -> per-interface wins, noted.
        runner = _iface_runner(
            _NETSH_IFACE_EN_DISABLED, global_stdout=_NETSH_GLOBAL_ENABLED
        )
        eth = _by_index(NicDetector(runner).observe(), 12)
        self.assertEqual(eth.dhcpstaticipcoexistence_state, "disabled")
        self.assertIn("dhcpstaticipcoexistence", eth.field_errors)
        self.assertIn("preferred over global", eth.field_errors["dhcpstaticipcoexistence"])

    def test_per_interface_unknown_falls_back_to_global(self):
        # Per-interface line absent, global=enabled -> use global, noted.
        runner = _iface_runner(
            _NETSH_GLOBAL_NO_COEX, global_stdout=_NETSH_GLOBAL_ENABLED
        )
        eth = _by_index(NicDetector(runner).observe(), 12)
        self.assertEqual(eth.dhcpstaticipcoexistence_state, "enabled")
        self.assertIn("dhcpstaticipcoexistence", eth.field_errors)
        self.assertIn("using global", eth.field_errors["dhcpstaticipcoexistence"])

    def test_both_unknown_degrades_with_field_error(self):
        # Per-interface line absent AND global absent -> unknown + note.
        runner = _iface_runner(
            _NETSH_GLOBAL_NO_COEX, global_stdout=_NETSH_GLOBAL_NO_COEX
        )
        eth = _by_index(NicDetector(runner).observe(), 12)
        self.assertEqual(eth.dhcpstaticipcoexistence_state, "unknown")
        self.assertIn("dhcpstaticipcoexistence", eth.field_errors)

    def test_per_interface_command_failure_falls_back_to_global(self):
        runner = _full_runner()  # show global -> enabled, no per-interface
        runner.set("show interface 12", _err())
        eth = _by_index(NicDetector(runner).observe(), 12)
        # global enabled used as fallback
        self.assertEqual(eth.dhcpstaticipcoexistence_state, "enabled")
        self.assertIn("dhcpstaticipcoexistence", eth.field_errors)

    def test_localized_value_unrecognized_degrades_to_unknown(self):
        runner = _iface_runner(
            _NETSH_IFACE_CN_LOCALIZED_VALUE, global_stdout=_NETSH_GLOBAL_NO_COEX
        )
        eth = _by_index(NicDetector(runner).observe(), 12)
        self.assertEqual(eth.dhcpstaticipcoexistence_state, "unknown")
        self.assertIn("dhcpstaticipcoexistence", eth.field_errors)
        self.assertIn(
            "coexistence_value_unrecognized",
            eth.field_errors["dhcpstaticipcoexistence"],
        )

    def test_observe_never_raises_when_per_interface_query_raises(self):
        # _full_runner has no per-interface fixture -> the runner raises for
        # the per-interface call; observe must not propagate it.
        state = NicDetector(_full_runner()).observe()
        self.assertEqual(len(state.adapters), 2)
        # global enabled still used
        self.assertEqual(
            _by_index(state, 12).dhcpstaticipcoexistence_state, "enabled"
        )

    def test_per_interface_query_is_read_only_netsh_show(self):
        runner = _iface_runner(_NETSH_IFACE_EN_DISABLED)
        NicDetector(runner).observe()
        per_calls = [
            " ".join(args)
            for args, _t in runner.calls
            if "show interface" in " ".join(args)
        ]
        self.assertTrue(per_calls)
        for flat in per_calls:
            self.assertIn("netsh", flat)
            self.assertIn("show", flat)
            for forbidden in ("set", "New-", "Remove-", "Set-"):
                self.assertNotIn(forbidden, flat)


class TestCoexistenceFeedsPlanner(unittest.TestCase):
    """Improved per-interface detection flows into the dry-run plan (C2 safety)."""

    def test_per_interface_disabled_makes_plan_require_coexistence(self):
        from backend.nic_planner import PlanRequest, plan as plan_nic_changes

        # Localized machine: global omits coexistence, per-interface=disabled,
        # adapter index 12 has DHCP enabled.
        state = NicDetector(_iface_runner(_NETSH_IFACE_CN_DISABLED)).observe()
        eth = _by_index(state, 12)
        self.assertEqual(eth.dhcpstaticipcoexistence_state, "disabled")

        result = plan_nic_changes(
            state,
            PlanRequest(
                selected_adapter_guid="{AAAA1111-0000-0000-0000-000000000001}",
                candidate_secondary_ipv4="192.168.1.240",
                candidate_prefix_length=24,
            ),
        )
        # DHCP enabled + coexistence disabled => coexistence change would be
        # required, which C2 Add must later reject.
        self.assertTrue(result.dry_run_plan.would_enable_coexistence)


# ═══════════════════════════════════════════════════════════════════════════
# Robust subprocess output decoding (localized Windows / netsh GBK output)
# ═══════════════════════════════════════════════════════════════════════════

class TestRobustDecoding(unittest.TestCase):
    def test_decodes_simplified_chinese_coexistence_line(self):
        text = "接口 以太网 参数\r\nDHCP/静态 IP 共存         : disabled\r\n"
        decoded = decode_command_output(text.encode("gb18030"))
        self.assertIn("共存", decoded)
        self.assertEqual(_parse_coexistence_detail(decoded), ("disabled", None))

    def test_invalid_byte_0x80_does_not_crash(self):
        decoded = decode_command_output(b"\x80\x81 partial netsh output")
        self.assertIsInstance(decoded, str)

    def test_utf8_sig_and_passthrough_and_none(self):
        self.assertEqual(decode_command_output(b"\xef\xbb\xbfhello"), "hello")
        self.assertEqual(decode_command_output("already-str"), "already-str")
        self.assertEqual(decode_command_output(None), "")
        self.assertEqual(decode_command_output(b""), "")

    def test_per_interface_disabled_still_parses_after_gb18030_roundtrip(self):
        decoded = decode_command_output(
            _NETSH_IFACE_CN_DISABLED.encode("gb18030")
        )
        runner = _iface_runner(decoded)
        eth = _by_index(NicDetector(runner).observe(), 12)
        self.assertEqual(eth.dhcpstaticipcoexistence_state, "disabled")

    def test_observe_never_raises_on_undecodable_per_interface_output(self):
        # A lossy/replacement decode of undecodable bytes must not crash observe.
        runner = _iface_runner(decode_command_output(b"\x80\x80\x80"))
        state = NicDetector(runner).observe()
        self.assertEqual(len(state.adapters), 2)
        # No coexistence label parseable -> degrades to unknown, not a crash.
        self.assertEqual(
            _by_index(state, 12).dhcpstaticipcoexistence_state, "unknown"
        )

    def test_no_write_commands_after_decode_change(self):
        runner = _iface_runner(_NETSH_IFACE_CN_DISABLED)
        NicDetector(runner).observe()
        self.assertTrue(runner.calls)
        for args, _t in runner.calls:
            flat = " ".join(args)
            for forbidden in (
                "set ", "New-Net", "Remove-Net", "Set-Net", "netsh set",
            ):
                self.assertNotIn(forbidden, flat)


# ═══════════════════════════════════════════════════════════════════════════
# Broadcast candidate computation
# ═══════════════════════════════════════════════════════════════════════════

class TestBroadcastCandidates(unittest.TestCase):
    def test_broadcast_from_primary(self):
        state = NicDetector(_full_runner()).observe()
        eth = _by_index(state, 12)
        bc = eth.broadcast_candidates
        self.assertEqual(bc.limited_broadcast, "255.255.255.255")
        self.assertEqual(bc.directed_broadcast, "192.168.1.255")
        self.assertEqual(bc.network_address, "192.168.1.0")

    def test_limited_broadcast_always_present(self):
        runner = _full_runner()
        runner.set("Get-NetIPAddress", _ok("[]"))
        state = NicDetector(runner).observe()
        eth = _by_index(state, 12)
        self.assertEqual(eth.broadcast_candidates.limited_broadcast, "255.255.255.255")
        self.assertIsNone(eth.broadcast_candidates.directed_broadcast)


# ═══════════════════════════════════════════════════════════════════════════
# Graceful degradation
# ═══════════════════════════════════════════════════════════════════════════

class TestGracefulDegradation(unittest.TestCase):
    def test_missing_dhcp_field_is_unknown_not_crash(self):
        runner = _full_runner()
        runner.set("Get-NetIPInterface", _ok("[]"))
        state = NicDetector(runner).observe()
        eth = _by_index(state, 12)
        self.assertIsNone(eth.dhcp_enabled)
        self.assertIn("dhcp_enabled", eth.field_errors)

    def test_address_query_failure_degrades_locally(self):
        runner = _full_runner()
        runner.set("Get-NetIPAddress", _err())
        state = NicDetector(runner).observe()
        # Adapters still parsed; IP fields degrade.
        self.assertEqual(len(state.adapters), 2)
        eth = _by_index(state, 12)
        self.assertIsNone(eth.primary_ipv4)
        self.assertEqual(eth.existing_secondary_ipv4, [])
        self.assertIn("ipv4", eth.field_errors)
        self.assertTrue(any("ip_addresses" in d for d in state.diagnostics))

    def test_adapter_query_failure_returns_empty_with_last_error(self):
        runner = _full_runner()
        runner.set("Get-NetAdapter", _err())
        state = NicDetector(runner).observe()
        self.assertEqual(state.adapters, [])
        self.assertIsNotNone(state.last_error)
        self.assertTrue(any("adapters" in d for d in state.diagnostics))

    def test_route_query_failure_degrades(self):
        runner = _full_runner()
        runner.set("Get-NetRoute", _err())
        state = NicDetector(runner).observe()
        self.assertIsNone(_by_index(state, 12).default_route)
        self.assertTrue(any("default_route" in d for d in state.diagnostics))

    def test_observe_never_raises_on_total_failure(self):
        runner = FakeCommandRunner()  # no responses registered -> runner raises
        # observe must capture the runner failure and not propagate it.
        state = NicDetector(runner).observe()
        self.assertEqual(state.adapters, [])
        self.assertIsNotNone(state.last_error)

    def test_to_dict_serializable(self):
        state = NicDetector(_full_runner()).observe()
        as_dict = state.to_dict()
        # Round-trips through JSON without error.
        _json.dumps(as_dict)
        self.assertEqual(len(as_dict["adapters"]), 2)


# ═══════════════════════════════════════════════════════════════════════════
# Read-only guarantee: no mutation commands ever issued
# ═══════════════════════════════════════════════════════════════════════════

class TestReadOnlyGuarantee(unittest.TestCase):
    _FORBIDDEN = (
        "Set-NetAdapter",
        "Set-NetIPAddress",
        "New-NetIPAddress",
        "Remove-NetIPAddress",
        "New-NetRoute",
        "Remove-NetRoute",
        "Set-NetIPInterface",
        "netsh set",
        "set global",
    )

    def test_no_mutation_commands_in_any_call(self):
        runner = _full_runner()
        NicDetector(runner).observe()
        self.assertTrue(runner.calls)
        for args, _timeout in runner.calls:
            flat = " ".join(args)
            for forbidden in self._FORBIDDEN:
                self.assertNotIn(
                    forbidden, flat,
                    msg=f"Forbidden mutation token {forbidden!r} found in {flat!r}",
                )

    def test_only_read_only_verbs_used(self):
        runner = _full_runner()
        NicDetector(runner).observe()
        for args, _timeout in runner.calls:
            flat = " ".join(args)
            # Each call is either a read-only Get-Net* PowerShell query or a
            # read-only netsh "show" query.
            is_get = "Get-Net" in flat
            is_netsh_show = ("netsh" in flat and "show" in flat)
            self.assertTrue(
                is_get or is_netsh_show,
                msg=f"Unexpected non-read-only command: {flat!r}",
            )

    def test_no_admin_required_flag(self):
        # The detector must not embed elevation / RunAs requests.
        runner = _full_runner()
        NicDetector(runner).observe()
        for args, _timeout in runner.calls:
            flat = " ".join(args).lower()
            self.assertNotIn("runas", flat)
            self.assertNotIn("-verb", flat)


# ── helpers ──────────────────────────────────────────────────────────────────

def _by_index(state: ObservedNetworkState, interface_index: int) -> ObservedAdapterState:
    for adapter in state.adapters:
        if adapter.interface_index == interface_index:
            return adapter
    raise AssertionError(f"adapter with interface_index={interface_index} not found")


if __name__ == "__main__":
    unittest.main()
