from typing import Literal

from pydantic import BaseModel, Field, field_validator, model_validator

MAX_QUESTION_CHARS = 1_000
# 16 since Ask sends up to 12 widened passages; older apps send 6–8.
MAX_PASSAGES = 16
MAX_PASSAGE_CHARS = 2_000
MAX_HISTORY_TURNS = 6
MAX_HISTORY_TURN_CHARS = 2_000
MAX_TOTAL_CHARS = 32_000


class ChatPassage(BaseModel):
    """A chunk of the user's document, found by search on the phone."""

    id: int = Field(ge=1, le=MAX_PASSAGES)
    document: str = Field(min_length=1, max_length=200)
    page: int = Field(ge=1, le=100_000)
    text: str = Field(min_length=1, max_length=MAX_PASSAGE_CHARS)


class ChatTurn(BaseModel):
    role: Literal["user", "assistant"]
    content: str = Field(min_length=1, max_length=MAX_HISTORY_TURN_CHARS)


class ChatRequest(BaseModel):
    question: str = Field(min_length=1, max_length=MAX_QUESTION_CHARS)
    # "lesson" teaches the topic named in the question instead of answering it.
    mode: Literal["answer", "lesson"] = "answer"
    passages: list[ChatPassage] = Field(default_factory=list, max_length=MAX_PASSAGES)
    history: list[ChatTurn] = Field(default_factory=list, max_length=MAX_HISTORY_TURNS)

    @field_validator("question")
    @classmethod
    def question_has_text(cls, value: str) -> str:
        value = value.strip()
        if not value:
            raise ValueError("Enter a question.")
        return value

    @model_validator(mode="after")
    def fits_limits(self) -> "ChatRequest":
        ids = [passage.id for passage in self.passages]
        if len(ids) != len(set(ids)):
            raise ValueError("Each passage needs its own id.")
        total = (
            len(self.question)
            + sum(len(passage.text) for passage in self.passages)
            + sum(len(turn.content) for turn in self.history)
        )
        if total > MAX_TOTAL_CHARS:
            raise ValueError("The question and passages are too long.")
        return self
