"""Tests for v0.5-C4b game-visible address selection."""
from __future__ import annotations

import copy
import dataclasses
import unittest

from adapters.host_local_alias_adapter import (
    HOST_ALIAS_BIND_VERIFIED,
    HOST_ALIAS_PORT_IN_USE,
    HostLocalAliasStartError,
)
from backend.advertised_address import (
    AdvertisedAddressBuilder,
    AdvertisedAddressPlan,
    secondary_adapter_bind_verified,
)
from backend.models import (
    ADAPTER_STATUS_ERROR,
    ADAPTER_STATUS_READY,
    ADAPTER_TYPE_BUNDLE,
    ADAPTER_TYPE_LOCAL_UDP_BRIDGE,
    ADAPTER_TYPE_TCP_FORWARD,
    AdapterConfig,
    AdapterStatus,
    AdvertisedAddress,
)
from backend.nic_detector import (
    ObservedAdapterState,
    ObservedNetworkState,
    SecondaryIpv4Entry,
)
from backend.session_manager import SessionManager


GUID = "{C4B-0000-0000-0000-000000000001}"
SECONDARY = "192.168.5.240"
PORT = 47584


def _marker(**overrides):
    marker = {
        "ip_address": SECONDARY,
        "prefix_length": 24,
        "skip_as_source": True,
        "interface_index": 19,
        "adapter_guid": GUID,
        "policy_store": "ActiveStore",
    }
    marker.update(overrides)
    return marker


def _state(*, secondaries=None, interface_index=19, guid=GUID):
    return ObservedNetworkState(adapters=[
        ObservedAdapterState(
            adapter_guid=guid,
            adapter_alias="Ethernet",
            interface_index=interface_index,
            status="Up",
            dhcp_enabled=True,
            primary_ipv4="192.168.5.9",
            primary_prefix_length=24,
            existing_secondary_ipv4=list(
                secondaries
                if secondaries is not None
                else [SecondaryIpv4Entry(SECONDARY, 24, True, "ActiveStore")]
            ),
        ),
    ])


def _bundle_config():
    return AdapterConfig(
        enabled=True,
        adapter_type=ADAPTER_TYPE_BUNDLE,
        bind_host="127.0.0.1",
        bind_port=PORT,
        target_host="127.0.0.1",
        target_port=0,
    )


class _SmokeResult:
    def __init__(self, ok):
        self.ok = ok


class _FakeSmoke:
    def __init__(self, ok=True):
        self.ok = ok
        self.calls = []

    def run(self, request):
        self.calls.append(request)
        return _SmokeResult(self.ok)


class _RaisingSmoke:
    def run(self, request):
        raise OSError("smoke failed")


class _MutablePlanBuilder:
    def __init__(self, marker_present=False):
        self.marker_present = marker_present
        self.calls = 0

    def prepare(self, adapter_config, local_game_port):
        self.calls += 1
        if self.marker_present:
            return AdvertisedAddressPlan(
                bind_host=SECONDARY,
                local_game_port=local_game_port,
                reason="managed_secondary_ip_pending_adapter_bind",
                marker_present=True,
                secondary_ip=SECONDARY,
                adapter_guid=GUID,
                interface_index=19,
                interface_alias="Ethernet",
                marker_ip_address=SECONDARY,
                marker_prefix_length=24,
                marker_skip_as_source=True,
                attempted_bind_address=SECONDARY,
            )
        return AdvertisedAddressPlan(
            bind_host="127.0.0.1",
            local_game_port=local_game_port,
            reason="no_managed_secondary_ip",
        )


class _FixedPlanBuilder:
    def __init__(self, plan):
        self.plan = plan

    def prepare(self, adapter_config, local_game_port):
        return dataclasses.replace(
            self.plan,
            local_game_port=local_game_port,
        )


