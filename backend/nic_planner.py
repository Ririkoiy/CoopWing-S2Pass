# -*- coding: utf-8 -*-
"""Secondary IP / NIC safety snapshot + dry-run planner (v0.5-B).

Purpose
-------
Build a PURE, SIDE-EFFECT-FREE planning layer on top of the v0.5-A read-only
``observed_state`` (``backend.nic_detector``).

This module performs NO system mutation of any kind:

- It does NOT add / remove Secondary IPs.
- It does NOT set SkipAsSource.
- It does NOT enable / disable dhcpstaticipcoexistence.
- It does NOT modify DHCP or the default route.
- It does NOT execute ``netsh`` / ``Set-*`` / ``New-*`` / ``Remove-*``.
- It does NOT require administrator privileges to run.
- It does NOT implement real restore or abnormal-exit recovery.

It only produces planning models:

- :class:`NicSnapshot`        — a read-only pre-mutation snapshot.
- :class:`DryRunPlan`         — what a future apply step *would* do, validated.
- :class:`ManagedStatePreview`— only the changes Co-opWinG would *claim*.
- :class:`RestorePreview`     — what a future *managed-only* restore would undo.

Critical invariant
-------------------
``observed_state`` and ``NicSnapshot`` are diagnostics / planning inputs ONLY.
They are NEVER a full rollback target. A future restore (a later phase) must
act exclusively on Co-opWinG-managed changes (``ManagedStatePreview``), never
on the whole old NIC state. ``default_route`` / ``primary_ipv4`` / DHCP state /
the user's pre-existing secondary IPs are recorded for diagnostics but are
explicitly excluded from any restore preview.
"""

from __future__ import annotations

import dataclasses
import ipaddress
from typing import Any, Dict, List, Optional

from backend.nic_detector import (
    ObservedAdapterState,
    ObservedNetworkState,
    compute_directed_broadcast,
    compute_network_address,
    is_same_subnet,
)


SCHEMA_VERSION = "0.5-B"

RISK_NONE = "none"
RISK_LOW = "low"
RISK_MEDIUM = "medium"
RISK_HIGH = "high"
RISK_BLOCKED = "blocked"

COEX_ENABLED = "enabled"
COEX_DISABLED = "disabled"
COEX_UNKNOWN = "unknown"

# Fixed, exhaustive list of things this planner (and a future apply step) will
# never do. Surfaced verbatim in every DryRunPlan.
_WILL_NOT_DO: tuple[str, ...] = (
    "will_not_modify_protocol",
    "will_not_modify_gameplay_relay_path",
    "will_not_modify_default_route",
    "will_not_modify_primary_ipv4",
    "will_not_modify_dhcp_enabled_state",
    "will_not_delete_existing_user_secondary_ip",
    "will_not_create_virtual_nic",
    "will_not_auto_execute_nic_mutation",
    "will_not_enable_cross_subnet_unless_advanced_experimental_override",
)

# restore_preview never touches these — managed-only restore semantics.
_RESTORE_EXCLUDES: tuple[str, ...] = (
    "default_route",
    "primary_ipv4",
    "dhcp_enabled",
    "user_existing_secondary_ipv4",
    "observed_state_full_rollback",
)


# ═══════════════════════════════════════════════════════════════════════════
# Planning input
# ═══════════════════════════════════════════════════════════════════════════

@dataclasses.dataclass(frozen=True)
class PlanRequest:
    """Inputs a user might choose under Advanced (future). Pure data."""
    selected_adapter_guid: Optional[str]
    candidate_secondary_ipv4: Optional[str]
    candidate_prefix_length: Optional[int] = None
    selected_primary_ipv4: Optional[str] = None
    selected_primary_prefix_length: Optional[int] = None
    cross_subnet_override_enabled: bool = False

    def to_dict(self) -> Dict[str, Any]:
        return {
            "selected_adapter_guid": self.selected_adapter_guid,
            "candidate_secondary_ipv4": self.candidate_secondary_ipv4,
            "candidate_prefix_length": self.candidate_prefix_length,
            "selected_primary_ipv4": self.selected_primary_ipv4,
            "selected_primary_prefix_length": self.selected_primary_prefix_length,
            "cross_subnet_override_enabled": self.cross_subnet_override_enabled,
        }


