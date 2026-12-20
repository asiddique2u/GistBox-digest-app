import unittest

from app.extraction.website import (
    MAX_PAGE_TEXT_CHARS,
    NoReadableContentError,
    extract_website_contents,
)

MENU = "".join(f"<div><a href='/s{i}'>Menu section {i}</a></div>" for i in range(200))
HEADLINES = [f"Council approves major transport plan number {i}" for i in range(6)]


def _card(headline: str) -> str:
    return (
        f"<div><h3><a href='/story'>{headline}</a></h3>"
        f"<p>Officials explained the next steps for this: {headline}.</p></div>"
    )


class WebsiteExtractionTests(unittest.TestCase):
    def test_listing_page_keeps_headlines_behind_long_menu(self) -> None:
        cards = "".join(_card(headline) for headline in HEADLINES)
        html = f"<html><title>News</title><body>{MENU}{cards}</body></html>"

        contents = extract_website_contents(html)

        for headline in HEADLINES:
            self.assertIn(f"- {headline}", contents)
        self.assertIn("Officials explained the next steps", contents)
        self.assertNotIn("Menu section", contents)
        self.assertLessEqual(len(contents), MAX_PAGE_TEXT_CHARS)

    def test_listing_page_lists_repeated_headline_once(self) -> None:
        cards = "".join(_card(headline) for headline in HEADLINES * 2)

        contents = extract_website_contents(f"<body>{cards}</body>")

        self.assertEqual(contents.count(f"- {HEADLINES[0]}"), 1)

    def test_article_with_related_stories_keeps_article_text(self) -> None:
        paragraphs = "".join(
            f"<p>Paragraph {i} explains how the new bridge was designed, funded, "
            "tested and finally opened to the public after a long delay.</p>"
            for i in range(8)
        )
        related = "".join(_card(headline) for headline in HEADLINES)
        html = (
            f"<body>{MENU}<h1>New bridge opens after a long delay</h1>"
            f"<article>{paragraphs}</article>{related}</body>"
        )

        contents = extract_website_contents(html)

        self.assertIn("Paragraph 0 explains", contents)
        self.assertNotIn("Menu section", contents)

    def test_page_with_only_menus_is_not_readable(self) -> None:
        for html in (f"<body>{MENU}</body>", "<html></html>", ""):
            with self.subTest(html=html[:20]), self.assertRaises(
                NoReadableContentError
            ):
                extract_website_contents(html)

    def test_short_page_is_readable(self) -> None:
        sentence = "This domain is for use in documentation examples without permission."

        self.assertIn(sentence, extract_website_contents(f"<p>{sentence}</p>"))

    def test_text_outside_paragraph_tags_is_readable(self) -> None:
        sentence = "The committee met on Monday and agreed to publish its full findings."

        self.assertIn(
            sentence, extract_website_contents(f"<div>{sentence}</div>")
        )


if __name__ == "__main__":
    unittest.main()
