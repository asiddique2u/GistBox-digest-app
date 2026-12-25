import logging
import os
import threading
import time
import uuid
from collections import deque
from collections.abc import Callable
from typing import Protocol

import httpx

logger = logging.getLogger(__name__)


class SlidingWindowLimiter:
    """Allows at most `limit` events per key in any `window_seconds` period.

    Counts live in this process's memory, which suits a single instance: a
    restart forgets them.
    """

    def __init__(
        self,
        limit: int,
        window_seconds: float,
        clock: Callable[[], float] = time.monotonic,
        max_keys: int = 10_000,
    ) -> None:
        self.limit = limit
        self.window_seconds = window_seconds
        self._clock = clock
        self._max_keys = max_keys
        self._events: dict[str, deque[float]] = {}
        self._lock = threading.Lock()

    def allow(self, key: str) -> bool:
        now = self._clock()
        cutoff = now - self.window_seconds
        with self._lock:
            events = self._events.get(key)
            if events is None:
                if len(self._events) >= self._max_keys:
                    self._prune(cutoff)
                events = self._events.setdefault(key, deque())
            while events and events[0] <= cutoff:
                events.popleft()
            if len(events) >= self.limit:
                return False
            events.append(now)
            return True

    def _prune(self, cutoff: float) -> None:
        for key in [k for k, v in self._events.items() if not v or v[-1] <= cutoff]:
            del self._events[key]
        # Still full of active keys: forget the oldest rather than grow forever.
        while len(self._events) >= self._max_keys:
            del self._events[next(iter(self._events))]


class Limiter(Protocol):
    def allow(self, key: str) -> bool: ...


class SharedWindowLimiter:
    """Like SlidingWindowLimiter, but the counts live in Upstash Redis, so
    every GistBox host shares them: two hosts still allow `limit` events.

    When Redis can't be reached, this host counts on its own until it can,
    so a Redis outage never stops GistBox.
    """

    def __init__(
        self,
        name: str,
        limit: int,
        window_seconds: float,
        *,
        url: str,
        token: str,
        transport: httpx.BaseTransport | None = None,
        clock: Callable[[], float] = time.time,
    ) -> None:
        self.name = name
        self.limit = limit
        self.window_seconds = window_seconds
        self._clock = clock
        self._local = SlidingWindowLimiter(limit, window_seconds)
        self._client = httpx.Client(
            base_url=url.rstrip("/"),
            headers={"Authorization": f"Bearer {token}"},
            timeout=3.0,
            transport=transport,
        )

    def allow(self, key: str) -> bool:
        if self.limit <= 0:
            return False
        now_ms = int(self._clock() * 1000)
        window_ms = int(self.window_seconds * 1000)
        redis_key = f"gistbox:limit:{self.name}:{key}"
        member = f"{now_ms}-{uuid.uuid4().hex}"
        try:
            results = self._run(
                [
                    ["ZREMRANGEBYSCORE", redis_key, "0", str(now_ms - window_ms)],
                    ["ZADD", redis_key, str(now_ms), member],
                    ["ZCARD", redis_key],
                    ["PEXPIRE", redis_key, str(window_ms)],
                ]
            )
            count = int(results[2])
            if count <= self.limit:
                return True
            # Over the limit: this attempt does not count.
            self._run([["ZREM", redis_key, member]])
            return False
        except (httpx.HTTPError, ValueError, KeyError, IndexError, TypeError) as exc:
            logger.warning("Shared limits unavailable (%s); counting on this host.", exc)
            return self._local.allow(key)

    def _run(self, commands: list[list[str]]) -> list[object]:
        response = self._client.post("/multi-exec", json=commands)
        response.raise_for_status()
        body = response.json()
        if not isinstance(body, list):
            raise ValueError("Unexpected reply from Redis")
        results = []
        for item in body:
            if not isinstance(item, dict) or "error" in item:
                raise ValueError(f"Redis error: {item}")
            results.append(item.get("result"))
        return results


def make_limiter(name: str, limit: int, window_seconds: float) -> Limiter:
    """A limiter shared by all hosts when Upstash Redis is configured
    (UPSTASH_REDIS_REST_URL and UPSTASH_REDIS_REST_TOKEN, or Vercel's
    KV_REST_API_URL and KV_REST_API_TOKEN), otherwise one in this process."""
    url = os.environ.get("UPSTASH_REDIS_REST_URL") or os.environ.get("KV_REST_API_URL")
    token = os.environ.get("UPSTASH_REDIS_REST_TOKEN") or os.environ.get("KV_REST_API_TOKEN")
    if url and token:
        return SharedWindowLimiter(name, limit, window_seconds, url=url, token=token)
    return SlidingWindowLimiter(limit, window_seconds)
