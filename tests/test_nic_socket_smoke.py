# -*- coding: utf-8 -*-
"""Tests for read-only v0.5-C4 NIC socket bind smoke diagnostics."""

from __future__ import annotations

import errno
import json
import socket
import unittest

from backend.nic_detector import (
    BroadcastCandidates,
    DefaultRouteInfo,
    ObservedAdapterState,
    ObservedNetworkState,
    SecondaryIpv4Entry,
)
from backend.nic_socket_smoke import NicSocketSmoke, SocketSmokeRequest


GUID = "{C4-0000-0000-0000-000000000001}"
PRIMARY = "192.168.5.9"
SECONDARY = "192.168.5.240"


def _adapter(
    *,
    primary=PRIMARY,
    route_digest="route-a",
    secondaries=None,
):
    return ObservedAdapterState(
        adapter_guid=GUID,
        adapter_alias="Ethernet",
        interface_index=19,
        status="Up",
        dhcp_enabled=True,
        primary_ipv4=primary,
        primary_prefix_length=24,
        existing_secondary_ipv4=list(
            secondaries
            if secondaries is not None
            else [SecondaryIpv4Entry(SECONDARY, 24, True, "ActiveStore")]
        ),
        default_route=DefaultRouteInfo(route_digest=route_digest),
        broadcast_candidates=BroadcastCandidates(
            limited_broadcast="255.255.255.255",
            directed_broadcast="192.168.5.255",
            network_address="192.168.5.0",
        ),
    )


def _state(adapter=None):
    return ObservedNetworkState(adapters=[adapter or _adapter()])


class _SequenceObserver:
    def __init__(self, states):
        self.states = list(states)

    def __call__(self):
        if len(self.states) == 1:
            return self.states[0]
        return self.states.pop(0)


def _request(**overrides):
    values = dict(
        selected_adapter_guid=GUID,
        host="127.0.0.1",
        port=0,
        tcp=True,
        udp=True,
    )
    values.update(overrides)
    return SocketSmokeRequest(**values)


class _FailingFactory:
    def __init__(self, socket_type, error):
        self.socket_type = socket_type
        self.error = error

    def __call__(self, family, socket_type):
        if socket_type == self.socket_type:
            raise self.error
        return socket.socket(family, socket_type)


class _RecordingSocket:
    def __init__(self, socket_type, calls):
        self.socket_type = socket_type
        self.calls = calls
        self.bound = ("127.0.0.1", 49152)

    def bind(self, address):
        self.calls.append(("bind", address))
        self.bound = (address[0], address[1] or 49152)

    def listen(self, backlog):
        self.calls.append(("listen", backlog))

    def getsockname(self):
        return self.bound

    def setsockopt(self, level, option, value):
        self.calls.append(("setsockopt", level, option, value))

    def sendto(self, payload, address):
        self.calls.append(("sendto", payload, address))

    def close(self):
        self.calls.append(("close", self.socket_type))


class _RecordingFactory:
    def __init__(self):
        self.calls = []

    def __call__(self, family, socket_type):
        self.calls.append(("socket", family, socket_type))
        return _RecordingSocket(socket_type, self.calls)


