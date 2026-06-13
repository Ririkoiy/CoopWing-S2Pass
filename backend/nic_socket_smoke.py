# -*- coding: utf-8 -*-
"""Read-only IPv4 socket bind smoke diagnostics (v0.5-C4)."""

from __future__ import annotations

import dataclasses
import errno
import ipaddress
import socket
from typing import Any, Callable, Dict, List, Optional

from backend.nic_detector import ObservedAdapterState, ObservedNetworkState
from backend.nic_planner import find_adapter_by_guid


SCHEMA_VERSION = "0.5-C4"


@dataclasses.dataclass(frozen=True)
class SocketSmokeRequest:
    selected_adapter_guid: Optional[str]
    host: Optional[str]
    port: Any = 0
    tcp: bool = True
    udp: bool = True
    broadcast: bool = False
    allow_broadcast_send: bool = False
    expected_interface_index: Optional[int] = None


@dataclasses.dataclass(frozen=True)
class SocketBindSmokeResult:
    attempted: bool
    ok: Optional[bool]
    error_code: Optional[str] = None
    error_message: Optional[str] = None

    def to_dict(self) -> Dict[str, Any]:
        return dataclasses.asdict(self)


@dataclasses.dataclass(frozen=True)
class BroadcastCapabilityResult:
    attempted: bool
    ok: Optional[bool]
    limited_broadcast: str
    directed_broadcast: Optional[str]
    sent_packet: bool = False
    error_code: Optional[str] = None
    error_message: Optional[str] = None

    def to_dict(self) -> Dict[str, Any]:
        return dataclasses.asdict(self)


@dataclasses.dataclass(frozen=True)
class NicSocketSmokeResult:
    schema_version: str
    ok: bool
    selected_adapter_guid: Optional[str]
    interface_index: Optional[int]
    host: Optional[str]
    requested_port: Any
    effective_tcp_port: Optional[int]
    effective_udp_port: Optional[int]
    tcp_bind: SocketBindSmokeResult
    udp_bind: SocketBindSmokeResult
    broadcast_capability: BroadcastCapabilityResult
    pre_state: Optional[Dict[str, Any]]
    post_state: Optional[Dict[str, Any]]
    primary_ipv4_unchanged: Optional[bool]
    primary_prefix_unchanged: Optional[bool]
    dhcp_unchanged: Optional[bool]
    default_route_unchanged: Optional[bool]
    adapter_identity_unchanged: Optional[bool]
    existing_secondary_preserved: Optional[bool]
    commands_executed: List[str]
    warnings: List[Dict[str, str]]
    errors: List[Dict[str, str]]

    def to_dict(self) -> Dict[str, Any]:
        payload = dataclasses.asdict(self)
        payload["tcp_bind"] = self.tcp_bind.to_dict()
        payload["udp_bind"] = self.udp_bind.to_dict()
        payload["broadcast_capability"] = self.broadcast_capability.to_dict()
        return payload


