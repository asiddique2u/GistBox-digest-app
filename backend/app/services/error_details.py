"""A one-line description of an AI service failure, for the logs."""

MAX_MESSAGE_CHARS = 300


def describe_error(exc: BaseException) -> str:
    """The error's type, HTTP status when it has one, and a short message.

    For example: "RateLimitError, status 429: Rate limit exceeded ..."
    """
    parts = [type(exc).__name__]
    status = getattr(exc, "status_code", None) or getattr(exc, "code", None)
    if isinstance(status, int):
        parts.append(f"status {status}")
    label = ", ".join(parts)
    message = " ".join(str(exc).split())[:MAX_MESSAGE_CHARS]
    return f"{label}: {message}" if message else label
