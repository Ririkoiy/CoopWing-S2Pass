# -*- coding: utf-8 -*-
"""Read-only Windows NIC detector (v0.5-A).

Purpose
-------
Collect Windows network adapter facts into an ``observed_state`` model.

This module is STRICTLY READ-ONLY. It performs fact collection and local
pure computation only. It MUST NEVER mutate system network state:

- It does NOT add / remove Secondary IPs.
- It does NOT modify DHCP, default route, or dhcpstaticipcoexistence.
- It does NOT set SkipAsSource.
- It does NOT require administrator privileges.
- It only issues read-only queries (Get-Net* / read-only netsh show).

If a field cannot be read it is recorded as ``unknown`` / ``None`` / empty
list, with a per-field or top-level error reason in ``diagnostics`` — the
detector degrades locally and never raises out of :meth:`NicDetector.observe`.

The command runner is injectable so unit tests use ``FakeCommandRunner`` and
never touch the real machine.
"""

from __future__ import annotations

import dataclasses
import ipaddress
import json as _json
import subprocess
import time
from typing import Any, Dict, List, Optional


UNKNOWN = "unknown"
LIMITED_BROADCAST = "255.255.255.255"


# ═══════════════════════════════════════════════════════════════════════════
# Command runner (mirrors secondary_ip_manager / process_port_detector pattern)
# ═══════════════════════════════════════════════════════════════════════════

# Robust decode order for subprocess output on (localized) Windows. netsh emits
# OEM/ANSI text (often GBK/cp936 on Simplified-Chinese installs); UTF variants
# are tried first for forward-compatibility, then Chinese code pages, and a
# final lossy fallback guarantees this never raises.
_DECODE_CODECS: tuple = (
    "utf-8-sig",
    "utf-8",
    "gb18030",   # superset of gbk/cp936; decodes byte 0x80 etc.
    "gbk",
    "cp936",
    "mbcs",      # Windows-only ANSI code page; skipped if unavailable
)


def decode_command_output(raw: Any) -> str:
    """Decode subprocess output bytes robustly; never raises.

    Accepts ``bytes``/``bytearray`` (preferred) or ``str`` (returned as-is for
    fakes/tests). Tries a sequence of codecs and finally falls back to a lossy
    UTF-8 decode with ``errors='replace'`` so a single undecodable byte cannot
    crash :meth:`NicDetector.observe` or any reader thread.
    """
    if raw is None:
        return ""
    if isinstance(raw, str):
        return raw
    if not isinstance(raw, (bytes, bytearray)):
        try:
            return str(raw)
        except Exception:
            return ""
    data = bytes(raw)
    if not data:
        return ""
    for codec in _DECODE_CODECS:
        try:
            return data.decode(codec)
        except (UnicodeDecodeError, LookupError):
            continue
    # Final lossy fallback — guaranteed not to raise.
    return data.decode("utf-8", errors="replace")


@dataclasses.dataclass(frozen=True)
class CommandResult:
    returncode: int
    stdout: str
    stderr: str


class CommandRunner:
    """Abstract read-only command runner. Tests inject FakeCommandRunner."""

    def run(self, args: List[str], timeout: float = 10.0) -> CommandResult:
        raise NotImplementedError


class SubprocessCommandRunner(CommandRunner):
    """Real command runner using subprocess.run.

    Captures raw bytes (NOT ``text=True``) and decodes with a robust,
    locale-tolerant decoder. On localized Windows, ``netsh`` emits text in the
    OEM/ANSI code page (e.g. GBK/cp936). Python's default text decoding can
    raise ``UnicodeDecodeError`` (e.g. byte 0x80) and degrade detection. Byte
    capture + :func:`decode_command_output` avoids that while never raising.
    """

    def run(self, args: List[str], timeout: float = 10.0) -> CommandResult:
        completed = subprocess.run(
            args,
            capture_output=True,
            text=False,            # capture raw bytes; decode ourselves
            timeout=timeout,
            shell=False,
        )
        return CommandResult(
            returncode=completed.returncode,
            stdout=decode_command_output(completed.stdout),
            stderr=decode_command_output(completed.stderr),
        )


