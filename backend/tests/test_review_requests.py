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
    from app import dependencies, main

ACTOR = "60000000-0000-0000-0000-000000000004"
EXPENSE = "70000000-0000-0000-0000-000000000001"
SUBMIT = f"/expenses/{EXPENSE}/review-request"
DECIDE = f"/review-requests/{EXPENSE}"
AUTH = {"Authorization": "Bearer test-token"}


class ReviewRequestEndpoints(unittest.TestCase):
    def setUp(self):
        self.db = Mock()
        auth_client = Mock()
        auth_client.auth.get_user.return_value = SimpleNamespace(user=SimpleNamespace(id=ACTOR))
        self.rpc = self.db.rpc.return_value.execute
        self.rpc.return_value = SimpleNamespace(data={})
        self.enterContext(patch.object(dependencies, "db", self.db))
        self.enterContext(patch.object(dependencies, "auth_client", auth_client))
        self.client = self.enterContext(TestClient(main.app))

    def test_review_endpoints_require_authentication(self):
        self.assertEqual(self.client.post(SUBMIT, json={"reason": "Please reconsider."}).status_code, 401)
        self.assertEqual(self.client.get("/review-requests").status_code, 401)
        self.assertEqual(self.client.patch(DECIDE, json={"decision": "approved"}).status_code, 401)
        self.db.rpc.assert_not_called()

    def test_submits_trimmed_reason_using_authenticated_user(self):
        self.rpc.return_value = SimpleNamespace(data={"expense_id": EXPENSE, "reason": "Client visit."})
        response = self.client.post(SUBMIT, json={"reason": "  Client visit.  "}, headers=AUTH)
        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.json()["expense_id"], EXPENSE)
        self.db.rpc.assert_called_once_with("rems_request_expense_review", {
            "p_actor_id": ACTOR, "p_expense_id": EXPENSE, "p_reason": "Client visit.",
        })

    def test_rejects_invalid_review_reasons_and_extra_fields(self):
        for body in (
            {"reason": " \n\t "}, {"reason": "a" * 1001}, {"reason": None},
            {"reason": "Client visit.", "actor_id": EXPENSE},
        ):
            with self.subTest(body=body):
                self.assertEqual(self.client.post(SUBMIT, json=body, headers=AUTH).status_code, 422)
        self.db.rpc.assert_not_called()

    def test_preserves_review_conflict_and_owner_not_found_errors(self):
        for code, detail in (
            ("PT404", "Expense not found."),
            ("PT409", "Only rejected expenses can be submitted for review."),
            ("PT409", "A review has already been requested for this expense."),
        ):
            with self.subTest(detail=detail):
                self.rpc.side_effect = APIError({"code": code, "message": detail})
                response = self.client.post(SUBMIT, json={"reason": "Please reconsider."}, headers=AUTH)
                self.assertEqual(response.status_code, int(code[2:]))
                self.assertEqual(response.json()["detail"], detail)

    def test_queue_passes_actor_and_pagination_to_database(self):
        response = self.client.get("/review-requests?offset=25&limit=25", headers=AUTH)
        self.assertEqual(response.status_code, 200)
        self.db.rpc.assert_called_once_with("rems_expense_review_queue", {
            "p_actor_id": ACTOR, "p_offset": 25, "p_limit": 25,
        })
        self.assertEqual(self.client.get("/review-requests?limit=101", headers=AUTH).status_code, 422)

    def test_queue_denies_non_reviewers(self):
        self.rpc.side_effect = APIError({"code": "PT403", "message": "Reviewer access is required."})
        response = self.client.get("/review-requests", headers=AUTH)
        self.assertEqual(response.status_code, 403)
        self.assertEqual(response.json()["detail"], "Reviewer access is required.")

    def test_decision_uses_authenticated_reviewer_and_optional_approval_note(self):
        self.rpc.return_value = SimpleNamespace(data={"decision": "approved", "expense_status": "approved"})
        response = self.client.patch(DECIDE, json={"decision": "approved"}, headers=AUTH)
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json()["expense_status"], "approved")
        self.db.rpc.assert_called_once_with("rems_decide_expense_review", {
            "p_reviewer_id": ACTOR, "p_expense_id": EXPENSE, "p_decision": "approved", "p_reason": None,
        })

    def test_decision_allows_browser_preflight(self):
        response = self.client.options(DECIDE, headers={
            "Origin": main.FRONTEND_URL,
            "Access-Control-Request-Method": "PATCH",
            "Access-Control-Request-Headers": "authorization,content-type",
        })
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(response.headers["access-control-allow-origin"], main.FRONTEND_URL)

    def test_denial_requires_a_reason(self):
        for body in (
            {"decision": "denied"}, {"decision": "denied", "reason": " \t "},
            {"decision": "rejected"}, {"decision": "approved", "reason": "a" * 1001},
        ):
            with self.subTest(decision=body["decision"]):
                self.assertEqual(self.client.patch(DECIDE, json=body, headers=AUTH).status_code, 422)
        self.db.rpc.assert_not_called()

    def test_denial_forwards_trimmed_reason_and_permission_errors(self):
        payload = {"decision": "denied", "reason": "  Still missing documentation.  "}
        self.rpc.side_effect = APIError({"code": "PT403", "message": "You cannot decide the review for this expense."})
        response = self.client.patch(DECIDE, json=payload, headers=AUTH)
        self.assertEqual(response.status_code, 403)
        self.assertEqual(response.json()["detail"], "You cannot decide the review for this expense.")
        self.db.rpc.assert_called_once_with("rems_decide_expense_review", {
            "p_reviewer_id": ACTOR, "p_expense_id": EXPENSE,
            "p_decision": "denied", "p_reason": "Still missing documentation.",
        })

    def test_employee_history_uses_authenticated_user(self):
        response = self.client.get("/expenses", headers=AUTH)
        self.assertEqual(response.status_code, 200)
        self.db.rpc.assert_called_once_with("rems_employee_expense_history", {"p_actor_id": ACTOR})
