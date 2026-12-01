from decimal import Decimal

from app.review_flags import unusual_amount_flag


# The median of these five approved amounts is USD 10.
HISTORY = ["8.00", "9.00", "10.00", "11.00", "12.00"]

# Case name, submitted USD, approved history, expected flag
CASES = [
    ("no-history",             "100.00", [], False),
    ("only-four-prior",        "100.00", HISTORY[:4], False),
    ("one-cent-below",          "29.99", HISTORY, False),
    ("exactly-three-times",     "30.00", HISTORY, True),
    ("one-cent-above",          "30.01", HISTORY, True),
    ("one-historical-outlier",  "30.00", ["8", "9", "10", "11", "200"], True),
]


def main():
    tp = fp = fn = tn = 0

    for name, amount, history, expected in CASES:
        flag = unusual_amount_flag(
            amount=Decimal(amount),
            currency="USD",
            approved_amounts=[Decimal(value) for value in history],
        )
        predicted = flag is not None and flag.code == "unusual_amount"

        if predicted and expected:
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
    print(f"Unusual amount precision: {precision}")
    print(f"Unusual amount recall: {recall}")
    return int(fp > 0 or fn > 0)


if __name__ == "__main__":
    raise SystemExit(main())