class FakeCommandRunner(CommandRunner):
    """Test-only runner with a programmable registry of keyword -> result."""

    def __init__(self, responses: Optional[Dict[str, CommandResult]] = None) -> None:
        self.responses: Dict[str, CommandResult] = dict(responses or {})
        self.calls: List[tuple[List[str], float]] = []

    def set(self, keyword: str, result: CommandResult) -> None:
        self.responses[keyword] = result

    def run(self, args: List[str], timeout: float = 10.0) -> CommandResult:
        self.calls.append((list(args), timeout))
        flat = " ".join(args)
        for keyword, result in self.responses.items():
            if keyword in flat:
                return result
        raise RuntimeError(
            f"FakeCommandRunner: no response registered for command args={args}"
        )


# ═══════════════════════════════════════════════════════════════════════════
# observed_state models
# ═══════════════════════════════════════════════════════════════════════════

@dataclasses.dataclass(frozen=True)
class SecondaryIpv4Entry:
    """An additional (non-primary) IPv4 address observed on an adapter."""
    ip_address: str
    prefix_length: Optional[int] = None
    skip_as_source: Optional[bool] = None   # None = unknown
    source: Optional[str] = None            # PowerShell Store, e.g. ActiveStore

    def to_dict(self) -> Dict[str, Any]:
        return {
            "ip_address": self.ip_address,
            "prefix_length": self.prefix_length,
            "skip_as_source": self.skip_as_source,
            "source": self.source,
        }


@dataclasses.dataclass(frozen=True)
class DefaultRouteInfo:
    """Read-only view of the IPv4 default route (0.0.0.0/0). Never modified."""
    gateway: Optional[str] = None
    interface_index: Optional[int] = None
    metric: Optional[int] = None
    route_digest: Optional[str] = None

    def to_dict(self) -> Dict[str, Any]:
        return {
            "gateway": self.gateway,
            "interface_index": self.interface_index,
            "metric": self.metric,
            "route_digest": self.route_digest,
        }


@dataclasses.dataclass(frozen=True)
class BroadcastCandidates:
    """Locally computed broadcast candidates. Pure calculation, no mutation."""
    limited_broadcast: str = LIMITED_BROADCAST
    directed_broadcast: Optional[str] = None
    network_address: Optional[str] = None

    def to_dict(self) -> Dict[str, Any]:
        return {
            "limited_broadcast": self.limited_broadcast,
            "directed_broadcast": self.directed_broadcast,
            "network_address": self.network_address,
        }


@dataclasses.dataclass(frozen=True)
class ObservedAdapterState:
    """observed_state for a single network adapter. adapter_guid is the stable key."""
    adapter_guid: Optional[str] = None
    adapter_alias: Optional[str] = None
    interface_index: Optional[int] = None
    adapter_description: Optional[str] = None
    status: str = UNKNOWN
    dhcp_enabled: Optional[bool] = None     # None = unknown
    primary_ipv4: Optional[str] = None
    primary_prefix_length: Optional[int] = None
    existing_secondary_ipv4: List[SecondaryIpv4Entry] = dataclasses.field(
        default_factory=list
    )
    default_route: Optional[DefaultRouteInfo] = None
    dhcpstaticipcoexistence_state: str = UNKNOWN  # enabled / disabled / unknown
    broadcast_candidates: BroadcastCandidates = dataclasses.field(
        default_factory=BroadcastCandidates
    )
    field_errors: Dict[str, str] = dataclasses.field(default_factory=dict)

    def to_dict(self) -> Dict[str, Any]:
        return {
            "adapter_guid": self.adapter_guid,
            "adapter_alias": self.adapter_alias,
            "interface_index": self.interface_index,
            "adapter_description": self.adapter_description,
            "status": self.status,
            "dhcp_enabled": self.dhcp_enabled,
            "primary_ipv4": self.primary_ipv4,
            "primary_prefix_length": self.primary_prefix_length,
            "existing_secondary_ipv4": [
                entry.to_dict() for entry in self.existing_secondary_ipv4
            ],
            "default_route": (
                self.default_route.to_dict() if self.default_route is not None else None
            ),
            "dhcpstaticipcoexistence_state": self.dhcpstaticipcoexistence_state,
            "broadcast_candidates": self.broadcast_candidates.to_dict(),
            "field_errors": dict(self.field_errors),
        }


