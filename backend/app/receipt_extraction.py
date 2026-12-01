import re
from contextlib import closing
from decimal import Decimal
from functools import cache
from io import BytesIO
from threading import Lock

from .ai import ReceiptExtraction, SuggestedField


ALLOWED_TYPES = {
    "application/pdf",
    "image/jpeg",
    "image/png",
}
MAX_RECEIPT_SIZE = 5 * 1024 * 1024
MAX_PDF_PAGES = 8
MAX_IMAGE_PIXELS = 16_000_000
MAX_OCR_EDGE = 2200
MAX_RECEIPT_TEXT = 12000
_pdf_lock = Lock()
_ocr_lock = Lock()

_TOTAL_LABELS = {
    "grand total": 4,
    "invoice total": 4,
    "total amount": 3,
    "total amount due": 1,
    "total": 3,
    "total charged": 3,
    "amount charged": 3,
    "total paid": 2,
    "amount paid": 2,
    "total due": 1,
    "amount due": 1,
    "balance due": 1,
}
_TOTAL_LINE = re.compile(
    rf"^({'|'.join(sorted(_TOTAL_LABELS, key=len, reverse=True))})\b\s*[:=|]*\s*(?:\.\.+\s*)?(.*)$",
    re.IGNORECASE,
)
_CURRENCY_CODES = "USD|CAD|AUD|NZD|EUR|GBP|JPY|CHF|INR|MXN|CNY|HKD|SGD"
_CURRENCY_TOKEN = rf"(?:{_CURRENCY_CODES}|US\$|CA\$|C\$|AU\$|A\$|NZ\$|[\$€£])"
_CURRENCY_LINE = re.compile(rf"^(?:currency\s*:\s*)?({_CURRENCY_CODES})$", re.IGNORECASE)
_AMOUNT = re.compile(
    rf"(?:(?P<prefix>{_CURRENCY_TOKEN})\s*)?"
    r"(?P<value>[0-9]{1,3}(?:,[0-9]{3})+\.[0-9]{2}"
    r"|[0-9]{1,3}(?:\.[0-9]{3})+,[0-9]{2}|[0-9]+(?:[.,][0-9]{2})?)"
    rf"(?:\s*(?P<suffix>{_CURRENCY_TOKEN}))?",
    re.IGNORECASE,
)
_CURRENCY_SYMBOLS = {
    "US$": "USD", "CA$": "CAD", "C$": "CAD",
    "AU$": "AUD", "A$": "AUD", "NZ$": "NZD", "€": "EUR", "£": "GBP",
}


def extract_text_from_bytes(
    content: bytes,
    content_type: str,
) -> str:
    if content_type not in ALLOWED_TYPES:
        raise ValueError("Unsupported receipt type")
    if len(content) > MAX_RECEIPT_SIZE:
        raise ValueError("Receipt exceeds the maximum file size")

    if content_type == "application/pdf":
        return _read_pdf(content)

    from PIL import Image, ImageOps

    with Image.open(BytesIO(content)) as image:
        if image.width * image.height > MAX_IMAGE_PIXELS:
            raise ValueError("Receipt image has too many pixels")
        image.thumbnail((MAX_OCR_EDGE, MAX_OCR_EDGE))
        with ImageOps.exif_transpose(image) as oriented:
            return _read_image(oriented)


def _read_pdf(content: bytes) -> str:
    import pypdfium2 as pdfium

    # PDFium requires calls and cleanup to be serialized across threads.
    with _pdf_lock, pdfium.PdfDocument(content) as document:
        if len(document) > MAX_PDF_PAGES:
            raise ValueError("Receipt PDF has too many pages")

        pages = []
        for page in document:
            with closing(page), closing(page.get_textpage()) as text_page:
                pages.append(text_page.get_text_bounded()[:MAX_RECEIPT_TEXT])
        embedded_text = "\n".join(pages)
        if _find_total(embedded_text)[0] is not None:
            return embedded_text

        # Scan pages that did not yield a total from their embedded text.
        for index, text in enumerate(pages):
            with closing(document[index]) as page:
                scale = min(3, MAX_OCR_EDGE / max(page.get_size()))
                with closing(page.render(scale=scale)) as bitmap, bitmap.to_pil() as image:
                    recognized = _read_image(image)
            pages[index] = recognized or text
        return "\n".join(pages)