# ═══════════════════════════════════════════════════════════════════════════
# Snapshot model (read-only pre-mutation snapshot — NOT a restore target)
# ═══════════════════════════════════════════════════════════════════════════

@dataclasses.dataclass(frozen=True)
class NicSnapshot:
    schema_version: str
    adapter_guid: Optional[str]
    adapter_alias: Optional[str]
    interface_index: Optional[int]
    observed_at: float
    original_dhcp_enabled: Optional[bool]
    original_primary_ipv4: Optional[str]
    original_primary_prefix_length: Optional[int]
    original_secondary_ipv4: List[Dict[str, Any]] = dataclasses.field(default_factory=list)
    original_default_route_digest: Optional[str] = None
    original_dhcpstaticipcoexistence_state: str = COEX_UNKNOWN
    original_skip_as_source_by_ip: Dict[str, Optional[bool]] = dataclasses.field(
        default_factory=dict
    )
    snapshot_purpose: str = (
        "pre_mutation_readonly_snapshot; diagnostics_only; "
        "NOT_a_restore_target; managed_restore_uses_managed_changes_only"
    )
    diagnostics: List[str] = dataclasses.field(default_factory=list)
    field_errors: Dict[str, str] = dataclasses.field(default_factory=dict)

    def to_dict(self) -> Dict[str, Any]:
        return {
            "schema_version": self.schema_version,
            "adapter_guid": self.adapter_guid,
            "adapter_alias": self.adapter_alias,
            "interface_index": self.interface_index,
            "observed_at": self.observed_at,
            "original_dhcp_enabled": self.original_dhcp_enabled,
            "original_primary_ipv4": self.original_primary_ipv4,
            "original_primary_prefix_length": self.original_primary_prefix_length,
            "original_secondary_ipv4": [dict(e) for e in self.original_secondary_ipv4],
            "original_default_route_digest": self.original_default_route_digest,
            "original_dhcpstaticipcoexistence_state": (
                self.original_dhcpstaticipcoexistence_state
            ),
            "original_skip_as_source_by_ip": dict(self.original_skip_as_source_by_ip),
            "snapshot_purpose": self.snapshot_purpose,
            "diagnostics": list(self.diagnostics),
            "field_errors": dict(self.field_errors),
        }


# ═══════════════════════════════════════════════════════════════════════════
# Planned change / preview models
# ═══════════════════════════════════════════════════════════════════════════

@dataclasses.dataclass(frozen=True)
class PlannedChange:
    kind: str
    description: str
    managed: bool
    params: Dict[str, Any] = dataclasses.field(default_factory=dict)

    def to_dict(self) -> Dict[str, Any]:
        return {
            "kind": self.kind,
            "description": self.description,
            "managed": self.managed,
            "params": dict(self.params),
        }


@dataclasses.dataclass(frozen=True)
class ManagedStatePreview:
    """Only the changes Co-opWinG would claim ownership of (managed-only)."""
    adapter_guid: Optional[str]
    managed_secondary_ipv4: Optional[Dict[str, Any]] = None
    coexistence_changed_by_us: bool = False
    coexistence_revert_to: Optional[str] = None
    note: str = (
        "managed_state_preview lists only Co-opWinG-owned changes; "
        "it is the sole basis for any future managed-only restore"
    )

    def to_dict(self) -> Dict[str, Any]:
        return {
            "adapter_guid": self.adapter_guid,
            "managed_secondary_ipv4": (
                dict(self.managed_secondary_ipv4)
                if self.managed_secondary_ipv4 is not None
                else None
            ),
            "coexistence_changed_by_us": self.coexistence_changed_by_us,
            "coexistence_revert_to": self.coexistence_revert_to,
            "note": self.note,
        }


