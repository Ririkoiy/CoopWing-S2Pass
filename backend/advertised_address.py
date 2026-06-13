"""Read-only game-visible address selection for v0.5-C4b."""
from __future__ import annotations

import contextlib
import dataclasses
from typing import Any, Callable, Dict, Optional

from backend.models import (
    ADAPTER_TYPE_BUNDLE,
    ADAPTER_TYPE_TCP_FORWARD,
    ADAPTER_TYPE_TCP_RELAY,
    AdapterConfig,
    AdapterStatus,
    AdvertisedAddress,
    BUNDLE_RULE_TCP_RELAY,
    BUNDLE_RULE_UDP_RAW_BRIDGE,
)
from backend.nic_detector import ObservedNetworkState
from backend.nic_planner import find_adapter_by_guid
from backend.nic_socket_smoke import NicSocketSmoke, SocketSmokeRequest


LOCALHOST = "127.0.0.1"


@dataclasses.dataclass(frozen=True)
class AdvertisedAddressPlan:
    """Frozen address decision made before adapters start."""
    bind_host: str
    local_game_port: int
    reason: str
    marker_present: bool = False
    secondary_ip: Optional[str] = None
    adapter_guid: Optional[str] = None
    interface_index: Optional[int] = None
    interface_alias: Optional[str] = None
    marker_ip_address: Optional[str] = None
    marker_prefix_length: Optional[int] = None
    marker_skip_as_source: Optional[bool] = None
    attempted_bind_address: Optional[str] = None

    @property
    def secondary_candidate(self) -> bool:
        return self.secondary_ip is not None

    def initial_address(self) -> AdvertisedAddress:
        return AdvertisedAddress(
            host=LOCALHOST,
            port=self.local_game_port,
            source="localhost",
            bind_verified=False,
            confidence="safe",
            reason=self.reason,
        )


class AdvertisedAddressBuilder:
    """Selects a bind host without mutating NIC state or marker ownership."""

    def __init__(
        self,
        *,
        observe: Callable[[], ObservedNetworkState],
        get_managed_secondary_marker: Callable[[], Optional[Dict[str, Any]]],
        socket_smoke: NicSocketSmoke,
        mutation_guard: Optional[Any] = None,
    ) -> None:
        self._observe = observe
        self._get_marker = get_managed_secondary_marker
        self._socket_smoke = socket_smoke
        self._mutation_guard = mutation_guard

    def prepare(
        self,
        adapter_config: Optional[AdapterConfig],
        local_game_port: int,
    ) -> AdvertisedAddressPlan:
        port = _valid_local_game_port(local_game_port)
        if adapter_config is None or not adapter_config.enabled:
            return AdvertisedAddressPlan(
                bind_host=LOCALHOST,
                local_game_port=port,
                reason="localhost_default",
            )

        bundle_create_fallback = (
            adapter_config.adapter_type == ADAPTER_TYPE_BUNDLE
            and adapter_config.target_port not in (None, 0)
        )

        guard = (
            self._mutation_guard
            if self._mutation_guard is not None
            else contextlib.nullcontext()
        )
        with guard:
            marker = self._get_marker()
            if not marker:
                return AdvertisedAddressPlan(
                    bind_host=LOCALHOST,
                    local_game_port=port,
                    reason="no_managed_secondary_ip",
                )

            ip_address = _marker_str(marker, "ip_address")
            adapter_guid = _marker_str(marker, "adapter_guid")
            interface_index = _marker_int(marker, "interface_index")
            prefix_length = _marker_int(marker, "prefix_length")
            skip_as_source = marker.get("skip_as_source")
            marker_fields = {
                "marker_present": True,
                "adapter_guid": adapter_guid,
                "interface_index": interface_index,
                "marker_ip_address": ip_address,
                "marker_prefix_length": prefix_length,
                "marker_skip_as_source": (
                    skip_as_source if isinstance(skip_as_source, bool) else None
                ),
            }
            if ip_address is None or adapter_guid is None or interface_index is None:
                return AdvertisedAddressPlan(
                    bind_host=LOCALHOST,
                    local_game_port=port,
                    reason="managed_secondary_marker_invalid",
                    **marker_fields,
                )
            if skip_as_source is not True:
                return AdvertisedAddressPlan(
                    bind_host=LOCALHOST,
                    local_game_port=port,
                    reason="managed_secondary_skip_as_source_invalid",
                    **marker_fields,
                )

            try:
                observed = self._observe()
            except Exception:
                return AdvertisedAddressPlan(
                    bind_host=LOCALHOST,
                    local_game_port=port,
                    reason="managed_secondary_observe_failed",
                    **marker_fields,
                )
            adapter = find_adapter_by_guid(observed, adapter_guid)
            if adapter is None:
                return AdvertisedAddressPlan(
                    bind_host=LOCALHOST,
                    local_game_port=port,
                    reason="managed_secondary_adapter_missing",
                    **marker_fields,
                )
            if adapter.interface_index != interface_index:
                return AdvertisedAddressPlan(
                    bind_host=LOCALHOST,
                    local_game_port=port,
                    reason="managed_secondary_adapter_missing",
                    interface_alias=adapter.adapter_alias,
                    **marker_fields,
                )

            observed_entry = next(
                (
                    entry
                    for entry in adapter.existing_secondary_ipv4
                    if entry.ip_address == ip_address
                ),
                None,
            )
            if observed_entry is None:
                return AdvertisedAddressPlan(
                    bind_host=LOCALHOST,
                    local_game_port=port,
                    reason="managed_secondary_ip_missing",
                    interface_alias=adapter.adapter_alias,
                    **marker_fields,
                )
            if observed_entry.skip_as_source is not True:
                return AdvertisedAddressPlan(
                    bind_host=LOCALHOST,
                    local_game_port=port,
                    reason="managed_secondary_skip_as_source_invalid",
                    interface_alias=adapter.adapter_alias,
                    **marker_fields,
                )

            if bundle_create_fallback:
                return AdvertisedAddressPlan(
                    bind_host=LOCALHOST,
                    local_game_port=port,
                    reason=(
                        "bundle_create_secondary_bind_not_supported_"
                        "fallback_localhost"
                    ),
                    interface_alias=adapter.adapter_alias,
                    **marker_fields,
                )

            tcp, udp = _smoke_protocols(adapter_config)
            try:
                smoke = self._socket_smoke.run(SocketSmokeRequest(
                    selected_adapter_guid=adapter_guid,
                    expected_interface_index=interface_index,
                    host=ip_address,
                    port=port,
                    tcp=tcp,
                    udp=udp,
                    broadcast=False,
                    allow_broadcast_send=False,
                ))
            except Exception:
                smoke = None
            if smoke is None or not smoke.ok:
                return AdvertisedAddressPlan(
                    bind_host=LOCALHOST,
                    local_game_port=port,
                    reason="managed_secondary_socket_smoke_failed",
                    interface_alias=adapter.adapter_alias,
                    **marker_fields,
                )

            return AdvertisedAddressPlan(
                bind_host=ip_address,
                local_game_port=port,
                reason="managed_secondary_ip_pending_adapter_bind",
                marker_present=True,
                secondary_ip=ip_address,
                adapter_guid=adapter_guid,
                interface_index=interface_index,
                interface_alias=adapter.adapter_alias,
                marker_ip_address=ip_address,
                marker_prefix_length=prefix_length,
                marker_skip_as_source=True,
                attempted_bind_address=ip_address,
            )