@cache
def _ocr_engine():
    from rapidocr import RapidOCR

    return RapidOCR(params={
        "EngineConfig.onnxruntime.intra_op_num_threads": 1,
        "EngineConfig.onnxruntime.inter_op_num_threads": 1,
        "Global.log_level": "critical",
    })


def _read_image(image) -> str:
    with _ocr_lock:
        result = _ocr_engine()(image)
    if result.boxes is None or not result.txts or not result.scores:
        return ""

    # OCR can return the label and price as separate boxes, sometimes right to left.
    fragments = []
    for box, text, score in zip(result.boxes, result.txts, result.scores):
        top, bottom = min(box[:, 1]), max(box[:, 1])
        left = min(box[:, 0])
        fragments.append(((top + bottom) / 2, bottom - top, left, text if score >= 0.80 else "?"))
    fragments.sort(key=lambda fragment: fragment[0])

    lines = []
    row = []
    row_y = row_height = 0
    for y, height, x, text in fragments:
        if row and abs(y - row_y) > min(height, row_height) / 2:
            lines.append(" ".join(value for _, value in sorted(row)))
            row = []
        if not row:
            row_y, row_height = y, height
        row.append((x, text))
    if row:
        lines.append(" ".join(value for _, value in sorted(row)))
    return "\n".join(lines)


def _parse_amount(text: str, document_currency: str | None) -> tuple[str, str | None] | None:
    match = _AMOUNT.fullmatch(text)
    if not match:
        return None

    amount = match["value"]
    if len(amount) > 24:
        return None
    if amount.rfind(",") > amount.rfind("."):
        amount = amount.replace(".", "").replace(",", ".")
    else:
        amount = amount.replace(",", "")

    symbols = {token.upper() for token in (match["prefix"], match["suffix"]) if token}
    explicit = {_CURRENCY_SYMBOLS.get(token, token) for token in symbols if token != "$"}
    if len(explicit) > 1:
        currency = None
    else:
        currency = next(iter(explicit), document_currency or ("USD" if "$" in symbols else None))
    return f"{Decimal(amount):.2f}", currency


def _find_total(text: str) -> tuple[str | None, str | None]:
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    currencies = {
        match[1].upper() for line in lines if (match := _CURRENCY_LINE.fullmatch(line))
    }
    document_currency = next(iter(currencies)) if len(currencies) == 1 else None
    candidates = []
    for index, line in enumerate(lines):
        match = _TOTAL_LINE.fullmatch(line)
        if not match:
            continue
        label, value = match.groups()
        if not value and index + 1 < len(lines):
            value = lines[index + 1]
        if parsed := _parse_amount(value, document_currency):
            candidates.append((_TOTAL_LABELS[label.lower()], *parsed))

    if not candidates:
        return None, None
    highest_priority = max(priority for priority, _, _ in candidates)
    totals = {amount for priority, amount, _ in candidates if priority == highest_priority}
    if len(totals) != 1:
        return None, None
    currencies = {
        currency for priority, _, currency in candidates if priority == highest_priority and currency
    }
    currency = next(iter(currencies)) if len(currencies) == 1 else None
    return next(iter(totals)), currency


def _field(value, confidence, source="receipt"):
    return SuggestedField(
        value=value,
        confidence=confidence if value else 0,
        source=source if value else "unknown",
    )


def parse_receipt_text(text: str) -> ReceiptExtraction:
    safe_text = text[:MAX_RECEIPT_TEXT]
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

    total, currency = _find_total(text[:MAX_RECEIPT_TEXT * MAX_PDF_PAGES])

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
        currency=_field(currency, 0.55),
        total=_field(total, 0.90),
        category=_field(None, 0),
        warnings=warnings,
        requires_confirmation=True,
    )
