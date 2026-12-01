# REMS offline AI evaluations

From the `backend` directory, use the project virtual environment to run:

```bash
.venv/bin/python -m evals.evaluate_receipts_categories &&
.venv/bin/python -m evals.evaluate_policy_flags &&
.venv/bin/python -m evals.evaluate_unusual_amounts
```

The evaluations use synthetic inputs and run offline. Each script exits with a nonzero status if a prediction differs from its expected label.

| Evaluation | Cases | Recorded result |
| --- | ---: | --- |
| Receipt text parsing | 3 | Merchant, date, total, and currency each matched 3/3 labels |
| Category suggestion | 3 | 3/3 correct, including one expected abstention |
| Policy conflict | 6 | 3 true positives, 3 true negatives, 0 false positives, 0 false negatives |
| Unusual amount | 6 | 3 true positives, 3 true negatives, 0 false positives, 0 false negatives |

The receipt evaluation starts from text. Image and PDF extraction are tested separately. These scores describe the listed cases only.

## Human review and fallback

- Employees confirm extracted receipt fields. If a file cannot be read, REMS prompts for manual entry. A missing total remains unknown.
- A policy conflict is flagged when an amount exceeds the configured limit or a required receipt is missing. An amount exactly at the limit is within the cap.
- The unusual-amount flag needs at least five comparable approved expenses. It triggers at or above three times their median.
- Flags provide evidence for the assigned reviewer. The reviewer makes the reimbursement decision.

## Safety tests

Run the relevant backend tests from the same directory:

```bash
.venv/bin/python -m unittest discover -s tests -p 'test_approval_summary.py' -v &&
.venv/bin/python -m unittest discover -s tests -p 'test_receipt_api.py' -v &&
.venv/bin/python -m unittest discover -s tests -p 'test_approval_summary_access.py' -v
```

These tests cover conflicting totals, instructions embedded in receipt text, unreadable uploads, and API handling of database access denials. The access tests use a mocked database.
