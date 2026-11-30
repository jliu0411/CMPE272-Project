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
        main.app.dependency_overrides[main.current_user] = (
            lambda: SimpleNamespace(id="employee")
        )
        self.client = TestClient(main.app)

    def tearDown(self):
        main.app.dependency_overrides.clear()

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