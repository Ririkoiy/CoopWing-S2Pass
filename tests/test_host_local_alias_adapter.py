from __future__ import annotations

import socket
import threading
import unittest

from adapters.host_local_alias_adapter import (
    HOST_ALIAS_BIND_VERIFIED,
    HOST_ALIAS_PORT_IN_USE,
    HostLocalAliasAdapter,
    HostLocalAliasStartError,
)
from adapters.profile import GameProfile


ALIAS_HOST = "127.0.0.2"
TARGET_HOST = "127.0.0.1"


class _TcpUdpEcho:
    def __init__(self) -> None:
        self._stop = threading.Event()
        self._tcp = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self._tcp.bind((TARGET_HOST, 0))
        self.port = self._tcp.getsockname()[1]
        self._tcp.listen()
        self._tcp.settimeout(0.2)
        self._udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self._udp.bind((TARGET_HOST, self.port))
        self._udp.settimeout(0.2)
        self._threads = [
            threading.Thread(target=self._tcp_loop, daemon=True),
            threading.Thread(target=self._udp_loop, daemon=True),
        ]
        for thread in self._threads:
            thread.start()

    def stop(self) -> None:
        self._stop.set()
        self._tcp.close()
        self._udp.close()
        for thread in self._threads:
            thread.join(timeout=1.0)

    def _tcp_loop(self) -> None:
        while not self._stop.is_set():
            try:
                conn, _ = self._tcp.accept()
            except socket.timeout:
                continue
            except OSError:
                return
            with conn:
                while True:
                    data = conn.recv(4096)
                    if not data:
                        break
                    conn.sendall(data)

    def _udp_loop(self) -> None:
        while not self._stop.is_set():
            try:
                data, addr = self._udp.recvfrom(65535)
            except socket.timeout:
                continue
            except OSError:
                return
            self._udp.sendto(data, addr)


def _profile(port: int) -> GameProfile:
    return GameProfile(
        profile_id="host-alias-test",
        display_name="Host alias test",
        exe_path="",
        adapter_type="host_local_alias",
        protocol="tcp+udp",
        local_bind_host=ALIAS_HOST,
        local_bind_port=port,
        remote_target_host=TARGET_HOST,
        remote_target_port=port,
    )


class HostLocalAliasAdapterTests(unittest.TestCase):
    def setUp(self) -> None:
        self.echo = _TcpUdpEcho()
        self.addCleanup(self.echo.stop)

    def test_tcp_and_udp_proxy_and_release(self) -> None:
        adapter = HostLocalAliasAdapter(_profile(self.echo.port))
        adapter.start()
        self.addCleanup(adapter.stop)

        with socket.create_connection((ALIAS_HOST, self.echo.port), timeout=2) as tcp:
            tcp.sendall(b"tcp-alias")
            self.assertEqual(tcp.recv(4096), b"tcp-alias")

        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as udp:
            udp.settimeout(2)
            udp.sendto(b"udp-alias", (ALIAS_HOST, self.echo.port))
            data, _ = udp.recvfrom(4096)
            self.assertEqual(data, b"udp-alias")

        self.assertEqual(
            adapter.get_diagnostics()["reason"],
            HOST_ALIAS_BIND_VERIFIED,
        )
        adapter.stop()
        self._assert_alias_bind_available(self.echo.port)

    def test_tcp_conflict_rolls_back_without_udp_listener(self) -> None:
        occupied = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        occupied.bind((ALIAS_HOST, self.echo.port))
        occupied.listen()
        self.addCleanup(occupied.close)
        adapter = HostLocalAliasAdapter(_profile(self.echo.port))

        with self.assertRaises(HostLocalAliasStartError) as raised:
            adapter.start()

        self.assertEqual(raised.exception.reason, HOST_ALIAS_PORT_IN_USE)
        udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            udp.bind((ALIAS_HOST, self.echo.port))
        finally:
            udp.close()

    def test_udp_conflict_rolls_back_tcp_listener(self) -> None:
        occupied = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        occupied.bind((ALIAS_HOST, self.echo.port))
        self.addCleanup(occupied.close)
        adapter = HostLocalAliasAdapter(_profile(self.echo.port))

        with self.assertRaises(HostLocalAliasStartError) as raised:
            adapter.start()

        self.assertEqual(raised.exception.reason, HOST_ALIAS_PORT_IN_USE)
        tcp = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            tcp.bind((ALIAS_HOST, self.echo.port))
        finally:
            tcp.close()

    def test_source_does_not_enable_address_reuse(self) -> None:
        source = (
            __import__("inspect")
            .getsource(__import__(
                "adapters.host_local_alias_adapter",
                fromlist=["HostLocalAliasAdapter"],
            ))
        )
        self.assertNotIn("SO_REUSEADDR", source)
        self.assertNotIn("SO_REUSEPORT", source)
        for protocol_term in (
            "CREATE_ROOM",
            "JOIN_ROOM",
            "RELAY_ENABLED",
            "relay_token",
        ):
            self.assertNotIn(protocol_term, source)

    @staticmethod
    def _assert_alias_bind_available(port: int) -> None:
        tcp = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            tcp.bind((ALIAS_HOST, port))
            udp.bind((ALIAS_HOST, port))
        finally:
            tcp.close()
            udp.close()


if __name__ == "__main__":
    unittest.main()
