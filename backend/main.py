import json
import logging
import os
from collections.abc import Iterator

from fastapi import BackgroundTasks, FastAPI, HTTPException, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import StreamingResponse
from pydantic import TypeAdapter, ValidationError
from starlette.concurrency import run_in_threadpool
from starlette.datastructures import UploadFile

from app.agent.digest_models import DigestDetailLevel
from app.agent.qa import ChatAgent, ChatUnavailableError
from app.agent.research import (
    FallbackReason,
    FallbackResearchAgent,
    ResearchAgent,
    ResearchFailedError,
    ResearchUnavailableError,
)
from app.agent.study import StudyAgent, StudyUnavailableError
from app.schemas.chat import ChatRequest
from app.schemas.digest import DigestRequest, DigestResponse
from app.schemas.study import (
    ExtractRequest,
    ExtractResponse,
    OutlineRequest,
    OutlineResponse,
    QuizRequest,
    QuizResponse,
    ResearchRequest,
    ResearchResponse,
)
from app.services.content_digest import DigestGenerationError
from app.services.page_extract import PageIsPdf, extract_page_text
from app.services.pdf_digest import (
    MAX_PDF_SIZE_MB,
    MAX_REQUEST_BODY_BYTES,
    OCRProcessingError,
    OCRUnavailableError,
    PDFPageLimitError,
    PDFProcessingError,
    PDFTooLargeError,
    UnsupportedPDFError,
    process_pdf_digest,
)
from app.services.rate_limit import SlidingWindowLimiter
from app.services.request_context import DigestRequestContext
from app.services.url_digest import (
    ContentTooLarge,
    ContentExtractionError,
    UnsupportedContentType,
    URLFetchError,
    UnsafeURL,
    process_digest_request,
)

logger = logging.getLogger(__name__)

app = FastAPI(
    title="GistBox API",
    description="API for GistBox application",
    version="1.0.0",
)

allowed_origins = [
    origin.strip()
    for origin in os.getenv(
        "CORS_ALLOWED_ORIGINS",
        "http://localhost:3000,http://127.0.0.1:3000",
    ).split(",")
    if origin.strip()
]
if "*" in allowed_origins:
    raise ValueError("CORS_ALLOWED_ORIGINS must contain explicit origins.")

app.add_middleware(
    CORSMiddleware,
    allow_origins=allowed_origins,
    allow_methods=["POST"],
    allow_headers=["Content-Type"],
)


@app.get("/health")
def health_check():
    return {"status": "healthy"}


@app.post(
    "/digest",
    response_model=DigestResponse,
    response_model_exclude_none=True,
)
def create_digest(
    request: DigestRequest, background_tasks: BackgroundTasks
) -> DigestResponse:
    context = DigestRequestContext(
        url=str(request.url or request.urls[0]),
        urls=[str(url) for url in request.urls] if request.urls else None,
        detail_level=request.detail_level,
    )
    cleanup_scheduled = False
    try:
        try:
            digest = process_digest_request(context)
        except UnsafeURL as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        except UnsupportedContentType as exc:
            raise HTTPException(status_code=415, detail=str(exc)) from exc
        except ContentTooLarge as exc:
            raise HTTPException(status_code=413, detail=str(exc)) from exc
        except ContentExtractionError as exc:
            raise HTTPException(status_code=422, detail=str(exc)) from exc
        except URLFetchError as exc:
            raise HTTPException(status_code=502, detail=str(exc)) from exc
        except DigestGenerationError as exc:
            raise HTTPException(status_code=503, detail=str(exc)) from exc

        response = DigestResponse(
            url=request.url,
            urls=request.urls,
            detail_level=request.detail_level,
            title=digest.title,
            summary=digest.summary,
        )
        background_tasks.add_task(context.clear)
        cleanup_scheduled = True
        return response
    finally:
        if not cleanup_scheduled:
            context.clear()


@app.post(
    "/digest/pdf",
    response_model=DigestResponse,
    response_model_exclude_none=True,
)
async def create_pdf_digest(
    request: Request, background_tasks: BackgroundTasks
) -> DigestResponse:
    content_length = request.headers.get("content-length")
    if content_length:
        try:
            request_size = int(content_length)
        except ValueError as exc:
            raise HTTPException(
                status_code=400,
                detail="The request has an invalid Content-Length header.",
            ) from exc
        if request_size < 0:
            raise HTTPException(
                status_code=400,
                detail="The request has an invalid Content-Length header.",
            )
        if request_size > MAX_REQUEST_BODY_BYTES:
            raise HTTPException(
                status_code=413,
                detail=f"The upload exceeds the {MAX_PDF_SIZE_MB} MB file limit.",
            )

    form = await request.form(max_files=1, max_fields=1)
    try:
        file = form.get("file")
        if not isinstance(file, UploadFile):
            raise HTTPException(
                status_code=422,
                detail="Provide one PDF file in the 'file' field.",
            )
        try:
            detail_level = TypeAdapter(DigestDetailLevel).validate_python(
                form.get("detail_level", "detailed")
            )
        except ValidationError as exc:
            raise HTTPException(
                status_code=422,
                detail="Choose a valid digest detail level.",
            ) from exc

        return await _create_pdf_digest_response(
            file=file,
            detail_level=detail_level,
            background_tasks=background_tasks,
        )
    finally:
        await form.close()


