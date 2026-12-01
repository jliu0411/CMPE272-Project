from decimal import Decimal

from app.review_flags import policy_conflict_flag


# Case name, submitted USD, receipt required, receipt attached, expected flag
CASES = [
    ("below-limit",              "10.00", True,  True,  False),
    ("exactly-at-limit",         "50.00", True,  True,  False),
    ("one-cent-over",            "50.01", True,  True,  True),
    ("required-receipt-missing", "10.00", True,  False, True),
    ("optional-receipt-missing", "10.00", False, False, False),
    ("both-rules-triggered",     "60.00", True,  False, True),
]


def main():
    tp = fp = fn = tn = 0

    for name, amount, required, attached, expected in CASES:
        flag = policy_conflict_flag(
            amount=Decimal(amount),
            limit=Decimal("50.00"),
            currency="USD",
            receipt_required=required,
            receipt_attached=attached,
        )
        predicted = flag is not None and flag.code == "policy_conflict"

        if expected and predicted:
            tp += 1
        elif predicted:
            fp += 1
        elif expected:
            fn += 1
        else:
            tn += 1

        if predicted != expected:
            print(f"{name}: expected flag={expected}, got {predicted}")

    print(f"TP={tp} FP={fp} FN={fn} TN={tn}")
    precision = f"{tp / (tp + fp):.1%}" if tp + fp else "undefined"
    recall = f"{tp / (tp + fn):.1%}" if tp + fn else "undefined"
    print(f"Policy flag precision: {precision}")
    print(f"Policy flag recall: {recall}")
    return int(fp > 0 or fn > 0)


if __name__ == "__main__":
    raise SystemExit(main())
