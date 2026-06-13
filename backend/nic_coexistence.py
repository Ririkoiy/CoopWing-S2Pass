# -*- coding: utf-8 -*-
"""Controlled manual "enable dhcpstaticipcoexistence" flow (v0.5-C2.6).

Scope (v0.5-C2.6 ONLY)
----------------------
This module implements the SINGLE allowed setting mutation in this slice:
enabling ``dhcpstaticipcoexistence`` on the user-selected adapter, only when
the observed state is explicitly ``disabled``, under explicit confirmation,
with post-mutation verification and an immediate rollback (back to
``disabled``) if verification fails. This is an Advanced manual precondition
step for a future C2 Add Secondary IP — it is NOT Create/Join automation.

Command scope — VERIFIED
------------------------
``dhcpstaticipcoexistence`` is a PER-INTERFACE IPv4 setting, not a global one.
This was verified read-only on the target Windows build:

- ``netsh interface ipv4 set global ?`` does NOT list dhcpstaticipcoexistence.
- ``netsh interface ipv4 set interface ?`` DOES list
  ``[[dhcpstaticipcoexistence=]enabled|disabled]`` and accepts
  ``[interface=]<name-or-index>`` plus ``[store=]active|persistent``.

So the scoped, adapter-local command is used:

    netsh interface ipv4 set interface interface=<index>
        dhcpstaticipcoexistence=enabled store=active

``store=active`` keeps the change in the running configuration only (cleared on
reboot), the most recoverable / least persistent option. The interface is
targeted by its validated integer index, never by interpolating the (possibly
non-ASCII) adapter alias into a shell string.

This module deliberately does NOT implement:
- Add / Remove Secondary IP
- general Restore
- abnormal-exit recovery / persistent recovery state file
- any default route / primary IPv4 / DHCP enabled-state modification

FORBIDDEN command surface: ``Set-Net*``, ``New-NetIPAddress``,
``Remove-NetIPAddress``, ``Set-NetIPAddress``, ``Set-NetIPInterface``,
``New-NetRoute``, ``Remove-NetRoute``, route mutation, DHCP enable/disable,
``netsh ... set global``. Only the specific per-interface coexistence
enable/rollback ``set interface`` command may appear in the mutation path.

Tests inject ``FakeCommandRunner`` and fake observed states; the real machine
is never mutated in tests.
"""

from __future__ import annotations

import dataclasses
import sys
from typing import Any, Callable, Dict, List, Optional

from backend.nic_detector import (
    CommandResult,
    CommandRunner,
    ObservedAdapterState,
    ObservedNetworkState,
    SubprocessCommandRunner,
)
from backend.nic_planner import find_adapter_by_guid
from backend.nic_mutation_guard import NicMutationGuard

SCHEMA_VERSION = "0.5-C2.6"

# result.status values
STATUS_ENABLED = "enabled"                 # newly enabled by this call
STATUS_ALREADY_ENABLED = "already_enabled"  # no-op, was already enabled
STATUS_REJECTED = "enable_rejected"
STATUS_NEEDS_ADMIN = "needs_admin"
STATUS_FAILED = "enable_failed"

# command_log kinds (NOT raw command strings)
CMD_ENABLE = "enable_coexistence"
CMD_ROLLBACK = "rollback_disable_coexistence"

COMMAND_SCOPE = "per_interface"
COMMAND_SCOPE_NOTE = (
    "dhcpstaticipcoexistence is a per-interface Windows IPv4 setting "
    "(verified via 'netsh interface ipv4 set interface ?'); applied only to "
    "the selected adapter with store=active (non-persistent / reboot-clears)."
)

COEX_ENABLED = "enabled"
COEX_DISABLED = "disabled"
COEX_UNKNOWN = "unknown"

_RESTORE_NOT_IMPLEMENTED_NOTE = (
    "Restore is not implemented in v0.5-C2.6. Only an immediate rollback "
    "(back to disabled) is performed if this enable attempt fails post-check. "
    "A future C3 managed restore should consult the managed_state_marker."
)