async def _create_pdf_digest_response(
    file: UploadFile,
    detail_level: DigestDetailLevel,
    background_tasks: BackgroundTasks,
) -> DigestResponse:
    context = DigestRequestContext(
        url="",
        detail_level=detail_level,
        source_type="pdf",
    )
    cleanup_scheduled = False
    try:
        try:
            digest = await run_in_threadpool(
                process_pdf_digest,
                source=file.file,
                filename=file.filename or "",
                detail_level=detail_level,
                context=context,
            )
        except UnsupportedPDFError as exc:
            raise HTTPException(status_code=415, detail=str(exc)) from exc
        except (PDFTooLargeError, PDFPageLimitError) as exc:
            raise HTTPException(status_code=413, detail=str(exc)) from exc
        except PDFProcessingError as exc:
            raise HTTPException(status_code=422, detail=str(exc)) from exc
        except OCRUnavailableError as exc:
            raise HTTPException(status_code=503, detail=str(exc)) from exc
        except OCRProcessingError as exc:
            raise HTTPException(status_code=422, detail=str(exc)) from exc
        except DigestGenerationError as exc:
            raise HTTPException(status_code=503, detail=str(exc)) from exc

        response = DigestResponse(
            filename=context.filename,
            detail_level=detail_level,
            title=digest.title,
            summary=digest.summary,
        )
        background_tasks.add_task(context.clear)
        cleanup_scheduled = True
        return response
    finally:
        if not cleanup_scheduled:
            context.clear()



# Each client may ask 20 questions per 5 minutes, and everyone together 300.
chat_client_limiter = SlidingWindowLimiter(limit=20, window_seconds=300)
chat_total_limiter = SlidingWindowLimiter(limit=300, window_seconds=300)


def _client_key(request: Request) -> str:
    # Render's proxy appends the address it received the request from, so the
    # last entry is the one a client cannot forge.
    forwarded = request.headers.get("x-forwarded-for", "")
    addresses = [part.strip() for part in forwarded.split(",") if part.strip()]
    if addresses:
        return addresses[-1]
    return request.client.host if request.client else "unknown"


def _ndjson(event: dict[str, str]) -> bytes:
    return (json.dumps(event, ensure_ascii=False) + "\n").encode("utf-8")


def _chat_events(pieces: Iterator[str]) -> Iterator[bytes]:
    try:
        for piece in pieces:
            yield _ndjson({"type": "delta", "text": piece})
    except Exception as exc:
        logger.warning("Chat answer stopped early (%s)", type(exc).__name__)
        yield _ndjson(
            {"type": "error", "detail": "The answer was cut off. Try again."}
        )
        return
    yield _ndjson({"type": "done"})


@app.post("/chat")
async def chat(request: ChatRequest, http_request: Request) -> StreamingResponse:
    """Streams an answer to a question about passages from the user's document.

    The response is newline-delimited JSON: "delta" events carry text, then
    one "done" or "error" event ends it. Nothing is stored.
    """
    if not chat_client_limiter.allow(_client_key(http_request)):
        raise HTTPException(
            status_code=429,
            detail="Too many questions. Wait a few minutes and try again.",
        )
    if not chat_total_limiter.allow("all"):
        raise HTTPException(
            status_code=429,
            detail="GistBox is busy. Try again in a minute.",
        )

    try:
        pieces = await run_in_threadpool(
            ChatAgent().stream_answer,
            request.question,
            request.passages,
            request.history,
            request.mode,
        )
    except ChatUnavailableError as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from exc

    return StreamingResponse(
        _chat_events(pieces),
        media_type="application/x-ndjson",
        headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"},
    )


