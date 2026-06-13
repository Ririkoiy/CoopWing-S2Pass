# -*- coding: utf-8 -*-
"""Advanced manual "Add Secondary IPv4" controlled applier (v0.5-C2).

Scope (v0.5-C2 ONLY)
--------------------
This module implements the SINGLE real NIC write operation allowed in this
slice: adding ONE same-subnet Secondary IPv4 with ``SkipAsSource=True``, under
strict pre-flight validation, with post-mutation verification and an
immediate, managed-only rollback of the just-added IP if verification fails.

It deliberately does NOT implement, and MUST NOT be extended in this slice to:

- Remove Secondary IP (user-facing remove flow)
- Restore (general managed restore)
- Abnormal-exit recovery / persistent recovery state file
- Cross-subnet add
- DHCP / dhcpstaticipcoexistence modification
- default route modification
- primary IPv4 modification

Allowed mutation command surface (narrow, test-covered)
------------------------------------------------------
- ``New-NetIPAddress`` ... ``-SkipAsSource $true -PolicyStore ActiveStore``
  (the add)
- ``Remove-NetIPAddress`` ... ``-PolicyStore ActiveStore`` (immediate rollback
  of ONLY the just-added IP)

FORBIDDEN in this path: ``Set-Net*``, ``netsh set``, ``New-NetRoute``,
``Remove-NetRoute``, any route mutation, any DHCP enable/disable mutation.

PolicyStore choice
------------------
``-PolicyStore ActiveStore`` is used intentionally. ActiveStore changes are
applied to the *running* configuration only and are NOT persisted across a
reboot / adapter reset. This is the safest, most easily recoverable, least
persistent option for a manual Advanced operation: a reboot fully clears any
trace even in the unlikely event the in-session rollback could not run. We do
NOT write to the PersistentStore in C2 — no durable mutation of the user's
network configuration.

Command safety
--------------
Command templates are fixed argument arrays. User-derived values
(interface index, IPv4 address, prefix length) are validated (ints / parsed
IPv4) and passed as discrete ``argv`` elements with ``shell=False`` via the
injected :class:`CommandRunner`. No user input is interpolated into a shell
command string.

Tests inject ``FakeCommandRunner`` and fake observed states; the real machine
is never touched in tests.
"""

from __future__ import annotations

import dataclasses
import ipaddress
from typing import Any, Callable, Dict, List, Optional

from backend.nic_detector import (
    CommandResult,
    CommandRunner,
    ObservedAdapterState,
    ObservedNetworkState,
    SubprocessCommandRunner,
)
from backend.nic_planner import (
    PlanRequest,
    find_adapter_by_guid,
    plan as plan_nic_changes,
)
from backend.nic_mutation_guard import NicMutationGuard

SCHEMA_VERSION = "0.5-C2"

# result.status values
STATUS_ADDED = "added"
STATUS_REJECTED = "add_rejected"
STATUS_NEEDS_ADMIN = "needs_admin"
STATUS_FAILED = "add_failed"

# command_log kinds (NOT raw command strings)
CMD_ADD = "add_secondary_ip"
CMD_ROLLBACK = "rollback_remove_secondary_ip"

_COEX_UNKNOWN_OPTIONAL_BLOCK = "coexistence_state_unknown_modification_blocked"

_RESTORE_NOT_IMPLEMENTED_NOTE = (
    "real restore is not implemented in v0.5-C2; manual Remove/Restore will be "
    "implemented in a later, separately reviewed slice. Only an immediate "
    "rollback of the just-added IP is performed on Add failure."
)

_PS_PREFIX = [
    "powershell",
    "-NoProfile",
    "-NonInteractive",
    "-ExecutionPolicy",
    "Bypass",
    "-Command",
]


def build_add_command(
    interface_index: int, ip_address: str, prefix_length: int
) -> List[str]:
    """Fixed-argument-array New-NetIPAddress add command (SkipAsSource, ActiveStore).

    Values are passed as discrete argv elements (shell=False). No string
    interpolation of user input into a shell command string.
    """
    return _PS_PREFIX + [
        "New-NetIPAddress",
        "-InterfaceIndex",
        str(int(interface_index)),
        "-IPAddress",
        ip_address,
        "-PrefixLength",
        str(int(prefix_length)),
        "-SkipAsSource",
        "$true",
        "-PolicyStore",
        "ActiveStore",
        "-ErrorAction",
        "Stop",
    ]