# Verbatim list of things the C2.6 enable path will never do.
_WILL_NOT_DO_C2_6: tuple = (
    "will_not_modify_protocol",
    "will_not_modify_gameplay_relay_path",
    "will_not_modify_default_route",
    "will_not_modify_primary_ipv4",
    "will_not_modify_dhcp_enabled_state",
    "will_not_add_secondary_ip",
    "will_not_remove_secondary_ip",
    "will_not_modify_existing_secondary_ip",
    "will_not_restore",
    "will_not_implement_abnormal_exit_recovery",
    "will_not_modify_coexistence_if_unknown",
    "will_not_modify_coexistence_if_already_enabled",
    "will_not_run_in_create_or_join_flow",
)

_NETSH_SET_INTERFACE = ["netsh", "interface", "ipv4", "set", "interface"]


def build_enable_command(interface_index: int) -> List[str]:
    """Fixed-argv per-interface coexistence ENABLE command (store=active).

    The interface index is validated to an int and embedded only as the value
    of the ``interface=`` token; no user input / alias is interpolated into a
    shell string and ``shell=False`` is used by the runner.
    """
    return _NETSH_SET_INTERFACE + [
        "interface=" + str(int(interface_index)),
        "dhcpstaticipcoexistence=enabled",
        "store=active",
    ]


def build_rollback_command(interface_index: int) -> List[str]:
    """Fixed-argv per-interface coexistence DISABLE command for rollback only.

    Used solely to revert an enable performed by this call; never a general
    restore primitive.
    """
    return _NETSH_SET_INTERFACE + [
        "interface=" + str(int(interface_index)),
        "dhcpstaticipcoexistence=disabled",
        "store=active",
    ]


@dataclasses.dataclass(frozen=True)
class EnableCoexistenceRequest:
    """Input for the controlled enable-coexistence flow. Pure data."""

    selected_adapter_guid: Optional[str]
    explicit_confirmation: bool = False
    confirmation_text: Optional[str] = None
    expected_interface_index: Optional[int] = None
    expected_current_state: Optional[str] = None  # e.g. "disabled"

    def to_dict(self) -> Dict[str, Any]:
        return {
            "selected_adapter_guid": self.selected_adapter_guid,
            "explicit_confirmation": self.explicit_confirmation,
            "confirmation_text": self.confirmation_text,
            "expected_interface_index": self.expected_interface_index,
            "expected_current_state": self.expected_current_state,
        }


@dataclasses.dataclass(frozen=True)
class EnableCoexistenceResult:
    """JSON-serializable outcome of an enable-coexistence attempt."""

    schema_version: str
    status: str
    ok: bool
    changed: bool
    selected_adapter_guid: Optional[str]
    interface_index: Optional[int]
    command_scope: str
    command_scope_note: str
    requires_admin: bool
    needs_admin: bool
    explicit_confirmation: bool
    original_coexistence_state: Optional[str]
    coexistence_state: Optional[str]
    mutation_attempted: bool
    rollback_attempted: bool
    rollback_succeeded: Optional[bool]
    last_error: Optional[str]
    manual_warning: Optional[str]
    blocked_reasons: List[str]
    warnings: List[str]
    errors: List[str]
    # post-check verification flags (None when not evaluated)
    coexistence_enabled: Optional[bool]
    primary_ipv4_unchanged: Optional[bool]
    primary_prefix_unchanged: Optional[bool]
    dhcp_unchanged: Optional[bool]
    default_route_unchanged: Optional[bool]
    adapter_identity_unchanged: Optional[bool]
    existing_secondary_unchanged: Optional[bool]
    managed_state_marker: Optional[Dict[str, Any]]
    snapshot: Optional[Dict[str, Any]]
    post_state: Optional[Dict[str, Any]]
    commands_executed: List[str]
    will_not_do: List[str]
    restore_not_implemented_note: str

    def to_dict(self) -> Dict[str, Any]:
        return {
            "schema_version": self.schema_version,
            "status": self.status,
            "ok": self.ok,
            "changed": self.changed,
            "selected_adapter_guid": self.selected_adapter_guid,
            "interface_index": self.interface_index,
            "command_scope": self.command_scope,
            "command_scope_note": self.command_scope_note,
            "requires_admin": self.requires_admin,
            "needs_admin": self.needs_admin,
            "explicit_confirmation": self.explicit_confirmation,
            "original_coexistence_state": self.original_coexistence_state,
            "coexistence_state": self.coexistence_state,
            "mutation_attempted": self.mutation_attempted,
            "rollback_attempted": self.rollback_attempted,
            "rollback_succeeded": self.rollback_succeeded,
            "last_error": self.last_error,
            "manual_warning": self.manual_warning,
            "blocked_reasons": list(self.blocked_reasons),
            "warnings": list(self.warnings),
            "errors": list(self.errors),
            "coexistence_enabled": self.coexistence_enabled,
            "primary_ipv4_unchanged": self.primary_ipv4_unchanged,
            "primary_prefix_unchanged": self.primary_prefix_unchanged,
            "dhcp_unchanged": self.dhcp_unchanged,
            "default_route_unchanged": self.default_route_unchanged,
            "adapter_identity_unchanged": self.adapter_identity_unchanged,
            "existing_secondary_unchanged": self.existing_secondary_unchanged,
            "managed_state_marker": (
                dict(self.managed_state_marker)
                if self.managed_state_marker is not None
                else None
            ),
            "snapshot": dict(self.snapshot) if self.snapshot is not None else None,
            "post_state": (
                dict(self.post_state) if self.post_state is not None else None
            ),
            "commands_executed": list(self.commands_executed),
            "will_not_do": list(self.will_not_do),
            "restore_not_implemented_note": self.restore_not_implemented_note,
        }


