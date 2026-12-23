"""Reads the full main text of one web page for a study pack.

Unlike the digest pipeline, nothing is summarised and no links are followed:
the phone stores the text and searches it itself.
"""

import logging
from dataclasses import dataclass
from urllib.parse import urlsplit

import trafilatura
from trafilatura.metadata import extract_metadata

from ..extraction.website import NoReadableContentError, extract_website_contents
from .url_digest import (
    YOUTUBE_HOSTS,
    ContentExtractionError,
    UnsupportedContentType,
    _download_html,
    _validate_public_url,
)

logger = logging.getLogger(__name__)

MAX_STUDY_HTML_BYTES = 5 * 1024 * 1024
MAX_STUDY_TEXT_CHARS = 150_000
MIN_STUDY_TEXT_CHARS = 1_000
# Short pages with these phrases are bot checks or cookie walls, not content.
BLOCKED_PAGE_PHRASES = (
    "enable javascript",
    "javascript is disabled",
    "javascript is required",
    "verify you are human",
    "checking your browser",
    "access denied",
    "are you a robot",
    "client challenge",
    "captcha",
)
BLOCKED_PAGE_MAX_CHARS = 3_000
PDF_CONTENT_TYPES = frozenset({"application/pdf", "application/x-pdf"})


class PageIsPdf(RuntimeError):
    """The URL serves a PDF, which the phone downloads and reads itself."""


@dataclass(frozen=True)
class PageText:
    url: str
    title: str
    text: str


def is_blocked_page(text: str) -> bool:
    if len(text) > BLOCKED_PAGE_MAX_CHARS:
        return False
    lowered = text.casefold()
    return any(phrase in lowered for phrase in BLOCKED_PAGE_PHRASES)


def extract_page_text(url: str, html: str | None = None) -> PageText:
    """Reads a page's main text. Pass html when the phone already downloaded
    the page; the URL is then only used for titles and relative links."""
    hostname, _ = _validate_public_url(url)
    if hostname in YOUTUBE_HOSTS:
        raise UnsupportedContentType("Videos can't be added to a study pack")
    if html is None:
        try:
            html = _download_html(url, max_bytes=MAX_STUDY_HTML_BYTES)
        except UnsupportedContentType as exc:
            if exc.content_type in PDF_CONTENT_TYPES:
                raise PageIsPdf("The URL points to a PDF") from exc
            raise

    text = trafilatura.extract(
        html,
        url=url,
        include_comments=False,
        include_tables=True,
        favor_recall=True,
    )
    if not text or len(text) < MIN_STUDY_TEXT_CHARS:
        # Some pages defeat trafilatura; the digest extractor reads the body.
        try:
            text = extract_website_contents(html, max_chars=MAX_STUDY_TEXT_CHARS)
        except NoReadableContentError as exc:
            raise ContentExtractionError("The page has no readable text") from exc
    text = text.strip()
    if is_blocked_page(text):
        raise ContentExtractionError("The site blocked GistBox from reading this page")
    if len(text) < MIN_STUDY_TEXT_CHARS:
        raise ContentExtractionError("The page has too little text to study from")

    metadata = extract_metadata(html, default_url=url)
    title = metadata.title.strip() if metadata and metadata.title else ""
    return PageText(
        url=url,
        title=(title or urlsplit(url).hostname or "Web page")[:200],
        text=text[:MAX_STUDY_TEXT_CHARS],
    )