@dataclasses.dataclass(frozen=True)
class RestorePreview:
    """Describes ONLY what a future managed-only restore would undo.

    This is a *preview shape* — no restore is implemented this round. It never
    references default route, primary IPv4, DHCP, or the user's existing
    secondary IPs.
    """
    would_remove_secondary_ipv4: Optional[Dict[str, Any]] = None
    would_revert_coexistence: bool = False
    coexistence_revert_to: Optional[str] = None
    explicitly_excludes: List[str] = dataclasses.field(
        default_factory=lambda: list(_RESTORE_EXCLUDES)
    )
    note: str = (
        "preview only; future restore acts strictly on Co-opWinG-managed "
        "changes and never on observed_state or snapshot as a rollback target"
    )

    def to_dict(self) -> Dict[str, Any]:
        return {
            "would_remove_secondary_ipv4": (
                dict(self.would_remove_secondary_ipv4)
                if self.would_remove_secondary_ipv4 is not None
                else None
            ),
            "would_revert_coexistence": self.would_revert_coexistence,
            "coexistence_revert_to": self.coexistence_revert_to,
            "explicitly_excludes": list(self.explicitly_excludes),
            "note": self.note,
        }


# ═══════════════════════════════════════════════════════════════════════════
# Dry-run plan model
# ═══════════════════════════════════════════════════════════════════════════

@dataclasses.dataclass(frozen=True)
class DryRunPlan:
    schema_version: str
    selected_adapter_guid: Optional[str]
    candidate_secondary_ipv4: Optional[str]
    candidate_prefix_length: Optional[int]
    is_valid_candidate: bool
    is_same_subnet: bool
    cross_subnet_locked: bool
    cross_subnet_override_enabled: bool
    requires_admin: bool
    will_modify_nic: bool
    will_add_secondary_ip: bool
    will_set_skip_as_source: bool
    coexistence_may_be_required: bool
    would_enable_coexistence: bool
    coexistence_changed_by_us_if_applied: bool
    planned_changes: List[PlannedChange]
    managed_state_preview: ManagedStatePreview
    restore_preview: RestorePreview
    warnings: List[str]
    errors: List[str]
    blocked_reasons: List[str]
    blocked_optional_changes: List[str]
    will_not_do: List[str]
    risk_level: str
    requires_explicit_confirmation: bool

    def to_dict(self) -> Dict[str, Any]:
        return {
            "schema_version": self.schema_version,
            "selected_adapter_guid": self.selected_adapter_guid,
            "candidate_secondary_ipv4": self.candidate_secondary_ipv4,
            "candidate_prefix_length": self.candidate_prefix_length,
            "is_valid_candidate": self.is_valid_candidate,
            "is_same_subnet": self.is_same_subnet,
            "cross_subnet_locked": self.cross_subnet_locked,
            "cross_subnet_override_enabled": self.cross_subnet_override_enabled,
            "requires_admin": self.requires_admin,
            "will_modify_nic": self.will_modify_nic,
            "will_add_secondary_ip": self.will_add_secondary_ip,
            "will_set_skip_as_source": self.will_set_skip_as_source,
            "coexistence_may_be_required": self.coexistence_may_be_required,
            "would_enable_coexistence": self.would_enable_coexistence,
            "coexistence_changed_by_us_if_applied": (
                self.coexistence_changed_by_us_if_applied
            ),
            "planned_changes": [c.to_dict() for c in self.planned_changes],
            "managed_state_preview": self.managed_state_preview.to_dict(),
            "restore_preview": self.restore_preview.to_dict(),
            "warnings": list(self.warnings),
            "errors": list(self.errors),
            "blocked_reasons": list(self.blocked_reasons),
            "blocked_optional_changes": list(self.blocked_optional_changes),
            "will_not_do": list(self.will_not_do),
            "risk_level": self.risk_level,
            "requires_explicit_confirmation": self.requires_explicit_confirmation,
        }


