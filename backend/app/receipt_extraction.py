import re
from io import BytesIO

from .ai import ReceiptExtraction, SuggestedField


ALLOWED_TYPES = {
    "application/pdf",
    "image/jpeg",
    "image/png",
}


def extract_text_from_bytes(
    content: bytes,
    content_type: str,
) -> str:
    if content_type not in ALLOWED_TYPES:
        raise ValueError("Unsupported receipt type")

    if content_type == "application/pdf":
        from pypdf import PdfReader

        reader = PdfReader(BytesIO(content))
        return "\n".join(
            page.extract_text() or ""
            for page in reader.pages
        )

    from PIL import Image
    import pytesseract

    image = Image.open(BytesIO(content))
    return pytesseract.image_to_string(image)


def _field(value, confidence, source="receipt"):
    return SuggestedField(
        value=value,
        confidence=confidence if value else 0,
        source=source if value else "unknown",
    )


def parse_receipt_text(text: str) -> ReceiptExtraction:
    safe_text = text[:12000]
    warnings = []

    merchant_match = re.search(
        r"(?:merchant|vendor|store)\s*:\s*(.+)",
        safe_text,
        re.IGNORECASE,
    )

    date_match = re.search(
        r"\b(20\d{2}[-/]\d{1,2}[-/]\d{1,2})\b",
        safe_text,
    )

    total_match = re.search(
        r"(?:total|amount|due)[\s:$€£]*"
        r"([0-9]+(?:[.,][0-9]{2})?)",
        safe_text,
        re.IGNORECASE,
    )

    merchant = (
        merchant_match.group(1).strip()[:120]
        if merchant_match
        else None
    )

    expense_date = (
        date_match.group(1).replace("/", "-")
        if date_match
        else None
    )

    total = (
        total_match.group(1).replace(",", ".")
        if total_match
        else None
    )

    if not merchant:
        warnings.append("Merchant was not confidently identified.")

    if not expense_date:
        warnings.append(
            "Expense date was not confidently identified."
        )

    if not total:
        warnings.append(
            "Total was not confidently identified."
        )

    return ReceiptExtraction(
        merchant=_field(merchant, 0.86),
        expense_date=_field(expense_date, 0.86),
        currency=_field(
            "USD" if "$" in safe_text else None,
            0.55,
        ),
        total=_field(total, 0.90),
        category=_field(None, 0),
        warnings=warnings,
        requires_confirmation=True,
    )