def build_rollback_command(interface_index: int, ip_address: str) -> List[str]:
    """Fixed-argument-array Remove-NetIPAddress command for immediate rollback.

    Removes ONLY the just-added IP from the ActiveStore. Never used as a
    general restore primitive in C2.
    """
    return _PS_PREFIX + [
        "Remove-NetIPAddress",
        "-InterfaceIndex",
        str(int(interface_index)),
        "-IPAddress",
        ip_address,
        "-PolicyStore",
        "ActiveStore",
        "-Confirm:$false",
        "-ErrorAction",
        "Stop",
    ]


@dataclasses.dataclass(frozen=True)
class AddSecondaryIpRequest:
    """Input for the controlled Add Secondary IP flow. Pure data."""

    selected_adapter_guid: Optional[str]
    candidate_secondary_ipv4: Optional[str]
    candidate_prefix_length: Optional[int] = None
    explicit_confirmation: bool = False
    confirmation_text: Optional[str] = None
    # Must be False / unsupported in C2.
    cross_subnet_override_enabled: bool = False
    # Optional confirmation token (no token issuance exists yet; advisory only).
    dry_run_plan_id: Optional[str] = None

    def to_dict(self) -> Dict[str, Any]:
        return {
            "selected_adapter_guid": self.selected_adapter_guid,
            "candidate_secondary_ipv4": self.candidate_secondary_ipv4,
            "candidate_prefix_length": self.candidate_prefix_length,
            "explicit_confirmation": self.explicit_confirmation,
            "confirmation_text": self.confirmation_text,
            "cross_subnet_override_enabled": self.cross_subnet_override_enabled,
            "dry_run_plan_id": self.dry_run_plan_id,
        }


@dataclasses.dataclass(frozen=True)
class AddSecondaryIpResult:
    """JSON-serializable outcome of an Add Secondary IP attempt."""

    schema_version: str
    status: str
    ok: bool
    added: bool
    selected_adapter_guid: Optional[str]
    candidate_secondary_ipv4: Optional[str]
    candidate_prefix_length: Optional[int]
    explicit_confirmation: bool
    requires_admin: bool
    needs_admin: bool
    mutation_attempted: bool
    rollback_attempted: bool
    rollback_succeeded: Optional[bool]
    last_error: Optional[str]
    blocked_reasons: List[str]
    warnings: List[str]
    errors: List[str]
    # post-check verification flags (None when not evaluated)
    candidate_present: Optional[bool]
    skip_as_source_verified: Optional[bool]
    primary_ipv4_unchanged: Optional[bool]
    primary_prefix_unchanged: Optional[bool]
    dhcp_unchanged: Optional[bool]
    default_route_unchanged: Optional[bool]
    adapter_identity_unchanged: Optional[bool]
    existing_secondary_preserved: Optional[bool]
    coexistence_unchanged: Optional[bool]
    managed_state_marker: Optional[Dict[str, Any]]
    managed_state_preview: Dict[str, Any]
    restore_preview: Dict[str, Any]
    post_state: Optional[Dict[str, Any]]
    commands_executed: List[str]
    will_not_do: List[str]
    restore_not_implemented_note: str

    def to_dict(self) -> Dict[str, Any]:
        return {
            "schema_version": self.schema_version,
            "status": self.status,
            "ok": self.ok,
            "added": self.added,
            "selected_adapter_guid": self.selected_adapter_guid,
            "candidate_secondary_ipv4": self.candidate_secondary_ipv4,
            "candidate_prefix_length": self.candidate_prefix_length,
            "explicit_confirmation": self.explicit_confirmation,
            "requires_admin": self.requires_admin,
            "needs_admin": self.needs_admin,
            "mutation_attempted": self.mutation_attempted,
            "rollback_attempted": self.rollback_attempted,
            "rollback_succeeded": self.rollback_succeeded,
            "last_error": self.last_error,
            "blocked_reasons": list(self.blocked_reasons),
            "warnings": list(self.warnings),
            "errors": list(self.errors),
            "candidate_present": self.candidate_present,
            "skip_as_source_verified": self.skip_as_source_verified,
            "primary_ipv4_unchanged": self.primary_ipv4_unchanged,
            "primary_prefix_unchanged": self.primary_prefix_unchanged,
            "dhcp_unchanged": self.dhcp_unchanged,
            "default_route_unchanged": self.default_route_unchanged,
            "adapter_identity_unchanged": self.adapter_identity_unchanged,
            "existing_secondary_preserved": self.existing_secondary_preserved,
            "coexistence_unchanged": self.coexistence_unchanged,
            "managed_state_marker": (
                dict(self.managed_state_marker)
                if self.managed_state_marker is not None
                else None
            ),
            "managed_state_preview": dict(self.managed_state_preview),
            "restore_preview": dict(self.restore_preview),
            "post_state": (
                dict(self.post_state) if self.post_state is not None else None
            ),
            "commands_executed": list(self.commands_executed),
            "will_not_do": list(self.will_not_do),
            "restore_not_implemented_note": self.restore_not_implemented_note,
        }


