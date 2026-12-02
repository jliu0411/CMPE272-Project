import os
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

from fastapi.testclient import TestClient
from httpx import ConnectError
from postgrest.exceptions import APIError

with patch.dict(os.environ, {
    "SUPABASE_URL": "https://rems-test.example",
    "SUPABASE_SECRET_KEY": "sb_secret_test_placeholder",
}):
    from app import dependencies, main

ACTOR = "00000000-0000-0000-0000-000000000001"
TARGET = "00000000-0000-0000-0000-000000000002"
POLICY = "00000000-0000-0000-0000-000000000003"
AUTH = {"Authorization": "Bearer test-token"}
NEW_POLICY = {"role": "employee", "category": "Meals", "max_amount": "100.05"}
ADMIN_ROUTES = [
    ("GET", "/admin/dashboard", None),
    ("GET", "/admin/category-feedback-metrics", None),
    ("GET", "/admin/spending-report", None),
    ("GET", "/admin/users", None),
    ("PATCH", f"/admin/users/{TARGET}/role", {"role": "manager"}),
    ("PATCH", f"/admin/users/{TARGET}/manager", {"manager_id": ACTOR}),
    ("GET", "/admin/policies", None),
    ("POST", "/admin/policies", NEW_POLICY),
    ("PATCH", f"/admin/policies/{POLICY}", {"active": False}),
    ("GET", "/admin/expenses", None),
    ("GET", f"/admin/expenses/{TARGET}/audit-history", None),
]