# ═══════════════════════════════════════════════════════════════════════════
# Enabler
# ═══════════════════════════════════════════════════════════════════════════


class CoexistenceEnabler:
    """Controlled per-interface dhcpstaticipcoexistence enabler for v0.5-C2.6.

    Parameters mirror :class:`backend.nic_applier.NicApplier`:

    - ``observe``: zero-arg callable returning a fresh ObservedNetworkState
      (pre-flight, post-mutation verify, and rollback-verify observes).
    - ``runner``: CommandRunner used ONLY for the narrow enable/rollback
      ``netsh set interface`` commands. Injected FakeCommandRunner in tests.
    - ``has_permission``: optional zero-arg callable; when falsy, returns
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
        # NOT persisted; no next-start recovery in C2.6.
        self._managed_marker: Optional[Dict[str, Any]] = None

    # ── current-session managed marker access (read/clear only) ─────────

    def managed_coexistence_marker(self) -> Optional[Dict[str, Any]]:
        """Return a copy of the current-session managed coexistence marker.

        Read-only accessor used by the C3 managed restore flow. Returns
        ``None`` when this process/session did not enable coexistence.
        """
        with self._mutation_guard:
            return dict(self._managed_marker) if self._managed_marker else None

    def clear_managed_coexistence_marker(self) -> None:
        """Clear the current-session managed coexistence marker (after revert)."""
        with self._mutation_guard:
            self._managed_marker = None

    @property
    def mutation_guard(self) -> NicMutationGuard:
        return self._mutation_guard

    def bind_mutation_guard(self, guard: NicMutationGuard) -> None:
        """Bind the process-shared guard during backend startup wiring."""
        self._mutation_guard = guard

    # ── public entry point ──────────────────────────────────────────────

    def enable(self, request: EnableCoexistenceRequest) -> EnableCoexistenceResult:
        with self._mutation_guard:
            return self._enable_unlocked(request)

    def _enable_unlocked(
        self, request: EnableCoexistenceRequest
    ) -> EnableCoexistenceResult:
        # ── 1. adapter GUID presence (no mutation) ──────────────────────
        guid = (
            request.selected_adapter_guid.strip()
            if isinstance(request.selected_adapter_guid, str)
            else None
        )
        if not guid:
            return self._rejected(request, ["selected_adapter_guid_missing"])

        # ── 2. observe + find adapter (no mutation) ─────────────────────
        pre_state = self._safe_observe()
        pre_adapter = find_adapter_by_guid(pre_state, guid)
        if pre_adapter is None:
            return self._rejected(request, ["selected_adapter_not_found"])

        # ── 3. adapter must have a primary IPv4 ─────────────────────────
        if not pre_adapter.primary_ipv4:
            return self._rejected(
                request,
                ["primary_ipv4_missing"],
                interface_index=pre_adapter.interface_index,
                original_state=pre_adapter.dhcpstaticipcoexistence_state,
            )

        # ── 4. optional expectation checks ──────────────────────────────
        if (
            request.expected_interface_index is not None
            and pre_adapter.interface_index != request.expected_interface_index
        ):
            return self._rejected(
                request,
                ["interface_index_mismatch"],
                interface_index=pre_adapter.interface_index,
                original_state=pre_adapter.dhcpstaticipcoexistence_state,
            )

        original_state = pre_adapter.dhcpstaticipcoexistence_state
        if (
            request.expected_current_state is not None
            and request.expected_current_state != original_state
        ):
            return self._rejected(
                request,
                ["current_state_mismatch"],
                interface_index=pre_adapter.interface_index,
                original_state=original_state,
            )

        # ── 5. current coexistence state branching ──────────────────────
        if original_state == COEX_UNKNOWN:
            return self._rejected(
                request,
                ["coexistence_state_unknown"],
                interface_index=pre_adapter.interface_index,
                original_state=original_state,
            )
        if original_state == COEX_ENABLED:
            # No-op: already enabled, no mutation.
            return self._already_enabled(request, pre_adapter)

        if original_state != COEX_DISABLED:
            # Defensive: any other value is treated as not-safe-to-change.
            return self._rejected(
                request,
                ["coexistence_state_not_disabled"],
                interface_index=pre_adapter.interface_index,
                original_state=original_state,
            )

        # ── 6. explicit confirmation required to mutate ─────────────────
        if request.explicit_confirmation is not True:
            return self._rejected(
                request,
                ["explicit_confirmation_required"],
                interface_index=pre_adapter.interface_index,
                original_state=original_state,
            )

        interface_index = pre_adapter.interface_index
        if interface_index is None:
            return self._rejected(
                request,
                ["interface_index_unknown"],
                original_state=original_state,
            )

        # ── 7. permission check — needs_admin WITHOUT mutation ──────────
        requires_admin = True
        if self._has_permission is not None:
            try:
                permitted = bool(self._has_permission())
            except Exception:
                permitted = False
            if not permitted:
                return self._needs_admin(
                    request, pre_adapter, original_state
                )

        snapshot = _snapshot(pre_adapter)

        # ── 8. perform the single allowed mutation (enable) ─────────────
        commands_executed: List[str] = []
        enable_cmd = build_enable_command(interface_index)
        commands_executed.append(CMD_ENABLE)
        enable_result = self._run(enable_cmd)

        # ── 9. re-observe + post-check ──────────────────────────────────
        post_state = self._safe_observe()
        post_adapter = find_adapter_by_guid(post_state, guid)

        if enable_result.returncode == 0:
            checks = _verify_post_state(pre_adapter, post_adapter)
            if checks["all_ok"]:
                marker = {
                    "coexistence_changed_by_us": True,
                    "coexistence_revert_to": COEX_DISABLED,
                    "command_scope": COMMAND_SCOPE,
                    "adapter_guid": guid,
                    "interface_index": interface_index,
                }
                self._managed_marker = dict(marker)
                return self._success(
                    request,
                    pre_adapter=pre_adapter,
                    post_adapter=post_adapter,
                    requires_admin=requires_admin,
                    original_state=original_state,
                    marker=marker,
                    snapshot=snapshot,
                    checks=checks,
                    commands_executed=commands_executed,
                )
            last_error = "post_check_failed: " + ", ".join(checks["failed"])
            return self._rollback_and_fail(
                request,
                interface_index=interface_index,
                requires_admin=requires_admin,
                original_state=original_state,
                snapshot=snapshot,
                commands_executed=commands_executed,
                last_error=last_error,
                checks=checks,
            )

        # ── 10. enable command failed ───────────────────────────────────
        enable_error = (enable_result.stderr or enable_result.stdout or "").strip()
        last_error = (
            f"enable_command_failed (rc={enable_result.returncode}): "
            f"{enable_error[:300]}"
        )
        post_coex = (
            post_adapter.dhcpstaticipcoexistence_state
            if post_adapter is not None
            else COEX_UNKNOWN
        )
        if post_coex == COEX_ENABLED:
            # unexpectedly changed despite rc!=0 -> roll back
            return self._rollback_and_fail(
                request,
                interface_index=interface_index,
                requires_admin=requires_admin,
                original_state=original_state,
                snapshot=snapshot,
                commands_executed=commands_executed,
                last_error=last_error,
                checks=None,
            )
        # clean failure — nothing changed, no rollback
        return self._failed_no_rollback(
            request,
            interface_index=interface_index,
            requires_admin=requires_admin,
            original_state=original_state,
            snapshot=snapshot,
            post_adapter=post_adapter,
            commands_executed=commands_executed,
            last_error=last_error,
        )

    # ── command + observe plumbing ──────────────────────────────────────

    def _run(self, args: List[str]) -> CommandResult:
        try:
            return self._runner.run(args, timeout=self._timeout)
        except Exception as exc:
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

    def _base_kwargs(self, request: EnableCoexistenceRequest) -> Dict[str, Any]:
        return {
            "schema_version": SCHEMA_VERSION,
            "selected_adapter_guid": request.selected_adapter_guid,
            "command_scope": COMMAND_SCOPE,
            "command_scope_note": COMMAND_SCOPE_NOTE,
            "explicit_confirmation": request.explicit_confirmation,
            "will_not_do": list(_WILL_NOT_DO_C2_6),
            "restore_not_implemented_note": _RESTORE_NOT_IMPLEMENTED_NOTE,
        }

    def _rejected(
        self,
        request: EnableCoexistenceRequest,
        blocked_reasons: List[str],
        *,
        interface_index: Optional[int] = None,
        original_state: Optional[str] = None,
    ) -> EnableCoexistenceResult:
        return EnableCoexistenceResult(
            status=STATUS_REJECTED,
            ok=False,
            changed=False,
            interface_index=interface_index,
            requires_admin=False,
            needs_admin=False,
            original_coexistence_state=original_state,
            coexistence_state=original_state,
            mutation_attempted=False,
            rollback_attempted=False,
            rollback_succeeded=None,
            last_error=None,
            manual_warning=None,
            blocked_reasons=list(blocked_reasons),
            warnings=[],
            errors=[],
            coexistence_enabled=None,
            primary_ipv4_unchanged=None,
            primary_prefix_unchanged=None,
            dhcp_unchanged=None,
            default_route_unchanged=None,
            adapter_identity_unchanged=None,
            existing_secondary_unchanged=None,
            managed_state_marker=None,
            snapshot=None,
            post_state=None,
            commands_executed=[],
            **self._base_kwargs(request),
        )

    def _already_enabled(
        self,
        request: EnableCoexistenceRequest,
        adapter: ObservedAdapterState,
    ) -> EnableCoexistenceResult:
        return EnableCoexistenceResult(
            status=STATUS_ALREADY_ENABLED,
            ok=True,
            changed=False,
            interface_index=adapter.interface_index,
            requires_admin=False,
            needs_admin=False,
            original_coexistence_state=COEX_ENABLED,
            coexistence_state=COEX_ENABLED,
            mutation_attempted=False,
            rollback_attempted=False,
            rollback_succeeded=None,
            last_error=None,
            manual_warning=None,
            blocked_reasons=[],
            warnings=["coexistence already enabled; no change made"],
            errors=[],
            coexistence_enabled=True,
            primary_ipv4_unchanged=None,
            primary_prefix_unchanged=None,
            dhcp_unchanged=None,
            default_route_unchanged=None,
            adapter_identity_unchanged=None,
            existing_secondary_unchanged=None,
            managed_state_marker=None,
            snapshot=_snapshot(adapter),
            post_state=adapter.to_dict(),
            commands_executed=[],
            **self._base_kwargs(request),
        )

    def _needs_admin(
        self,
        request: EnableCoexistenceRequest,
        adapter: ObservedAdapterState,
        original_state: str,
    ) -> EnableCoexistenceResult:
        return EnableCoexistenceResult(
            status=STATUS_NEEDS_ADMIN,
            ok=False,
            changed=False,
            interface_index=adapter.interface_index,
            requires_admin=True,
            needs_admin=True,
            original_coexistence_state=original_state,
            coexistence_state=original_state,
            mutation_attempted=False,
            rollback_attempted=False,
            rollback_succeeded=None,
            last_error="backend lacks IP mutation permission (administrator required)",
            manual_warning=None,
            blocked_reasons=["needs_admin"],
            warnings=[],
            errors=[],
            coexistence_enabled=None,
            primary_ipv4_unchanged=None,
            primary_prefix_unchanged=None,
            dhcp_unchanged=None,
            default_route_unchanged=None,
            adapter_identity_unchanged=None,
            existing_secondary_unchanged=None,
            managed_state_marker=None,
            snapshot=_snapshot(adapter),
            post_state=None,
            commands_executed=[],
            **self._base_kwargs(request),
        )

    def _success(
        self,
        request: EnableCoexistenceRequest,
        *,
        pre_adapter: ObservedAdapterState,
        post_adapter: Optional[ObservedAdapterState],
        requires_admin: bool,
        original_state: str,
        marker: Dict[str, Any],
        snapshot: Dict[str, Any],
        checks: Dict[str, Any],
        commands_executed: List[str],
    ) -> EnableCoexistenceResult:
        return EnableCoexistenceResult(
            status=STATUS_ENABLED,
            ok=True,
            changed=True,
            interface_index=pre_adapter.interface_index,
            requires_admin=requires_admin,
            needs_admin=False,
            original_coexistence_state=original_state,
            coexistence_state=COEX_ENABLED,
            mutation_attempted=True,
            rollback_attempted=False,
            rollback_succeeded=None,
            last_error=None,
            manual_warning=None,
            blocked_reasons=[],
            warnings=[
                "no Add Secondary IP was executed in this step",
                "Restore is not implemented in this step",
            ],
            errors=[],
            coexistence_enabled=True,
            primary_ipv4_unchanged=checks["primary_ipv4_unchanged"],
            primary_prefix_unchanged=checks["primary_prefix_unchanged"],
            dhcp_unchanged=checks["dhcp_unchanged"],
            default_route_unchanged=checks["default_route_unchanged"],
            adapter_identity_unchanged=checks["adapter_identity_unchanged"],
            existing_secondary_unchanged=checks["existing_secondary_unchanged"],
            managed_state_marker=dict(marker),
            snapshot=snapshot,
            post_state=(
                post_adapter.to_dict() if post_adapter is not None else None
            ),
            commands_executed=list(commands_executed),
            **self._base_kwargs(request),
        )

    def _rollback_and_fail(
        self,
        request: EnableCoexistenceRequest,
        *,
        interface_index: int,
        requires_admin: bool,
        original_state: str,
        snapshot: Dict[str, Any],
        commands_executed: List[str],
        last_error: str,
        checks: Optional[Dict[str, Any]],
    ) -> EnableCoexistenceResult:
        # rollback only because THIS call changed disabled -> enabled
        rollback_cmd = build_rollback_command(interface_index)
        commands_executed.append(CMD_ROLLBACK)
        rb_result = self._run(rollback_cmd)

        rb_state = self._safe_observe()
        rb_adapter = find_adapter_by_guid(rb_state, request.selected_adapter_guid)
        rb_coex = (
            rb_adapter.dhcpstaticipcoexistence_state
            if rb_adapter is not None
            else COEX_UNKNOWN
        )
        rollback_succeeded = (rb_result.returncode == 0) and (rb_coex == COEX_DISABLED)

        errors: List[str] = []
        manual_warning: Optional[str] = None
        if not rollback_succeeded:
            rb_err = (rb_result.stderr or rb_result.stdout or "").strip()
            errors.append(
                "rollback_failed: coexistence may still be enabled. No broader "
                f"restore was attempted. detail: {rb_err[:200]}"
            )
            manual_warning = (
                "MANUAL ACTION MAY BE REQUIRED: rollback to disabled could not "
                "be verified. Only coexistence was targeted; no other settings "
                "were touched."
            )

        return EnableCoexistenceResult(
            status=STATUS_FAILED,
            ok=False,
            changed=False if rollback_succeeded else True,
            interface_index=interface_index,
            requires_admin=requires_admin,
            needs_admin=False,
            original_coexistence_state=original_state,
            coexistence_state=rb_coex,
            mutation_attempted=True,
            rollback_attempted=True,
            rollback_succeeded=rollback_succeeded,
            last_error=last_error,
            manual_warning=manual_warning,
            blocked_reasons=[],
            warnings=[],
            errors=errors,
            coexistence_enabled=(checks["coexistence_enabled"] if checks else None),
            primary_ipv4_unchanged=(checks["primary_ipv4_unchanged"] if checks else None),
            primary_prefix_unchanged=(
                checks["primary_prefix_unchanged"] if checks else None
            ),
            dhcp_unchanged=(checks["dhcp_unchanged"] if checks else None),
            default_route_unchanged=(
                checks["default_route_unchanged"] if checks else None
            ),
            adapter_identity_unchanged=(
                checks["adapter_identity_unchanged"] if checks else None
            ),
            existing_secondary_unchanged=(
                checks["existing_secondary_unchanged"] if checks else None
            ),
            managed_state_marker=None,
            snapshot=snapshot,
            post_state=(rb_adapter.to_dict() if rb_adapter is not None else None),
            commands_executed=list(commands_executed),
            **self._base_kwargs(request),
        )

    def _failed_no_rollback(
        self,
        request: EnableCoexistenceRequest,
        *,
        interface_index: int,
        requires_admin: bool,
        original_state: str,
        snapshot: Dict[str, Any],
        post_adapter: Optional[ObservedAdapterState],
        commands_executed: List[str],
        last_error: str,
    ) -> EnableCoexistenceResult:
        return EnableCoexistenceResult(
            status=STATUS_FAILED,
            ok=False,
            changed=False,
            interface_index=interface_index,
            requires_admin=requires_admin,
            needs_admin=False,
            original_coexistence_state=original_state,
            coexistence_state=(
                post_adapter.dhcpstaticipcoexistence_state
                if post_adapter is not None
                else COEX_UNKNOWN
            ),
            mutation_attempted=True,
            rollback_attempted=False,
            rollback_succeeded=None,
            last_error=last_error,
            manual_warning=None,
            blocked_reasons=[],
            warnings=[],
            errors=[],
            coexistence_enabled=False,
            primary_ipv4_unchanged=None,
            primary_prefix_unchanged=None,
            dhcp_unchanged=None,
            default_route_unchanged=None,
            adapter_identity_unchanged=None,
            existing_secondary_unchanged=None,
            managed_state_marker=None,
            snapshot=snapshot,
            post_state=(
                post_adapter.to_dict() if post_adapter is not None else None
            ),
            commands_executed=list(commands_executed),
            **self._base_kwargs(request),
        )


# ═══════════════════════════════════════════════════════════════════════════
# Pure helpers
# ═══════════════════════════════════════════════════════════════════════════


def _snapshot(adapter: ObservedAdapterState) -> Dict[str, Any]:
    """Read-only diagnostics snapshot of the selected adapter (never a restore target)."""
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
            e.to_dict() for e in adapter.existing_secondary_ipv4
        ],
        "original_dhcpstaticipcoexistence_state": (
            adapter.dhcpstaticipcoexistence_state
        ),
    }


def _verify_post_state(
    pre: ObservedAdapterState,
    post: Optional[ObservedAdapterState],
) -> Dict[str, Any]:
    """Verify only coexistence changed (to enabled); everything else unchanged."""
    failed: List[str] = []

    if post is None:
        return {
            "all_ok": False,
            "failed": ["post_adapter_missing"],
            "coexistence_enabled": False,
            "primary_ipv4_unchanged": False,
            "primary_prefix_unchanged": False,
            "dhcp_unchanged": False,
            "default_route_unchanged": False,
            "adapter_identity_unchanged": False,
            "existing_secondary_unchanged": False,
        }

    coexistence_enabled = post.dhcpstaticipcoexistence_state == COEX_ENABLED
    if not coexistence_enabled:
        failed.append("coexistence_not_enabled")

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

    pre_secondaries = {e.ip_address for e in pre.existing_secondary_ipv4}
    post_secondaries = {e.ip_address for e in post.existing_secondary_ipv4}
    existing_secondary_unchanged = pre_secondaries == post_secondaries
    if not existing_secondary_unchanged:
        failed.append("existing_secondary_changed")

    return {
        "all_ok": not failed,
        "failed": failed,
        "coexistence_enabled": coexistence_enabled,
        "primary_ipv4_unchanged": primary_ipv4_unchanged,
        "primary_prefix_unchanged": primary_prefix_unchanged,
        "dhcp_unchanged": dhcp_unchanged,
        "default_route_unchanged": default_route_unchanged,
        "adapter_identity_unchanged": adapter_identity_unchanged,
        "existing_secondary_unchanged": existing_secondary_unchanged,
    }


def default_mutation_runner() -> CommandRunner:
    """Real (subprocess) mutation runner. shell=False fixed-argv execution."""
    return SubprocessCommandRunner()


# ═══════════════════════════════════════════════════════════════════════════
# Windows elevated-admin detection (permission probe — never mutates anything)
# ═══════════════════════════════════════════════════════════════════════════


def _check_admin_via_token_membership() -> bool:
    """Return True iff the current process token has the elevated BUILTIN\\
    Administrators SID enabled.

    Uses ``CheckTokenMembership`` against the Administrators group SID
    (S-1-5-32-544). For an elevated process the SID is enabled → True; for a
    non-elevated admin user the SID is present but deny-only → False; this is
    exactly "can this process mutate NIC settings". Raises on any WinAPI
    failure so callers can fall back.
    """
    import ctypes
    from ctypes import wintypes

    advapi32 = ctypes.windll.advapi32

    class _SidIdentifierAuthority(ctypes.Structure):
        _fields_ = [("Value", ctypes.c_byte * 6)]

    nt_authority = _SidIdentifierAuthority()
    nt_authority.Value[5] = 5  # SECURITY_NT_AUTHORITY

    SECURITY_BUILTIN_DOMAIN_RID = 0x00000020
    DOMAIN_ALIAS_RID_ADMINS = 0x00000220

    advapi32.AllocateAndInitializeSid.argtypes = [
        ctypes.c_void_p,
        ctypes.c_byte,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.DWORD,
        ctypes.POINTER(ctypes.c_void_p),
    ]
    advapi32.AllocateAndInitializeSid.restype = wintypes.BOOL
    advapi32.CheckTokenMembership.argtypes = [
        wintypes.HANDLE,
        ctypes.c_void_p,
        ctypes.POINTER(wintypes.BOOL),
    ]
    advapi32.CheckTokenMembership.restype = wintypes.BOOL
    advapi32.FreeSid.argtypes = [ctypes.c_void_p]
    advapi32.FreeSid.restype = ctypes.c_void_p

    administrators_group = ctypes.c_void_p()
    if not advapi32.AllocateAndInitializeSid(
        ctypes.byref(nt_authority),
        2,
        SECURITY_BUILTIN_DOMAIN_RID,
        DOMAIN_ALIAS_RID_ADMINS,
        0, 0, 0, 0, 0, 0,
        ctypes.byref(administrators_group),
    ):
        raise OSError("AllocateAndInitializeSid failed")

    try:
        is_member = wintypes.BOOL(0)
        # token handle None => use the current effective (process) token.
        if not advapi32.CheckTokenMembership(
            None, administrators_group, ctypes.byref(is_member)
        ):
            raise OSError("CheckTokenMembership failed")
        return bool(is_member.value)
    finally:
        advapi32.FreeSid(administrators_group)


def _is_user_an_admin() -> bool:
    """Fallback: shell32.IsUserAnAdmin(). Raises on failure for the caller."""
    import ctypes

    return bool(ctypes.windll.shell32.IsUserAnAdmin())


def has_windows_admin_rights(
    *,
    platform: Optional[str] = None,
    token_probe: Optional[Callable[[], bool]] = None,
    fallback_probe: Optional[Callable[[], bool]] = None,
) -> bool:
    """Robustly detect whether this process can mutate Windows NIC settings.

    Returns True only for an elevated administrator process. Off-Windows
    returns False. Tries the elevated-token membership check first, then
    ``IsUserAnAdmin`` as a fallback; any probe failure degrades safely to
    False (never raises). Probes are injectable for tests.
    """
    effective_platform = platform if platform is not None else sys.platform
    if effective_platform != "win32":
        return False

    primary = token_probe or _check_admin_via_token_membership
    try:
        return bool(primary())
    except Exception:
        pass

    fallback = fallback_probe or _is_user_an_admin
    try:
        return bool(fallback())
    except Exception:
        return False


def default_permission_checker() -> Callable[[], bool]:
    """Default ``has_permission`` callable for the enabler: real elevation check."""
    return has_windows_admin_rights
