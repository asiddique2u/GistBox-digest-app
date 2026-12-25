"""Running GistBox on several hosts: shared limits, health and hand-offs."""

import json
import unittest
from unittest.mock import patch

import httpx
from fastapi.testclient import TestClient

import main
from app.services.pdf_digest import OCRUnavailableError
from app.services.rate_limit import (
    SharedWindowLimiter,
    SlidingWindowLimiter,
    make_limiter,
)


class FakeUpstash:
    """The few Redis sorted-set commands the limiter sends, over REST."""

    def __init__(self) -> None:
        self.sets: dict[str, dict[str, float]] = {}
        self.requests = 0
        self.down = False

    def handle(self, request: httpx.Request) -> httpx.Response:
        self.requests += 1
        assert request.headers["authorization"] == "Bearer secret"
        if self.down:
            return httpx.Response(503, text="down")
        assert request.url.path == "/multi-exec"
        results = []
        for command, key, *args in json.loads(request.content):
            members = self.sets.setdefault(key, {})
            if command == "ZREMRANGEBYSCORE":
                low, high = float(args[0]), float(args[1])
                gone = [m for m, score in members.items() if low <= score <= high]
                for member in gone:
                    del members[member]
                results.append({"result": len(gone)})
            elif command == "ZADD":
                members[args[1]] = float(args[0])
                results.append({"result": 1})
            elif command == "ZCARD":
                results.append({"result": len(members)})
            elif command == "ZREM":
                results.append({"result": int(members.pop(args[0], None) is not None)})
            elif command == "PEXPIRE":
                results.append({"result": 1})
            else:
                return httpx.Response(400, json={"error": "unknown"})
        return httpx.Response(200, json=results)


class SharedWindowLimiterTests(unittest.TestCase):
    def setUp(self) -> None:
        self.redis = FakeUpstash()
        self.now = [1000.0]

    def limiter(self, limit: int = 2) -> SharedWindowLimiter:
        return SharedWindowLimiter(
            "test",
            limit,
            10,
            url="https://redis.example",
            token="secret",
            transport=httpx.MockTransport(self.redis.handle),
            clock=lambda: self.now[0],
        )

    def test_two_hosts_share_one_limit(self) -> None:
        render, vercel = self.limiter(), self.limiter()
        self.assertTrue(render.allow("a"))
        self.assertTrue(vercel.allow("a"))
        self.assertFalse(render.allow("a"))
        self.assertFalse(vercel.allow("a"))
        self.assertTrue(vercel.allow("b"))

    def test_refused_attempts_do_not_count_and_old_ones_expire(self) -> None:
        limiter = self.limiter(limit=1)
        self.assertTrue(limiter.allow("a"))
        self.assertFalse(limiter.allow("a"))
        self.now[0] += 11
        self.assertTrue(limiter.allow("a"))

    def test_counts_on_this_host_when_redis_is_down(self) -> None:
        limiter = self.limiter(limit=1)
        self.redis.down = True
        with self.assertLogs("app.services.rate_limit", "WARNING"):
            self.assertTrue(limiter.allow("a"))
            self.assertFalse(limiter.allow("a"))

    def test_zero_limit_allows_nothing_without_calling_redis(self) -> None:
        self.assertFalse(self.limiter(limit=0).allow("a"))
        self.assertEqual(self.redis.requests, 0)

    def test_make_limiter_uses_redis_only_when_configured(self) -> None:
        with patch.dict("os.environ", {}, clear=True):
            self.assertIsInstance(make_limiter("x", 1, 1), SlidingWindowLimiter)
        with patch.dict(
            "os.environ",
            {"KV_REST_API_URL": "https://r.example", "KV_REST_API_TOKEN": "t"},
            clear=True,
        ):
            self.assertIsInstance(make_limiter("x", 1, 1), SharedWindowLimiter)


class HostTests(unittest.TestCase):
    def setUp(self) -> None:
        self.client = TestClient(main.app)

    def test_health_says_what_this_host_can_do(self) -> None:
        body = self.client.get("/health").json()
        self.assertEqual(body["status"], "healthy")
        self.assertIn(body["host"], {"local", "render", "vercel"})
        self.assertIsInstance(body["ocr"], bool)
        self.assertGreater(body["max_upload_mb"], 0)

    def test_scanned_pdf_without_ocr_asks_for_another_host(self) -> None:
        with patch.object(
            main, "process_pdf_digest", side_effect=OCRUnavailableError("no OCR")
        ):
            response = self.client.post(
                "/digest/pdf",
                data={"detail_level": "short"},
                files={"file": ("scan.pdf", b"%PDF-1.4 scan", "application/pdf")},
            )
        self.assertEqual(response.status_code, 503)
        self.assertEqual(response.headers[main.RETRY_ELSEWHERE_HEADER], "ocr")

    def test_website_visitors_are_counted_apart_only_with_the_proxy_key(self) -> None:
        def key(headers: dict[str, str]) -> str:
            scope = {
                "type": "http",
                "headers": [(k.lower().encode(), v.encode()) for k, v in headers.items()],
                "client": ("10.0.0.1", 1),
            }
            return main._client_key(main.Request(scope))

        visitor = {"x-gistbox-client": "203.0.113.9", "x-forwarded-for": "198.51.100.1"}
        with patch.dict("os.environ", {"GISTBOX_PROXY_KEY": "k"}):
            self.assertEqual(
                key({**visitor, "x-gistbox-proxy-key": "k"}), "web:203.0.113.9"
            )
            self.assertEqual(
                key({**visitor, "x-gistbox-proxy-key": "wrong"}), "198.51.100.1"
            )
        with patch.dict("os.environ", {}, clear=True):
            self.assertEqual(key({**visitor, "x-gistbox-proxy-key": "k"}), "198.51.100.1")


if __name__ == "__main__":
    unittest.main()
