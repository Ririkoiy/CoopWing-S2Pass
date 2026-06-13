# -*- coding: utf-8 -*-
"""Managed Remove / current-session managed Restore (v0.5-C3).

Scope (v0.5-C3 ONLY)
--------------------
Restore ONLY Co-opWinG-managed network changes recorded as current-session
in-memory markers:

- Remove the Secondary IPv4 that C2 Add added (managed secondary marker).
- Revert dhcpstaticipcoexistence to ``disabled`` ONLY if the current process
  holds a C2.6 coexistence marker proving Co-opWinG enabled it
  (``coexistence_changed_by_us=true`` and ``coexistence_revert_to="disabled"``).

Hard invariants
---------------
- "Managed" means a CURRENT-SESSION in-memory marker exists. Observed state and
  the diagnostics snapshot are NEVER a restore target.
- No ownership is ever inferred from observed state. If no marker matches the
  selected adapter, return ``not_managed`` / ``nothing_to_restore`` and mutate
  nothing.
- Never removes a user-created secondary IP; only the exact managed IP.
- Never disables coexistence unless a matching current-session marker exists.
- No abnormal-exit recovery, no recovery file, no startup scanner, no snapshot
  full rollback.

Allowed mutation commands (narrow, test-covered)
------------------------------------------------
- ``Remove-NetIPAddress -InterfaceIndex <idx> -IPAddress <ip>
  -PolicyStore ActiveStore -Confirm:$false`` (managed secondary removal)
- ``netsh interface ipv4 set interface interface=<idx>
  dhcpstaticipcoexistence=disabled store=active`` (managed coexistence revert)

Both are reused from the C2/C2.6 modules. FORBIDDEN: ``Set-NetIPAddress``,
``Set-NetIPInterface``, ``New-NetIPAddress``, ``New-NetRoute``,
``Remove-NetRoute``, ``netsh set global``, any default route / primary IPv4 /
DHCP enabled-state modification.

Tests inject fake observed states, fake command runners, and fake marker
providers; the real machine is never mutated in tests.
"""

from __future__ import annotations

import dataclasses
from typing import Any, Callable, Dict, List, Optional

from backend.nic_applier import build_rollback_command as build_remove_secondary_command
from backend.nic_coexistence import build_rollback_command as build_revert_coexistence_command
from backend.nic_detector import (
    CommandResult,
    CommandRunner,
    ObservedAdapterState,
    ObservedNetworkState,
    SubprocessCommandRunner,
)
from backend.nic_planner import find_adapter_by_guid
from backend.nic_mutation_guard import NicMutationGuard

SCHEMA_VERSION = "0.5-C3"

# result.status values
STATUS_RESTORED = "restored"                 # all owned ops succeeded (incl. coex)
STATUS_REMOVED_SECONDARY = "removed_secondary"  # only managed secondary removed
STATUS_NOTHING = "nothing_to_restore"        # no markers at all
STATUS_NOT_MANAGED = "not_managed"           # markers exist but not for this adapter
STATUS_NEEDS_ADMIN = "needs_admin"
STATUS_FAILED = "failed"
STATUS_PARTIAL = "partial"

CMD_REMOVE_SECONDARY = "remove_managed_secondary_ip"
CMD_REVERT_COEXISTENCE = "revert_managed_coexistence"

COEX_ENABLED = "enabled"
COEX_DISABLED = "disabled"
COEX_UNKNOWN = "unknown"

_WILL_NOT_DO_C3: tuple = (
    "will_not_modify_protocol",
    "will_not_modify_gameplay_relay_path",
    "will_not_modify_default_route",
    "will_not_modify_primary_ipv4",
    "will_not_modify_dhcp_enabled_state",
    "will_not_remove_user_existing_secondary_ip",
    "will_not_perform_snapshot_full_rollback",
    "will_not_infer_ownership_from_observed_state",
    "will_not_implement_abnormal_exit_recovery",
    "will_not_write_recovery_file",
    "will_not_add_secondary_ip",
    "will_not_modify_default_route_or_routes",
)


