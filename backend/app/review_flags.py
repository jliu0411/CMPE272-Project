from dataclasses import dataclass
from decimal import Decimal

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

def policy_conflict_flag(
    *, amount: Decimal, limit: Decimal, currency: str,
    receipt_required: bool, receipt_attached: bool,
) -> ReviewFlag | None:
    evidence = []
    if amount > limit:
        evidence.append(
            f"Submitted amount {currency} {amount:,.2f} exceeds the current "
            f"limit of {currency} {limit:,.2f}."
        )
    if receipt_required and not receipt_attached:
        evidence.append("The current policy requires a receipt. No receipt is attached.")
    if not evidence:
        return None

    return ReviewFlag(
        code="policy_conflict",
        severity="medium",
        explanation="The expense conflicts with the current reimbursement policy.",
        evidence=tuple(evidence),
        limitation="Policy settings may have changed since submission.",
        requires_human_review=False,
    )