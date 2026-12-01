from dataclasses import dataclass


@dataclass(frozen=True)
class ReviewFlag:
    code: str
    severity: str
    explanation: str
    evidence: tuple[str, ...]
    limitation: str
    requires_human_review: bool


def possible_duplicate_flag(possible_duplicate: bool) -> ReviewFlag | None:
    if not possible_duplicate:
        return None

    return ReviewFlag(
        code="possible_duplicate",
        severity="low",
        explanation="An earlier expense from this employee matched this submission.",
        evidence=("Employee", "Expense date", "Amount", "Currency"),
        limitation="Legitimate repeat purchases can have the same details.",
        requires_human_review=False,
    )