@dataclasses.dataclass(frozen=True)
class PlanResult:
    """Convenience wrapper bundling the snapshot and the dry-run plan."""
    snapshot: Optional[NicSnapshot]
    dry_run_plan: DryRunPlan

    def to_dict(self) -> Dict[str, Any]:
        return {
            "snapshot": self.snapshot.to_dict() if self.snapshot is not None else None,
            "dry_run_plan": self.dry_run_plan.to_dict(),
        }


# ═══════════════════════════════════════════════════════════════════════════
# Adapter lookup
# ═══════════════════════════════════════════════════════════════════════════

def find_adapter_by_guid(
    observed_state: ObservedNetworkState,
    adapter_guid: Optional[str],
) -> Optional[ObservedAdapterState]:
    """Find an adapter by GUID (stable key). Exact match, then case-insensitive."""
    if not adapter_guid:
        return None
    for adapter in observed_state.adapters:
        if adapter.adapter_guid == adapter_guid:
            return adapter
    lowered = adapter_guid.casefold()
    for adapter in observed_state.adapters:
        if adapter.adapter_guid and adapter.adapter_guid.casefold() == lowered:
            return adapter
    return None


# ═══════════════════════════════════════════════════════════════════════════
# Snapshot builder (read-only; never a restore target)
# ═══════════════════════════════════════════════════════════════════════════

def build_snapshot(
    observed_state: ObservedNetworkState,
    adapter_guid: Optional[str],
) -> Optional[NicSnapshot]:
    """Build a read-only pre-mutation snapshot for the selected adapter.

    Returns ``None`` if the adapter cannot be found. Never mutates anything.
    """
    adapter = find_adapter_by_guid(observed_state, adapter_guid)
    if adapter is None:
        return None

    field_errors: Dict[str, str] = dict(adapter.field_errors)
    diagnostics: List[str] = []

    secondary_records: List[Dict[str, Any]] = []
    skip_by_ip: Dict[str, Optional[bool]] = {}

    # Primary IPv4 was selected by the detector as the non-SkipAsSource address;
    # we record it but do not assert its skip state (best-effort -> None).
    if adapter.primary_ipv4 is not None:
        skip_by_ip[adapter.primary_ipv4] = None

    for entry in adapter.existing_secondary_ipv4:
        secondary_records.append({
            "ip_address": entry.ip_address,
            "prefix_length": entry.prefix_length,
            "skip_as_source": entry.skip_as_source,
            "source": entry.source,
        })
        skip_by_ip[entry.ip_address] = entry.skip_as_source

    route_digest = (
        adapter.default_route.route_digest
        if adapter.default_route is not None
        else None
    )
    if route_digest is not None:
        diagnostics.append(
            "default_route recorded for diagnostics only; never restored"
        )

    return NicSnapshot(
        schema_version=SCHEMA_VERSION,
        adapter_guid=adapter.adapter_guid,
        adapter_alias=adapter.adapter_alias,
        interface_index=adapter.interface_index,
        observed_at=observed_state.observed_at,
        original_dhcp_enabled=adapter.dhcp_enabled,
        original_primary_ipv4=adapter.primary_ipv4,
        original_primary_prefix_length=adapter.primary_prefix_length,
        original_secondary_ipv4=secondary_records,
        original_default_route_digest=route_digest,
        original_dhcpstaticipcoexistence_state=adapter.dhcpstaticipcoexistence_state,
        original_skip_as_source_by_ip=skip_by_ip,
        diagnostics=diagnostics,
        field_errors=field_errors,
    )


# ═══════════════════════════════════════════════════════════════════════════
# Candidate address classification (pure)
# ═══════════════════════════════════════════════════════════════════════════