class NicSocketSmoke:
    """Runs local socket bind checks without NIC or marker mutation."""

    def __init__(
        self,
        observe: Callable[[], ObservedNetworkState],
        socket_factory: Callable[..., Any] = socket.socket,
    ) -> None:
        self._observe = observe
        self._socket_factory = socket_factory

    def run(self, request: SocketSmokeRequest) -> NicSocketSmokeResult:
        errors: List[Dict[str, str]] = []
        warnings: List[Dict[str, str]] = []
        tcp_result = SocketBindSmokeResult(False, None)
        udp_result = SocketBindSmokeResult(False, None)
        effective_tcp_port: Optional[int] = None
        effective_udp_port: Optional[int] = None

        guid = (
            request.selected_adapter_guid.strip()
            if isinstance(request.selected_adapter_guid, str)
            else None
        )
        host = request.host.strip() if isinstance(request.host, str) else None
        pre_network = self._safe_observe(errors, "pre_observe_failed")
        pre_adapter = (
            find_adapter_by_guid(pre_network, guid)
            if pre_network is not None and guid
            else None
        )
        if not guid:
            _append_error(errors, "selected_adapter_guid_missing", "selected adapter GUID is required")
        elif pre_adapter is None:
            _append_error(errors, "selected_adapter_not_found", "selected adapter was not observed")

        port = _valid_port(request.port)
        if port is None:
            _append_error(errors, "invalid_port", "port must be an integer from 0 through 65535")
        if request.tcp is not True and request.udp is not True:
            _append_error(errors, "no_socket_protocol_selected", "tcp or udp must be enabled")

        parsed_host = _parse_ipv4(host)
        if parsed_host is None:
            _append_error(errors, "invalid_host", "host must be a valid IPv4 address")
        elif pre_adapter is not None and not _host_allowed(parsed_host, pre_adapter):
            _append_error(
                errors,
                "host_not_on_selected_adapter",
                "host must be loopback, the selected adapter primary IPv4, or an existing secondary IPv4",
            )

        if (
            pre_adapter is not None
            and request.expected_interface_index is not None
            and request.expected_interface_index != pre_adapter.interface_index
        ):
            _append_error(errors, "interface_index_mismatch", "selected adapter interface index changed")

        pre_digest = _adapter_digest(pre_adapter)
        if not errors and host is not None and port is not None:
            if request.tcp:
                tcp_result, effective_tcp_port = self._bind_tcp(host, port)
                if tcp_result.ok is False:
                    _append_error(
                        errors,
                        tcp_result.error_code or "tcp_bind_failed",
                        tcp_result.error_message or "TCP bind failed",
                    )
            if request.udp:
                udp_result, effective_udp_port = self._bind_udp(host, port)
                if udp_result.ok is False:
                    _append_error(
                        errors,
                        udp_result.error_code or "udp_bind_failed",
                        udp_result.error_message or "UDP bind failed",
                    )

        broadcast_result = self._broadcast_result(
            request=request,
            adapter=pre_adapter,
            host=host,
            runnable=not errors,
            warnings=warnings,
        )
        if broadcast_result.ok is False:
            _append_error(
                errors,
                broadcast_result.error_code or "broadcast_setup_failed",
                broadcast_result.error_message or "broadcast capability setup failed",
            )

        post_adapter: Optional[ObservedAdapterState] = None
        if pre_adapter is not None:
            post_network = self._safe_observe(errors, "post_observe_failed")
            if post_network is not None:
                post_adapter = find_adapter_by_guid(post_network, guid)
                if post_adapter is None:
                    _append_error(
                        errors,
                        "post_adapter_missing",
                        "selected adapter was missing after socket smoke",
                    )
        post_digest = _adapter_digest(post_adapter)
        drift = _compare_digests(pre_digest, post_digest)
        for field, unchanged in drift.items():
            if unchanged is False:
                code = field.replace("_unchanged", "_changed")
                _append_error(errors, code, code.replace("_", " "))

        requested_binds_ok = (
            (not request.tcp or tcp_result.ok is True)
            and (not request.udp or udp_result.ok is True)
        )
        if request.broadcast and broadcast_result.ok is not True:
            requested_binds_ok = False

        return NicSocketSmokeResult(
            schema_version=SCHEMA_VERSION,
            ok=not errors and requested_binds_ok and all(
                value is True for value in drift.values()
            ),
            selected_adapter_guid=guid,
            interface_index=pre_adapter.interface_index if pre_adapter else None,
            host=host,
            requested_port=request.port,
            effective_tcp_port=effective_tcp_port,
            effective_udp_port=effective_udp_port,
            tcp_bind=tcp_result,
            udp_bind=udp_result,
            broadcast_capability=broadcast_result,
            pre_state=pre_digest,
            post_state=post_digest,
            primary_ipv4_unchanged=drift["primary_ipv4_unchanged"],
            primary_prefix_unchanged=drift["primary_prefix_unchanged"],
            dhcp_unchanged=drift["dhcp_unchanged"],
            default_route_unchanged=drift["default_route_unchanged"],
            adapter_identity_unchanged=drift["adapter_identity_unchanged"],
            existing_secondary_preserved=drift["existing_secondary_unchanged"],
            commands_executed=[],
            warnings=warnings,
            errors=errors,
        )

    def _bind_tcp(
        self, host: str, port: int
    ) -> tuple[SocketBindSmokeResult, Optional[int]]:
        sock = None
        try:
            sock = self._socket_factory(socket.AF_INET, socket.SOCK_STREAM)
            sock.bind((host, port))
            sock.listen(1)
            effective_port = int(sock.getsockname()[1])
            return SocketBindSmokeResult(True, True), effective_port
        except Exception as exc:
            code, message = _socket_error(exc)
            return SocketBindSmokeResult(True, False, code, message), None
        finally:
            if sock is not None:
                sock.close()

    def _bind_udp(
        self, host: str, port: int
    ) -> tuple[SocketBindSmokeResult, Optional[int]]:
        sock = None
        try:
            sock = self._socket_factory(socket.AF_INET, socket.SOCK_DGRAM)
            sock.bind((host, port))
            effective_port = int(sock.getsockname()[1])
            return SocketBindSmokeResult(True, True), effective_port
        except Exception as exc:
            code, message = _socket_error(exc)
            return SocketBindSmokeResult(True, False, code, message), None
        finally:
            if sock is not None:
                sock.close()

    def _broadcast_result(
        self,
        *,
        request: SocketSmokeRequest,
        adapter: Optional[ObservedAdapterState],
        host: Optional[str],
        runnable: bool,
        warnings: List[Dict[str, str]],
    ) -> BroadcastCapabilityResult:
        limited = "255.255.255.255"
        directed = _directed_broadcast(adapter)
        if not request.broadcast:
            return BroadcastCapabilityResult(False, None, limited, directed)
        if not runnable or adapter is None or host is None:
            return BroadcastCapabilityResult(
                False,
                None,
                limited,
                directed,
                error_code="broadcast_prerequisite_failed",
                error_message="broadcast capability setup was skipped",
            )

        sock = None
        try:
            sock = self._socket_factory(socket.AF_INET, socket.SOCK_DGRAM)
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
            sock.bind((host, 0))
            if request.allow_broadcast_send:
                warnings.append({
                    "code": "broadcast_send_not_implemented",
                    "message": "v0.5-C4 checks broadcast socket setup but does not send packets",
                })
            return BroadcastCapabilityResult(True, True, limited, directed)
        except Exception as exc:
            code, message = _socket_error(exc)
            return BroadcastCapabilityResult(
                True,
                False,
                limited,
                directed,
                error_code=code,
                error_message=message,
            )
        finally:
            if sock is not None:
                sock.close()

    def _safe_observe(
        self,
        errors: List[Dict[str, str]],
        code: str,
    ) -> Optional[ObservedNetworkState]:
        try:
            state = self._observe()
            if not isinstance(state, ObservedNetworkState):
                raise TypeError("observer returned an unsupported payload")
            if state.last_error:
                _append_error(errors, code, state.last_error)
                return None
            return state
        except Exception as exc:
            _append_error(errors, code, f"NIC observation failed: {exc}")
            return None