@dataclasses.dataclass(frozen=True)
class ObservedNetworkState:
    """Top-level observed_state snapshot across all adapters. Read-only."""
    adapters: List[ObservedAdapterState] = dataclasses.field(default_factory=list)
    observed_at: float = 0.0
    last_error: Optional[str] = None
    diagnostics: List[str] = dataclasses.field(default_factory=list)

    def to_dict(self) -> Dict[str, Any]:
        return {
            "adapters": [adapter.to_dict() for adapter in self.adapters],
            "observed_at": self.observed_at,
            "last_error": self.last_error,
            "diagnostics": list(self.diagnostics),
        }


# ═══════════════════════════════════════════════════════════════════════════
# Pure computation helpers (no system access, no mutation)
# ═══════════════════════════════════════════════════════════════════════════

def compute_network_address(ip_address: str, prefix_length: int) -> Optional[str]:
    """Return the IPv4 network address for ``ip_address/prefix_length``.

    Returns ``None`` on invalid input. Pure function — never touches the system.
    """
    try:
        network = ipaddress.ip_network(f"{ip_address}/{prefix_length}", strict=False)
    except (ValueError, TypeError):
        return None
    if network.version != 4:
        return None
    return str(network.network_address)


def compute_directed_broadcast(ip_address: str, prefix_length: int) -> Optional[str]:
    """Return the directed (subnet) broadcast for ``ip_address/prefix_length``.

    Returns ``None`` on invalid input. Pure function — never touches the system.
    """
    try:
        network = ipaddress.ip_network(f"{ip_address}/{prefix_length}", strict=False)
    except (ValueError, TypeError):
        return None
    if network.version != 4:
        return None
    return str(network.broadcast_address)


def is_same_subnet(candidate_ip: str, reference_ip: str, prefix_length: int) -> bool:
    """Return True if ``candidate_ip`` is in the same subnet as ``reference_ip``.

    Returns ``False`` on invalid input. Pure function — never touches the system.
    """
    try:
        network = ipaddress.ip_network(
            f"{reference_ip}/{prefix_length}", strict=False
        )
        candidate = ipaddress.ip_address(candidate_ip)
    except (ValueError, TypeError):
        return False
    if network.version != 4 or candidate.version != 4:
        return False
    return candidate in network


def _is_usable_ipv4(value: str) -> bool:
    try:
        parsed = ipaddress.ip_address(value)
    except (ValueError, TypeError):
        return False
    return (
        parsed.version == 4
        and not parsed.is_loopback
        and not parsed.is_link_local
        and not parsed.is_unspecified
        and not parsed.is_multicast
    )


# ═══════════════════════════════════════════════════════════════════════════
# Read-only PowerShell / netsh query templates (fixed, no input interpolation)
# ═══════════════════════════════════════════════════════════════════════════

# Get-NetAdapter: adapter identity. InterfaceGuid is the stable primary key.
_PS_ADAPTERS = (
    "Get-NetAdapter -ErrorAction SilentlyContinue "
    "| Select-Object Name,InterfaceIndex,InterfaceDescription,Status,"
    "InterfaceGuid "
    "| ForEach-Object { [PSCustomObject]@{"
    "adapter_alias=$_.Name;"
    "interface_index=$_.InterfaceIndex;"
    "adapter_description=$_.InterfaceDescription;"
    "status=[string]$_.Status;"
    "adapter_guid=[string]$_.InterfaceGuid"
    "} } | ConvertTo-Json"
)