def _classify_candidate_address(
    candidate: str,
    effective_prefix: Optional[int],
) -> Optional[str]:
    """Return a blocked-reason token if the candidate is an unsuitable address.

    Returns ``None`` when the address itself is a usable host address.
    Pure function — no system access.
    """
    try:
        parsed = ipaddress.ip_address(candidate)
    except (ValueError, TypeError):
        return "candidate_invalid_ipv4"
    if parsed.version != 4:
        return "candidate_not_ipv4"
    if parsed.is_loopback:
        return "candidate_is_loopback"
    if parsed.is_multicast:
        return "candidate_is_multicast"
    if parsed.is_unspecified:
        return "candidate_is_unspecified"
    if parsed.is_link_local:
        return "candidate_is_link_local"
    if parsed.is_reserved:
        return "candidate_is_reserved"

    # Network / directed-broadcast unsuitability is prefix-dependent.
    if effective_prefix is not None and 0 <= effective_prefix <= 32:
        network_addr = compute_network_address(candidate, effective_prefix)
        broadcast_addr = compute_directed_broadcast(candidate, effective_prefix)
        if effective_prefix <= 30:
            if network_addr is not None and candidate == network_addr:
                return "candidate_is_network_address"
            if broadcast_addr is not None and candidate == broadcast_addr:
                return "candidate_is_directed_broadcast"
    return None


def _valid_prefix(prefix: Optional[int]) -> bool:
    return isinstance(prefix, int) and not isinstance(prefix, bool) and 0 <= prefix <= 32


# ═══════════════════════════════════════════════════════════════════════════
# Dry-run plan builder (pure planning, no side effects)
# ═══════════════════════════════════════════════════════════════════════════

