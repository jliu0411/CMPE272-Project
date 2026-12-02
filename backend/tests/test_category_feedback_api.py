import unittest
from types import SimpleNamespace
from unittest.mock import patch
from uuid import UUID

from fastapi.testclient import TestClient

from app import main


class CategoryFeedbackAPITests(unittest.TestCase):
    def setUp(self):
        self.employee_id = UUID("00000000-0000-4000-8000-000000000001")
        self.suggestion_id = "00000000-0000-4000-8000-000000000032"
        self.url = f"/ai/category-suggestions/{self.suggestion_id}/feedback"

        def signed_in_employee():
            return SimpleNamespace(id=self.employee_id)

        self.enterContext(patch.dict(
            main.app.dependency_overrides,
            {main.current_user: signed_in_employee},
        ))
        self.rpc = self.enterContext(patch.object(main, "execute_rpc"))
        self.client = self.enterContext(TestClient(main.app))

    def test_accept_and_dismiss_use_signed_in_employee(self):
        for choice in ("accepted", "dismissed"):
            with self.subTest(choice=choice):
                self.rpc.reset_mock()
                self.rpc.return_value = {"response": choice}

                response = self.client.post(self.url, json={"response": choice})

                self.assertEqual(response.status_code, 200, response.text)
                self.assertEqual(response.json(), {"response": choice})
                self.rpc.assert_called_once_with(
                    main.db,
                    "rems_category_feedback",
                    {
                        "p_actor_id": str(self.employee_id),
                        "p_suggestion_id": self.suggestion_id,
                        "p_response": choice,
                    },
                    "Unable to record suggestion feedback.",
                )

    def test_invalid_feedback_is_rejected_before_database_call(self):
        response = self.client.post(self.url, json={"response": "maybe"})

        self.assertEqual(response.status_code, 422, response.text)
        self.rpc.assert_not_called()