@dataclasses.dataclass(frozen=True)
class RestoreManagedRequest:
    """Input for the controlled managed-restore flow. Pure data."""

    selected_adapter_guid: Optional[str]
    explicit_confirmation: bool = False
    confirmation_text: Optional[str] = None
    expected_interface_index: Optional[int] = None
    expected_managed_ip: Optional[str] = None
    restore_coexistence_if_managed: bool = True

    def to_dict(self) -> Dict[str, Any]:
        return {
            "selected_adapter_guid": self.selected_adapter_guid,
            "explicit_confirmation": self.explicit_confirmation,
            "confirmation_text": self.confirmation_text,
            "expected_interface_index": self.expected_interface_index,
            "expected_managed_ip": self.expected_managed_ip,
            "restore_coexistence_if_managed": self.restore_coexistence_if_managed,
        }


@dataclasses.dataclass(frozen=True)
class RestoreManagedResult:
    """JSON-serializable outcome of a managed-restore attempt."""

    schema_version: str
    status: str
    ok: bool
    selected_adapter_guid: Optional[str]
    interface_index: Optional[int]
    mutation_attempted: bool
    secondary_remove_attempted: bool
    secondary_removed: Optional[bool]
    coexistence_revert_attempted: bool
    coexistence_reverted: Optional[bool]
    rollback_attempted: bool
    managed_marker_found: bool
    coexistence_marker_found: bool
    last_error: Optional[str]
    blocked_reasons: List[str]
    warnings: List[str]
    # post-check booleans (None when not evaluated)
    managed_secondary_absent: Optional[bool]
    primary_ipv4_unchanged: Optional[bool]
    primary_prefix_unchanged: Optional[bool]
    dhcp_unchanged: Optional[bool]
    default_route_unchanged: Optional[bool]
    adapter_identity_unchanged: Optional[bool]
    user_existing_secondary_preserved: Optional[bool]
    coexistence_expected_state_verified: Optional[bool]
    post_state: Optional[Dict[str, Any]]
    commands_executed: List[str]
    will_not_do: List[str]

    def to_dict(self) -> Dict[str, Any]:
        return {
            "schema_version": self.schema_version,
            "status": self.status,
            "ok": self.ok,
            "selected_adapter_guid": self.selected_adapter_guid,
            "interface_index": self.interface_index,
            "mutation_attempted": self.mutation_attempted,
            "secondary_remove_attempted": self.secondary_remove_attempted,
            "secondary_removed": self.secondary_removed,
            "coexistence_revert_attempted": self.coexistence_revert_attempted,
            "coexistence_reverted": self.coexistence_reverted,
            "rollback_attempted": self.rollback_attempted,
            "managed_marker_found": self.managed_marker_found,
            "coexistence_marker_found": self.coexistence_marker_found,
            "last_error": self.last_error,
            "blocked_reasons": list(self.blocked_reasons),
            "warnings": list(self.warnings),
            "managed_secondary_absent": self.managed_secondary_absent,
            "primary_ipv4_unchanged": self.primary_ipv4_unchanged,
            "primary_prefix_unchanged": self.primary_prefix_unchanged,
            "dhcp_unchanged": self.dhcp_unchanged,
            "default_route_unchanged": self.default_route_unchanged,
            "adapter_identity_unchanged": self.adapter_identity_unchanged,
            "user_existing_secondary_preserved": (
                self.user_existing_secondary_preserved
            ),
            "coexistence_expected_state_verified": (
                self.coexistence_expected_state_verified
            ),
            "post_state": (
                dict(self.post_state) if self.post_state is not None else None
            ),
            "commands_executed": list(self.commands_executed),
            "will_not_do": list(self.will_not_do),
        }


# ═══════════════════════════════════════════════════════════════════════════
# Restorer
# ═══════════════════════════════════════════════════════════════════════════