class _FakeAdapterManager:
    def __init__(self, fail_secondary=False):
        self.fail_secondary = fail_secondary
        self.configs = {}
        self.statuses = {}
        self.configure_hosts = []

    def configure(self, session_id, config):
        self.configs[session_id] = config
        self.configure_hosts.append(config.bind_host if config else None)
        status = AdapterStatus.from_config(config)
        self.statuses[session_id] = status
        return status

    def start(self, session_id):
        config = self.configs[session_id]
        if self.fail_secondary and config.bind_host == SECONDARY:
            status = AdapterStatus(
                enabled=True,
                status=ADAPTER_STATUS_ERROR,
                adapter_type=config.adapter_type,
                bind_host=SECONDARY,
                bind_port=PORT,
                target_host="127.0.0.1",
                target_port=0,
                error={"code": "BUNDLE_START_FAILED", "message": "bind failed"},
            )
        elif config.adapter_type != ADAPTER_TYPE_BUNDLE:
            status = AdapterStatus(
                enabled=True,
                status=ADAPTER_STATUS_READY,
                adapter_type=config.adapter_type,
                bind_host=config.bind_host,
                bind_port=config.bind_port or PORT,
                target_host=config.target_host,
                target_port=config.target_port,
            )
        else:
            host = config.bind_host
            status = AdapterStatus(
                enabled=True,
                status=ADAPTER_STATUS_READY,
                adapter_type=ADAPTER_TYPE_BUNDLE,
                bind_host=host,
                bind_port=PORT,
                target_host="127.0.0.1",
                target_port=0,
                payload_diagnostics={
                    "local_game_connection": {"host": host, "port": PORT},
                    "rules": [
                        {
                            "kind": "tcp_relay",
                            "running": True,
                            "local_bind_host": host,
                            "local_bind_port": PORT,
                        },
                        {
                            "kind": "udp_raw_bridge",
                            "running": True,
                            "local_bind_host": host,
                            "local_bind_port": PORT,
                        },
                    ],
                },
            )
        self.statuses[session_id] = status
        return status

    def snapshot(self, session_id):
        return self.statuses.get(session_id)

    def stop(self, session_id):
        return self.statuses.get(session_id)


class _FakeHostAlias:
    def __init__(self, profile, *, failure_reason=None):
        self.profile = profile
        self.failure_reason = failure_reason
        self.running = False
        self.stop_count = 0

    def start(self):
        if self.failure_reason is not None:
            raise HostLocalAliasStartError(
                self.failure_reason,
                "simulated host alias bind failure",
            )
        self.running = True

    def stop(self):
        self.stop_count += 1
        self.running = False

    def get_diagnostics(self):
        return {
            "status": "ready" if self.running else "stopped",
            "bind_host": self.profile.local_bind_host,
            "bind_port": self.profile.local_bind_port,
            "target_host": self.profile.remote_target_host,
            "target_port": self.profile.remote_target_port,
            "tcp_available": self.running,
            "udp_available": self.running,
            "reason": HOST_ALIAS_BIND_VERIFIED,
        }


class _HostAliasFactory:
    def __init__(self, failure_reason=None):
        self.failure_reason = failure_reason
        self.created = []

    def __call__(self, profile):
        alias = _FakeHostAlias(
            profile,
            failure_reason=self.failure_reason,
        )
        self.created.append(alias)
        return alias