def advertised_address_from_status(
    status: Optional[AdapterStatus],
    *,
    source: str,
    reason: str,
    fallback_port: int,
) -> AdvertisedAddress:
    host, port = local_game_connection_from_status(status)
    if source == "secondary_ip":
        return AdvertisedAddress(
            host=host or LOCALHOST,
            port=port or _valid_local_game_port(fallback_port),
            source="secondary_ip",
            bind_verified=True,
            confidence="experimental",
            reason=reason,
        )
    return AdvertisedAddress(
        host=LOCALHOST,
        port=port or _valid_local_game_port(fallback_port),
        source="localhost",
        bind_verified=bool(
            status is not None
            and status.status == "ready"
            and host == LOCALHOST
            and port
        ),
        confidence="safe",
        reason=reason,
    )


def secondary_adapter_bind_verified(
    status: Optional[AdapterStatus],
    expected_host: str,
    expected_port: int = 0,
) -> bool:
    if status is None or status.status != "ready":
        return False
    if status.adapter_type != ADAPTER_TYPE_BUNDLE:
        return (
            status.bind_host == expected_host
            and isinstance(status.bind_port, int)
            and status.bind_port > 0
            and (expected_port <= 0 or status.bind_port == expected_port)
        )

    host, port = local_game_connection_from_status(status)
    if host != expected_host or port is None or port <= 0:
        return False
    if expected_port > 0 and port != expected_port:
        return False
    diagnostics = status.payload_diagnostics or {}
    rules = diagnostics.get("rules")
    if isinstance(rules, list) and rules:
        return all(
            _bundle_rule_bound(rules, kind, expected_host, port)
            for kind in (BUNDLE_RULE_TCP_RELAY, BUNDLE_RULE_UDP_RAW_BRIDGE)
        )
    bind_results = diagnostics.get("bind_results")
    if not isinstance(bind_results, list):
        return False
    return all(
        _bundle_bind_result_verified(
            bind_results,
            kind,
            expected_host,
            port,
        )
        for kind in (BUNDLE_RULE_TCP_RELAY, BUNDLE_RULE_UDP_RAW_BRIDGE)
    )


def local_game_connection_from_status(
    status: Optional[AdapterStatus],
) -> tuple[Optional[str], Optional[int]]:
    if status is None:
        return None, None
    diagnostics = status.payload_diagnostics or {}
    connection = diagnostics.get("local_game_connection")
    if isinstance(connection, dict):
        host = connection.get("host")
        port = connection.get("port")
        if isinstance(host, str) and isinstance(port, int) and port > 0:
            return host, port
    if (
        status.status == "ready"
        and isinstance(status.bind_host, str)
        and isinstance(status.bind_port, int)
        and status.bind_port > 0
    ):
        return status.bind_host, status.bind_port
    return None, None


