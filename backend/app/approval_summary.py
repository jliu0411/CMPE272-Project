from dataclasses import dataclass
from decimal import Decimal, InvalidOperation

from .ai import ReceiptExtraction


@dataclass(frozen=True)
class AmountSummary:
    submitted_amount: str
    receipt_amount: str | None
    amount_mismatch: bool | None


def summarize_amount(
    amount: str, currency: str, receipt: ReceiptExtraction
) -> AmountSummary:
    submitted = Decimal(str(amount))
    submitted_label = f"{currency} {submitted:.2f}"

    raw_total = receipt.total.value
    if raw_total is None:
        return AmountSummary(submitted_label, None, None)

    try:
        receipt_total = Decimal(raw_total)
    except InvalidOperation:
        return AmountSummary(submitted_label, None, None)

    if not receipt_total.is_finite():
        return AmountSummary(submitted_label, None, None)

    receipt_currency = receipt.currency.value
    if not receipt_currency:
        return AmountSummary(submitted_label, f"{receipt_total:.2f}", None)

    receipt_label = f"{receipt_currency} {receipt_total:.2f}"
    mismatch = currency != receipt_currency or submitted != receipt_total
    return AmountSummary(submitted_label, receipt_label, mismatch)