# Get-NetIPAddress IPv4: per-address facts including SkipAsSource and Store.
_PS_IPADDRESSES = (
    "Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue "
    "| Select-Object InterfaceIndex,IPAddress,PrefixLength,SkipAsSource,"
    "AddressState,Store "
    "| ForEach-Object { [PSCustomObject]@{"
    "interface_index=$_.InterfaceIndex;"
    "ip_address=$_.IPAddress;"
    "prefix_length=$_.PrefixLength;"
    "skip_as_source=$_.SkipAsSource;"
    "address_state=[string]$_.AddressState;"
    "source=[string]$_.Store"
    "} } | ConvertTo-Json"
)

# Get-NetIPInterface IPv4: per-interface DHCP state (read-only).
_PS_IPINTERFACES = (
    "Get-NetIPInterface -AddressFamily IPv4 -ErrorAction SilentlyContinue "
    "| Select-Object InterfaceIndex,Dhcp "
    "| ForEach-Object { [PSCustomObject]@{"
    "interface_index=$_.InterfaceIndex;"
    "dhcp=[string]$_.Dhcp"
    "} } | ConvertTo-Json"
)

# Get-NetRoute default route only (0.0.0.0/0). Read-only.
_PS_DEFAULT_ROUTES = (
    "Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue "
    "| Select-Object InterfaceIndex,NextHop,RouteMetric,InterfaceMetric "
    "| ForEach-Object { [PSCustomObject]@{"
    "interface_index=$_.InterfaceIndex;"
    "gateway=[string]$_.NextHop;"
    "route_metric=$_.RouteMetric;"
    "interface_metric=$_.InterfaceMetric"
    "} } | ConvertTo-Json"
)

# Read-only netsh global query. dhcpstaticipcoexistence, when present, is parsed
# from the output text; otherwise the state is reported as unknown.
_NETSH_SHOW_GLOBAL = ["netsh", "interface", "ipv4", "show", "global"]

# Read-only per-interface netsh query (preferred coexistence source). The
# interface index is appended as a discrete, validated argv element. On many
# localized Windows builds the global query omits the coexistence line entirely
# while the per-interface query still reports it (e.g. Simplified Chinese:
# "DHCP/静态 IP 共存 : disabled").
_NETSH_SHOW_INTERFACE = ["netsh", "interface", "ipv4", "show", "interface"]

# Coexistence label tokens (read-only output parsing). English label is
# "DHCP/Static IP coexistence"; Simplified Chinese label contains "共存".
_COEX_LABEL_TOKENS_EN = ("coexistence",)
_COEX_LABEL_TOKEN_CN = "共存"
# Value tokens. Even on localized Windows the value is frequently the English
# "enabled"/"disabled"; Chinese localized values (启用/禁用) are also handled.
_COEX_ENABLED_TOKEN_CN = "启用"
_COEX_DISABLED_TOKEN_CN = "禁用"

_PS_PREFIX = ["powershell", "-NoProfile", "-NonInteractive",
              "-ExecutionPolicy", "Bypass", "-Command"]


# ═══════════════════════════════════════════════════════════════════════════
# Detector
# ═══════════════════════════════════════════════════════════════════════════

