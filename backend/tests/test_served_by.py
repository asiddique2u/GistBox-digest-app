import unittest
from unittest.mock import patch

from fastapi import FastAPI
from fastapi.testclient import TestClient
from starlette.concurrency import run_in_threadpool

import main
from app.agent.digest_agent import DigestAgent
from app.agent.qa import ChatAgent
from app.services.rate_limit import SlidingWindowLimiter
from app.services.served_by import (
    QUALITY_BY_PROVIDER,
    ServedByMiddleware,
    record_provider,
)
from tests.test_chat import StubStreamer


def small_app() -> FastAPI:
    app = FastAPI()
    app.add_middleware(ServedByMiddleware)

    @app.get("/sync")
    def sync_endpoint():
        record_provider("gemini")
        return {"ok": True}

    @app.get("/threaded")
    async def threaded_endpoint():
        await run_in_threadpool(record_provider, "openai")
        return {"ok": True}

    @app.get("/none")
    def no_ai():
        return {"ok": True}

    return app


class ServedByMiddlewareTests(unittest.TestCase):
    def setUp(self) -> None:
        self.client = TestClient(small_app())

    def test_a_sync_endpoint_reports_its_provider(self) -> None:
        response = self.client.get("/sync")
        self.assertEqual(response.headers["x-gistbox-provider"], "gemini")
        self.assertEqual(response.headers["x-gistbox-quality"], "medium")

    def test_a_worker_thread_reports_its_provider(self) -> None:
        response = self.client.get("/threaded")
        self.assertEqual(response.headers["x-gistbox-provider"], "openai")
        self.assertEqual(response.headers["x-gistbox-quality"], "high")

    def test_no_headers_without_ai(self) -> None:
        response = self.client.get("/none")
        self.assertNotIn("x-gistbox-provider", response.headers)
        self.assertNotIn("x-gistbox-quality", response.headers)

    def test_requests_do_not_share_a_provider(self) -> None:
        self.client.get("/sync")
        self.assertNotIn("x-gistbox-provider", self.client.get("/none").headers)

    def test_quality_tiers(self) -> None:
        self.assertEqual(QUALITY_BY_PROVIDER["openai"], "high")
        self.assertEqual(QUALITY_BY_PROVIDER["gemini"], "medium")
        self.assertEqual(QUALITY_BY_PROVIDER["openrouter"], "low")
        self.assertEqual(QUALITY_BY_PROVIDER["extractive"], "low")


class ServedByEndpointTests(unittest.TestCase):
    def setUp(self) -> None:
        main.chat_client_limiter = SlidingWindowLimiter(limit=20, window_seconds=300)
        main.chat_total_limiter = SlidingWindowLimiter(limit=300, window_seconds=300)

    def test_chat_reports_the_provider_that_answered(self) -> None:
        agent = ChatAgent(
            providers=[
                StubStreamer("gemini", RuntimeError("quota")),
                StubStreamer("openrouter", ["Two years [1]."]),
            ]
        )
        with patch.object(main, "ChatAgent", return_value=agent):
            response = TestClient(main.app).post(
                "/chat",
                json={
                    "question": "How long?",
                    "passages": [
                        {"id": 1, "document": "M.pdf", "page": 1, "text": "Two years."}
                    ],
                },
            )
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.headers["x-gistbox-provider"], "openrouter")
        self.assertEqual(response.headers["x-gistbox-quality"], "low")


class DigestAgentRecordsTests(unittest.TestCase):
    def test_extractive_fallback_is_reported(self) -> None:
        app = FastAPI()
        app.add_middleware(ServedByMiddleware)

        @app.get("/digest")
        def digest():
            DigestAgent(providers=[], allow_extractive_fallback=True).generate_digest(
                "Title", "One sentence here. Another sentence there.", "article"
            )
            return {}

        response = TestClient(app).get("/digest")
        self.assertEqual(response.headers["x-gistbox-provider"], "extractive")
        self.assertEqual(response.headers["x-gistbox-quality"], "low")


if __name__ == "__main__":
    unittest.main()