# ═══════════════════════════════════════════════════════════════════════════
# Applier
# ═══════════════════════════════════════════════════════════════════════════


class NicApplier:
    """Controlled "Add Secondary IPv4" applier for v0.5-C2.

    Parameters
    ----------
    observe:
        Zero-arg callable returning a fresh :class:`ObservedNetworkState`. Used
        for the pre-flight observe, the post-mutation verify observe, and the
        rollback-verify observe. Injected so tests control observed states and
        never touch the real machine.
    runner:
        :class:`CommandRunner` used ONLY for the narrow add/rollback mutation
        commands. Injected ``FakeCommandRunner`` in tests.
    has_permission:
        Optional zero-arg callable returning whether the backend has IP
        mutation permission. When it returns falsy, Add returns
        ``needs_admin`` WITHOUT attempting any mutation.
    """

    def __init__(
        self,
        observe: Callable[[], ObservedNetworkState],
        runner: CommandRunner,
        has_permission: Optional[Callable[[], bool]] = None,
        timeout: float = 10.0,
        mutation_guard: Optional[NicMutationGuard] = None,
    ) -> None:
        self._observe = observe
        self._runner = runner
        self._has_permission = has_permission
        self._timeout = timeout
        self._mutation_guard = mutation_guard or NicMutationGuard()
        # Narrowly-scoped in-memory managed marker for the CURRENT session only.
        # NOT persisted; no next-start recovery in C2.
        self._managed_marker: Optional[Dict[str, Any]] = None

    # ── current-session managed marker access (read/clear only) ─────────

    def managed_secondary_marker(self) -> Optional[Dict[str, Any]]:
        """Return a copy of the current-session managed Secondary IP marker.

        Read-only accessor used by the C3 managed restore flow. Returns
        ``None`` when nothing was added by this process/session.
        """
        with self._mutation_guard:
            return dict(self._managed_marker) if self._managed_marker else None

    def clear_managed_secondary_marker(self) -> None:
        """Clear the current-session managed Secondary IP marker (after restore)."""
        with self._mutation_guard:
            self._managed_marker = None

    @property
    def mutation_guard(self) -> NicMutationGuard:
        return self._mutation_guard

    def bind_mutation_guard(self, guard: NicMutationGuard) -> None:
        """Bind the process-shared guard during backend startup wiring."""
        self._mutation_guard = guard

    # ── public entry point ──────────────────────────────────────────────

    def add_secondary_ip(
        self, request: AddSecondaryIpRequest
    ) -> AddSecondaryIpResult:
        with self._mutation_guard:
            return self._add_secondary_ip_unlocked(request)

    def _add_secondary_ip_unlocked(
        self, request: AddSecondaryIpRequest
    ) -> AddSecondaryIpResult:
        # ── 1. explicit confirmation gate (no mutation) ─────────────────
        if request.explicit_confirmation is not True:
            return self._rejected(
                request,
                ["explicit_confirmation_required"],
                managed_preview={},
                restore_preview={},
                requires_admin=False,
            )

        # ── 2. cross-subnet override is not supported in C2 (no mutation)
        if request.cross_subnet_override_enabled:
            return self._rejected(
                request,
                ["cross_subnet_override_not_supported_in_c2"],
                managed_preview={},
                restore_preview={},
                requires_admin=False,
            )

        # ── 3. adapter GUID presence (no mutation) ──────────────────────
        guid = (
            request.selected_adapter_guid.strip()
            if isinstance(request.selected_adapter_guid, str)
            else None
        )
        if not guid:
            return self._rejected(
                request,
                ["selected_adapter_guid_missing"],
                managed_preview={},
                restore_preview={},
                requires_admin=False,
            )

        # ── 4. re-observe + rebuild dry-run plan (no mutation) ──────────
        pre_state = self._safe_observe()
        plan_request = PlanRequest(
            selected_adapter_guid=guid,
            candidate_secondary_ipv4=request.candidate_secondary_ipv4,
            candidate_prefix_length=request.candidate_prefix_length,
            cross_subnet_override_enabled=False,
        )
        plan_result = plan_nic_changes(pre_state, plan_request)
        dry = plan_result.dry_run_plan
        managed_preview = dry.managed_state_preview.to_dict()
        restore_preview = dry.restore_preview.to_dict()

        pre_adapter = find_adapter_by_guid(pre_state, guid)
        if pre_adapter is None:
            reasons = list(dry.blocked_reasons) or ["selected_adapter_not_found"]
            return self._rejected(
                request,
                reasons,
                managed_preview=managed_preview,
                restore_preview=restore_preview,
                requires_admin=False,
                warnings=list(dry.warnings),
            )

        # ── 5. hard blocked reasons (cross-subnet, exists, conflict, …) ─
        if dry.blocked_reasons:
            return self._rejected(
                request,
                list(dry.blocked_reasons),
                managed_preview=managed_preview,
                restore_preview=restore_preview,
                requires_admin=dry.requires_admin,
                warnings=list(dry.warnings),
            )

        # ── 6. same-subnet must hold (defensive) ────────────────────────
        if not dry.is_same_subnet:
            return self._rejected(
                request,
                ["candidate_not_same_subnet"],
                managed_preview=managed_preview,
                restore_preview=restore_preview,
                requires_admin=dry.requires_admin,
                warnings=list(dry.warnings),
            )

        # ── 7. coexistence handling (NEVER modify coexistence in C2) ────
        if dry.would_enable_coexistence:
            return self._rejected(
                request,
                ["coexistence_change_required_but_not_supported_in_c2"],
                managed_preview=managed_preview,
                restore_preview=restore_preview,
                requires_admin=dry.requires_admin,
                warnings=list(dry.warnings),
            )
        if _COEX_UNKNOWN_OPTIONAL_BLOCK in dry.blocked_optional_changes:
            return self._rejected(
                request,
                ["coexistence_state_unknown_not_supported_in_c2"],
                managed_preview=managed_preview,
                restore_preview=restore_preview,
                requires_admin=dry.requires_admin,
                warnings=list(dry.warnings),
            )

        # ── 8. resolve concrete mutation parameters + validate ──────────
        candidate = dry.candidate_secondary_ipv4
        prefix = dry.candidate_prefix_length
        interface_index = pre_adapter.interface_index
        if interface_index is None:
            return self._rejected(
                request,
                ["interface_index_unknown"],
                managed_preview=managed_preview,
                restore_preview=restore_preview,
                requires_admin=dry.requires_admin,
                warnings=list(dry.warnings),
            )
        if not _is_host_ipv4(candidate) or not _valid_prefix(prefix):
            # Defense in depth — planner should already have blocked these.
            return self._rejected(
                request,
                ["candidate_invalid_for_mutation"],
                managed_preview=managed_preview,
                restore_preview=restore_preview,
                requires_admin=dry.requires_admin,
                warnings=list(dry.warnings),
            )

        # ── 9. permission check — return needs_admin WITHOUT mutation ───
        if self._has_permission is not None:
            try:
                permitted = bool(self._has_permission())
            except Exception:
                permitted = False
            if not permitted:
                return self._needs_admin(
                    request,
                    candidate=candidate,
                    prefix=prefix,
                    managed_preview=managed_preview,
                    restore_preview=restore_preview,
                    warnings=list(dry.warnings),
                )

        # ── 10. perform the single allowed mutation (add) ───────────────
        commands_executed: List[str] = []
        add_cmd = build_add_command(interface_index, candidate, prefix)
        commands_executed.append(CMD_ADD)
        add_result = self._run(add_cmd)

        # ── 11. re-observe post-state ───────────────────────────────────
        post_state = self._safe_observe()
        post_adapter = find_adapter_by_guid(post_state, guid)
        present, skip_flag = _candidate_presence(post_adapter, candidate)

        if add_result.returncode == 0:
            checks = _verify_post_state(
                pre_adapter, post_adapter, candidate, present, skip_flag
            )
            if checks["all_ok"]:
                # success — record narrowly-scoped managed marker
                marker = {
                    "ip_address": candidate,
                    "prefix_length": prefix,
                    "skip_as_source": True,
                    "interface_index": interface_index,
                    "adapter_guid": guid,
                    "policy_store": "ActiveStore",
                }
                self._managed_marker = dict(marker)
                return self._success(
                    request,
                    candidate=candidate,
                    prefix=prefix,
                    requires_admin=dry.requires_admin,
                    managed_marker=marker,
                    managed_preview=managed_preview,
                    restore_preview=restore_preview,
                    post_adapter=post_adapter,
                    checks=checks,
                    commands_executed=commands_executed,
                    warnings=list(dry.warnings),
                )
            # post-check failed → immediate rollback of ONLY the added IP
            last_error = "post_check_failed: " + ", ".join(checks["failed"])
            return self._rollback_and_fail(
                request,
                interface_index=interface_index,
                candidate=candidate,
                prefix=prefix,
                requires_admin=dry.requires_admin,
                managed_preview=managed_preview,
                restore_preview=restore_preview,
                commands_executed=commands_executed,
                last_error=last_error,
                checks=checks,
                warnings=list(dry.warnings),
            )

        # ── 12. add command failed ──────────────────────────────────────
        add_error = (add_result.stderr or add_result.stdout or "").strip()
        last_error = (
            f"add_command_failed (rc={add_result.returncode}): {add_error[:300]}"
        )
        if present:
            # partial mutation — roll back only the just-added IP
            return self._rollback_and_fail(
                request,
                interface_index=interface_index,
                candidate=candidate,
                prefix=prefix,
                requires_admin=dry.requires_admin,
                managed_preview=managed_preview,
                restore_preview=restore_preview,
                commands_executed=commands_executed,
                last_error=last_error,
                checks=None,
                warnings=list(dry.warnings),
            )
        # clean failure — nothing was mutated, no rollback needed
        return self._failed_no_rollback(
            request,
            candidate=candidate,
            prefix=prefix,
            requires_admin=dry.requires_admin,
            managed_preview=managed_preview,
            restore_preview=restore_preview,
            post_adapter=post_adapter,
            commands_executed=commands_executed,
            last_error=last_error,
            warnings=list(dry.warnings),
        )

    # ── command + observe plumbing ──────────────────────────────────────

    def _run(self, args: List[str]) -> CommandResult:
        try:
            return self._runner.run(args, timeout=self._timeout)
        except Exception as exc:  # runner / subprocess failure
            return CommandResult(returncode=1, stdout="", stderr=str(exc))

    def _safe_observe(self) -> ObservedNetworkState:
        try:
            state = self._observe()
            if isinstance(state, ObservedNetworkState):
                return state
            raise TypeError("observe returned an unsupported payload")
        except Exception as exc:
            reason = f"NIC observe failed: {exc}"
            return ObservedNetworkState(last_error=reason, diagnostics=[reason])

    # ── result constructors ─────────────────────────────────────────────

    def _rejected(
        self,
        request: AddSecondaryIpRequest,
        blocked_reasons: List[str],
        *,
        managed_preview: Dict[str, Any],
        restore_preview: Dict[str, Any],
        requires_admin: bool,
        warnings: Optional[List[str]] = None,
    ) -> AddSecondaryIpResult:
        return AddSecondaryIpResult(
            schema_version=SCHEMA_VERSION,
            status=STATUS_REJECTED,
            ok=False,
            added=False,
            selected_adapter_guid=request.selected_adapter_guid,
            candidate_secondary_ipv4=request.candidate_secondary_ipv4,
            candidate_prefix_length=request.candidate_prefix_length,
            explicit_confirmation=request.explicit_confirmation,
            requires_admin=requires_admin,
            needs_admin=False,
            mutation_attempted=False,
            rollback_attempted=False,
            rollback_succeeded=None,
            last_error=None,
            blocked_reasons=list(blocked_reasons),
            warnings=list(warnings or []),
            errors=[],
            candidate_present=None,
            skip_as_source_verified=None,
            primary_ipv4_unchanged=None,
            primary_prefix_unchanged=None,
            dhcp_unchanged=None,
            default_route_unchanged=None,
            adapter_identity_unchanged=None,
            existing_secondary_preserved=None,
            coexistence_unchanged=None,
            managed_state_marker=None,
            managed_state_preview=managed_preview,
            restore_preview=restore_preview,
            post_state=None,
            commands_executed=[],
            will_not_do=list(_WILL_NOT_DO_C2),
            restore_not_implemented_note=_RESTORE_NOT_IMPLEMENTED_NOTE,
        )

    def _needs_admin(
        self,
        request: AddSecondaryIpRequest,
        *,
        candidate: Optional[str],
        prefix: Optional[int],
        managed_preview: Dict[str, Any],
        restore_preview: Dict[str, Any],
        warnings: List[str],
    ) -> AddSecondaryIpResult:
        return AddSecondaryIpResult(
            schema_version=SCHEMA_VERSION,
            status=STATUS_NEEDS_ADMIN,
            ok=False,
            added=False,
            selected_adapter_guid=request.selected_adapter_guid,
            candidate_secondary_ipv4=candidate,
            candidate_prefix_length=prefix,
            explicit_confirmation=request.explicit_confirmation,
            requires_admin=True,
            needs_admin=True,
            mutation_attempted=False,
            rollback_attempted=False,
            rollback_succeeded=None,
            last_error="backend lacks IP mutation permission (administrator required)",
            blocked_reasons=["needs_admin"],
            warnings=list(warnings),
            errors=[],
            candidate_present=None,
            skip_as_source_verified=None,
            primary_ipv4_unchanged=None,
            primary_prefix_unchanged=None,
            dhcp_unchanged=None,
            default_route_unchanged=None,
            adapter_identity_unchanged=None,
            existing_secondary_preserved=None,
            coexistence_unchanged=None,
            managed_state_marker=None,
            managed_state_preview=managed_preview,
            restore_preview=restore_preview,
            post_state=None,
            commands_executed=[],
            will_not_do=list(_WILL_NOT_DO_C2),
            restore_not_implemented_note=_RESTORE_NOT_IMPLEMENTED_NOTE,
        )

    def _success(
        self,
        request: AddSecondaryIpRequest,
        *,
        candidate: str,
        prefix: int,
        requires_admin: bool,
        managed_marker: Dict[str, Any],
        managed_preview: Dict[str, Any],
        restore_preview: Dict[str, Any],
        post_adapter: Optional[ObservedAdapterState],
        checks: Dict[str, Any],
        commands_executed: List[str],
        warnings: List[str],
    ) -> AddSecondaryIpResult:
        return AddSecondaryIpResult(
            schema_version=SCHEMA_VERSION,
            status=STATUS_ADDED,
            ok=True,
            added=True,
            selected_adapter_guid=request.selected_adapter_guid,
            candidate_secondary_ipv4=candidate,
            candidate_prefix_length=prefix,
            explicit_confirmation=request.explicit_confirmation,
            requires_admin=requires_admin,
            needs_admin=False,
            mutation_attempted=True,
            rollback_attempted=False,
            rollback_succeeded=None,
            last_error=None,
            blocked_reasons=[],
            warnings=list(warnings),
            errors=[],
            candidate_present=True,
            skip_as_source_verified=checks["skip_as_source"],
            primary_ipv4_unchanged=checks["primary_ipv4_unchanged"],
            primary_prefix_unchanged=checks["primary_prefix_unchanged"],
            dhcp_unchanged=checks["dhcp_unchanged"],
            default_route_unchanged=checks["default_route_unchanged"],
            adapter_identity_unchanged=checks["adapter_identity_unchanged"],
            existing_secondary_preserved=checks["existing_secondary_preserved"],
            coexistence_unchanged=checks["coexistence_unchanged"],
            managed_state_marker=dict(managed_marker),
            managed_state_preview=managed_preview,
            restore_preview=restore_preview,
            post_state=(
                post_adapter.to_dict() if post_adapter is not None else None
            ),
            commands_executed=list(commands_executed),
            will_not_do=list(_WILL_NOT_DO_C2),
            restore_not_implemented_note=_RESTORE_NOT_IMPLEMENTED_NOTE,
        )

    def _rollback_and_fail(
        self,
        request: AddSecondaryIpRequest,
        *,
        interface_index: int,
        candidate: str,
        prefix: int,
        requires_admin: bool,
        managed_preview: Dict[str, Any],
        restore_preview: Dict[str, Any],
        commands_executed: List[str],
        last_error: str,
        checks: Optional[Dict[str, Any]],
        warnings: List[str],
    ) -> AddSecondaryIpResult:
        rollback_cmd = build_rollback_command(interface_index, candidate)
        commands_executed.append(CMD_ROLLBACK)
        rb_result = self._run(rollback_cmd)

        # verify rollback by re-observing — candidate must be gone
        rb_state = self._safe_observe()
        rb_adapter = find_adapter_by_guid(rb_state, request.selected_adapter_guid)
        present_after, _ = _candidate_presence(rb_adapter, candidate)
        rollback_succeeded = (rb_result.returncode == 0) and (not present_after)

        errors: List[str] = []
        warn = list(warnings)
        if not rollback_succeeded:
            rb_err = (rb_result.stderr or rb_result.stdout or "").strip()
            errors.append(
                "rollback_failed: the just-added Secondary IP "
                f"{candidate}/{prefix} may still be present. "
                "No broader restore was attempted. Manual removal may be "
                f"required. detail: {rb_err[:200]}"
            )
            warn.append(
                "MANUAL ACTION MAY BE REQUIRED: immediate rollback could not be "
                "verified; only the just-added IP was targeted, no other IPs "
                "were touched."
            )

        return AddSecondaryIpResult(
            schema_version=SCHEMA_VERSION,
            status=STATUS_FAILED,
            ok=False,
            added=False,
            selected_adapter_guid=request.selected_adapter_guid,
            candidate_secondary_ipv4=candidate,
            candidate_prefix_length=prefix,
            explicit_confirmation=request.explicit_confirmation,
            requires_admin=requires_admin,
            needs_admin=False,
            mutation_attempted=True,
            rollback_attempted=True,
            rollback_succeeded=rollback_succeeded,
            last_error=last_error,
            blocked_reasons=[],
            warnings=warn,
            errors=errors,
            candidate_present=present_after,
            skip_as_source_verified=(
                checks["skip_as_source"] if checks is not None else None
            ),
            primary_ipv4_unchanged=(
                checks["primary_ipv4_unchanged"] if checks is not None else None
            ),
            primary_prefix_unchanged=(
                checks["primary_prefix_unchanged"] if checks is not None else None
            ),
            dhcp_unchanged=(
                checks["dhcp_unchanged"] if checks is not None else None
            ),
            default_route_unchanged=(
                checks["default_route_unchanged"] if checks is not None else None
            ),
            adapter_identity_unchanged=(
                checks["adapter_identity_unchanged"] if checks is not None else None
            ),
            existing_secondary_preserved=(
                checks["existing_secondary_preserved"]
                if checks is not None
                else None
            ),
            coexistence_unchanged=(
                checks["coexistence_unchanged"] if checks is not None else None
            ),
            managed_state_marker=None,
            managed_state_preview=managed_preview,
            restore_preview=restore_preview,
            post_state=(
                rb_adapter.to_dict() if rb_adapter is not None else None
            ),
            commands_executed=list(commands_executed),
            will_not_do=list(_WILL_NOT_DO_C2),
            restore_not_implemented_note=_RESTORE_NOT_IMPLEMENTED_NOTE,
        )

    def _failed_no_rollback(
        self,
        request: AddSecondaryIpRequest,
        *,
        candidate: str,
        prefix: int,
        requires_admin: bool,
        managed_preview: Dict[str, Any],
        restore_preview: Dict[str, Any],
        post_adapter: Optional[ObservedAdapterState],
        commands_executed: List[str],
        last_error: str,
        warnings: List[str],
    ) -> AddSecondaryIpResult:
        return AddSecondaryIpResult(
            schema_version=SCHEMA_VERSION,
            status=STATUS_FAILED,
            ok=False,
            added=False,
            selected_adapter_guid=request.selected_adapter_guid,
            candidate_secondary_ipv4=candidate,
            candidate_prefix_length=prefix,
            explicit_confirmation=request.explicit_confirmation,
            requires_admin=requires_admin,
            needs_admin=False,
            mutation_attempted=True,
            rollback_attempted=False,
            rollback_succeeded=None,
            last_error=last_error,
            blocked_reasons=[],
            warnings=list(warnings),
            errors=[],
            candidate_present=False,
            skip_as_source_verified=None,
            primary_ipv4_unchanged=None,
            primary_prefix_unchanged=None,
            dhcp_unchanged=None,
            default_route_unchanged=None,
            adapter_identity_unchanged=None,
            existing_secondary_preserved=None,
            coexistence_unchanged=None,
            managed_state_marker=None,
            managed_state_preview=managed_preview,
            restore_preview=restore_preview,
            post_state=(
                post_adapter.to_dict() if post_adapter is not None else None
            ),
            commands_executed=list(commands_executed),
            will_not_do=list(_WILL_NOT_DO_C2),
            restore_not_implemented_note=_RESTORE_NOT_IMPLEMENTED_NOTE,
        )