class NicDetector:
    """Read-only Windows NIC detector.

    Inject ``FakeCommandRunner`` in tests. Real collection uses
    ``SubprocessCommandRunner``. :meth:`observe` never raises — failures are
    captured as ``unknown`` values plus ``diagnostics`` / ``field_errors``.
    """

    def __init__(self, runner: CommandRunner, timeout: float = 10.0) -> None:
        self._runner = runner
        self._timeout = timeout

    # ── public entry point ──────────────────────────────────────────────

    def observe(self) -> ObservedNetworkState:
        observed_at = time.time()
        diagnostics: List[str] = []
        last_error: Optional[str] = None

        adapter_rows, err = self._safe_query_json(_PS_ADAPTERS, "Get-NetAdapter")
        if err is not None:
            # Without adapters there is nothing to assemble; degrade gracefully.
            diagnostics.append(f"adapters: {err}")
            return ObservedNetworkState(
                adapters=[],
                observed_at=observed_at,
                last_error=err,
                diagnostics=diagnostics,
            )

        ip_rows, ip_err = self._safe_query_json(_PS_IPADDRESSES, "Get-NetIPAddress")
        if ip_err is not None:
            diagnostics.append(f"ip_addresses: {ip_err}")

        iface_rows, iface_err = self._safe_query_json(
            _PS_IPINTERFACES, "Get-NetIPInterface"
        )
        if iface_err is not None:
            diagnostics.append(f"ip_interfaces: {iface_err}")

        route_rows, route_err = self._safe_query_json(
            _PS_DEFAULT_ROUTES, "Get-NetRoute"
        )
        if route_err is not None:
            diagnostics.append(f"default_route: {route_err}")

        coexistence_state, coex_err = self._query_coexistence()
        if coex_err is not None:
            diagnostics.append(f"dhcpstaticipcoexistence: {coex_err}")

        # Index lookups by interface_index.
        ip_by_index = self._group_by_index(ip_rows)
        dhcp_by_index = self._dhcp_by_index(iface_rows)
        route_by_index = self._route_by_index(route_rows)

        adapters: List[ObservedAdapterState] = []
        for row in adapter_rows:
            adapters.append(
                self._build_adapter(
                    row,
                    ip_by_index=ip_by_index,
                    dhcp_by_index=dhcp_by_index,
                    route_by_index=route_by_index,
                    global_coexistence_state=coexistence_state,
                    global_coexistence_error=coex_err,
                    address_query_failed=ip_err is not None,
                    dhcp_query_failed=iface_err is not None,
                )
            )

        return ObservedNetworkState(
            adapters=adapters,
            observed_at=observed_at,
            last_error=last_error,
            diagnostics=diagnostics,
        )

    # ── per-adapter assembly ────────────────────────────────────────────

    def _build_adapter(
        self,
        row: Dict[str, Any],
        *,
        ip_by_index: Dict[int, List[Dict[str, Any]]],
        dhcp_by_index: Dict[int, Optional[bool]],
        route_by_index: Dict[int, DefaultRouteInfo],
        global_coexistence_state: str,
        global_coexistence_error: Optional[str],
        address_query_failed: bool,
        dhcp_query_failed: bool,
    ) -> ObservedAdapterState:
        field_errors: Dict[str, str] = {}

        interface_index = _coerce_int(row.get("interface_index"))
        adapter_guid = _coerce_str(row.get("adapter_guid"))
        adapter_alias = _coerce_str(row.get("adapter_alias"))
        adapter_description = _coerce_str(row.get("adapter_description"))
        status = _coerce_str(row.get("status")) or UNKNOWN

        # dhcpstaticipcoexistence: prefer per-interface read-only detection,
        # fall back to the global query, never guess silently.
        coexistence_state, coex_note = self._resolve_coexistence(
            interface_index,
            global_coexistence_state,
            global_coexistence_error,
        )
        if coex_note is not None:
            field_errors["dhcpstaticipcoexistence"] = coex_note

        # IPv4 addresses for this adapter.
        addr_rows: List[Dict[str, Any]] = []
        if interface_index is not None:
            addr_rows = ip_by_index.get(interface_index, [])
        if address_query_failed:
            field_errors["ipv4"] = "address query failed"

        primary_ipv4: Optional[str] = None
        primary_prefix_length: Optional[int] = None
        secondaries: List[SecondaryIpv4Entry] = []

        usable = [r for r in addr_rows if _is_usable_ipv4(_coerce_str(r.get("ip_address")) or "")]
        # Primary preference: an address NOT flagged SkipAsSource, else first usable.
        ordered = sorted(
            usable,
            key=lambda r: (1 if r.get("skip_as_source") is True else 0),
        )
        for idx, addr in enumerate(ordered):
            ip_value = _coerce_str(addr.get("ip_address"))
            prefix = _coerce_int(addr.get("prefix_length"))
            skip = addr.get("skip_as_source")
            skip_bool = skip if isinstance(skip, bool) else None
            source = _coerce_str(addr.get("source"))
            if idx == 0:
                primary_ipv4 = ip_value
                primary_prefix_length = prefix
            else:
                secondaries.append(
                    SecondaryIpv4Entry(
                        ip_address=ip_value or "",
                        prefix_length=prefix,
                        skip_as_source=skip_bool,
                        source=source,
                    )
                )

        # DHCP state.
        dhcp_enabled: Optional[bool] = None
        if interface_index is not None and interface_index in dhcp_by_index:
            dhcp_enabled = dhcp_by_index[interface_index]
        if dhcp_query_failed or dhcp_enabled is None:
            field_errors.setdefault("dhcp_enabled", "unknown")

        # Default route.
        default_route: Optional[DefaultRouteInfo] = None
        if interface_index is not None:
            default_route = route_by_index.get(interface_index)

        # Broadcast candidates (pure computation from primary IPv4 + prefix).
        directed = None
        network_addr = None
        if primary_ipv4 is not None and primary_prefix_length is not None:
            directed = compute_directed_broadcast(primary_ipv4, primary_prefix_length)
            network_addr = compute_network_address(primary_ipv4, primary_prefix_length)
        broadcast = BroadcastCandidates(
            limited_broadcast=LIMITED_BROADCAST,
            directed_broadcast=directed,
            network_address=network_addr,
        )

        return ObservedAdapterState(
            adapter_guid=adapter_guid,
            adapter_alias=adapter_alias,
            interface_index=interface_index,
            adapter_description=adapter_description,
            status=status,
            dhcp_enabled=dhcp_enabled,
            primary_ipv4=primary_ipv4,
            primary_prefix_length=primary_prefix_length,
            existing_secondary_ipv4=secondaries,
            default_route=default_route,
            dhcpstaticipcoexistence_state=coexistence_state,
            broadcast_candidates=broadcast,
            field_errors=field_errors,
        )

    # ── indexers ────────────────────────────────────────────────────────

    @staticmethod
    def _group_by_index(rows: List[Dict[str, Any]]) -> Dict[int, List[Dict[str, Any]]]:
        grouped: Dict[int, List[Dict[str, Any]]] = {}
        for row in rows:
            index = _coerce_int(row.get("interface_index"))
            if index is None:
                continue
            grouped.setdefault(index, []).append(row)
        return grouped

    @staticmethod
    def _dhcp_by_index(rows: List[Dict[str, Any]]) -> Dict[int, Optional[bool]]:
        mapping: Dict[int, Optional[bool]] = {}
        for row in rows:
            index = _coerce_int(row.get("interface_index"))
            if index is None:
                continue
            dhcp_text = (_coerce_str(row.get("dhcp")) or "").lower()
            if dhcp_text == "enabled":
                mapping[index] = True
            elif dhcp_text == "disabled":
                mapping[index] = False
            else:
                mapping[index] = None
        return mapping

    @staticmethod
    def _route_by_index(rows: List[Dict[str, Any]]) -> Dict[int, DefaultRouteInfo]:
        mapping: Dict[int, DefaultRouteInfo] = {}
        for row in rows:
            index = _coerce_int(row.get("interface_index"))
            if index is None:
                continue
            route_metric = _coerce_int(row.get("route_metric"))
            interface_metric = _coerce_int(row.get("interface_metric"))
            metric = route_metric if route_metric is not None else interface_metric
            gateway = _coerce_str(row.get("gateway"))
            digest_parts = [
                f"0.0.0.0/0",
                f"if={index}",
                f"gw={gateway or 'none'}",
                f"metric={metric if metric is not None else 'unknown'}",
            ]
            info = DefaultRouteInfo(
                gateway=gateway,
                interface_index=index,
                metric=metric,
                route_digest="|".join(digest_parts),
            )
            # Keep the lowest-metric default route per interface.
            existing = mapping.get(index)
            if existing is None or (
                metric is not None
                and existing.metric is not None
                and metric < existing.metric
            ):
                mapping[index] = info
        return mapping

    # ── read-only query plumbing ────────────────────────────────────────

    def _safe_query_json(
        self, script: str, keyword: str
    ) -> tuple[List[Dict[str, Any]], Optional[str]]:
        """Run a read-only PowerShell query, returning (rows, error_reason)."""
        try:
            result = self._runner.run(_PS_PREFIX + [script], timeout=self._timeout)
        except Exception as exc:  # subprocess / runner failure
            return [], f"{keyword} command failed: {exc}"
        if result.returncode != 0:
            return [], (
                f"{keyword} failed (rc={result.returncode}): "
                f"{result.stderr.strip()[:200]}"
            )
        raw = (result.stdout or "").strip()
        if not raw:
            return [], None
        try:
            parsed = _json.loads(raw)
        except _json.JSONDecodeError as exc:
            return [], f"{keyword} JSON parse error: {exc}"
        if isinstance(parsed, dict):
            return [parsed], None
        if isinstance(parsed, list):
            return [row for row in parsed if isinstance(row, dict)], None
        return [], None

    def _query_coexistence(self) -> tuple[str, Optional[str]]:
        """Read-only GLOBAL dhcpstaticipcoexistence probe (fallback source).

        Returns ``(state, error_reason)`` where state is one of
        ``enabled`` / ``disabled`` / ``unknown``. Any failure or absent value
        degrades to ``unknown`` rather than raising. Per-interface detection
        (:meth:`_query_interface_coexistence`) is preferred over this.
        """
        try:
            result = self._runner.run(_NETSH_SHOW_GLOBAL, timeout=self._timeout)
        except Exception as exc:
            return UNKNOWN, f"netsh show global failed: {exc}"
        if result.returncode != 0:
            return UNKNOWN, (
                f"netsh show global failed (rc={result.returncode}): "
                f"{result.stderr.strip()[:200]}"
            )
        state, reason = _parse_coexistence_detail(result.stdout or "")
        if state == UNKNOWN and reason is not None:
            return UNKNOWN, f"global {reason}"
        return state, None

    def _query_interface_coexistence(
        self, interface_index: int
    ) -> tuple[str, Optional[str], Optional[str]]:
        """Read-only PER-INTERFACE dhcpstaticipcoexistence probe (preferred).

        Returns ``(state, parse_reason, command_error)``. ``state`` is one of
        ``enabled`` / ``disabled`` / ``unknown``. Never raises.
        """
        try:
            result = self._runner.run(
                _NETSH_SHOW_INTERFACE + [str(int(interface_index))],
                timeout=self._timeout,
            )
        except Exception as exc:
            return UNKNOWN, None, f"netsh show interface failed: {exc}"
        if result.returncode != 0:
            return (
                UNKNOWN,
                None,
                f"netsh show interface failed (rc={result.returncode}): "
                f"{result.stderr.strip()[:160]}",
            )
        state, reason = _parse_coexistence_detail(result.stdout or "")
        return state, reason, None

    def _resolve_coexistence(
        self,
        interface_index: Optional[int],
        global_state: str,
        global_error: Optional[str],
    ) -> tuple[str, Optional[str]]:
        """Resolve coexistence: prefer per-interface, fall back to global.

        Returns ``(state, field_error_note)``. ``field_error_note`` is set
        whenever the result is ``unknown`` or when sources disagree, so the
        resolution is explained rather than guessed silently.
        """
        if interface_index is None:
            if global_state != UNKNOWN:
                return global_state, None
            reason = global_error or "coexistence_label_not_found_in_global"
            return UNKNOWN, f"interface_index_unknown; {reason}"

        per_state, per_reason, per_cmd_err = self._query_interface_coexistence(
            interface_index
        )

        if per_state != UNKNOWN:
            # Per-interface explicit result wins.
            if global_state != UNKNOWN and global_state != per_state:
                return per_state, (
                    f"per_interface={per_state} preferred over "
                    f"global={global_state}"
                )
            return per_state, None

        # Per-interface unknown -> fall back to global if it is explicit.
        per_detail = per_cmd_err or per_reason or "coexistence_unparsed"
        if global_state != UNKNOWN:
            return global_state, (
                f"per_interface_unknown ({per_detail}); using global="
                f"{global_state}"
            )

        # Both sources unknown.
        global_detail = global_error or "global_coexistence_unknown"
        return UNKNOWN, (
            f"unknown: per_interface={per_detail}; {global_detail}"
        )


