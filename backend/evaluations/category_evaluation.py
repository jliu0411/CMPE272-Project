import json

from app.category_suggestion import suggest_category


HELD_OUT_EXAMPLES = [
    ("Customer lunch at a restaurant", "Meals"),
    ("Hotel stay for a conference", "Travel"),
    ("Printer paper and office stationery", "Office Supplies"),
    ("Taxi from airport to customer site", "Transportation"),
    ("New laptop for engineering work", "Equipment"),
    ("Office equipment purchase", "Equipment"),
]


def evaluate_category_suggestions():
    confusion_matrix = {}
    correct = 0
    abstained = 0

    for description, expected in HELD_OUT_EXAMPLES:
        result = suggest_category(description)
        predicted = result.category or "ABSTAIN"

        if result.abstained:
            abstained += 1

        if predicted == expected:
            correct += 1

        confusion_matrix.setdefault(
            expected,
            {},
        )
        confusion_matrix[expected][predicted] = (
            confusion_matrix[expected].get(predicted, 0) + 1
        )

    total = len(HELD_OUT_EXAMPLES)

    return {
        "total_examples": total,
        "correct": correct,
        "accuracy": round(correct / total, 3),
        "abstained": abstained,
        "confusion_matrix": confusion_matrix,
    }


if __name__ == "__main__":
    print(
        json.dumps(
            evaluate_category_suggestions(),
            indent=2,
        )
    )