class TestNicSocketSmoke(unittest.TestCase):
    def test_tcp_localhost_ephemeral_succeeds(self):
        result = NicSocketSmoke(lambda: _state()).run(
            _request(udp=False)
        )
        self.assertTrue(result.ok)
        self.assertTrue(result.tcp_bind.ok)
        self.assertGreater(result.effective_tcp_port, 0)

    def test_udp_localhost_ephemeral_succeeds(self):
        result = NicSocketSmoke(lambda: _state()).run(
            _request(tcp=False)
        )
        self.assertTrue(result.ok)
        self.assertTrue(result.udp_bind.ok)
        self.assertGreater(result.effective_udp_port, 0)

    def test_primary_ipv4_can_be_bind_tested(self):
        factory = _RecordingFactory()
        result = NicSocketSmoke(lambda: _state(), factory).run(
            _request(host=PRIMARY, udp=False)
        )
        self.assertTrue(result.ok)
        self.assertIn(("bind", (PRIMARY, 0)), factory.calls)

    def test_tcp_bind_failure_is_structured(self):
        factory = _FailingFactory(
            socket.SOCK_STREAM,
            OSError(errno.EADDRNOTAVAIL, "not available"),
        )
        result = NicSocketSmoke(lambda: _state(), factory).run(
            _request(udp=False)
        )
        self.assertFalse(result.ok)
        self.assertEqual(result.tcp_bind.error_code, "address_not_available")

    def test_udp_bind_failure_is_structured(self):
        factory = _FailingFactory(
            socket.SOCK_DGRAM,
            OSError(errno.EACCES, "denied"),
        )
        result = NicSocketSmoke(lambda: _state(), factory).run(
            _request(tcp=False)
        )
        self.assertFalse(result.ok)
        self.assertEqual(result.udp_bind.error_code, "permission_denied")

    def test_exact_tcp_port_conflict_is_structured(self):
        held = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.addCleanup(held.close)
        held.bind(("127.0.0.1", 0))
        held.listen(1)
        port = held.getsockname()[1]

        result = NicSocketSmoke(lambda: _state()).run(
            _request(port=port, udp=False)
        )
        self.assertFalse(result.ok)
        self.assertEqual(result.tcp_bind.error_code, "port_in_use")

    def test_invalid_host_is_structured(self):
        result = NicSocketSmoke(lambda: _state()).run(
            _request(host="not-an-ip")
        )
        self.assertFalse(result.ok)
        self.assertIn("invalid_host", {item["code"] for item in result.errors})
        self.assertFalse(result.tcp_bind.attempted)
        self.assertFalse(result.udp_bind.attempted)

    def test_selected_adapter_missing_is_structured(self):
        result = NicSocketSmoke(lambda: ObservedNetworkState()).run(_request())
        self.assertFalse(result.ok)
        self.assertIn(
            "selected_adapter_not_found",
            {item["code"] for item in result.errors},
        )

    def test_primary_ipv4_drift_fails(self):
        observer = _SequenceObserver([
            _state(),
            _state(_adapter(primary="192.168.5.10")),
        ])
        result = NicSocketSmoke(observer).run(_request(udp=False))
        self.assertFalse(result.ok)
        self.assertFalse(result.primary_ipv4_unchanged)

    def test_default_route_drift_fails(self):
        observer = _SequenceObserver([
            _state(),
            _state(_adapter(route_digest="route-b")),
        ])
        result = NicSocketSmoke(observer).run(_request(tcp=False))
        self.assertFalse(result.ok)
        self.assertFalse(result.default_route_unchanged)

    def test_existing_secondary_preserved_check(self):
        same = NicSocketSmoke(lambda: _state()).run(_request(udp=False))
        self.assertTrue(same.existing_secondary_preserved)

        observer = _SequenceObserver([
            _state(),
            _state(_adapter(secondaries=[])),
        ])
        changed = NicSocketSmoke(observer).run(_request(udp=False))
        self.assertFalse(changed.ok)
        self.assertFalse(changed.existing_secondary_preserved)

    def test_broadcast_setup_does_not_send_packet(self):
        factory = _RecordingFactory()
        result = NicSocketSmoke(lambda: _state(), factory).run(
            _request(tcp=False, broadcast=True, allow_broadcast_send=False)
        )
        self.assertTrue(result.ok)
        self.assertTrue(result.broadcast_capability.ok)
        self.assertFalse(result.broadcast_capability.sent_packet)
        self.assertNotIn("sendto", [call[0] for call in factory.calls])

    def test_commands_executed_is_always_empty(self):
        result = NicSocketSmoke(lambda: _state()).run(_request())
        self.assertEqual(result.commands_executed, [])

    def test_socket_smoke_does_not_touch_markers(self):
        markers = {
            "secondary": {"ip_address": SECONDARY},
            "coexistence": {"coexistence_changed_by_us": True},
        }
        before = json.loads(json.dumps(markers))
        NicSocketSmoke(lambda: _state()).run(_request(udp=False))
        self.assertEqual(markers, before)

    def test_explicit_old_secondary_can_be_tested_without_ownership(self):
        factory = _RecordingFactory()
        result = NicSocketSmoke(lambda: _state(), factory).run(
            _request(host=SECONDARY, tcp=False)
        )
        self.assertTrue(result.ok)
        self.assertEqual(result.host, SECONDARY)
        self.assertNotIn("managed", json.dumps(result.to_dict()).lower())

    def test_json_serialization(self):
        result = NicSocketSmoke(lambda: _state()).run(_request())
        encoded = json.dumps(result.to_dict())
        self.assertIn('"schema_version": "0.5-C4"', encoded)


if __name__ == "__main__":
    unittest.main()
