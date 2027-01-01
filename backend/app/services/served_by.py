"""Tells the client which AI service answered, so it can show answer quality.

An agent calls record_provider() with the provider that produced the reply;
ServedByMiddleware then adds two headers to that request's response:
X-GistBox-Provider (openai, gemini, openrouter, ...) and X-GistBox-Quality
(high, medium or low). Requests that used no AI get neither header.
"""

from contextvars import ContextVar

PROVIDER_HEADER = "X-GistBox-Provider"
QUALITY_HEADER = "X-GistBox-Quality"

QUALITY_BY_PROVIDER = {
    "openai": "high",
    "anthropic": "high",
    "gemini": "medium",
    "openrouter": "low",
    "ollama": "low",
    # No AI answered: the digest is sentences picked from the source.
    "extractive": "low",
}

# One dict per request, shared with the worker threads the endpoint uses
# (they copy the context, so they see the same dict and can fill it in).
_served: ContextVar[dict[str, str] | None] = ContextVar("gistbox_served", default=None)


def record_provider(name: str) -> None:
    """Notes that this provider produced the current request's reply."""
    holder = _served.get()
    if holder is not None:
        holder["provider"] = name


def served_headers(provider: str | None) -> list[tuple[bytes, bytes]]:
    if not provider:
        return []
    quality = QUALITY_BY_PROVIDER.get(provider, "low")
    return [
        (PROVIDER_HEADER.lower().encode(), provider.encode()),
        (QUALITY_HEADER.lower().encode(), quality.encode()),
    ]


class ServedByMiddleware:
    """Pure ASGI middleware, so the endpoint runs in this same context."""

    def __init__(self, app) -> None:
        self.app = app

    async def __call__(self, scope, receive, send) -> None:
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return
        holder: dict[str, str] = {}
        token = _served.set(holder)

        async def send_with_headers(message) -> None:
            if message["type"] == "http.response.start":
                extra = served_headers(holder.get("provider"))
                if extra:
                    message = {
                        **message,
                        "headers": [*message.get("headers", []), *extra],
                    }
            await send(message)

        try:
            await self.app(scope, receive, send_with_headers)
        finally:
            _served.reset(token)
