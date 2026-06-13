# -*- coding: utf-8 -*-
"""Shared in-process guard for current-session NIC mutations."""

from __future__ import annotations

import threading
from typing import Any


class NicMutationGuard:
    """Re-entrant mutex shared by all NIC mutation entrypoints."""

    def __init__(self) -> None:
        self._lock = threading.RLock()

    def __enter__(self) -> "NicMutationGuard":
        self._lock.acquire()
        return self

    def __exit__(
        self,
        exc_type: Any,
        exc_value: Any,
        traceback: Any,
    ) -> None:
        self._lock.release()

