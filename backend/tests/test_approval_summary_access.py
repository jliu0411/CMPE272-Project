import os
import unittest
from types import SimpleNamespace
from unittest.mock import patch
from uuid import uuid4

from fastapi.testclient import TestClient
from postgrest.exceptions import APIError

with patch.dict(os.environ, {
    "SUPABASE_URL": "https://rems-test.example",
    "SUPABASE_SECRET_KEY": "sb_secret_test_placeholder",
}):
    from app import main


class ApprovalSummaryAccessTests(unittest.TestCase):
    def check_denial(self, code, message, expected_status):
        user_id = str(uuid4())
        expense_id = str(uuid4())

        def signed_in_user():
            return SimpleNamespace(id=user_id)

        with patch.dict(main.app.dependency_overrides, {
            main.current_user: signed_in_user,
        }), patch.object(main, "db") as db, TestClient(main.app) as client:
            db.rpc.return_value.execute.side_effect = APIError({
                "code": code,
                "message": message,
            })

            response = client.get(f"/expenses/{expense_id}/approval-summary")

            self.assertEqual(response.status_code, expected_status)
            self.assertEqual(response.json(), {"detail": message})
            db.rpc.assert_called_once_with("rems_reviewable_expense", {
                "p_reviewer_id": user_id,
                "p_expense_id": expense_id,
            })
            db.table.assert_not_called()
            db.storage.from_.assert_not_called()

    def test_employee_denial_returns_403(self):
        self.check_denial("PT403", "Reviewer access is required.", 403)

    def test_unassigned_reviewer_denial_returns_404(self):
        self.check_denial("PT404", "Expense not found for this reviewer.", 404)
