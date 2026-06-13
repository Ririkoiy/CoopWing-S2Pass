# -*- coding: utf-8 -*-
"""Deterministic tests for the shared v0.5-C3.5 NIC mutation guard."""

from __future__ import annotations

import threading
import unittest

from backend.nic_applier import AddSecondaryIpRequest, NicApplier, STATUS_NEEDS_ADMIN
from backend.nic_coexistence import CoexistenceEnabler
from backend.nic_detector import (
    CommandResult,
    DefaultRouteInfo,
    FakeCommandRunner,
    ObservedAdapterState,
    ObservedNetworkState,
    SecondaryIpv4Entry,
)
from backend.nic_mutation_guard import NicMutationGuard
from backend.nic_restorer import ManagedRestorer, RestoreManagedRequest
from backend.server import make_server


GUID = "{C35-0000-0000-0000-000000000001}"
IP = "192.168.5.240"


def _adapter(*, with_secondary: bool) -> ObservedAdapterState:
    secondaries = []
    if with_secondary:
        secondaries.append(
            SecondaryIpv4Entry(IP, 24, True, "ActiveStore")
        )
    return ObservedAdapterState(
        adapter_guid=GUID,
        adapter_alias="Ethernet",
        interface_index=19,
        status="Up",
        dhcp_enabled=False,
        primary_ipv4="192.168.5.9",
        primary_prefix_length=24,
        existing_secondary_ipv4=secondaries,
        default_route=DefaultRouteInfo(route_digest="route-digest"),
        dhcpstaticipcoexistence_state="enabled",
    )


def _state(*, with_secondary: bool) -> ObservedNetworkState:
    return ObservedNetworkState(adapters=[_adapter(with_secondary=with_secondary)])


class _SequenceObserver:
    def __init__(self, states, entered: threading.Event | None = None):
        self._states = list(states)
        self._entered = entered

    def __call__(self):
        if self._entered is not None:
            self._entered.set()
        if len(self._states) == 1:
            return self._states[0]
        return self._states.pop(0)


class _BlockingAddRunner:
    def __init__(self, entered: threading.Event, release: threading.Event):
        self.entered = entered
        self.release = release
        self.calls = []

    def run(self, args, timeout=10.0):
        self.calls.append((list(args), timeout))
        self.entered.set()
        if not self.release.wait(timeout=2):
            raise AssertionError("test did not release blocked add runner")
        return CommandResult(0, "ok", "")


class TestNicMutationGuard(unittest.TestCase):
    def test_entrypoints_share_same_guard_object(self):
        class Detector:
            def observe(self):
                return _state(with_secondary=False)

        server = make_server(
            host="127.0.0.1",
            port=0,
            quiet=True,
            nic_detector=Detector(),
        )
        self.addCleanup(server.server_close)
        handler = server.RequestHandlerClass
        guard = handler.nic_applier.mutation_guard

        self.assertIs(handler.nic_coexistence_enabler.mutation_guard, guard)
        self.assertIs(handler.nic_restorer.mutation_guard, guard)

    def test_restore_waits_until_add_marker_is_set(self):
        guard = NicMutationGuard()
        add_entered = threading.Event()
        release_add = threading.Event()
        restore_thread_started = threading.Event()
        restore_observed = threading.Event()

        applier = NicApplier(
            _SequenceObserver([
                _state(with_secondary=False),
                _state(with_secondary=True),
            ]),
            _BlockingAddRunner(add_entered, release_add),
            has_permission=lambda: True,
            mutation_guard=guard,
        )
        enabler = CoexistenceEnabler(
            lambda: _state(with_secondary=True),
            FakeCommandRunner(),
            mutation_guard=guard,
        )
        restore_runner = FakeCommandRunner()
        restore_runner.set("Remove-NetIPAddress", CommandResult(0, "ok", ""))
        restorer = ManagedRestorer(
            _SequenceObserver(
                [_state(with_secondary=True), _state(with_secondary=False)],
                entered=restore_observed,
            ),
            restore_runner,
            get_secondary_marker=applier.managed_secondary_marker,
            clear_secondary_marker=applier.clear_managed_secondary_marker,
            get_coexistence_marker=enabler.managed_coexistence_marker,
            clear_coexistence_marker=enabler.clear_managed_coexistence_marker,
            has_permission=lambda: True,
            mutation_guard=guard,
        )

        add_result = []
        restore_result = []
        add_thread = threading.Thread(
            target=lambda: add_result.append(applier.add_secondary_ip(
                AddSecondaryIpRequest(
                    selected_adapter_guid=GUID,
                    candidate_secondary_ipv4=IP,
                    candidate_prefix_length=24,
                    explicit_confirmation=True,
                )
            ))
        )

        def run_restore():
            restore_thread_started.set()
            restore_result.append(restorer.restore_managed(
                RestoreManagedRequest(
                    selected_adapter_guid=GUID,
                    explicit_confirmation=True,
                )
            ))

        restore_thread = threading.Thread(target=run_restore)
        add_thread.start()
        self.assertTrue(add_entered.wait(timeout=2))
        restore_thread.start()
        self.assertTrue(restore_thread_started.wait(timeout=2))
        self.assertFalse(restore_observed.is_set())

        release_add.set()
        add_thread.join(timeout=2)
        restore_thread.join(timeout=2)

        self.assertFalse(add_thread.is_alive())
        self.assertFalse(restore_thread.is_alive())
        self.assertTrue(add_result[0].ok)
        self.assertTrue(restore_result[0].ok)
        self.assertTrue(restore_observed.is_set())
        self.assertIsNone(applier.managed_secondary_marker())

    def test_permission_false_returns_without_mutation(self):
        guard = NicMutationGuard()
        runner = FakeCommandRunner()
        applier = NicApplier(
            lambda: _state(with_secondary=False),
            runner,
            has_permission=lambda: False,
            mutation_guard=guard,
        )
        result = applier.add_secondary_ip(AddSecondaryIpRequest(
            selected_adapter_guid=GUID,
            candidate_secondary_ipv4=IP,
            candidate_prefix_length=24,
            explicit_confirmation=True,
        ))

        self.assertEqual(result.status, STATUS_NEEDS_ADMIN)
        self.assertFalse(result.mutation_attempted)
        self.assertEqual(runner.calls, [])


if __name__ == "__main__":
    unittest.main()
