from pydantic import BaseModel, Field, HttpUrl, model_validator

from ..agent.digest_models import DigestDetailLevel


class DigestRequest(BaseModel):
    url: HttpUrl | None = None
    urls: list[HttpUrl] | None = Field(default=None, min_length=1, max_length=10)
    detail_level: DigestDetailLevel = "detailed"

    @model_validator(mode="after")
    def has_exactly_one_url_input(self) -> "DigestRequest":
        if (self.url is None) == (self.urls is None):
            raise ValueError("Provide either one URL or a list of URLs.")
        return self


class DigestResponse(BaseModel):
    url: HttpUrl | None = None
    urls: list[HttpUrl] | None = None
    filename: str | None = None
    detail_level: DigestDetailLevel
    title: str
    summary: str

    @model_validator(mode="after")
    def has_exactly_one_source(self) -> "DigestResponse":
        source_count = sum(
            source is not None
            for source in (self.url, self.urls, self.filename)
        )
        if source_count != 1 or self.urls == []:
            raise ValueError(
                "A digest response must include exactly one URL, URL list, or filename."
            )
        return self
