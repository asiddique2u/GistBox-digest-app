import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import MagicMock, call, patch

from fastapi.testclient import TestClient

from main import app
from backend.app.agent.digest_models import DigestOutput
from app.extraction.youtube import TranscriptFetchError
from app.services.request_context import DigestRequestContext
from app.extraction.website import NoReadableContentError
from app.services.url_digest import (
    ContentExtractionError,
    ContentTooLarge,
    ExtractedContent,
    UnsafeURL,
    UnsupportedContentType,
    URLFetchError,
    _download_html,
    _extract_youtube_content,
    _extract_web_content,
    _validate_public_url,
    process_digest_request,
    select_relevant_links,
    fetch_page_and_all_relevant_links,
)


client = TestClient(app)


class URLDigestTests(unittest.TestCase):
    def test_page_and_selected_links_use_validated_download_path(self) -> None:
        page_url = "https://example.com/"
        story_url = "https://example.com/news/story"
        with (
            patch(
                "app.services.url_digest._download_html",
                side_effect=["page html", "story html"],
            ) as download_html,
            patch(
                "app.services.url_digest.extract_website_contents",
                side_effect=["page content", "story content"],
            ),
            patch(
                "app.services.url_digest.select_relevant_links",
                return_value={
                    "links": [{"type": "news", "url": story_url}],
                },
            ),
        ):
            result = fetch_page_and_all_relevant_links(page_url)

        self.assertIn("page content", result)
        self.assertIn("story content", result)
        self.assertEqual(
            download_html.call_args_list,
            [call(page_url), call(story_url)],
        )

    def _fetch_with_links(self, downloads: list, contents: list) -> str:
        links = [
            {"type": f"news {index}", "url": f"https://example.com/{index}"}
            for index in range(len(downloads) - 1)
        ]
        with (
            patch("app.services.url_digest._download_html", side_effect=downloads),
            patch(
                "app.services.url_digest.extract_website_contents",
                side_effect=contents,
            ),
            patch(
                "app.services.url_digest.select_relevant_links",
                return_value={"links": links},
            ),
        ):
            return fetch_page_and_all_relevant_links("https://example.com/")

    def test_failed_followed_page_is_skipped(self) -> None:
        for error in (
            URLFetchError("blocked"),
            ContentTooLarge("too large"),
            UnsupportedContentType("not HTML"),
            UnsafeURL("redirected to a private address"),
        ):
            with self.subTest(error=type(error).__name__):
                result = self._fetch_with_links(
                    ["page html", error, "story html"],
                    ["page content", "story content"],
                )
                self.assertIn("page content", result)
                self.assertIn("story content", result)
                self.assertNotIn("news 0", result)

    def test_failed_requested_page_still_fails(self) -> None:
        with self.assertRaises(URLFetchError):
            self._fetch_with_links([URLFetchError("blocked")], [])

    def test_unreadable_landing_page_uses_followed_pages(self) -> None:
        result = self._fetch_with_links(
            ["page html", "story html"],
            [NoReadableContentError(), "story content"],
        )
        self.assertIn("story content", result)

    def test_no_readable_pages_raises_extraction_error(self) -> None:
        with self.assertRaises(ContentExtractionError):
            self._fetch_with_links(
                ["page html", "story html"],
                [NoReadableContentError(), NoReadableContentError()],
            )

    def test_select_relevant_links_skips_unresolvable_host(self) -> None:
        completion = MagicMock()
        completion.choices[0].message.content = json.dumps(
            {
                "links": [
                    {"type": "story", "url": "https://gone.example/story"},
                    {"type": "story", "url": "https://example.com/story"},
                ]
            }
        )
        with (
            patch.dict(os.environ, {"GEMINI_API_KEY": "test-key"}),
            patch("app.services.url_digest.load_dotenv"),
            patch(
                "app.services.url_digest._validate_public_url",
                side_effect=[URLFetchError("no host"), ("example.com", 443)],
            ),
            patch("app.services.url_digest.OpenAI") as openai_class,
        ):
            openai_class.return_value.chat.completions.create.return_value = (
                completion
            )
            result = select_relevant_links("https://example.com", "<html/>")

        self.assertEqual(
            [link["url"] for link in result["links"]],
            ["https://example.com/story"],
        )

    def test_select_relevant_links_loads_key_from_dotenv_path(self) -> None:
        with tempfile.TemporaryDirectory() as temp_dir:
            dotenv_path = Path(temp_dir) / ".env"
            dotenv_path.write_text("GEMINI_API_KEY=test-key\n", encoding="utf-8")
            completion = MagicMock()
            completion.choices[0].message.content = '{"links": []}'

            with (
                patch.dict(os.environ, {"GEMINI_API_KEY": ""}),
                patch("app.services.url_digest.DOTENV_PATH", dotenv_path),
                patch(
                    "app.services.url_digest._download_html",
                    return_value="<html></html>",
                ),
                patch(
                    "app.services.url_digest.get_links_user_prompt",
                    return_value="Links from page",
                ),
                patch("app.services.url_digest.OpenAI") as openai_class,
            ):
                openai_class.return_value.chat.completions.create.return_value = (
                    completion
                )
                result = select_relevant_links("https://example.com")

        self.assertEqual(result, {"links": []})
        self.assertEqual(
            openai_class.call_args.kwargs["api_key"],
            "test-key",
        )

    def test_select_relevant_links_rejects_private_urls_from_model(self) -> None:
        completion = MagicMock()
        completion.choices[0].message.content = json.dumps(
            {"links": [{"type": "story", "url": "http://127.0.0.1/admin"}]}
        )
        with (
            patch.dict(os.environ, {"GEMINI_API_KEY": "test-key"}),
            patch("app.services.url_digest.load_dotenv"),
            patch("app.services.url_digest._download_html", return_value="<html/>"),
            patch(
                "app.services.url_digest.get_links_user_prompt",
                return_value="Links from page",
            ),
            patch("app.services.url_digest.OpenAI") as openai_class,
        ):
            openai_class.return_value.chat.completions.create.return_value = (
                completion
            )
            with self.assertRaises(UnsafeURL):
                select_relevant_links("https://example.com")

    def test_select_relevant_links_caps_pages_to_fetch(self) -> None:
        selected = [
            {"type": "story", "url": f"https://example.com/story/{index}"}
            for index in range(12)
        ]
        completion = MagicMock()
        completion.choices[0].message.content = json.dumps({"links": selected})
        with (
            patch.dict(os.environ, {"GEMINI_API_KEY": "test-key"}),
            patch("app.services.url_digest.load_dotenv"),
            patch("app.services.url_digest._download_html", return_value="<html/>"),
            patch(
                "app.services.url_digest.get_links_user_prompt",
                return_value="Links from page",
            ),
            patch(
                "app.services.url_digest._validate_public_url",
                return_value=("example.com", 443),
            ),
            patch("app.services.url_digest.OpenAI") as openai_class,
        ):
            openai_class.return_value.chat.completions.create.return_value = (
                completion
            )
            result = select_relevant_links("https://example.com")

        self.assertEqual(len(result["links"]), 8)

    def test_digest_request_context_collects_source_data(self) -> None:
        context = DigestRequestContext(
            url="https://example.com/article",
            detail_level="medium",
        )
        extracted = ExtractedContent(
            title="A Useful Article",
            text="The article source text.",
            article_type="article",
        )
        digest = DigestOutput(title="A Useful Digest", summary="Key points.")

        with (
            patch(
                "app.services.url_digest._validate_public_url",
                return_value=("example.com", 443),
            ),
            patch(
                "app.services.url_digest._extract_web_content",
                return_value=extracted,
            ),
            patch("app.services.content_digest.DigestAgent") as agent_class,
        ):
            agent_class.return_value.generate_digest.return_value = digest
            result = process_digest_request(context)

        self.assertEqual(result, digest)
        self.assertEqual(context.article_type, "article")
        self.assertEqual(context.title, "A Useful Article")
        self.assertEqual(context.source_content, "The article source text.")
        self.assertEqual(context.digest, digest)
        self.assertIsNotNone(context.completed_at)
        agent_class.return_value.generate_digest.assert_called_once_with(
            title="A Useful Article",
            content="The article source text.",
            article_type="article",
            detail_level="medium",
        )

    def test_digest_request_combines_multiple_source_contents(self) -> None:
        urls = [
            "https://example.com/first",
            "https://example.com/second",
        ]
        context = DigestRequestContext(
            url=urls[0],
            urls=urls,
            detail_level="short",
        )
        contents = [
            ExtractedContent("First", "First article text.", "article"),
            ExtractedContent("Second", "Second article text.", "article"),
        ]
        digest = DigestOutput(title="Combined", summary="Shared insights.")

        with (
            patch(
                "app.services.url_digest._validate_public_url",
                return_value=("example.com", 443),
            ),
            patch(
                "app.services.url_digest._extract_web_content",
                side_effect=contents,
            ),
            patch("app.services.content_digest.DigestAgent") as agent_class,
        ):
            agent_class.return_value.generate_digest.return_value = digest
            result = process_digest_request(context)

        self.assertEqual(result, digest)
        self.assertIn("First article text.", context.source_content)
        self.assertIn("Second article text.", context.source_content)
        self.assertIn(urls[0], context.source_content)
        self.assertIn(urls[1], context.source_content)
        agent_class.return_value.generate_digest.assert_called_once()

    def test_digest_request_context_captures_youtube_transcript(self) -> None:
        context = DigestRequestContext(
            url="https://youtube.com/watch?v=abcdefghijk",
            detail_level="short",
        )
        extracted = ExtractedContent(
            title="A Video",
            text="The video transcript.",
            article_type="youtube",
        )
        digest = DigestOutput(title="A Video Digest", summary="Key points.")

        with (
            patch(
                "app.services.url_digest._validate_public_url",
                return_value=("youtube.com", 443),
            ),
            patch(
                "app.services.url_digest._extract_youtube_content",
                return_value=extracted,
            ),
            patch("app.services.content_digest.DigestAgent") as agent_class,
        ):
            agent_class.return_value.generate_digest.return_value = digest
            process_digest_request(context)

        self.assertEqual(context.article_type, "youtube")
        self.assertEqual(context.source_content, "The video transcript.")
        self.assertIsNotNone(context.request_id)
        self.assertIsNotNone(context.received_at)

    def test_youtube_transcript_fetch_error_is_reported_as_upstream_failure(
        self,
    ) -> None:
        with patch(
            "app.services.url_digest.YouTubeScraper"
        ) as scraper_class:
            scraper_class.return_value.get_transcript.side_effect = (
                TranscriptFetchError("upstream failure")
            )
            with self.assertRaises(URLFetchError):
                _extract_youtube_content(
                    "https://youtube.com/watch?v=abcdefghijk",
                    "youtube.com",
                )

    def test_post_digest_maps_transcript_fetch_error_to_bad_gateway(self) -> None:
        with patch(
            "main.process_digest_request",
            side_effect=URLFetchError(
                "The YouTube transcript service could not retrieve captions"
            ),
        ):
            response = client.post(
                "/digest",
                json={"url": "https://youtube.com/watch?v=abcdefghijk"},
            )

        self.assertEqual(response.status_code, 502)
        self.assertEqual(
            response.json()["detail"],
            "The YouTube transcript service could not retrieve captions",
        )

    def test_post_digest_returns_requested_detail_level(self) -> None:
        digest = DigestOutput(title="A Useful Digest", summary="Key points.")

        def generate(context: DigestRequestContext) -> DigestOutput:
            self.assertEqual(context.url, "https://example.com/article")
            self.assertEqual(context.detail_level, "detailed")
            context.title = digest.title
            context.source_content = "The source text."
            context.digest = digest
            return digest

        with patch("main.process_digest_request", side_effect=generate) as process:
            response = client.post(
                "/digest",
                json={
                    "url": "https://example.com/article",
                    "detail_level": "detailed",
                },
            )

        self.assertEqual(response.status_code, 200)
        self.assertEqual(
            response.json(),
            {
                "url": "https://example.com/article",
                "detail_level": "detailed",
                "title": "A Useful Digest",
                "summary": "Key points.",
            },
        )
        process.assert_called_once()
        context = process.call_args.args[0]
        self.assertEqual(context.url, "")
        self.assertIsNone(context.request_id)
        self.assertIsNone(context.received_at)
        self.assertIsNone(context.completed_at)
        self.assertIsNone(context.article_type)
        self.assertIsNone(context.title)
        self.assertIsNone(context.source_content)
        self.assertIsNone(context.digest)

    def test_post_digest_defaults_to_detailed(self) -> None:
        digest = DigestOutput(title="A Useful Digest", summary="Key points.")
        with patch("main.process_digest_request", return_value=digest) as process:
            response = client.post(
                "/digest",
                json={"url": "https://example.com/article"},
            )

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json()["detail_level"], "detailed")
        process.assert_called_once()
        self.assertEqual(
            process.call_args.args[0].detail_level,
            "detailed",
        )

    def test_post_digest_accepts_multiple_urls_and_returns_all_sources(self) -> None:
        urls = [
            "https://example.com/first",
            "https://example.com/second",
        ]
        digest = DigestOutput(title="Combined Digest", summary="Key points.")

        def generate(context: DigestRequestContext) -> DigestOutput:
            self.assertEqual(context.url, urls[0])
            self.assertEqual(context.urls, urls)
            return digest

        with patch("main.process_digest_request", side_effect=generate) as process:
            response = client.post(
                "/digest",
                json={"urls": urls, "detail_level": "medium"},
            )

        self.assertEqual(response.status_code, 200)
        self.assertEqual(
            response.json(),
            {
                "urls": urls,
                "detail_level": "medium",
                "title": "Combined Digest",
                "summary": "Key points.",
            },
        )
        self.assertEqual(process.call_count, 1)
        context = process.call_args.args[0]
        self.assertEqual(context.url, "")
        self.assertIsNone(context.urls)

    def test_post_digest_rejects_unknown_detail_level(self) -> None:
        with patch("main.process_digest_request") as process:
            response = client.post(
                "/digest",
                json={
                    "url": "https://example.com/article",
                    "detail_level": "extra-long",
                },
            )

        self.assertEqual(response.status_code, 422)
        process.assert_not_called()

    def test_post_digest_rejects_non_http_urls(self) -> None:
        with patch("main.process_digest_request") as process:
            response = client.post("/digest", json={"url": "file:///etc/passwd"})

        self.assertEqual(response.status_code, 422)
        process.assert_not_called()

    def test_post_digest_rejects_more_than_ten_urls(self) -> None:
        urls = [f"https://example.com/article/{index}" for index in range(11)]
        with patch("main.process_digest_request") as process:
            response = client.post("/digest", json={"urls": urls})

        self.assertEqual(response.status_code, 422)
        process.assert_not_called()

    def test_post_digest_maps_unsafe_url_to_client_error(self) -> None:
        context = DigestRequestContext(
            url="https://example.com/article",
            detail_level="detailed",
        )
        with patch(
            "main.DigestRequestContext",
            return_value=context,
        ), patch(
            "main.process_digest_request",
            side_effect=UnsafeURL("The URL must resolve to a public internet address"),
        ):
            response = client.post(
                "/digest",
                json={"url": "https://example.com/article"},
            )

        self.assertEqual(response.status_code, 400)
        self.assertEqual(context.url, "")
        self.assertIsNone(context.request_id)

    def test_private_ip_url_is_rejected(self) -> None:
        with self.assertRaises(UnsafeURL):
            _validate_public_url("http://127.0.0.1/")

    def test_redirect_to_private_ip_is_rejected(self) -> None:
        redirect_response = MagicMock()
        redirect_response.is_redirect = True
        redirect_response.headers = {"location": "http://127.0.0.1/admin"}

        stream_context = MagicMock()
        stream_context.__enter__.return_value = redirect_response
        http_client = MagicMock()
        http_client.stream.return_value = stream_context
        client_context = MagicMock()
        client_context.__enter__.return_value = http_client

        with (
            patch(
                "app.services.url_digest.httpx.Client",
                return_value=client_context,
            ),
            patch(
                "app.services.url_digest._validate_public_url",
                side_effect=[
                    ("example.com", 443),
                    UnsafeURL("The URL must resolve to a public internet address"),
                ],
            ),
        ):
            with self.assertRaises(UnsafeURL):
                _download_html("https://example.com/article")

        http_client.stream.assert_called_once()

    def test_extracts_article_text_and_title(self) -> None:
        html = """
        <html>
          <head><title>Article About Reliable Systems</title></head>
          <body><article>
            <h1>Article About Reliable Systems</h1>
            <p>Reliable systems need careful design and robust failure handling.
            Teams should test recovery paths and make errors observable.
            This article explains practical approaches for improving service
            resilience through monitoring, retries, and clear operational
            procedures.</p>
          </article></body>
        </html>
        """
        with patch(
            "app.services.url_digest._download_html",
            return_value=html,
        ), patch(
            "app.services.url_digest.select_relevant_links",
            return_value={"links": []},
        ):
            content = _extract_web_content("https://example.com/article")

        self.assertEqual(content.title, "Article About Reliable Systems")
        self.assertIn("robust failure handling", content.text)
        self.assertEqual(content.article_type, "article")


if __name__ == "__main__":
    unittest.main()