def build_dry_run_plan(
    observed_state: ObservedNetworkState,
    request: PlanRequest,
) -> DryRunPlan:
    """Produce a validated, side-effect-free dry-run plan. Never mutates."""
    warnings: List[str] = []
    errors: List[str] = []
    blocked: List[str] = []
    blocked_optional: List[str] = []
    planned_changes: List[PlannedChange] = []

    candidate = (
        request.candidate_secondary_ipv4.strip()
        if isinstance(request.candidate_secondary_ipv4, str)
        else None
    )

    # ── resolve adapter ─────────────────────────────────────────────────
    adapter = find_adapter_by_guid(observed_state, request.selected_adapter_guid)
    if adapter is None:
        blocked.append("selected_adapter_not_found")
        return _blocked_plan(request, candidate, blocked, warnings, errors)

    # ── resolve primary IPv4 + prefix (input overrides observed) ─────────
    primary_ipv4 = request.selected_primary_ipv4 or adapter.primary_ipv4
    primary_prefix = (
        request.selected_primary_prefix_length
        if request.selected_primary_prefix_length is not None
        else adapter.primary_prefix_length
    )
    if not primary_ipv4 or not _valid_prefix(primary_prefix):
        blocked.append("primary_ipv4_or_prefix_unknown")
        warnings.append("primary IPv4/prefix unavailable; cannot validate subnet")
        return _blocked_plan(request, candidate, blocked, warnings, errors)

    # ── candidate presence ──────────────────────────────────────────────
    if not candidate:
        blocked.append("candidate_secondary_ipv4_missing")
        return _blocked_plan(request, candidate, blocked, warnings, errors)

    effective_prefix = (
        request.candidate_prefix_length
        if request.candidate_prefix_length is not None
        else primary_prefix
    )
    if not _valid_prefix(effective_prefix):
        blocked.append("candidate_prefix_invalid")
        return _blocked_plan(request, candidate, blocked, warnings, errors)

    # ── candidate address validity ──────────────────────────────────────
    address_block = _classify_candidate_address(candidate, effective_prefix)
    if address_block is not None:
        blocked.append(address_block)

    is_valid_ipv4 = address_block not in (
        "candidate_invalid_ipv4",
        "candidate_not_ipv4",
    )

    # ── same-subnet determination (governed by primary ip + primary prefix)
    same_subnet = False
    if is_valid_ipv4:
        same_subnet = is_same_subnet(candidate, primary_ipv4, primary_prefix)

    # ── conflicts ───────────────────────────────────────────────────────
    if is_valid_ipv4 and candidate == primary_ipv4:
        blocked.append("candidate_conflicts_with_primary_ipv4")

    existing_match = None
    for entry in adapter.existing_secondary_ipv4:
        if entry.ip_address == candidate:
            existing_match = entry
            break
    if existing_match is not None:
        # Never take over or delete a user's existing secondary IP.
        blocked.append("candidate_already_exists_as_secondary")
        if existing_match.skip_as_source is not True:
            warnings.append(
                "existing secondary IP has SkipAsSource != True; "
                "not managed, not modified"
            )

    # ── cross-subnet policy ─────────────────────────────────────────────
    override = bool(request.cross_subnet_override_enabled)
    cross_subnet_locked = (not same_subnet) and (not override)
    if is_valid_ipv4 and not same_subnet:
        if not override:
            blocked.append("cross_subnet_locked")
            warnings.append(
                "candidate is cross-subnet; locked by default "
                "(Advanced experimental override required)"
            )
        else:
            warnings.append(
                "HIGH RISK: cross-subnet override enabled; candidate is not in "
                "the primary subnet — connectivity/routing may break"
            )

    # ── decide whether the plan can proceed ─────────────────────────────
    can_proceed = len(blocked) == 0

    # ── coexistence planning (plan only; never executed) ────────────────
    original_coex = adapter.dhcpstaticipcoexistence_state
    dhcp_enabled = adapter.dhcp_enabled
    coexistence_may_be_required = bool(dhcp_enabled is True)
    would_enable_coexistence = False
    coexistence_changed_by_us_if_applied = False
    coexistence_revert_to: Optional[str] = None

    if dhcp_enabled is None:
        warnings.append("dhcp_enabled state unknown; coexistence need is uncertain")

    if can_proceed and coexistence_may_be_required:
        if original_coex == COEX_DISABLED:
            would_enable_coexistence = True
            coexistence_changed_by_us_if_applied = True
            coexistence_revert_to = COEX_DISABLED
        elif original_coex == COEX_ENABLED:
            # Already enabled — do NOT claim ownership, do NOT plan to revert it.
            warnings.append(
                "dhcpstaticipcoexistence already enabled; not claimed by Co-opWinG"
            )
        else:  # unknown
            warnings.append(
                "dhcpstaticipcoexistence state unknown; will not plan to modify it"
            )
            blocked_optional.append(
                "coexistence_state_unknown_modification_blocked"
            )

    # ── build the actionable plan ───────────────────────────────────────
    will_add_secondary_ip = can_proceed
    will_set_skip_as_source = can_proceed   # our added IP is ALWAYS SkipAsSource=True
    will_modify_nic = can_proceed
    requires_admin = will_modify_nic

    managed_secondary: Optional[Dict[str, Any]] = None
    restore_remove: Optional[Dict[str, Any]] = None
    restore_revert_coex = False
    restore_coex_to: Optional[str] = None

    if can_proceed:
        secondary_params = {
            "ip_address": candidate,
            "prefix_length": effective_prefix,
            "skip_as_source": True,
            "interface_index": adapter.interface_index,
            "adapter_guid": adapter.adapter_guid,
        }
        planned_changes.append(PlannedChange(
            kind="add_secondary_ip",
            description=(
                f"Add Secondary IPv4 {candidate}/{effective_prefix} "
                f"with SkipAsSource=True"
            ),
            managed=True,
            params=dict(secondary_params),
        ))
        managed_secondary = dict(secondary_params)
        restore_remove = dict(secondary_params)

        if would_enable_coexistence:
            planned_changes.append(PlannedChange(
                kind="enable_dhcpstaticipcoexistence",
                description=(
                    "Enable dhcpstaticipcoexistence (originally disabled) so a "
                    "static Secondary IP can coexist with DHCP"
                ),
                managed=True,
                params={"from": COEX_DISABLED, "to": COEX_ENABLED},
            ))
            restore_revert_coex = True
            restore_coex_to = COEX_DISABLED

    # ── managed_state_preview (only Co-opWinG-owned changes) ────────────
    managed_preview = ManagedStatePreview(
        adapter_guid=adapter.adapter_guid,
        managed_secondary_ipv4=managed_secondary,
        coexistence_changed_by_us=coexistence_changed_by_us_if_applied and can_proceed,
        coexistence_revert_to=(
            coexistence_revert_to if (coexistence_changed_by_us_if_applied and can_proceed) else None
        ),
    )

    # ── restore_preview (managed-only; excludes route/primary/dhcp/user IPs)
    restore_preview = RestorePreview(
        would_remove_secondary_ipv4=restore_remove,
        would_revert_coexistence=restore_revert_coex,
        coexistence_revert_to=restore_coex_to,
    )

    # ── risk + confirmation ─────────────────────────────────────────────
    if not can_proceed:
        risk_level = RISK_BLOCKED
        requires_explicit_confirmation = False
    elif is_valid_ipv4 and not same_subnet and override:
        risk_level = RISK_HIGH
        requires_explicit_confirmation = True
    else:
        risk_level = RISK_MEDIUM
        requires_explicit_confirmation = True

    return DryRunPlan(
        schema_version=SCHEMA_VERSION,
        selected_adapter_guid=request.selected_adapter_guid,
        candidate_secondary_ipv4=candidate,
        candidate_prefix_length=effective_prefix,
        is_valid_candidate=can_proceed,
        is_same_subnet=same_subnet,
        cross_subnet_locked=cross_subnet_locked,
        cross_subnet_override_enabled=override,
        requires_admin=requires_admin,
        will_modify_nic=will_modify_nic,
        will_add_secondary_ip=will_add_secondary_ip,
        will_set_skip_as_source=will_set_skip_as_source,
        coexistence_may_be_required=coexistence_may_be_required,
        would_enable_coexistence=would_enable_coexistence and can_proceed,
        coexistence_changed_by_us_if_applied=(
            coexistence_changed_by_us_if_applied and can_proceed
        ),
        planned_changes=planned_changes,
        managed_state_preview=managed_preview,
        restore_preview=restore_preview,
        warnings=warnings,
        errors=errors,
        blocked_reasons=blocked,
        blocked_optional_changes=blocked_optional,
        will_not_do=list(_WILL_NOT_DO),
        risk_level=risk_level,
        requires_explicit_confirmation=requires_explicit_confirmation,
    )