class AdvertisedAddressBuilderTests(unittest.TestCase):
    def _builder(self, marker, state=None, smoke_ok=True):
        smoke = _FakeSmoke(smoke_ok)
        observe_calls = []

        def observe():
            observe_calls.append(True)
            return state or _state()

        builder = AdvertisedAddressBuilder(
            observe=observe,
            get_managed_secondary_marker=lambda: (
                copy.deepcopy(marker) if marker is not None else None
            ),
            socket_smoke=smoke,
        )
        return builder, smoke, observe_calls

    def test_no_managed_marker_defaults_to_localhost(self):
        builder, smoke, observe_calls = self._builder(None)
        plan = builder.prepare(_bundle_config(), PORT)

        self.assertEqual(plan.bind_host, "127.0.0.1")
        self.assertEqual(plan.reason, "no_managed_secondary_ip")
        self.assertFalse(plan.marker_present)
        self.assertEqual(smoke.calls, [])
        self.assertEqual(observe_calls, [])

    def test_observed_residue_alone_never_becomes_managed(self):
        builder, _, observe_calls = self._builder(None, state=_state())
        plan = builder.prepare(_bundle_config(), PORT)

        self.assertFalse(plan.secondary_candidate)
        self.assertEqual(plan.bind_host, "127.0.0.1")
        self.assertEqual(plan.reason, "no_managed_secondary_ip")
        self.assertEqual(observe_calls, [])

    def test_managed_marker_missing_ip_falls_back(self):
        builder, smoke, _ = self._builder(
            _marker(),
            state=_state(secondaries=[]),
        )
        plan = builder.prepare(_bundle_config(), PORT)

        self.assertEqual(
            plan.reason,
            "managed_secondary_ip_missing",
        )
        self.assertEqual(smoke.calls, [])

    def test_managed_marker_skip_as_source_false_falls_back(self):
        builder, smoke, _ = self._builder(
            _marker(),
            state=_state(secondaries=[
                SecondaryIpv4Entry(SECONDARY, 24, False, "ActiveStore"),
            ]),
        )
        plan = builder.prepare(_bundle_config(), PORT)

        self.assertEqual(
            plan.reason,
            "managed_secondary_skip_as_source_invalid",
        )
        self.assertEqual(smoke.calls, [])

    def test_marker_adapter_identity_mismatch_falls_back(self):
        builder, _, _ = self._builder(
            _marker(),
            state=_state(interface_index=20),
        )
        plan = builder.prepare(_bundle_config(), PORT)

        self.assertEqual(
            plan.reason,
            "managed_secondary_adapter_missing",
        )

    def test_bind_smoke_failure_falls_back(self):
        builder, smoke, _ = self._builder(_marker(), smoke_ok=False)
        plan = builder.prepare(_bundle_config(), PORT)

        self.assertEqual(
            plan.reason,
            "managed_secondary_socket_smoke_failed",
        )
        self.assertEqual(len(smoke.calls), 1)
        self.assertTrue(smoke.calls[0].tcp)
        self.assertTrue(smoke.calls[0].udp)
        self.assertFalse(smoke.calls[0].broadcast)

    def test_bind_smoke_exception_falls_back(self):
        builder = AdvertisedAddressBuilder(
            observe=_state,
            get_managed_secondary_marker=_marker,
            socket_smoke=_RaisingSmoke(),
        )

        plan = builder.prepare(_bundle_config(), PORT)

        self.assertEqual(
            plan.reason,
            "managed_secondary_socket_smoke_failed",
        )

    def test_bundle_create_target_remains_localhost(self):
        builder, smoke, observe_calls = self._builder(_marker())
        config = _bundle_config()
        config.target_port = PORT

        plan = builder.prepare(config, PORT)

        self.assertEqual(plan.bind_host, "127.0.0.1")
        self.assertEqual(
            plan.reason,
            "bundle_create_secondary_bind_not_supported_fallback_localhost",
        )
        self.assertEqual(smoke.calls, [])
        self.assertEqual(len(observe_calls), 1)
        self.assertEqual(plan.adapter_guid, GUID)
        self.assertEqual(plan.interface_index, 19)
        self.assertEqual(plan.marker_ip_address, SECONDARY)

    def test_verified_marker_and_smoke_produce_secondary_candidate(self):
        marker = _marker()
        before = copy.deepcopy(marker)
        builder, smoke, _ = self._builder(marker)
        plan = builder.prepare(_bundle_config(), PORT)

        self.assertTrue(plan.secondary_candidate)
        self.assertEqual(plan.bind_host, SECONDARY)
        self.assertEqual(plan.interface_index, 19)
        self.assertEqual(plan.adapter_guid, GUID)
        self.assertEqual(plan.marker_prefix_length, 24)
        self.assertTrue(plan.marker_skip_as_source)
        self.assertEqual(len(smoke.calls), 1)
        self.assertEqual(marker, before)

    def test_builder_does_not_create_or_clear_marker(self):
        marker = _marker()
        calls = {"get": 0}

        def get_marker():
            calls["get"] += 1
            return copy.deepcopy(marker)

        builder = AdvertisedAddressBuilder(
            observe=_state,
            get_managed_secondary_marker=get_marker,
            socket_smoke=_FakeSmoke(True),
        )
        builder.prepare(_bundle_config(), PORT)

        self.assertEqual(calls, {"get": 1})
        self.assertEqual(marker, _marker())