# Web search is the one costly call, so it has a daily limit per client.
research_client_limiter = SlidingWindowLimiter(limit=10, window_seconds=86_400)
# Each search is a paid OpenAI request, so the whole server allows 50 a day.
research_total_limiter = SlidingWindowLimiter(limit=50, window_seconds=86_400)
# When web search cannot be used, a much cheaper OpenRouter model suggests
# sources instead; it has its own, larger limits.
fallback_client_limiter = SlidingWindowLimiter(limit=30, window_seconds=86_400)
fallback_total_limiter = SlidingWindowLimiter(limit=300, window_seconds=86_400)
outline_client_limiter = SlidingWindowLimiter(limit=20, window_seconds=3_600)
extract_client_limiter = SlidingWindowLimiter(limit=120, window_seconds=3_600)
quiz_client_limiter = SlidingWindowLimiter(limit=40, window_seconds=3_600)
study_total_limiter = SlidingWindowLimiter(limit=2_000, window_seconds=3_600)


def _check_limits(
    http_request: Request,
    client_limiter: SlidingWindowLimiter,
    total_limiter: SlidingWindowLimiter,
    message: str,
    total_message: str = "GistBox is busy. Try again in a minute.",
) -> None:
    if not client_limiter.allow(_client_key(http_request)):
        raise HTTPException(status_code=429, detail=message)
    if not total_limiter.allow("all"):
        raise HTTPException(status_code=429, detail=total_message)


@app.post("/research", response_model=ResearchResponse)
async def research(request: ResearchRequest, http_request: Request) -> ResearchResponse:
    """Finds a study outline and sources. Nothing is stored.

    The paid OpenAI web search is tried first. When it is not set up, its
    daily limits are used up, or it fails, an OpenRouter model suggests
    sources without searching, and the response carries a notice saying so.
    """
    reason: FallbackReason = "unavailable"
    try:
        agent: ResearchAgent | None = ResearchAgent()
    except ResearchUnavailableError:
        agent = None
    # The limits are checked only when the search can run, so requests that
    # cannot reach OpenAI do not use up anyone's daily searches.
    if agent is not None and research_client_limiter.allow(_client_key(http_request)):
        if research_total_limiter.allow("all"):
            try:
                return await run_in_threadpool(
                    agent.research, request.topic, request.level, request.documents
                )
            except (ResearchUnavailableError, ResearchFailedError) as exc:
                logger.warning("Web search failed, using the fallback (%s)", exc)
        else:
            reason = "limit"
    elif agent is not None:
        reason = "limit"

    _check_limits(
        http_request,
        fallback_client_limiter,
        fallback_total_limiter,
        "You have used today's searches for sources. Try again tomorrow, or "
        "build a pack from your own files.",
        total_message="GistBox has reached today's limit for searches. Try "
        "again tomorrow, or build a pack from your own files.",
    )
    try:
        fallback = FallbackResearchAgent()
        return await run_in_threadpool(
            fallback.research,
            request.topic,
            request.level,
            request.documents,
            reason,
        )
    except ResearchUnavailableError as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from exc
    except ResearchFailedError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc


@app.post("/outline", response_model=OutlineResponse)
async def outline(request: OutlineRequest, http_request: Request) -> OutlineResponse:
    """Makes a study outline from the start of the student's own files."""
    _check_limits(
        http_request,
        outline_client_limiter,
        study_total_limiter,
        "Too many study packs at once. Wait a few minutes and try again.",
    )
    try:
        topics = await run_in_threadpool(
            StudyAgent().outline, request.topic, request.level, request.documents
        )
    except StudyUnavailableError as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from exc
    return OutlineResponse(outline=topics)


@app.post("/extract", response_model=ExtractResponse)
async def extract(request: ExtractRequest, http_request: Request) -> ExtractResponse:
    """Returns the main text of one web page, for the phone to store."""
    _check_limits(
        http_request,
        extract_client_limiter,
        study_total_limiter,
        "Too many pages at once. Wait a few minutes and try again.",
    )
    url = str(request.url)
    try:
        page = await run_in_threadpool(extract_page_text, url, request.html)
    except PageIsPdf:
        return ExtractResponse(url=url, kind="pdf")
    except UnsafeURL as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    except UnsupportedContentType as exc:
        raise HTTPException(status_code=415, detail=str(exc)) from exc
    except ContentTooLarge as exc:
        raise HTTPException(status_code=413, detail=str(exc)) from exc
    except ContentExtractionError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    except URLFetchError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc
    return ExtractResponse(url=page.url, kind="web", title=page.title, text=page.text)


@app.post("/quiz", response_model=QuizResponse)
async def quiz(request: QuizRequest, http_request: Request) -> QuizResponse:
    """Writes multiple-choice questions from passages the phone found."""
    _check_limits(
        http_request,
        quiz_client_limiter,
        study_total_limiter,
        "Too many new questions at once. Practise the saved ones, or wait a "
        "few minutes.",
    )
    try:
        questions = await run_in_threadpool(
            StudyAgent().quiz,
            request.topic,
            request.level,
            request.passages,
            request.count,
            request.avoid,
        )
    except StudyUnavailableError as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from exc
    return QuizResponse(questions=questions)