# ═══════════════════════════════════════════════════════════════════════════
# Pure helpers
# ═══════════════════════════════════════════════════════════════════════════

# Verbatim list of things the C2 Add path will never do.
_WILL_NOT_DO_C2: tuple = (
    "will_not_modify_protocol",
    "will_not_modify_gameplay_relay_path",
    "will_not_modify_default_route",
    "will_not_modify_primary_ipv4",
    "will_not_modify_dhcp_enabled_state",
    "will_not_modify_dhcpstaticipcoexistence",
    "will_not_delete_existing_user_secondary_ip",
    "will_not_remove_secondary_ip_user_flow",
    "will_not_restore",
    "will_not_implement_abnormal_exit_recovery",
    "will_not_add_cross_subnet",
    "will_not_create_virtual_nic",
    "will_not_call_set_net_or_route_mutation",
)


def _valid_prefix(prefix: Optional[int]) -> bool:
    return (
        isinstance(prefix, int)
        and not isinstance(prefix, bool)
        and 0 <= prefix <= 32
    )


def _is_host_ipv4(value: Optional[str]) -> bool:
    if not isinstance(value, str):
        return False
    try:
        parsed = ipaddress.ip_address(value)
    except (ValueError, TypeError):
        return False
    return (
        parsed.version == 4
        and not parsed.is_loopback
        and not parsed.is_multicast
        and not parsed.is_unspecified
        and not parsed.is_link_local
    )


