import unittest
from unittest.mock import patch

from fastapi.testclient import TestClient

from main import app
from backend.app.agent.digest_models import DigestOutput
from app.services.content_digest import DigestGenerationError

client = TestClient(app)


class TextDigestTests(unittest.TestCase):
    def test_digests_text_the_phone_read(self) -> None:
        digest = DigestOutput(title="Community pharmacy", summary="- Main point.")
        levels = []

        def generate_digest(*, context, **kwargs):
            levels.append(context.detail_level)
            return digest

        with patch(
            "main.generate_digest_for_content", side_effect=generate_digest
        ) as generate:
            response = client.post(
                "/digest/text",
                json={
                    "filename": "C:\\Books\\community pharmacy.pdf",
                    "text": "  Pharmacists dispense medicines.  ",
                    "detail_level": "short",
                },
            )

        self.assertEqual(response.status_code, 200)
        self.assertEqual(
            response.json(),
            {
                "filename": "community pharmacy.pdf",
                "detail_level": "short",
                "title": "Community pharmacy",
                "summary": "- Main point.",
            },
        )
        kwargs = generate.call_args.kwargs
        self.assertEqual(kwargs["text"], "Pharmacists dispense medicines.")
        self.assertEqual(kwargs["title"], "community pharmacy")
        self.assertEqual(kwargs["article_type"], "pdf")
        self.assertEqual(levels, ["short"])
        # The text is cleared from memory once the reply is sent.
        self.assertIsNone(kwargs["context"].source_content)

    def test_keeps_urdu_text(self) -> None:
        digest = DigestOutput(title="فارمیسی", summary="- نکتہ")
        with patch("main.generate_digest_for_content", return_value=digest) as generate:
            response = client.post(
                "/digest/text",
                json={"filename": "کتاب.pdf", "text": "دوا خانہ میں دوائیں"},
            )

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json()["title"], "فارمیسی")
        self.assertEqual(generate.call_args.kwargs["text"], "دوا خانہ میں دوائیں")

    def test_rejects_empty_or_oversized_text(self) -> None:
        with patch("main.generate_digest_for_content") as generate:
            blank = client.post(
                "/digest/text", json={"filename": "a.pdf", "text": "   "}
            )
            empty = client.post("/digest/text", json={"filename": "a.pdf", "text": ""})
            huge = client.post(
                "/digest/text", json={"filename": "a.pdf", "text": "x" * 50_001}
            )
            level = client.post(
                "/digest/text",
                json={"filename": "a.pdf", "text": "x", "detail_level": "huge"},
            )

        for response in (blank, empty, huge, level):
            self.assertEqual(response.status_code, 422)
        generate.assert_not_called()

    def test_ai_failure_is_a_503(self) -> None:
        with patch(
            "main.generate_digest_for_content",
            side_effect=DigestGenerationError("Digest generation failed"),
        ):
            response = client.post(
                "/digest/text", json={"filename": "a.pdf", "text": "Some text."}
            )

        self.assertEqual(response.status_code, 503)
        self.assertEqual(response.json()["detail"], "Digest generation failed")


if __name__ == "__main__":
    unittest.main()
