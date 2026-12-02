import os
from dataclasses import dataclass
from typing import Literal, Protocol

from pydantic import BaseModel, Field


@dataclass(frozen=True)
class AISettings:
    provider: str
    timeout_seconds: float
    max_input_bytes: int
    retention_seconds: int
    monthly_budget_usd: float

    @classmethod
    def from_env(cls):
        return cls(
            provider=os.getenv("REMS_AI_PROVIDER", "local").lower(),
            timeout_seconds=float(
                os.getenv("REMS_AI_TIMEOUT_SECONDS", "10")
            ),
            max_input_bytes=int(
                os.getenv("REMS_AI_MAX_INPUT_BYTES", "5242880")
            ),
            retention_seconds=int(
                os.getenv("REMS_AI_RETENTION_SECONDS", "0")
            ),
            monthly_budget_usd=float(
                os.getenv("REMS_AI_MONTHLY_BUDGET_USD", "0")
            ),
        )


class SuggestedField(BaseModel):
    value: str | None = None
    confidence: float = Field(default=0, ge=0, le=1)
    source: Literal[
        "receipt",
        "description",
        "provider",
        "unknown",
    ] = "unknown"


class ReceiptExtraction(BaseModel):
    merchant: SuggestedField = Field(
        default_factory=SuggestedField
    )
    expense_date: SuggestedField = Field(
        default_factory=SuggestedField
    )
    currency: SuggestedField = Field(
        default_factory=SuggestedField
    )
    total: SuggestedField = Field(
        default_factory=SuggestedField
    )
    category: SuggestedField = Field(
        default_factory=SuggestedField
    )
    warnings: list[str] = Field(default_factory=list)
    requires_confirmation: bool = True


class CategorySuggestion(BaseModel):
    suggestion_id: str | None = None
    category: str | None = None
    confidence: float = Field(default=0, ge=0, le=1)
    candidates: list[str] = Field(default_factory=list)
    abstained: bool = True
    reason: str | None = None


class RiskFlag(BaseModel):
    code: str
    severity: Literal["low", "medium", "high"]
    explanation: str
    requires_human_review: bool = True


class AIProvider(Protocol):
    def extract_receipt(self, text: str) -> ReceiptExtraction:
        ...

    def suggest_category(
        self,
        description: str,
    ) -> CategorySuggestion:
        ...

    def flag_risk(self, expense: dict) -> list[RiskFlag]:
        ...


class LocalMockProvider:
    """Offline provider that abstains instead of inventing data."""

    def extract_receipt(self, text: str) -> ReceiptExtraction:
        return ReceiptExtraction(
            warnings=[
                "AI extraction is not configured; "
                "enter receipt fields manually."
            ]
        )

    def suggest_category(
        self,
        description: str,
    ) -> CategorySuggestion:
        return CategorySuggestion(
            reason=(
                "No AI provider is configured; "
                "choose a category manually."
            )
        )

    def flag_risk(self, expense: dict) -> list[RiskFlag]:
        return []


def get_ai_provider() -> AIProvider:
    settings = AISettings.from_env()

    if settings.provider in {"local", "mock"}:
        return LocalMockProvider()

    raise RuntimeError(
        "Unsupported AI provider. "
        "Use REMS_AI_PROVIDER=local or mock."
    )