class ManagedRestorer:
    """Restores ONLY current-session Co-opWinG-managed NIC changes.

    Marker access is injected as callables so the restorer never reaches into
    private state and is fully testable:

    - ``get_secondary_marker`` / ``clear_secondary_marker``
    - ``get_coexistence_marker`` / ``clear_coexistence_marker``

    ``has_permission`` is the shared Windows elevated-token checker (same as
    C2/C2.6). When falsy, returns ``needs_admin`` WITHOUT mutation.
    """

    def __init__(
        self,
        observe: Callable[[], ObservedNetworkState],
        runner: CommandRunner,
        *,
        get_secondary_marker: Callable[[], Optional[Dict[str, Any]]],
        clear_secondary_marker: Callable[[], None],
        get_coexistence_marker: Callable[[], Optional[Dict[str, Any]]],
        clear_coexistence_marker: Callable[[], None],
        has_permission: Optional[Callable[[], bool]] = None,
        timeout: float = 10.0,
        mutation_guard: Optional[NicMutationGuard] = None,
    ) -> None:
        self._observe = observe
        self._runner = runner
        self._get_secondary_marker = get_secondary_marker
        self._clear_secondary_marker = clear_secondary_marker
        self._get_coexistence_marker = get_coexistence_marker
        self._clear_coexistence_marker = clear_coexistence_marker
        self._has_permission = has_permission
        self._timeout = timeout
        self._mutation_guard = mutation_guard or NicMutationGuard()

    # ── public entry point ──────────────────────────────────────────────

    @property
    def mutation_guard(self) -> NicMutationGuard:
        return self._mutation_guard

    def bind_mutation_guard(self, guard: NicMutationGuard) -> None:
        """Bind the process-shared guard during backend startup wiring."""
        self._mutation_guard = guard

    def restore_managed(self, request: RestoreManagedRequest) -> RestoreManagedResult:
        with self._mutation_guard:
            return self._restore_managed_unlocked(request)

    def _restore_managed_unlocked(
        self, request: RestoreManagedRequest
    ) -> RestoreManagedResult:
        guid = (
            request.selected_adapter_guid.strip()
            if isinstance(request.selected_adapter_guid, str)
            else None
        )
        if not guid:
            return self._blocked(request, ["selected_adapter_guid_missing"])

        pre_state = self._safe_observe()
        pre_adapter = find_adapter_by_guid(pre_state, guid)
        if pre_adapter is None:
            return self._blocked(
                request, ["selected_adapter_not_found"]
            )

        if request.explicit_confirmation is not True:
            return self._blocked(
                request,
                ["explicit_confirmation_required"],
                interface_index=pre_adapter.interface_index,
            )

        secondary_marker = self._get_secondary_marker()
        coexistence_marker = self._get_coexistence_marker()
        any_marker = secondary_marker is not None or coexistence_marker is not None

        sec_owned = self._secondary_owned(secondary_marker, guid, pre_adapter, request)
        coex_owned = (
            request.restore_coexistence_if_managed
            and self._coexistence_owned(coexistence_marker, guid, pre_adapter)
        )

        if not any_marker:
            return self._nothing_to_restore(request, pre_adapter)
        if not sec_owned and not coex_owned:
            # markers exist, but none belongs to this selected adapter
            return self._not_managed(request, pre_adapter)

        # permission required only because we will mutate something
        if self._has_permission is not None:
            try:
                permitted = bool(self._has_permission())
            except Exception:
                permitted = False
            if not permitted:
                return self._needs_admin(request, pre_adapter)

        warnings: List[str] = []
        errors: List[str] = []
        commands: List[str] = []

        secondary_remove_attempted = False
        secondary_removed: Optional[bool] = None
        managed_secondary_absent: Optional[bool] = None
        primary_ipv4_unchanged: Optional[bool] = None
        primary_prefix_unchanged: Optional[bool] = None
        dhcp_unchanged: Optional[bool] = None
        default_route_unchanged: Optional[bool] = None
        adapter_identity_unchanged: Optional[bool] = None
        user_existing_secondary_preserved: Optional[bool] = None
        coexistence_revert_attempted = False
        coexistence_reverted: Optional[bool] = None
        coexistence_expected_state_verified: Optional[bool] = None
        last_error: Optional[str] = None

        baseline = pre_adapter  # rolling baseline for verification
        latest_post: Optional[ObservedAdapterState] = pre_adapter

        # ── step 1: managed Secondary IP removal ────────────────────────
        if sec_owned:
            ip = str(secondary_marker["ip_address"])
            idx = int(secondary_marker["interface_index"])
            present, _ = _presence(pre_adapter, ip)
            if not present:
                warnings.append("managed_secondary_already_absent")
                secondary_removed = True
                managed_secondary_absent = True
                self._clear_secondary_marker()
            else:
                secondary_remove_attempted = True
                commands.append(CMD_REMOVE_SECONDARY)
                rc = self._run(build_remove_secondary_command(idx, ip))
                post_state = self._safe_observe()
                post_adapter = find_adapter_by_guid(post_state, guid)
                latest_post = post_adapter
                checks = _verify_removal(pre_adapter, post_adapter, ip)
                managed_secondary_absent = checks["managed_secondary_absent"]
                primary_ipv4_unchanged = checks["primary_ipv4_unchanged"]
                primary_prefix_unchanged = checks["primary_prefix_unchanged"]
                dhcp_unchanged = checks["dhcp_unchanged"]
                default_route_unchanged = checks["default_route_unchanged"]
                adapter_identity_unchanged = checks["adapter_identity_unchanged"]
                user_existing_secondary_preserved = checks[
                    "user_existing_secondary_preserved"
                ]
                if rc.returncode == 0 and checks["all_ok"]:
                    secondary_removed = True
                    baseline = post_adapter or pre_adapter
                    self._clear_secondary_marker()  # clear only after verified
                else:
                    secondary_removed = False
                    detail = (
                        (rc.stderr or rc.stdout or "").strip()
                        if rc.returncode != 0
                        else "post_check_failed: " + ", ".join(checks["failed"])
                    )
                    last_error = f"secondary_remove_failed: {detail[:240]}"
                    errors.append(last_error)
                    # keep marker; do not attempt broader restore

        # ── step 2: managed coexistence revert ──────────────────────────
        if coex_owned:
            # If secondary removal was attempted and failed, do not proceed.
            if secondary_removed is False:
                warnings.append(
                    "coexistence_revert_skipped_due_to_secondary_failure"
                )
            else:
                idx = int(coexistence_marker["interface_index"])
                # re-observe fresh baseline for coexistence verification
                base_state = self._safe_observe()
                base_adapter = find_adapter_by_guid(base_state, guid) or baseline
                if (
                    base_adapter is not None
                    and base_adapter.dhcpstaticipcoexistence_state != COEX_ENABLED
                ):
                    # nothing to revert (already not enabled) -> clear marker
                    warnings.append("coexistence_already_not_enabled")
                    coexistence_reverted = True
                    coexistence_expected_state_verified = True
                    self._clear_coexistence_marker()
                else:
                    coexistence_revert_attempted = True
                    commands.append(CMD_REVERT_COEXISTENCE)
                    rc = self._run(build_revert_coexistence_command(idx))
                    post_state = self._safe_observe()
                    post_adapter = find_adapter_by_guid(post_state, guid)
                    latest_post = post_adapter or latest_post
                    checks = _verify_coexistence_revert(base_adapter, post_adapter)
                    coexistence_expected_state_verified = checks["coexistence_disabled"]
                    # fold unchanged flags (do not overwrite a prior False)
                    primary_ipv4_unchanged = _and_opt(
                        primary_ipv4_unchanged, checks["primary_ipv4_unchanged"]
                    )
                    dhcp_unchanged = _and_opt(dhcp_unchanged, checks["dhcp_unchanged"])
                    default_route_unchanged = _and_opt(
                        default_route_unchanged, checks["default_route_unchanged"]
                    )
                    adapter_identity_unchanged = _and_opt(
                        adapter_identity_unchanged, checks["adapter_identity_unchanged"]
                    )
                    if rc.returncode == 0 and checks["all_ok"]:
                        coexistence_reverted = True
                        self._clear_coexistence_marker()
                    else:
                        coexistence_reverted = False
                        detail = (
                            (rc.stderr or rc.stdout or "").strip()
                            if rc.returncode != 0
                            else "post_check_failed: " + ", ".join(checks["failed"])
                        )
                        ce = f"coexistence_revert_failed: {detail[:240]}"
                        errors.append(ce)
                        if last_error is None:
                            last_error = ce
        elif request.restore_coexistence_if_managed and not coex_owned:
            # secondary cleanup may still have happened; coexistence simply not
            # managed by this process — report, not fatal.
            warnings.append("coexistence_not_managed")

        mutation_attempted = secondary_remove_attempted or coexistence_revert_attempted

        status, ok = _status_for(
            sec_owned=sec_owned,
            coex_owned=coex_owned,
            secondary_removed=secondary_removed,
            coexistence_reverted=coexistence_reverted,
        )

        return RestoreManagedResult(
            schema_version=SCHEMA_VERSION,
            status=status,
            ok=ok,
            selected_adapter_guid=request.selected_adapter_guid,
            interface_index=pre_adapter.interface_index,
            mutation_attempted=mutation_attempted,
            secondary_remove_attempted=secondary_remove_attempted,
            secondary_removed=secondary_removed,
            coexistence_revert_attempted=coexistence_revert_attempted,
            coexistence_reverted=coexistence_reverted,
            rollback_attempted=False,
            managed_marker_found=sec_owned,
            coexistence_marker_found=coex_owned,
            last_error=last_error,
            blocked_reasons=[],
            warnings=warnings,
            managed_secondary_absent=managed_secondary_absent,
            primary_ipv4_unchanged=primary_ipv4_unchanged,
            primary_prefix_unchanged=primary_prefix_unchanged,
            dhcp_unchanged=dhcp_unchanged,
            default_route_unchanged=default_route_unchanged,
            adapter_identity_unchanged=adapter_identity_unchanged,
            user_existing_secondary_preserved=user_existing_secondary_preserved,
            coexistence_expected_state_verified=coexistence_expected_state_verified,
            post_state=(latest_post.to_dict() if latest_post is not None else None),
            commands_executed=commands,
            will_not_do=list(_WILL_NOT_DO_C3),
        )

    # ── ownership checks ────────────────────────────────────────────────

    @staticmethod
    def _secondary_owned(
        marker: Optional[Dict[str, Any]],
        guid: str,
        adapter: ObservedAdapterState,
        request: RestoreManagedRequest,
    ) -> bool:
        if not marker:
            return False
        if marker.get("adapter_guid") != guid:
            return False
        if marker.get("interface_index") != adapter.interface_index:
            return False
        if marker.get("policy_store") != "ActiveStore":
            return False
        if (
            request.expected_interface_index is not None
            and marker.get("interface_index") != request.expected_interface_index
        ):
            return False
        if (
            request.expected_managed_ip is not None
            and marker.get("ip_address") != request.expected_managed_ip
        ):
            return False
        return True

    @staticmethod
    def _coexistence_owned(
        marker: Optional[Dict[str, Any]],
        guid: str,
        adapter: ObservedAdapterState,
    ) -> bool:
        if not marker:
            return False
        return (
            marker.get("coexistence_changed_by_us") is True
            and marker.get("coexistence_revert_to") == COEX_DISABLED
            and marker.get("adapter_guid") == guid
            and marker.get("interface_index") == adapter.interface_index
            and marker.get("command_scope") == "per_interface"
        )

    # ── plumbing ────────────────────────────────────────────────────────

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

    # ── result constructors for non-mutating outcomes ───────────────────

    def _result(
        self,
        request: RestoreManagedRequest,
        *,
        status: str,
        ok: bool,
        interface_index: Optional[int],
        blocked_reasons: Optional[List[str]] = None,
        warnings: Optional[List[str]] = None,
        managed_marker_found: bool = False,
        coexistence_marker_found: bool = False,
        last_error: Optional[str] = None,
        post_state: Optional[Dict[str, Any]] = None,
    ) -> RestoreManagedResult:
        return RestoreManagedResult(
            schema_version=SCHEMA_VERSION,
            status=status,
            ok=ok,
            selected_adapter_guid=request.selected_adapter_guid,
            interface_index=interface_index,
            mutation_attempted=False,
            secondary_remove_attempted=False,
            secondary_removed=None,
            coexistence_revert_attempted=False,
            coexistence_reverted=None,
            rollback_attempted=False,
            managed_marker_found=managed_marker_found,
            coexistence_marker_found=coexistence_marker_found,
            last_error=last_error,
            blocked_reasons=list(blocked_reasons or []),
            warnings=list(warnings or []),
            managed_secondary_absent=None,
            primary_ipv4_unchanged=None,
            primary_prefix_unchanged=None,
            dhcp_unchanged=None,
            default_route_unchanged=None,
            adapter_identity_unchanged=None,
            user_existing_secondary_preserved=None,
            coexistence_expected_state_verified=None,
            post_state=post_state,
            commands_executed=[],
            will_not_do=list(_WILL_NOT_DO_C3),
        )

    def _blocked(
        self,
        request: RestoreManagedRequest,
        blocked_reasons: List[str],
        *,
        interface_index: Optional[int] = None,
    ) -> RestoreManagedResult:
        return self._result(
            request,
            status=STATUS_FAILED,
            ok=False,
            interface_index=interface_index,
            blocked_reasons=blocked_reasons,
        )

    def _nothing_to_restore(
        self, request: RestoreManagedRequest, adapter: ObservedAdapterState
    ) -> RestoreManagedResult:
        return self._result(
            request,
            status=STATUS_NOTHING,
            ok=True,
            interface_index=adapter.interface_index,
            warnings=["no current-session managed markers exist"],
        )

    def _not_managed(
        self, request: RestoreManagedRequest, adapter: ObservedAdapterState
    ) -> RestoreManagedResult:
        return self._result(
            request,
            status=STATUS_NOT_MANAGED,
            ok=True,
            interface_index=adapter.interface_index,
            warnings=[
                "managed markers exist but none belongs to the selected adapter; "
                "ownership is never inferred from observed state"
            ],
        )

    def _needs_admin(
        self, request: RestoreManagedRequest, adapter: ObservedAdapterState
    ) -> RestoreManagedResult:
        return self._result(
            request,
            status=STATUS_NEEDS_ADMIN,
            ok=False,
            interface_index=adapter.interface_index,
            blocked_reasons=["needs_admin"],
            last_error="backend lacks IP mutation permission (administrator required)",
        )