def _append_error(errors: List[Dict[str, str]], code: str, message: str) -> None:
    if not any(item["code"] == code for item in errors):
        errors.append({"code": code, "message": message})


def _valid_port(value: Any) -> Optional[int]:
    if isinstance(value, bool) or not isinstance(value, int):
        return None
    return value if 0 <= value <= 65535 else None


def _parse_ipv4(value: Optional[str]) -> Optional[str]:
    try:
        return str(ipaddress.IPv4Address(value)) if value is not None else None
    except ipaddress.AddressValueError:
        return None


def _host_allowed(host: str, adapter: ObservedAdapterState) -> bool:
    if host == "127.0.0.1" or host == adapter.primary_ipv4:
        return True
    return host in {entry.ip_address for entry in adapter.existing_secondary_ipv4}


def _directed_broadcast(adapter: Optional[ObservedAdapterState]) -> Optional[str]:
    if adapter is None:
        return None
    candidate = adapter.broadcast_candidates.directed_broadcast
    if candidate:
        return candidate
    try:
        network = ipaddress.IPv4Network(
            f"{adapter.primary_ipv4}/{adapter.primary_prefix_length}",
            strict=False,
        )
        return str(network.broadcast_address)
    except (ipaddress.AddressValueError, ipaddress.NetmaskValueError, TypeError):
        return None


def _adapter_digest(
    adapter: Optional[ObservedAdapterState],
) -> Optional[Dict[str, Any]]:
    if adapter is None:
        return None
    secondaries = sorted([
        (
            entry.ip_address,
            entry.prefix_length,
            entry.skip_as_source,
            entry.source,
        )
        for entry in adapter.existing_secondary_ipv4
    ], key=lambda item: (
        item[0],
        item[1] if item[1] is not None else -1,
        str(item[2]),
        item[3] or "",
    ))
    return {
        "adapter_guid": adapter.adapter_guid,
        "interface_index": adapter.interface_index,
        "primary_ipv4": adapter.primary_ipv4,
        "primary_prefix_length": adapter.primary_prefix_length,
        "dhcp_enabled": adapter.dhcp_enabled,
        "default_route_digest": (
            adapter.default_route.route_digest
            if adapter.default_route is not None
            else None
        ),
        "existing_secondary_ipv4": [
            {
                "ip_address": ip,
                "prefix_length": prefix,
                "skip_as_source": skip,
                "source": source,
            }
            for ip, prefix, skip, source in secondaries
        ],
    }


def _compare_digests(
    pre: Optional[Dict[str, Any]],
    post: Optional[Dict[str, Any]],
) -> Dict[str, Optional[bool]]:
    if pre is None or post is None:
        return {
            "primary_ipv4_unchanged": None,
            "primary_prefix_unchanged": None,
            "dhcp_unchanged": None,
            "default_route_unchanged": None,
            "adapter_identity_unchanged": None,
            "existing_secondary_unchanged": None,
        }
    return {
        "primary_ipv4_unchanged": pre["primary_ipv4"] == post["primary_ipv4"],
        "primary_prefix_unchanged": (
            pre["primary_prefix_length"] == post["primary_prefix_length"]
        ),
        "dhcp_unchanged": pre["dhcp_enabled"] == post["dhcp_enabled"],
        "default_route_unchanged": (
            pre["default_route_digest"] == post["default_route_digest"]
        ),
        "adapter_identity_unchanged": (
            pre["adapter_guid"] == post["adapter_guid"]
            and pre["interface_index"] == post["interface_index"]
        ),
        "existing_secondary_unchanged": (
            pre["existing_secondary_ipv4"] == post["existing_secondary_ipv4"]
        ),
    }


def _socket_error(exc: Exception) -> tuple[str, str]:
    value = getattr(exc, "errno", None)
    if isinstance(exc, (socket.gaierror, ValueError)):
        return "invalid_host", str(exc)
    if value in (errno.EADDRNOTAVAIL, 10049):
        return "address_not_available", str(exc)
    if value in (errno.EADDRINUSE, 10048):
        return "port_in_use", str(exc)
    if value in (errno.EACCES, errno.EPERM, 10013):
        return "permission_denied", str(exc)
    return "socket_error", str(exc)
