import os
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

from fastapi.testclient import TestClient
from postgrest.exceptions import APIError

with patch.dict(os.environ, {
    "SUPABASE_URL": "https://rems-test.example",
    "SUPABASE_SECRET_KEY": "sb_secret_test_placeholder",
}):
    from app import main

REVIEWER = "00000000-0000-0000-0000-000000000002"
EXPENSE = "00000000-0000-0000-0000-000000000001"


class ApprovalPermissionTests(unittest.TestCase):
    def setUp(self):
        self.db = Mock()
        self.rpc = self.db.rpc.return_value.execute

        self.db_patch = patch.object(main, "db", self.db)
        self.db_patch.start()

        self.auth_patch = patch.dict(
            main.app.dependency_overrides,
            {
                main.current_user: lambda: SimpleNamespace(id=REVIEWER),
            },
        )
        self.auth_patch.start()

        self.client = TestClient(main.app)

        self.addCleanup(self.auth_patch.stop)
        self.addCleanup(self.db_patch.stop)

    def test_employee_cannot_approve_expense(self):
        self.rpc.side_effect = APIError({"code": "PT403", "message": "Reviewer access is required."})
        response = self.client.post(
            "/approve",
            params={
                "expense_id": EXPENSE,
                "decision": "approved",
            },
        )

        self.assertEqual(response.status_code, 403)
        self.assertEqual(
            response.json()["detail"],
            "Reviewer access is required.",
        )

    def test_decides_using_authenticated_reviewer_and_returns_conflicts(self):
        self.rpc.side_effect = APIError({"code": "PT409", "message": "This expense has already been reviewed."})
        response = self.client.post(
            "/approve", params={"expense_id": EXPENSE, "decision": "approved", "reason": "  Confirmed.  "},
        )
        self.assertEqual(response.status_code, 409)
        self.db.rpc.assert_called_once_with("rems_review_expense", {
            "p_reviewer_id": REVIEWER, "p_expense_id": EXPENSE, "p_decision": "approved", "p_reason": "Confirmed.",
        })

    def test_receipt_access_is_checked_before_download(self):
        self.rpc.side_effect = APIError({"code": "PT404", "message": "Receipt not found for this reviewer."})
        response = self.client.get(f"/receipts/{EXPENSE}/view")

        self.assertEqual(response.status_code, 404)
        self.db.rpc.assert_called_once_with("rems_reviewable_receipt", {
            "p_reviewer_id": REVIEWER, "p_receipt_id": EXPENSE,
        })
        self.db.storage.from_.assert_not_called()

    def test_rejection_requires_reason(self):
        response = self.client.post(
            "/approve",
            params={
                "expense_id": EXPENSE,
                "decision": "rejected",
            },
        )

        self.assertEqual(response.status_code, 422)
        self.assertEqual(
            response.json()["detail"],
            "A rejection reason is required.",
        )
        self.db.rpc.assert_not_called()

if __name__ == "__main__":
    unittest.main()