# ═══════════════════════════════════════════════════════════════════════════
# Pure helpers
# ═══════════════════════════════════════════════════════════════════════════


def _and_opt(current: Optional[bool], new: bool) -> bool:
    if current is None:
        return new
    return current and new


def _presence(
    adapter: Optional[ObservedAdapterState], ip: str
) -> tuple[bool, Optional[bool]]:
    if adapter is None:
        return (False, None)
    for entry in adapter.existing_secondary_ipv4:
        if entry.ip_address == ip:
            return (True, entry.skip_as_source)
    if adapter.primary_ipv4 == ip:
        return (True, None)
    return (False, None)


def _verify_removal(
    pre: ObservedAdapterState,
    post: Optional[ObservedAdapterState],
    managed_ip: str,
) -> Dict[str, Any]:
    """Verify the managed IP is gone and nothing else changed."""
    failed: List[str] = []
    if post is None:
        return {
            "all_ok": False,
            "failed": ["post_adapter_missing"],
            "managed_secondary_absent": False,
            "primary_ipv4_unchanged": False,
            "primary_prefix_unchanged": False,
            "dhcp_unchanged": False,
            "default_route_unchanged": False,
            "adapter_identity_unchanged": False,
            "user_existing_secondary_preserved": False,
        }

    present_after, _ = _presence(post, managed_ip)
    managed_secondary_absent = not present_after
    if not managed_secondary_absent:
        failed.append("managed_secondary_still_present")

    primary_ipv4_unchanged = pre.primary_ipv4 == post.primary_ipv4
    if not primary_ipv4_unchanged:
        failed.append("primary_ipv4_changed")
    primary_prefix_unchanged = pre.primary_prefix_length == post.primary_prefix_length
    if not primary_prefix_unchanged:
        failed.append("primary_prefix_changed")
    dhcp_unchanged = pre.dhcp_enabled == post.dhcp_enabled
    if not dhcp_unchanged:
        failed.append("dhcp_enabled_changed")
    default_route_unchanged = _route_digest(pre) == _route_digest(post)
    if not default_route_unchanged:
        failed.append("default_route_changed")
    adapter_identity_unchanged = (
        pre.adapter_guid == post.adapter_guid
        and pre.interface_index == post.interface_index
    )
    if not adapter_identity_unchanged:
        failed.append("adapter_identity_changed")

    # every pre-existing secondary EXCEPT the managed one must still be present
    pre_other = {e.ip_address for e in pre.existing_secondary_ipv4} - {managed_ip}
    post_set = {e.ip_address for e in post.existing_secondary_ipv4}
    user_existing_secondary_preserved = pre_other.issubset(post_set)
    if not user_existing_secondary_preserved:
        failed.append("user_existing_secondary_removed")

    return {
        "all_ok": not failed,
        "failed": failed,
        "managed_secondary_absent": managed_secondary_absent,
        "primary_ipv4_unchanged": primary_ipv4_unchanged,
        "primary_prefix_unchanged": primary_prefix_unchanged,
        "dhcp_unchanged": dhcp_unchanged,
        "default_route_unchanged": default_route_unchanged,
        "adapter_identity_unchanged": adapter_identity_unchanged,
        "user_existing_secondary_preserved": user_existing_secondary_preserved,
    }