class AdminEndpointTests(unittest.TestCase):
    def setUp(self):
        self.db = Mock()
        self.auth_client = Mock()
        self.auth_client.auth.get_user.return_value = SimpleNamespace(user=SimpleNamespace(id=ACTOR))
        self.profile_query = self.db.table.return_value.select.return_value.eq.return_value.limit.return_value
        self.set_role("admin")
        self.rpc = self.db.rpc.return_value.execute
        self.rpc.return_value = SimpleNamespace(data={"total": 0})
        self.enterContext(patch.object(dependencies, "db", self.db))
        self.enterContext(patch.object(dependencies, "auth_client", self.auth_client))
        self.client = self.enterContext(TestClient(main.app))

    def set_role(self, role):
        self.profile_query.execute.return_value = SimpleNamespace(data=[{"role": role}])

    def fail_rpc(self, code, message):
        self.rpc.side_effect = APIError({"code": code, "message": message})

    def test_category_feedback_metrics_returns_counts_for_signed_in_admin(self):
        counts = {"issued": 5, "accepted": 2, "dismissed": 1}
        self.rpc.return_value = SimpleNamespace(data=counts)

        response = self.client.get("/admin/category-feedback-metrics", headers=AUTH)

        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(response.json(), counts)
        self.db.rpc.assert_called_once_with(
            "rems_admin_category_feedback_metrics",
            {"p_actor_id": ACTOR},
        )


    def test_every_route_requires_a_token(self):
        for method, path, body in ADMIN_ROUTES:
            with self.subTest(path=path, method=method):
                self.assertEqual(self.client.request(method, path, json=body).status_code, 401)
        self.db.rpc.assert_not_called()

    def test_invalid_token_is_rejected(self):
        self.auth_client.auth.get_user.side_effect = ValueError("token rejected")
        self.assertEqual(self.client.get("/admin/dashboard", headers=AUTH).status_code, 401)

    def test_employee_and_manager_are_denied_from_all_routes(self):
        for role in ("employee", "manager"):
            self.set_role(role)
            for method, path, body in ADMIN_ROUTES:
                with self.subTest(role=role, path=path, method=method):
                    response = self.client.request(method, path, json=body, headers=AUTH)
                    self.assertEqual(response.status_code, 403, response.text)
            response = self.client.patch(f"/admin/users/{ACTOR}/role", json={"role": "admin"}, headers=AUTH)
            self.assertEqual(response.status_code, 403)
        self.db.rpc.assert_not_called()

    def test_admin_can_access_every_route(self):
        for method, path, body in ADMIN_ROUTES:
            with self.subTest(path=path, method=method):
                response = self.client.request(method, path, json=body, headers=AUTH)
                self.assertEqual(response.status_code, 201 if method == "POST" else 200, response.text)
                self.assertEqual(self.db.rpc.call_args.args[1]["p_actor_id"], ACTOR)
        self.auth_client.auth.get_user.assert_called_with("test-token")
        self.db.table.return_value.select.return_value.eq.assert_called_with("id", ACTOR)

    def test_changes_another_users_role_and_manager_through_rpc(self):
        response = self.client.patch(f"/admin/users/{TARGET}/role", json={"role": "manager"}, headers=AUTH)
        self.assertEqual(response.status_code, 200)
        self.db.rpc.assert_called_with("rems_admin_change_role", {
            "p_actor_id": ACTOR, "p_target_id": TARGET, "p_role": "manager",
        })
        response = self.client.patch(f"/admin/users/{TARGET}/manager", json={"manager_id": None}, headers=AUTH)
        self.assertEqual(response.status_code, 200)
        self.db.rpc.assert_called_with("rems_admin_change_manager", {
            "p_actor_id": ACTOR, "p_target_id": TARGET, "p_manager_id": None,
        })

    def test_self_demotion_conflict_is_returned(self):
        self.fail_rpc("PT409", "You cannot demote your own administrator account.")
        response = self.client.patch(f"/admin/users/{ACTOR}/role", json={"role": "employee"}, headers=AUTH)
        self.assertEqual(response.status_code, 409)
        self.assertIn("demote your own", response.json()["detail"])

    def test_manager_validation_error_is_returned(self):
        self.fail_rpc("PT400", "Select an existing manager or administrator.")
        response = self.client.patch(f"/admin/users/{TARGET}/manager", json={"manager_id": POLICY}, headers=AUTH)
        self.assertEqual(response.status_code, 400)
        self.assertEqual(response.json()["detail"], "Select an existing manager or administrator.")

    def test_invalid_limits_and_null_updates_never_reach_sql(self):
        for amount in ["-1", "100.001", "10000000000", "NaN", None]:
            with self.subTest(amount=amount):
                response = self.client.post("/admin/policies", json={**NEW_POLICY, "max_amount": amount}, headers=AUTH)
                self.assertEqual(response.status_code, 422)
        for body in ({}, {"active": None}, {"category": "Invalid"}):
            response = self.client.patch(f"/admin/policies/{POLICY}", json=body, headers=AUTH)
            self.assertEqual(response.status_code, 422)
        self.db.rpc.assert_not_called()

    def test_serializes_amounts_as_decimal_strings(self):
        response = self.client.post("/admin/policies", json=NEW_POLICY, headers=AUTH)
        self.assertEqual(response.status_code, 201)
        self.assertEqual(self.db.rpc.call_args.args[1]["p_changes"]["max_amount"], "100.05")

    def test_duplicate_policy_conflict_is_returned(self):
        self.fail_rpc("PT409", "An active policy already exists for this role and category.")
        response = self.client.post("/admin/policies", json=NEW_POLICY, headers=AUTH)
        self.assertEqual(response.status_code, 409)
        self.assertIn("active policy already exists", response.json()["detail"])

    def test_filter_pagination_and_sort_are_forwarded(self):
        response = self.client.get(
            "/admin/expenses",
            params={"search": " Alice ", "status": "pending", "category": "Meals",
                    "sort": "amount_desc", "offset": 25, "limit": 25},
            headers=AUTH,
        )
        self.assertEqual(response.status_code, 200)
        self.db.rpc.assert_called_with("rems_admin_expenses", {
            "p_actor_id": ACTOR, "p_search": "Alice", "p_status": "pending",
            "p_category": "Meals", "p_sort": "amount_desc", "p_offset": 25, "p_limit": 25,
        })
        self.assertEqual(self.client.get("/admin/expenses?limit=101", headers=AUTH).status_code, 422)

    def test_internal_database_details_are_hidden(self):
        self.fail_rpc("42501", "Secret database details")
        with self.assertLogs("app.dependencies", level="ERROR"):
            response = self.client.get("/admin/dashboard", headers=AUTH)
        self.assertEqual(response.status_code, 500)
        self.assertEqual(response.json(), {"detail": "Unable to load company statistics."})

    def test_expense_audit_history_forwards_expense_id_and_pagination(self):
        response = self.client.get(
            f"/admin/expenses/{TARGET}/audit-history", params={"offset": 25, "limit": 25}, headers=AUTH,
        )
        self.assertEqual(response.status_code, 200)
        self.db.rpc.assert_called_once_with("rems_admin_expense_audit_history", {
            "p_actor_id": ACTOR, "p_expense_id": TARGET, "p_offset": 25, "p_limit": 25,
        })
        invalid = self.client.get(f"/admin/expenses/{TARGET}/audit-history?limit=101", headers=AUTH)
        self.assertEqual(invalid.status_code, 422)

    def test_expense_audit_history_returns_not_found_for_unknown_expense(self):
        self.fail_rpc("PT404", "Expense not found.")
        response = self.client.get(f"/admin/expenses/{TARGET}/audit-history", headers=AUTH)
        self.assertEqual(response.status_code, 404)
        self.assertEqual(response.json(), {"detail": "Expense not found."})

    def test_spending_report_forwards_optional_expense_dates(self):
        for params, start, end in (
            ({}, None, None),
            ({"start_date": "2025-02-01"}, "2025-02-01", None),
            ({"start_date": "2025-02-01", "end_date": "2025-02-28"}, "2025-02-01", "2025-02-28"),
        ):
            with self.subTest(params=params):
                response = self.client.get("/admin/spending-report", params=params, headers=AUTH)
                self.assertEqual(response.status_code, 200)
                self.db.rpc.assert_called_with("rems_admin_spending_report", {
                    "p_actor_id": ACTOR, "p_start_date": start, "p_end_date": end,
                })

    def test_spending_report_rejects_invalid_expense_dates(self):
        response = self.client.get("/admin/spending-report?start_date=2025-02-30", headers=AUTH)
        self.assertEqual(response.status_code, 422)
        response = self.client.get(
            "/admin/spending-report?start_date=2025-02-28&end_date=2025-02-01", headers=AUTH,
        )
        self.assertEqual(response.status_code, 422)
        self.assertEqual(response.json()["detail"], "Start date must be on or before end date.")
        self.db.rpc.assert_not_called()

    def test_authorization_lookup_failures_are_handled(self):
        self.profile_query.execute.side_effect = ConnectError("Private database address")
        with self.assertLogs("app.admin", level="ERROR"):
            response = self.client.get("/admin/dashboard", headers=AUTH)
        self.assertEqual(response.status_code, 500)
        self.assertEqual(response.json(), {"detail": "Unable to verify administrator access."})

    def test_admin_patch_passes_cors_preflight(self):
        response = self.client.options(f"/admin/users/{TARGET}/role", headers={
            "Origin": main.FRONTEND_URL, "Access-Control-Request-Method": "PATCH",
            "Access-Control-Request-Headers": "authorization,content-type",
        })
        self.assertEqual(response.status_code, 200)
