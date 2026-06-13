"""Host-local TCP+UDP alias for a verified managed Secondary IP.

This adapter is backend-local plumbing. It does not construct or inspect
S2Pass protocol messages and it never mutates NIC configuration.
"""
from __future__ import annotations

import errno
import select
import socket
import threading
import time
from typing import Dict, Optional, Set, Tuple

from adapters.base import AdapterBase
from adapters.profile import GameProfile


HOST_ALIAS_BIND_VERIFIED = "host_local_alias_bind_verified"
HOST_ALIAS_BIND_FAILED = "host_local_alias_bind_failed"
HOST_ALIAS_PORT_IN_USE = "host_local_alias_port_in_use"
HOST_ALIAS_NOT_SUPPORTED = "host_local_alias_not_supported"


class HostLocalAliasStartError(RuntimeError):
    def __init__(self, reason: str, message: str) -> None:
        super().__init__(message)
        self.reason = reason


class HostLocalAliasAdapter(AdapterBase):
    """Atomically bind TCP and UDP aliases and proxy them to a local game."""

    def __init__(
        self,
        profile: GameProfile,
        *,
        connect_timeout: float = 3.0,
        udp_peer_idle_seconds: float = 60.0,
    ) -> None:
        super().__init__(profile)
        self._alias_host = profile.local_bind_host
        self._alias_port = profile.local_bind_port or 0
        self._target_host = profile.remote_target_host
        self._target_port = profile.remote_target_port or 0
        if not self._alias_host or not self._alias_port:
            raise ValueError("Host alias requires a fixed bind host and port")
        if not self._target_host or not self._target_port:
            raise ValueError("Host alias requires a fixed target host and port")

        self._connect_timeout = connect_timeout
        self._udp_peer_idle_seconds = udp_peer_idle_seconds
        self._stop_event = threading.Event()
        self._lock = threading.Lock()
        self._tcp_listener: Optional[socket.socket] = None
        self._udp_listener: Optional[socket.socket] = None
        self._threads: Set[threading.Thread] = set()
        self._tcp_connections: Set[socket.socket] = set()
        self._udp_targets: Dict[Tuple[str, int], socket.socket] = {}
        self._udp_last_activity: Dict[Tuple[str, int], float] = {}
        self._is_running = False
        self.last_error: Optional[str] = None

    def start(self) -> None:
        if self._is_running:
            return

        tcp_listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        udp_listener = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            tcp_listener.bind((self._alias_host, self._alias_port))
            tcp_listener.listen()
            tcp_listener.settimeout(0.2)
            udp_listener.bind((self._alias_host, self._alias_port))
            udp_listener.settimeout(0.2)
        except OSError as exc:
            tcp_listener.close()
            udp_listener.close()
            reason = _bind_failure_reason(exc)
            raise HostLocalAliasStartError(
                reason,
                f"Failed to bind host alias "
                f"{self._alias_host}:{self._alias_port}: {exc}",
            ) from exc

        self._stop_event.clear()
        self._tcp_listener = tcp_listener
        self._udp_listener = udp_listener
        self._is_running = True
        self._start_thread(self._tcp_accept_loop, "host-alias-tcp")
        self._start_thread(self._udp_receive_loop, "host-alias-udp")

    def stop(self) -> None:
        if not self._is_running and self._tcp_listener is None:
            return

        self._stop_event.set()
        with self._lock:
            sockets = [
                self._tcp_listener,
                self._udp_listener,
                *self._tcp_connections,
                *self._udp_targets.values(),
            ]
            threads = list(self._threads)
            self._tcp_connections.clear()
            self._udp_targets.clear()
            self._udp_last_activity.clear()
            self._tcp_listener = None
            self._udp_listener = None

        for sock in sockets:
            if sock is not None:
                _close_socket(sock)
        for thread in threads:
            if thread is not threading.current_thread():
                thread.join(timeout=2.0)

        with self._lock:
            self._threads.clear()
        self._is_running = False

    def is_running(self) -> bool:
        return self._is_running

    def get_pid(self) -> None:
        return None

    def get_local_addr(self) -> Tuple[Optional[str], Optional[int]]:
        if not self._is_running:
            return None, None
        return self._alias_host, self._alias_port

    def get_diagnostics(self) -> Dict[str, object]:
        return {
            "status": "ready" if self._is_running else "stopped",
            "bind_host": self._alias_host,
            "bind_port": self._alias_port,
            "target_host": self._target_host,
            "target_port": self._target_port,
            "tcp_available": self._is_running,
            "udp_available": self._is_running,
            "reason": (
                HOST_ALIAS_BIND_VERIFIED
                if self._is_running
                else self.last_error
            ),
        }

    def _start_thread(self, target, name: str) -> None:
        thread = threading.Thread(target=target, name=name, daemon=True)
        with self._lock:
            self._threads.add(thread)
        thread.start()

    def _tcp_accept_loop(self) -> None:
        listener = self._tcp_listener
        if listener is None:
            return
        while not self._stop_event.is_set():
            try:
                client, _ = listener.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            with self._lock:
                self._tcp_connections.add(client)
            self._start_thread(
                lambda sock=client: self._proxy_tcp_connection(sock),
                "host-alias-tcp-client",
            )

    def _proxy_tcp_connection(self, client: socket.socket) -> None:
        target: Optional[socket.socket] = None
        try:
            target = socket.create_connection(
                (self._target_host, self._target_port),
                timeout=self._connect_timeout,
            )
            target.settimeout(None)
            with self._lock:
                self._tcp_connections.add(target)
            while not self._stop_event.is_set():
                readable, _, _ = select.select([client, target], [], [], 0.2)
                if not readable:
                    continue
                for source in readable:
                    data = source.recv(65536)
                    if not data:
                        return
                    destination = target if source is client else client
                    destination.sendall(data)
        except OSError as exc:
            if not self._stop_event.is_set():
                self.last_error = f"TCP alias proxy failed: {exc}"
        finally:
            with self._lock:
                self._tcp_connections.discard(client)
                if target is not None:
                    self._tcp_connections.discard(target)
            _close_socket(client)
            if target is not None:
                _close_socket(target)

    def _udp_receive_loop(self) -> None:
        listener = self._udp_listener
        if listener is None:
            return
        while not self._stop_event.is_set():
            try:
                data, client_addr = listener.recvfrom(65535)
            except socket.timeout:
                self._expire_udp_peers()
                continue
            except OSError:
                break
            target = self._udp_target_for(client_addr)
            if target is None:
                continue
            try:
                target.send(data)
                with self._lock:
                    self._udp_last_activity[client_addr] = time.monotonic()
            except OSError as exc:
                if not self._stop_event.is_set():
                    self.last_error = f"UDP alias proxy failed: {exc}"
                self._remove_udp_peer(client_addr)

    def _udp_target_for(
        self,
        client_addr: Tuple[str, int],
    ) -> Optional[socket.socket]:
        with self._lock:
            existing = self._udp_targets.get(client_addr)
            if existing is not None:
                return existing

        target = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            target.bind(("127.0.0.1", 0))
            target.connect((self._target_host, self._target_port))
            target.settimeout(0.2)
        except OSError as exc:
            target.close()
            self.last_error = f"UDP alias target setup failed: {exc}"
            return None

        with self._lock:
            if self._stop_event.is_set():
                target.close()
                return None
            existing = self._udp_targets.get(client_addr)
            if existing is not None:
                target.close()
                return existing
            self._udp_targets[client_addr] = target
            self._udp_last_activity[client_addr] = time.monotonic()
        self._start_thread(
            lambda addr=client_addr, sock=target: self._udp_response_loop(
                addr,
                sock,
            ),
            "host-alias-udp-client",
        )
        return target

    def _udp_response_loop(
        self,
        client_addr: Tuple[str, int],
        target: socket.socket,
    ) -> None:
        while not self._stop_event.is_set():
            try:
                data = target.recv(65535)
            except socket.timeout:
                with self._lock:
                    last = self._udp_last_activity.get(client_addr, 0.0)
                if time.monotonic() - last >= self._udp_peer_idle_seconds:
                    break
                continue
            except OSError:
                break
            listener = self._udp_listener
            if listener is None:
                break
            try:
                listener.sendto(data, client_addr)
                with self._lock:
                    self._udp_last_activity[client_addr] = time.monotonic()
            except OSError:
                break
        self._remove_udp_peer(client_addr, expected=target)

    def _expire_udp_peers(self) -> None:
        now = time.monotonic()
        with self._lock:
            expired = [
                addr
                for addr, last in self._udp_last_activity.items()
                if now - last >= self._udp_peer_idle_seconds
            ]
        for addr in expired:
            self._remove_udp_peer(addr)

    def _remove_udp_peer(
        self,
        client_addr: Tuple[str, int],
        *,
        expected: Optional[socket.socket] = None,
    ) -> None:
        with self._lock:
            target = self._udp_targets.get(client_addr)
            if target is None or (expected is not None and target is not expected):
                return
            self._udp_targets.pop(client_addr, None)
            self._udp_last_activity.pop(client_addr, None)
        _close_socket(target)


def _bind_failure_reason(exc: OSError) -> str:
    if exc.errno in {errno.EADDRINUSE, errno.EACCES} or getattr(
        exc,
        "winerror",
        None,
    ) in {10013, 10048}:
        return HOST_ALIAS_PORT_IN_USE
    return HOST_ALIAS_BIND_FAILED


def _close_socket(sock: socket.socket) -> None:
    try:
        sock.shutdown(socket.SHUT_RDWR)
    except OSError:
        pass
    try:
        sock.close()
    except OSError:
        pass
