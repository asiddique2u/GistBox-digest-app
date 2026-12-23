"""Finds links that clearly do not exist, so they are not offered to students.

Used for sources an AI model suggested without searching the web. Only a
missing page (404 or 410), a host that does not exist, or a link that is not
a public web address counts as dead. Sites that refuse the server (403, 429)
or time out are kept: many block cloud servers but open fine on a phone.
"""

import logging
from collections.abc import Iterable
from concurrent.futures import ThreadPoolExecutor
from urllib.parse import urljoin

import httpx

from .url_digest import URLFetchError, UnsafeURL, _validate_public_url

logger = logging.getLogger(__name__)

CHECK_TIMEOUT = httpx.Timeout(6.0, connect=4.0)
MAX_CHECK_REDIRECTS = 4
MAX_CHECK_WORKERS = 8
DEAD_STATUSES = frozenset({404, 410})
USER_AGENT = "Mozilla/5.0 (compatible; GistBox/1.1; +https://gist-box-digest-app.vercel.app)"


def link_is_dead(url: str, transport: httpx.BaseTransport | None = None) -> bool:
    current = url
    with httpx.Client(
        transport=transport,
        timeout=CHECK_TIMEOUT,
        follow_redirects=False,
        headers={"User-Agent": USER_AGENT},
        trust_env=False,
    ) as client:
        for _ in range(MAX_CHECK_REDIRECTS + 1):
            try:
                # Every hop is checked, so a redirect cannot reach a private
                # address.
                _validate_public_url(current)
            except (UnsafeURL, URLFetchError):
                return True
            try:
                # Only the headers are read; the body is never downloaded.
                with client.stream("GET", current) as response:
                    if response.is_redirect:
                        location = response.headers.get("location")
                        if not location:
                            return False
                        current = urljoin(current, location)
                        continue
                    return response.status_code in DEAD_STATUSES
            except httpx.HTTPError:
                return False
    return False


def dead_links(urls: Iterable[str]) -> set[str]:
    unique = list(dict.fromkeys(urls))
    if not unique:
        return set()
    with ThreadPoolExecutor(max_workers=min(MAX_CHECK_WORKERS, len(unique))) as pool:
        results = list(pool.map(link_is_dead, unique))
    dead = {url for url, is_dead in zip(unique, results) if is_dead}
    logger.info("Link check found %d of %d links dead", len(dead), len(unique))
    return dead
