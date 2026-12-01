import json
from collections import Counter
from pathlib import Path

from app.category_suggestion import suggest_category
from app.receipt_extraction import parse_receipt_text


DATASET = Path(__file__).with_name("receipt_category_cases.json")


def main():
    cases = json.loads(DATASET.read_text(encoding="utf-8"))
    if not cases:
        raise ValueError("The evaluation dataset is empty.")

    correct = Counter()
    scored = Counter()

    for case in cases:
        receipt = parse_receipt_text(case["receipt_text"])
        suggestion = suggest_category(case["description"])

        for field, expected in case["expected_receipt"].items():
            actual = getattr(receipt, field).value
            scored[field] += 1
            correct[field] += actual == expected
            if actual != expected:
                print(f"{case['id']} {field}: expected {expected!r}, got {actual!r}")

        expected = case["expected_category"]
        matched = suggestion.category == expected and suggestion.abstained == (expected is None)
        scored["category"] += 1
        correct["category"] += matched
        if not matched:
            print(f"{case['id']} category: expected {expected!r}, "
                  f"got {suggestion.category!r}, abstained={suggestion.abstained}")

    for field, count in scored.items():
        print(f"{field}: {correct[field]}/{count} ({correct[field] / count:.1%})")

    return int(any(correct[field] != count for field, count in scored.items()))


if __name__ == "__main__":
    raise SystemExit(main())