def _candidate_presence(
    adapter: Optional[ObservedAdapterState], candidate: str
) -> tuple[bool, Optional[bool]]:
    """Return (present, skip_as_source) for *candidate* on *adapter*.

    Checks the observed secondary IPs first (where a SkipAsSource=True address
    is expected to land), then falls back to the primary IPv4.
    """
    if adapter is None:
        return (False, None)
    for entry in adapter.existing_secondary_ipv4:
        if entry.ip_address == candidate:
            return (True, entry.skip_as_source)
    if adapter.primary_ipv4 == candidate:
        return (True, None)
    return (False, None)


def _verify_post_state(
    pre: ObservedAdapterState,
    post: Optional[ObservedAdapterState],
    candidate: str,
    present: bool,
    skip_flag: Optional[bool],
) -> Dict[str, Any]:
    """Verify the post-mutation observed adapter state.

    All of these MUST hold for a successful Add:
      - candidate present, with SkipAsSource=True
      - primary IPv4 / prefix unchanged
      - DHCP enabled state unchanged
      - default route digest unchanged
      - adapter identity (GUID + interface index) unchanged
      - the user's pre-existing secondary IPs all still present
      - dhcpstaticipcoexistence state unchanged
    """
    failed: List[str] = []

    if post is None:
        return {
            "all_ok": False,
            "failed": ["post_adapter_missing"],
            "skip_as_source": False,
            "primary_ipv4_unchanged": False,
            "primary_prefix_unchanged": False,
            "dhcp_unchanged": False,
            "default_route_unchanged": False,
            "adapter_identity_unchanged": False,
            "existing_secondary_preserved": False,
            "coexistence_unchanged": False,
        }

    candidate_present = present
    if not candidate_present:
        failed.append("candidate_not_present")

    skip_ok = skip_flag is True
    if not skip_ok:
        failed.append("skip_as_source_not_true")

    primary_ipv4_unchanged = pre.primary_ipv4 == post.primary_ipv4
    if not primary_ipv4_unchanged:
        failed.append("primary_ipv4_changed")

    primary_prefix_unchanged = (
        pre.primary_prefix_length == post.primary_prefix_length
    )
    if not primary_prefix_unchanged:
        failed.append("primary_prefix_changed")

    dhcp_unchanged = pre.dhcp_enabled == post.dhcp_enabled
    if not dhcp_unchanged:
        failed.append("dhcp_enabled_changed")

    pre_digest = (
        pre.default_route.route_digest if pre.default_route is not None else None
    )
    post_digest = (
        post.default_route.route_digest if post.default_route is not None else None
    )
    default_route_unchanged = pre_digest == post_digest
    if not default_route_unchanged:
        failed.append("default_route_changed")

    adapter_identity_unchanged = (
        pre.adapter_guid == post.adapter_guid
        and pre.interface_index == post.interface_index
    )
    if not adapter_identity_unchanged:
        failed.append("adapter_identity_changed")

    pre_secondaries = {
        e.ip_address for e in pre.existing_secondary_ipv4
    }
    post_secondaries = {
        e.ip_address for e in post.existing_secondary_ipv4
    }
    # Every pre-existing user secondary must still be present afterwards.
    existing_secondary_preserved = pre_secondaries.issubset(post_secondaries)
    if not existing_secondary_preserved:
        failed.append("existing_secondary_removed")

    coexistence_unchanged = (
        pre.dhcpstaticipcoexistence_state == post.dhcpstaticipcoexistence_state
    )
    if not coexistence_unchanged:
        failed.append("coexistence_changed")

    return {
        "all_ok": not failed,
        "failed": failed,
        "skip_as_source": skip_ok,
        "primary_ipv4_unchanged": primary_ipv4_unchanged,
        "primary_prefix_unchanged": primary_prefix_unchanged,
        "dhcp_unchanged": dhcp_unchanged,
        "default_route_unchanged": default_route_unchanged,
        "adapter_identity_unchanged": adapter_identity_unchanged,
        "existing_secondary_preserved": existing_secondary_preserved,
        "coexistence_unchanged": coexistence_unchanged,
    }


def default_mutation_runner() -> CommandRunner:
    """Real (subprocess) mutation runner. shell=False fixed-argv execution."""
    return SubprocessCommandRunner()