# ═══════════════════════════════════════════════════════════════════════════
# Coexistence text parsing (localization-aware, read-only)
# ═══════════════════════════════════════════════════════════════════════════

def _parse_coexistence_detail(text: str) -> tuple[str, Optional[str]]:
    """Parse dhcpstaticipcoexistence state from read-only netsh output text.

    Handles English ("DHCP/Static IP coexistence : enabled/disabled") and
    localized Simplified-Chinese ("DHCP/静态 IP 共存 ： disabled/启用/禁用")
    output. Returns ``(state, reason)`` where:

    - ``(enabled|disabled, None)`` when a coexistence line is found and parsed,
    - ``(unknown, "coexistence_value_unrecognized")`` when the label line is
      found but the value cannot be interpreted (e.g. an unhandled locale),
    - ``(unknown, "coexistence_label_not_found")`` when no coexistence line is
      present at all.

    Pure function — never touches the system, never raises.
    """
    for raw in text.splitlines():
        line = raw
        lowered = line.lower()
        has_label = (
            any(token in lowered for token in _COEX_LABEL_TOKENS_EN)
            or _COEX_LABEL_TOKEN_CN in line
        )
        if not has_label:
            continue
        # Take the text after the first colon (ASCII or full-width) if present.
        value = line
        for sep in (":", "："):
            if sep in line:
                value = line.split(sep, 1)[-1]
                break
        value_lower = value.lower()
        # Check disabled before enabled ("disabled" never contains "enabled").
        if "disabled" in value_lower or _COEX_DISABLED_TOKEN_CN in value:
            return "disabled", None
        if "enabled" in value_lower or _COEX_ENABLED_TOKEN_CN in value:
            return "enabled", None
        # Label present but value not recognized (likely an unhandled locale).
        return UNKNOWN, "coexistence_value_unrecognized"
    return UNKNOWN, "coexistence_label_not_found"


# ═══════════════════════════════════════════════════════════════════════════
# Small coercion helpers (tolerant: never raise)
# ═══════════════════════════════════════════════════════════════════════════
def _coerce_int(value: Any) -> Optional[int]:
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value
    if isinstance(value, str) and value.strip().lstrip("-").isdigit():
        try:
            return int(value.strip())
        except ValueError:
            return None
    return None


def _coerce_str(value: Any) -> Optional[str]:
    if value is None:
        return None
    if isinstance(value, str):
        trimmed = value.strip()
        return trimmed or None
    return str(value)