def attach_address_diagnostics(
    status: Optional[AdapterStatus],
    advertised_address: Optional[AdvertisedAddress],
    plan: Optional[AdvertisedAddressPlan] = None,
) -> None:
    if status is None:
        return
    diagnostics = dict(status.payload_diagnostics or {})
    host, port = local_game_connection_from_status(status)
    if "local_game_connection" not in diagnostics and host and port:
        diagnostics["local_game_connection"] = {"host": host, "port": port}
    if advertised_address is not None:
        diagnostics["advertised_address"] = advertised_address.to_dict()
    if plan is not None:
        diagnostics.update(
            secondary_ip_session_diagnostics(plan, advertised_address)
        )
        diagnostics.update({
            "secondary_ip_reason": plan.reason,
            "managed_marker_present": plan.marker_present,
            "marker_adapter_guid": plan.adapter_guid,
            "marker_interface_index": plan.interface_index,
            "marker_ip_address": plan.marker_ip_address,
            "marker_prefix_length": plan.marker_prefix_length,
            "marker_skip_as_source": plan.marker_skip_as_source,
            "target_interface": (
                {
                    "adapter_guid": plan.adapter_guid,
                    "interface_index": plan.interface_index,
                    "interface_alias": plan.interface_alias,
                }
                if plan.adapter_guid is not None or plan.interface_index is not None
                else None
            ),
            "secondary_bind_address": plan.attempted_bind_address,
        })
    status.payload_diagnostics = diagnostics


def secondary_ip_session_diagnostics(
    plan: AdvertisedAddressPlan,
    advertised_address: Optional[AdvertisedAddress],
) -> Dict[str, Any]:
    """Separate managed Secondary IP capability from game-address use."""
    advertised = (
        advertised_address is not None
        and advertised_address.source == "secondary_ip"
    )
    if advertised:
        capability_status = "advertised"
        capability_reason = advertised_address.reason
        advertise_status = "advertised"
    elif plan.reason in {
        "bundle_create_secondary_bind_not_supported_fallback_localhost",
        "host_local_alias_bind_failed",
        "host_local_alias_port_in_use",
        "host_local_alias_not_supported",
    }:
        capability_status = "verified"
        capability_reason = "managed_secondary_marker_observed_verified"
        advertise_status = (
            "not_supported_for_create"
            if plan.reason
            == "bundle_create_secondary_bind_not_supported_fallback_localhost"
            else "localhost_fallback"
        )
    elif plan.secondary_candidate:
        capability_status = "verified"
        capability_reason = "managed_secondary_marker_observed_verified"
        advertise_status = "localhost_fallback"
    elif plan.marker_present:
        capability_status = "failed"
        capability_reason = plan.reason
        advertise_status = "failed"
    elif plan.reason == "localhost_default":
        capability_status = "not_applicable"
        capability_reason = plan.reason
        advertise_status = "not_applicable"
    else:
        capability_status = "unavailable"
        capability_reason = plan.reason
        advertise_status = "localhost_fallback"

    advertise_reason = (
        advertised_address.reason
        if advertised_address is not None and advertised_address.reason
        else plan.reason
    )
    return {
        "secondary_ip_capability_status": capability_status,
        "secondary_ip_capability_address": plan.marker_ip_address,
        "secondary_ip_capability_interface_index": plan.interface_index,
        "secondary_ip_capability_interface_alias": plan.interface_alias,
        "secondary_ip_capability_reason": capability_reason,
        "secondary_ip_advertise_status": advertise_status,
        "secondary_ip_advertise_reason": advertise_reason,
        "secondary_ip_game_address_used": advertised,
    }


def _smoke_protocols(config: AdapterConfig) -> tuple[bool, bool]:
    if config.adapter_type in {ADAPTER_TYPE_TCP_FORWARD, ADAPTER_TYPE_TCP_RELAY}:
        return True, False
    if config.adapter_type == ADAPTER_TYPE_BUNDLE:
        return True, True
    return False, True


def _bundle_rule_bound(
    rules: list[Any],
    kind: str,
    host: str,
    port: int,
) -> bool:
    for rule in rules:
        if not isinstance(rule, dict) or rule.get("kind") != kind:
            continue
        return (
            rule.get("running") is True
            and rule.get("local_bind_host") == host
            and rule.get("local_bind_port") == port
        )
    return False


def _bundle_bind_result_verified(
    bind_results: list[Any],
    kind: str,
    host: str,
    port: int,
) -> bool:
    for result in bind_results:
        if not isinstance(result, dict) or result.get("rule_kind") != kind:
            continue
        return (
            result.get("status") == "bound"
            and result.get("host") == host
            and result.get("port") == port
        )
    return False


def _marker_str(marker: Dict[str, Any], key: str) -> Optional[str]:
    value = marker.get(key)
    return value.strip() if isinstance(value, str) and value.strip() else None


def _marker_int(marker: Dict[str, Any], key: str) -> Optional[int]:
    value = marker.get(key)
    return value if type(value) is int else None


def _valid_local_game_port(value: int) -> int:
    return value if type(value) is int and 0 <= value <= 65535 else 0
