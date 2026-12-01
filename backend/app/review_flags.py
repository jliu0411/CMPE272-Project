from dataclasses import dataclass
from datetime import date
from decimal import Decimal, InvalidOperation
from statistics import median
from unicodedata import normalize

from .ai import ReceiptExtraction


ReceiptKey = tuple[str, date, str, Decimal]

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

def unusual_amount_flag(
    *, amount: Decimal, currency: str, approved_amounts: list[Decimal]
) -> ReviewFlag | None:
    if len(approved_amounts) < 5:
        return None

    typical_amount = median(approved_amounts)
    if amount < typical_amount * 3:
        return None

    median_label = f"{typical_amount:,.3f}".removesuffix("0")
    return ReviewFlag(
        code="unusual_amount",
        severity="low",
        explanation="The submitted amount is at least three times the historical median.",
        evidence=(
            f"Submitted amount: {currency} {amount:,.2f}",
            f"Median of {len(approved_amounts)} comparable approved expenses: "
            f"{currency} {median_label}",
        ),
        limitation="Legitimate one-time costs can exceed the historical median.",
        requires_human_review=False,
    )

def receipt_match_key(receipt: ReceiptExtraction) -> ReceiptKey | None:
    merchant = receipt.merchant.value
    date_text = receipt.expense_date.value
    currency = receipt.currency.value
    total = receipt.total.value
    if not (merchant and date_text and currency and total):
        return None

    merchant_key = "".join(
        char for char in normalize("NFKC", merchant).casefold() if char.isalnum()
    )
    try:
        receipt_date = date(*map(int, date_text.replace("/", "-").split("-")))
        amount = Decimal(total)
    except (ValueError, TypeError, InvalidOperation):
        return None
    if not merchant_key or not amount.is_finite() or amount <= 0:
        return None

    return merchant_key, receipt_date, currency.upper(), amount


def possible_receipt_match_flag() -> ReviewFlag:
    return ReviewFlag(
        code="possible_receipt_match",
        severity="low",
        explanation="An earlier receipt for this employee has matching extracted details.",
        evidence=("Merchant", "Receipt date", "Currency", "Receipt total"),
        limitation="Separate purchases can share these details, and receipt extraction can be inaccurate.",
        requires_human_review=False,
    )