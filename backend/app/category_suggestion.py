import re
from .ai import CategorySuggestion


SUPPORTED_CATEGORIES = (
    "Travel",
    "Meals",
    "Office Supplies",
    "Transportation",
    "Equipment",
    "Other",
)


CATEGORY_KEYWORDS = {
    "Travel": (
        "hotel",
        "flight",
        "airline",
        "lodging",
        "conference",
        "travel",
    ),
    "Meals": (
        "restaurant",
        "lunch",
        "dinner",
        "breakfast",
        "cafe",
        "coffee",
        "food",
        "meal",
    ),
    "Office Supplies": (
        "office",
        "paper",
        "printer",
        "stationery",
        "staples",
        "supplies",
    ),
    "Transportation": (
        "uber",
        "lyft",
        "taxi",
        "parking",
        "toll",
        "gas",
        "fuel",
        "train",
        "bus",
    ),
    "Equipment": (
        "laptop",
        "monitor",
        "keyboard",
        "hardware",
        "equipment",
        "computer",
    ),
}


def suggest_category(
    description: str,
    merchant: str | None = None,
) -> CategorySuggestion:
    text = f"{merchant or ''} {description}".lower()

    scores = {
        category: sum(
            1
            for keyword in keywords
            if re.search(
                rf"\b{re.escape(keyword)}\b",
                text,
                )
        )
        for category, keywords in CATEGORY_KEYWORDS.items()
    }

    ranked = sorted(
        scores.items(),
        key=lambda item: item[1],
        reverse=True,
    )

    best_category, best_score = ranked[0]
    second_score = ranked[1][1]
    total_score = sum(scores.values())

    if best_score == 0:
        return CategorySuggestion(
            category=None,
            confidence=0,
            candidates=[],
            abstained=True,
            reason="Insufficient evidence.",
        )

    if best_score == second_score:
        return CategorySuggestion(
            category=None,
            confidence=0.5,
            candidates=[
                category
                for category, score in ranked
                if score > 0
            ],
            abstained=True,
            reason="Evidence is ambiguous.",
        )

    confidence = min(
        0.98,
        0.55 + (best_score / total_score) * 0.4,
    )

    candidates = [
        category
        for category, score in ranked
        if score > 0
    ][:3]

    if confidence < 0.7:
        return CategorySuggestion(
            category=None,
            confidence=confidence,
            candidates=candidates,
            abstained=True,
            reason="Confidence is too low.",
        )

    return CategorySuggestion(
        category=best_category,
        confidence=confidence,
        candidates=candidates,
        abstained=False,
        reason=None,
    )