def _verify_coexistence_revert(
    pre: ObservedAdapterState,
    post: Optional[ObservedAdapterState],
) -> Dict[str, Any]:
    """Verify coexistence is now disabled and nothing else changed."""
    failed: List[str] = []
    if post is None:
        return {
            "all_ok": False,
            "failed": ["post_adapter_missing"],
            "coexistence_disabled": False,
            "primary_ipv4_unchanged": False,
            "dhcp_unchanged": False,
            "default_route_unchanged": False,
            "adapter_identity_unchanged": False,
        }
    coexistence_disabled = post.dhcpstaticipcoexistence_state == COEX_DISABLED
    if not coexistence_disabled:
        failed.append("coexistence_not_disabled")
    primary_ipv4_unchanged = pre.primary_ipv4 == post.primary_ipv4
    if not primary_ipv4_unchanged:
        failed.append("primary_ipv4_changed")
    dhcp_unchanged = pre.dhcp_enabled == post.dhcp_enabled
    if not dhcp_unchanged:
        failed.append("dhcp_enabled_changed")
    default_route_unchanged = _route_digest(pre) == _route_digest(post)
    if not default_route_unchanged:
        failed.append("default_route_changed")
    adapter_identity_unchanged = (
        pre.adapter_guid == post.adapter_guid
        and pre.interface_index == post.interface_index
    )
    if not adapter_identity_unchanged:
        failed.append("adapter_identity_changed")
    # existing secondaries unchanged (managed one already removed earlier)
    pre_set = {e.ip_address for e in pre.existing_secondary_ipv4}
    post_set = {e.ip_address for e in post.existing_secondary_ipv4}
    if pre_set != post_set:
        failed.append("existing_secondary_changed")
    return {
        "all_ok": not failed,
        "failed": failed,
        "coexistence_disabled": coexistence_disabled,
        "primary_ipv4_unchanged": primary_ipv4_unchanged,
        "dhcp_unchanged": dhcp_unchanged,
        "default_route_unchanged": default_route_unchanged,
        "adapter_identity_unchanged": adapter_identity_unchanged,
    }


def _route_digest(adapter: ObservedAdapterState) -> Optional[str]:
    return (
        adapter.default_route.route_digest
        if adapter.default_route is not None
        else None
    )


def _status_for(
    *,
    sec_owned: bool,
    coex_owned: bool,
    secondary_removed: Optional[bool],
    coexistence_reverted: Optional[bool],
) -> tuple[str, bool]:
    sec_ok = (not sec_owned) or (secondary_removed is True)
    coex_ok = (not coex_owned) or (coexistence_reverted is True)

    if sec_owned and coex_owned:
        if sec_ok and coex_ok:
            return STATUS_RESTORED, True
        if sec_ok or coex_ok:
            return STATUS_PARTIAL, False
        return STATUS_FAILED, False
    if sec_owned:
        return (STATUS_REMOVED_SECONDARY, True) if sec_ok else (STATUS_FAILED, False)
    if coex_owned:
        return (STATUS_RESTORED, True) if coex_ok else (STATUS_FAILED, False)
    return STATUS_NOTHING, True


def default_mutation_runner() -> CommandRunner:
    """Real (subprocess) mutation runner. shell=False fixed-argv execution."""
    return SubprocessCommandRunner()
