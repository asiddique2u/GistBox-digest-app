import unittest
from unittest.mock import patch

import httpx
from openai import APITimeoutError, BadRequestError, RateLimitError

from app.agent import digest_providers
from app.agent.digest_providers import OpenRouterDigestProvider
from app.services.error_details import describe_error

REQUEST = httpx.Request("POST", "https://openrouter.ai/api/v1/chat/completions")


def status_error(cls, status: int, message: str):
    return cls(message, response=httpx.Response(status, request=REQUEST), body=None)


class FakeCompletions:
    def __init__(self, outcomes):
        self.outcomes = list(outcomes)
        self.calls = 0

    def create(self, **request):
        self.calls += 1
        outcome = self.outcomes.pop(0)
        if isinstance(outcome, Exception):
            raise outcome
        return outcome


def provider_with(outcomes) -> tuple[OpenRouterDigestProvider, FakeCompletions]:
    provider = OpenRouterDigestProvider(api_key="test", model="test/model")
    fake = FakeCompletions(outcomes)
    provider.client = type("C", (), {"chat": type("Ch", (), {"completions": fake})()})()
    return provider, fake


class OpenRouterRetryTests(unittest.TestCase):
    def setUp(self) -> None:
        patcher = patch.object(digest_providers.time, "sleep")
        self.sleep = patcher.start()
        self.addCleanup(patcher.stop)

    def test_retries_once_after_a_rate_limit(self) -> None:
        provider, fake = provider_with(
            [status_error(RateLimitError, 429, "Rate limit exceeded"), "reply"]
        )
        with self.assertLogs(digest_providers.logger, "WARNING") as logs:
            self.assertEqual(provider._create(model="m", messages=[]), "reply")
        self.assertEqual(fake.calls, 2)
        self.assertIn("status 429", logs.output[0])
        self.sleep.assert_called_once()

    def test_gives_up_after_the_second_failure(self) -> None:
        provider, fake = provider_with(
            [status_error(RateLimitError, 429, "a"), status_error(RateLimitError, 429, "b")]
        )
        with self.assertLogs(digest_providers.logger, "WARNING"):
            with self.assertRaises(RateLimitError):
                provider._create(model="m", messages=[])
        self.assertEqual(fake.calls, 2)

    def test_does_not_retry_a_timeout(self) -> None:
        provider, fake = provider_with([APITimeoutError(request=REQUEST)])
        with self.assertRaises(APITimeoutError):
            provider._create(model="m", messages=[])
        self.assertEqual(fake.calls, 1)
        self.sleep.assert_not_called()

    def test_does_not_retry_a_bad_request(self) -> None:
        provider, fake = provider_with(
            [status_error(BadRequestError, 400, "response_format is not supported")]
        )
        with self.assertRaises(BadRequestError):
            provider._create(model="m", messages=[])
        self.assertEqual(fake.calls, 1)


class DescribeErrorTests(unittest.TestCase):
    def test_includes_status_and_message(self) -> None:
        text = describe_error(
            status_error(BadRequestError, 400, "No endpoints found\n that support json")
        )
        self.assertTrue(text.startswith("BadRequestError, status 400: "))
        self.assertIn("No endpoints found that support json", text)

    def test_plain_errors_and_long_messages(self) -> None:
        self.assertEqual(describe_error(ValueError()), "ValueError")
        self.assertLessEqual(len(describe_error(RuntimeError("x" * 1000))), 320)


if __name__ == "__main__":
    unittest.main()
