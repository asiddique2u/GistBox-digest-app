from urllib.parse import urljoin, urlsplit

from bs4 import BeautifulSoup

MAX_PAGE_TEXT_CHARS = 2_000
MAX_CANDIDATE_LINKS = 80
MAX_LINK_LABEL_CHARS = 160
MAX_LINK_URL_CHARS = 512


def extract_website_contents(html: str) -> str:
    soup = BeautifulSoup(html, "html.parser")
    title = soup.title.get_text(" ", strip=True) if soup.title else "No title found"
    if soup.body:
        for irrelevant in soup.body(["script", "style", "img", "input"]):
            irrelevant.decompose()
        text = soup.body.get_text(separator="\n", strip=True)
    else:
        text = ""
    return f"{title}\n\n{text}"[:MAX_PAGE_TEXT_CHARS]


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