def _blocked_plan(
    request: PlanRequest,
    candidate: Optional[str],
    blocked: List[str],
    warnings: List[str],
    errors: List[str],
) -> DryRunPlan:
    """Construct a fully inert (no-op) blocked plan."""
    override = bool(request.cross_subnet_override_enabled)
    return DryRunPlan(
        schema_version=SCHEMA_VERSION,
        selected_adapter_guid=request.selected_adapter_guid,
        candidate_secondary_ipv4=candidate,
        candidate_prefix_length=request.candidate_prefix_length,
        is_valid_candidate=False,
        is_same_subnet=False,
        cross_subnet_locked=not override,
        cross_subnet_override_enabled=override,
        requires_admin=False,
        will_modify_nic=False,
        will_add_secondary_ip=False,
        will_set_skip_as_source=False,
        coexistence_may_be_required=False,
        would_enable_coexistence=False,
        coexistence_changed_by_us_if_applied=False,
        planned_changes=[],
        managed_state_preview=ManagedStatePreview(
            adapter_guid=request.selected_adapter_guid,
        ),
        restore_preview=RestorePreview(),
        warnings=warnings,
        errors=errors,
        blocked_reasons=blocked,
        blocked_optional_changes=[],
        will_not_do=list(_WILL_NOT_DO),
        risk_level=RISK_BLOCKED,
        requires_explicit_confirmation=False,
    )


# ═══════════════════════════════════════════════════════════════════════════
# Convenience entry point
# ═══════════════════════════════════════════════════════════════════════════

def plan(
    observed_state: ObservedNetworkState,
    request: PlanRequest,
) -> PlanResult:
    """Build both the snapshot and the dry-run plan in one call. Pure."""
    snapshot = build_snapshot(observed_state, request.selected_adapter_guid)
    dry_run = build_dry_run_plan(observed_state, request)
    return PlanResult(snapshot=snapshot, dry_run_plan=dry_run)
