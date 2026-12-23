"""Requests and responses for study packs: research, outlines, page text and quizzes."""

from typing import Literal

from pydantic import BaseModel, Field, HttpUrl, field_validator, model_validator

from .chat import MAX_PASSAGES, ChatPassage

StudyLevel = Literal["school", "university", "interview", "general"]

MAX_TOPIC_CHARS = 200
MAX_DOCUMENT_HINTS = 5
MAX_EXCERPT_CHARS = 3_000
MIN_OUTLINE_TOPICS = 3
MAX_OUTLINE_TOPICS = 12
MAX_RESEARCH_SOURCES = 15
MAX_QUIZ_QUESTIONS = 10
MAX_AVOID_QUESTIONS = 40
MAX_QUIZ_PASSAGE_TOTAL_CHARS = 12_000


def _clean_line(value: str) -> str:
    return " ".join(value.split())


class DocumentHint(BaseModel):
    """The start of a file the student added, so the outline can follow it."""

    title: str = Field(min_length=1, max_length=200)
    excerpt: str = Field(min_length=1, max_length=MAX_EXCERPT_CHARS)


class ResearchRequest(BaseModel):
    topic: str = Field(min_length=2, max_length=MAX_TOPIC_CHARS)
    level: StudyLevel = "general"
    documents: list[DocumentHint] = Field(
        default_factory=list, max_length=MAX_DOCUMENT_HINTS
    )

    @field_validator("topic")
    @classmethod
    def topic_has_text(cls, value: str) -> str:
        value = _clean_line(value)
        if len(value) < 2:
            raise ValueError("Enter a study topic.")
        return value


class OutlineRequest(BaseModel):
    topic: str = Field(default="", max_length=MAX_TOPIC_CHARS)
    level: StudyLevel = "general"
    documents: list[DocumentHint] = Field(
        min_length=1, max_length=MAX_DOCUMENT_HINTS
    )

    @field_validator("topic")
    @classmethod
    def clean_topic(cls, value: str) -> str:
        return _clean_line(value)


class OutlineTopic(BaseModel):
    id: str = Field(pattern=r"^t[0-9]{1,2}$")
    title: str = Field(min_length=1, max_length=120)
    summary: str = Field(default="", max_length=300)

    @field_validator("title", "summary")
    @classmethod
    def clean_text(cls, value: str) -> str:
        return _clean_line(value)


class OutlineResponse(BaseModel):
    outline: list[OutlineTopic] = Field(
        min_length=MIN_OUTLINE_TOPICS, max_length=MAX_OUTLINE_TOPICS
    )


class ResearchSource(BaseModel):
    url: HttpUrl
    title: str = Field(min_length=1, max_length=200)
    kind: Literal["web", "pdf"]
    topic_ids: list[str] = Field(default_factory=list, max_length=MAX_OUTLINE_TOPICS)
    reason: str = Field(default="", max_length=300)


class ResearchResponse(BaseModel):
    topic: str
    level: StudyLevel
    outline: list[OutlineTopic]
    sources: list[ResearchSource] = Field(max_length=MAX_RESEARCH_SOURCES)
    # Set when the live web search could not be used and the sources were
    # suggested by an AI model without searching; the app shows it.
    notice: str | None = None


# Pages the phone downloads arrive with scripts and styles removed.
MAX_EXTRACT_HTML_CHARS = 2_000_000


class ExtractRequest(BaseModel):
    """A page to read. With html, the phone already downloaded the page
    (many sites refuse cloud servers), and the server only reads its text."""

    url: HttpUrl
    html: str | None = Field(default=None, max_length=MAX_EXTRACT_HTML_CHARS)


class ExtractResponse(BaseModel):
    """A web page's text, or kind "pdf" (and no text) when the URL serves a
    PDF, which the phone then downloads and reads itself."""

    url: str
    kind: Literal["web", "pdf"]
    title: str = ""
    text: str = ""


class QuizRequest(BaseModel):
    topic: str = Field(min_length=1, max_length=MAX_TOPIC_CHARS)
    level: StudyLevel = "general"
    passages: list[ChatPassage] = Field(min_length=1, max_length=MAX_PASSAGES)
    count: int = Field(default=5, ge=1, le=MAX_QUIZ_QUESTIONS)
    avoid: list[str] = Field(default_factory=list, max_length=MAX_AVOID_QUESTIONS)

    @field_validator("topic")
    @classmethod
    def topic_has_text(cls, value: str) -> str:
        value = _clean_line(value)
        if not value:
            raise ValueError("Enter a topic.")
        return value

    @field_validator("avoid")
    @classmethod
    def shorten_avoided(cls, value: list[str]) -> list[str]:
        return [_clean_line(item)[:300] for item in value if item.strip()]

    @model_validator(mode="after")
    def fits_limits(self) -> "QuizRequest":
        ids = [passage.id for passage in self.passages]
        if len(ids) != len(set(ids)):
            raise ValueError("Each passage needs its own id.")
        if sum(len(p.text) for p in self.passages) > MAX_QUIZ_PASSAGE_TOTAL_CHARS:
            raise ValueError("The passages are too long.")
        return self


class QuizQuestion(BaseModel):
    question: str = Field(min_length=5, max_length=500)
    options: list[str] = Field(min_length=4, max_length=4)
    answer: int = Field(ge=0, le=3)
    explanation: str = Field(min_length=1, max_length=800)
    passage_id: int = Field(ge=1, le=MAX_PASSAGES)

    @field_validator("question", "explanation")
    @classmethod
    def clean_text(cls, value: str) -> str:
        return value.strip()

    @field_validator("options")
    @classmethod
    def distinct_options(cls, value: list[str]) -> list[str]:
        cleaned = [_clean_line(option)[:200] for option in value]
        if any(not option for option in cleaned):
            raise ValueError("Every option needs text.")
        if len({option.casefold() for option in cleaned}) != len(cleaned):
            raise ValueError("The options must differ.")
        return cleaned


class QuizResponse(BaseModel):
    questions: list[QuizQuestion]
