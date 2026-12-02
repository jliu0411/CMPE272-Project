import os
import unittest
from types import SimpleNamespace
from unittest.mock import patch

from fastapi.testclient import TestClient

with patch.dict(os.environ, {
    "SUPABASE_URL": "https://rems-test.example",
    "SUPABASE_SECRET_KEY": "sb_secret_test_placeholder",
}):
    from app import main


class CategoryAPITests(unittest.TestCase):
    def setUp(self):
        db_patch = patch.object(main, "db")
        self.db = db_patch.start()
        self.addCleanup(db_patch.stop)
        self.audit_insert = self.db.table.return_value.insert
        self.audit_insert.return_value.execute.return_value.data = [
            {"id": "00000000-0000-4000-8000-000000000032"}
        ]
        main.app.dependency_overrides[main.current_user] = (
            lambda: SimpleNamespace(id="employee")
        )
        self.client = TestClient(main.app)

    def tearDown(self):
        main.app.dependency_overrides.clear()

    def test_disabled_ai_keeps_category_manual(self):
        with patch.dict(os.environ, {"REMS_AI_ENABLED": "false"}), \
             patch.object(main, "suggest_category") as suggest:
            response = self.client.post(
                "/ai/category-suggestion",
                json={"description": "Lunch at a restaurant"},
            )

        self.assertEqual(response.status_code, 200)
        result = response.json()
        self.assertTrue(result["abstained"])
        self.assertIsNone(result["category"])
        self.assertIn("manually", result["reason"])
        suggest.assert_not_called()

    def test_issued_suggestion_has_an_audit_id(self):
        description = "Private test lunch at a restaurant"
        audit_id = "00000000-0000-4000-8000-000000000032"

        with patch.object(main, "db") as db:
            insert = db.table.return_value.insert
            insert.return_value.execute.return_value.data = [{"id": audit_id}]

            response = self.client.post(
                "/ai/category-suggestion",
                json={"description": description},
            )

        self.assertEqual(response.status_code, 200)
        result = response.json()
        self.assertEqual(result["category"], "Meals")
        self.assertEqual(result.get("suggestion_id"), audit_id)
        db.table.assert_called_once_with("audit_logs")
        insert.assert_called_once_with({
            "actor_id": "employee",
            "action": "ai_category_suggested",
            "details": {"category": "Meals"},
        })

    def test_missing_audit_id_offers_manual_entry(self):
        self.audit_insert.return_value.execute.return_value.data = []
        response = self.client.post(
            "/ai/category-suggestion",
            json={"description": "Lunch at a restaurant"},
        )

        self.assertEqual(response.status_code, 200)
        result = response.json()
        self.assertTrue(result["abstained"])
        self.assertIsNone(result["category"])
        self.assertIsNone(result["suggestion_id"])
        self.assertIn("manually", result["reason"])

    def test_returns_category_suggestion(self):
        response = self.client.post(
            "/ai/category-suggestion",
            json={
                "description": "Lunch with a customer at a restaurant",
            },
        )

        self.assertEqual(response.status_code, 200)
        self.assertEqual(
            response.json()["category"],
            "Meals",
        )
        self.assertFalse(
            response.json()["abstained"]
        )

    def test_returns_abstention_for_ambiguous_text(self):
        response = self.client.post(
            "/ai/category-suggestion",
            json={
                "description": "Buy office equipment for the team",
            },
        )

        self.assertEqual(response.status_code, 200)
        self.assertTrue(
            response.json()["abstained"]
        )
        self.assertIsNone(
            response.json()["category"]
        )


if __name__ == "__main__":
    unittest.main()