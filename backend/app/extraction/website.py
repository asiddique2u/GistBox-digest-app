from collections import Counter
from urllib.parse import urljoin, urlsplit

from bs4 import BeautifulSoup, Tag

MAX_PAGE_TEXT_CHARS = 2_000
MAX_CANDIDATE_LINKS = 80
MAX_LINK_LABEL_CHARS = 160
MAX_LINK_URL_CHARS = 512
MIN_ARTICLE_BLOCK_CHARS = 600
MIN_HEADLINE_CHARS = 25
MIN_LISTING_HEADLINES = 5
MIN_SENTENCE_CHARS = 40


class NoReadableContentError(ValueError):
    """The page has no headlines or article text, only menus or other chrome."""


def _element_text(element: Tag) -> str:
    return " ".join(element.get_text(" ", strip=True).split())


def _is_article(body: Tag) -> bool:
    # Articles hold many paragraphs in one block; listing pages spread short
    # blurbs across separate cards.
    block_sizes: Counter[int] = Counter()
    for paragraph in body.find_all("p"):
        block_sizes[id(paragraph.parent)] += len(_element_text(paragraph))
    return max(block_sizes.values(), default=0) >= MIN_ARTICLE_BLOCK_CHARS


def _extract_headlines(body: Tag) -> str | None:
    """Return linked headlines with their blurbs, or None if not a listing."""
    lines: list[str] = []
    seen: set[str] = set()
    awaiting_blurb = False
    for element in body.find_all(["h1", "h2", "h3", "h4", "p"]):
        text = _element_text(element)
        if element.name == "p":
            if awaiting_blurb and len(text) >= MIN_SENTENCE_CHARS:
                lines.append(f"  {text}")
                awaiting_blurb = False
            continue
        awaiting_blurb = False
        is_linked = element.find("a") or element.find_parent("a")
        if len(text) < MIN_HEADLINE_CHARS or not is_linked or text in seen:
            continue
        seen.add(text)
        lines.append(f"- {text}")
        awaiting_blurb = True
    return "\n".join(lines) if len(seen) >= MIN_LISTING_HEADLINES else None


def _extract_body_text(body: Tag) -> str:
    text = body.get_text(separator="\n", strip=True)
    heading = body.find("h1")
    heading_text = heading.get_text(separator="\n", strip=True) if heading else ""
    if heading_text:
        # Menus and login prompts usually come before the main heading.
        main_text = text[max(text.find(heading_text), 0):]
        if _has_sentence(main_text):
            return main_text
    return text


def _has_sentence(text: str) -> bool:
    return any(len(line) >= MIN_SENTENCE_CHARS for line in text.splitlines())


def extract_website_contents(html: str, max_chars: int = MAX_PAGE_TEXT_CHARS) -> str:
    soup = BeautifulSoup(html, "html.parser")
    title = soup.title.get_text(" ", strip=True) if soup.title else "No title found"
    body = soup.body or soup
    for irrelevant in body(
        ["title", "script", "style", "img", "input", "nav", "footer", "noscript"]
    ):
        irrelevant.decompose()

    text = None if _is_article(body) else _extract_headlines(body)
    if text is None:
        text = _extract_body_text(body)
        # Inline links split a paragraph across lines, so check paragraphs too.
        if not _has_sentence(text) and not any(
            len(_element_text(paragraph)) >= MIN_SENTENCE_CHARS
            for paragraph in body.find_all("p")
        ):
            raise NoReadableContentError("The page has no readable content")
    return f"{title}\n\n{text}"[:max_chars]


def extract_website_links(html: str, base_url: str) -> list[tuple[str, str]]:
    soup = BeautifulSoup(html, "html.parser")
    links: list[tuple[str, str]] = []
    seen_urls: set[str] = set()

    for anchor in soup.find_all("a", href=True):
        href = anchor.get("href")
        if not isinstance(href, str):
            continue
        try:
            absolute_url = urljoin(base_url, href.strip())
            parsed_url = urlsplit(absolute_url)
        except ValueError:
            continue
        if (
            parsed_url.scheme not in {"http", "https"}
            or not parsed_url.hostname
            or parsed_url.username is not None
            or parsed_url.password is not None
            or len(absolute_url) > MAX_LINK_URL_CHARS
            or absolute_url in seen_urls
        ):
            continue

        label = " ".join(anchor.get_text(" ", strip=True).split())
        links.append((label[:MAX_LINK_LABEL_CHARS] or absolute_url, absolute_url))
        seen_urls.add(absolute_url)
        if len(links) == MAX_CANDIDATE_LINKS:
            break

    return links