class AdvertisedAddressBindVerificationTests(unittest.TestCase):
    def test_bundle_requires_tcp_and_udp_on_same_secondary_host_port(self):
        manager = _FakeAdapterManager()
        manager.configure("s_test", _bundle_config())
        status = manager.start("s_test")

        self.assertFalse(secondary_adapter_bind_verified(status, SECONDARY))

        config = _bundle_config()
        config.bind_host = SECONDARY
        manager.configure("s_test", config)
        status = manager.start("s_test")
        self.assertTrue(
            secondary_adapter_bind_verified(status, SECONDARY, PORT)
        )

        status.payload_diagnostics["rules"][1]["local_bind_port"] = PORT + 1
        self.assertFalse(secondary_adapter_bind_verified(status, SECONDARY))

    def test_fixed_port_must_match_actual_bind(self):
        status = AdapterStatus(
            enabled=True,
            status=ADAPTER_STATUS_READY,
            adapter_type=ADAPTER_TYPE_TCP_FORWARD,
            bind_host=SECONDARY,
            bind_port=PORT + 1,
        )

        self.assertFalse(
            secondary_adapter_bind_verified(status, SECONDARY, PORT)
        )


class SessionAdvertisedAddressTests(unittest.TestCase):
    def _join(self, manager):
        return manager.join_session({
            "server_host": "127.0.0.1",
            "room_id": "ABC234",
            "player_name": "Joiner",
            "adapter_config": _bundle_config().to_dict(),
        })

    def test_secondary_source_requires_actual_adapter_bind_success(self):
        plans = _MutablePlanBuilder(marker_present=True)
        adapters = _FakeAdapterManager()
        manager = SessionManager(
            advertised_address_builder=plans,
            adapter_manager=adapters,
        )

        info = self._join(manager)

        self.assertEqual(info.advertised_address.source, "secondary_ip")
        self.assertEqual(info.advertised_address.host, SECONDARY)
        self.assertTrue(info.advertised_address.bind_verified)
        self.assertEqual(
            info.advertised_address.reason,
            "managed_secondary_ip_bind_verified",
        )
        self.assertEqual(
            info.adapter_status.payload_diagnostics["advertised_address"],
            info.advertised_address.to_dict(),
        )
        self.assertIn(
            "local_game_connection",
            info.adapter_status.payload_diagnostics,
        )
        self.assertEqual(adapters.configure_hosts, [SECONDARY])
        self.assertEqual(
            info.secondary_ip_capability_status,
            "advertised",
        )
        self.assertEqual(
            info.secondary_ip_advertise_status,
            "advertised",
        )
        self.assertTrue(info.secondary_ip_game_address_used)
        self.assertEqual(
            info.secondary_ip_capability_address,
            SECONDARY,
        )
        self.assertEqual(
            info.secondary_ip_capability_interface_index,
            19,
        )

    def test_tcp_and_udp_bind_host_are_passed_to_adapter(self):
        for adapter_type in (
            ADAPTER_TYPE_TCP_FORWARD,
            ADAPTER_TYPE_LOCAL_UDP_BRIDGE,
        ):
            with self.subTest(adapter_type=adapter_type):
                plans = _MutablePlanBuilder(marker_present=True)
                adapters = _FakeAdapterManager()
                manager = SessionManager(
                    advertised_address_builder=plans,
                    adapter_manager=adapters,
                )
                config = AdapterConfig(
                    enabled=True,
                    adapter_type=adapter_type,
                    bind_host="127.0.0.1",
                    bind_port=PORT,
                    target_host="127.0.0.1",
                    target_port=27015,
                )

                info = manager.join_session({
                    "server_host": "127.0.0.1",
                    "room_id": "ABC234",
                    "player_name": "Joiner",
                    "adapter_config": config.to_dict(),
                })

                self.assertEqual(adapters.configure_hosts, [SECONDARY])
                self.assertEqual(info.adapter_status.bind_host, SECONDARY)
                self.assertEqual(info.adapter_status.bind_port, PORT)
                self.assertEqual(info.advertised_address.source, "secondary_ip")

    def test_secondary_bind_failure_restarts_adapter_on_localhost(self):
        plans = _MutablePlanBuilder(marker_present=True)
        adapters = _FakeAdapterManager(fail_secondary=True)
        manager = SessionManager(
            advertised_address_builder=plans,
            adapter_manager=adapters,
        )

        info = self._join(manager)

        self.assertEqual(
            adapters.configure_hosts,
            [SECONDARY, "127.0.0.1"],
        )
        self.assertEqual(info.adapter_status.status, "ready")
        self.assertEqual(info.advertised_address.source, "localhost")
        self.assertEqual(info.advertised_address.host, "127.0.0.1")
        self.assertTrue(info.advertised_address.bind_verified)
        self.assertEqual(info.secondary_ip_bind_address, SECONDARY)
        self.assertEqual(
            info.advertised_address.reason,
            "managed_secondary_actual_bind_failed",
        )
        diagnostics = info.adapter_status.payload_diagnostics
        self.assertEqual(diagnostics["marker_adapter_guid"], GUID)
        self.assertEqual(diagnostics["marker_interface_index"], 19)
        self.assertEqual(diagnostics["marker_ip_address"], SECONDARY)

    def test_running_session_does_not_hot_switch_but_next_session_rechecks(self):
        plans = _MutablePlanBuilder(marker_present=False)
        adapters = _FakeAdapterManager()
        manager = SessionManager(
            advertised_address_builder=plans,
            adapter_manager=adapters,
        )

        first = self._join(manager)
        plans.marker_present = True
        same = manager.get_session(first.session_id)
        second = self._join(manager)

        self.assertEqual(same.advertised_address.source, "localhost")
        self.assertEqual(second.advertised_address.source, "secondary_ip")
        self.assertEqual(plans.calls, 2)

    def test_json_serialization_and_legacy_connection_are_both_present(self):
        plans = _MutablePlanBuilder(marker_present=False)
        manager = SessionManager(
            advertised_address_builder=plans,
            adapter_manager=_FakeAdapterManager(),
        )
        data = self._join(manager).to_dict()

        self.assertEqual(
            data["advertised_address"],
            {
                "host": "127.0.0.1",
                "port": PORT,
                "source": "localhost",
                "bind_verified": True,
                "confidence": "safe",
                "reason": "no_managed_secondary_ip",
            },
        )
        self.assertIn(
            "local_game_connection",
            data["adapter_status"]["payload_diagnostics"],
        )
        self.assertEqual(
            data["secondary_ip_capability_status"],
            "unavailable",
        )
        self.assertEqual(
            data["secondary_ip_capability_reason"],
            "no_managed_secondary_ip",
        )
        self.assertEqual(
            data["secondary_ip_advertise_status"],
            "localhost_fallback",
        )
        self.assertFalse(data["secondary_ip_game_address_used"])

    def _create_with_host_alias(self, factory):
        plan = AdvertisedAddressPlan(
            bind_host="127.0.0.1",
            local_game_port=PORT,
            reason=(
                "bundle_create_secondary_bind_not_supported_"
                "fallback_localhost"
            ),
            marker_present=True,
            adapter_guid=GUID,
            interface_index=19,
            interface_alias="Ethernet",
            marker_ip_address=SECONDARY,
            marker_prefix_length=24,
            marker_skip_as_source=True,
        )
        manager = SessionManager(
            advertised_address_builder=_FixedPlanBuilder(plan),
            adapter_manager=_FakeAdapterManager(),
            host_alias_factory=factory,
        )
        config = _bundle_config()
        config.target_port = PORT

        info = manager.create_session({
            "server_host": "127.0.0.1",
            "player_name": "Creator",
            "game_server_port": PORT,
            "adapter_config": config.to_dict(),
        })
        return manager, info

    def test_bundle_create_alias_success_advertises_secondary_ip(self):
        aliases = _HostAliasFactory()
        manager, info = self._create_with_host_alias(aliases)
        self.addCleanup(manager.stop_session, info.session_id)

        self.assertEqual(len(aliases.created), 1)
        alias = aliases.created[0]
        self.assertEqual(alias.profile.local_bind_host, SECONDARY)
        self.assertEqual(alias.profile.local_bind_port, PORT)
        self.assertEqual(alias.profile.remote_target_host, "127.0.0.1")
        self.assertEqual(alias.profile.remote_target_port, PORT)
        self.assertEqual(info.advertised_address.source, "secondary_ip")
        self.assertEqual(info.advertised_address.host, SECONDARY)
        self.assertEqual(info.advertised_address.port, PORT)
        self.assertTrue(info.advertised_address.bind_verified)
        self.assertEqual(
            info.advertised_address.reason,
            HOST_ALIAS_BIND_VERIFIED,
        )
        self.assertEqual(info.adapter_bind_mode, "host_local_alias")
        self.assertEqual(info.secondary_ip_capability_status, "advertised")
        self.assertEqual(info.secondary_ip_advertise_status, "advertised")
        self.assertTrue(info.secondary_ip_game_address_used)
        diagnostics = info.adapter_status.payload_diagnostics
        self.assertTrue(diagnostics["host_local_alias"]["tcp_available"])
        self.assertTrue(diagnostics["host_local_alias"]["udp_available"])

    def test_bundle_create_alias_failure_keeps_verified_localhost_fallback(self):
        aliases = _HostAliasFactory(HOST_ALIAS_PORT_IN_USE)
        manager, info = self._create_with_host_alias(aliases)

        self.assertEqual(info.advertised_address.source, "localhost")
        self.assertEqual(
            info.advertised_address.reason,
            HOST_ALIAS_PORT_IN_USE,
        )
        self.assertEqual(info.secondary_ip_capability_status, "verified")
        self.assertEqual(info.secondary_ip_capability_address, SECONDARY)
        self.assertEqual(
            info.secondary_ip_capability_interface_index,
            19,
        )
        self.assertEqual(
            info.secondary_ip_capability_interface_alias,
            "Ethernet",
        )
        self.assertEqual(
            info.secondary_ip_capability_reason,
            "managed_secondary_marker_observed_verified",
        )
        self.assertEqual(
            info.secondary_ip_advertise_status,
            "localhost_fallback",
        )
        self.assertFalse(info.secondary_ip_game_address_used)
        self.assertEqual(info.adapter_bind_mode, "loopback")
        diagnostics = info.adapter_status.payload_diagnostics
        self.assertEqual(
            diagnostics["secondary_ip_capability_status"],
            "verified",
        )
        self.assertEqual(
            diagnostics["secondary_ip_advertise_status"],
            "localhost_fallback",
        )
        self.assertFalse(diagnostics["secondary_ip_game_address_used"])
        self.assertEqual(
            diagnostics["host_local_alias"]["reason"],
            HOST_ALIAS_PORT_IN_USE,
        )
        self.assertFalse(diagnostics["host_local_alias"]["tcp_available"])
        self.assertFalse(diagnostics["host_local_alias"]["udp_available"])

    def test_bundle_create_without_marker_never_starts_alias(self):
        aliases = _HostAliasFactory()
        manager = SessionManager(
            advertised_address_builder=_MutablePlanBuilder(marker_present=False),
            adapter_manager=_FakeAdapterManager(),
            host_alias_factory=aliases,
        )
        config = _bundle_config()
        config.target_port = PORT

        info = manager.create_session({
            "server_host": "127.0.0.1",
            "player_name": "Creator",
            "game_server_port": PORT,
            "adapter_config": config.to_dict(),
        })

        self.assertEqual(aliases.created, [])
        self.assertEqual(info.advertised_address.source, "localhost")
        self.assertEqual(
            info.advertised_address.reason,
            "no_managed_secondary_ip",
        )
        self.assertEqual(info.secondary_ip_capability_status, "unavailable")

    def test_stop_session_stops_host_alias(self):
        aliases = _HostAliasFactory()
        manager, info = self._create_with_host_alias(aliases)
        alias = aliases.created[0]

        manager.stop_session(info.session_id)

        self.assertEqual(alias.stop_count, 1)
        self.assertFalse(alias.running)
        diagnostics = info.adapter_status.payload_diagnostics["host_local_alias"]
        self.assertEqual(diagnostics["status"], "stopped")
        self.assertFalse(diagnostics["tcp_available"])
        self.assertFalse(diagnostics["udp_available"])

    def test_advertised_address_model_serializes(self):
        address = AdvertisedAddress(
            host=SECONDARY,
            port=PORT,
            source="secondary_ip",
            bind_verified=True,
            confidence="experimental",
            reason="managed_secondary_ip_bind_verified",
        )
        self.assertEqual(address.to_dict()["host"], SECONDARY)


if __name__ == "__main__":
    unittest.main()
