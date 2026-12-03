import os
import unittest
from datetime import date
from unittest.mock import patch

from fastapi.testclient import TestClient

with patch.dict(os.environ, {
    "SUPABASE_URL": "https://rems-test.example",
    "SUPABASE_SECRET_KEY": "sb_secret_test_placeholder",
}):
    from app import main, policy_assistant


class PolicyAssistantTests(unittest.TestCase):
    def setUp(self):
        self.enterContext(patch.dict(main.app.dependency_overrides, {
            policy_assistant.current_user: lambda: object(),
        }))
        self.retrieve = self.enterContext(patch.object(policy_assistant, "retrieve_policy_passages"))
        self.client = self.enterContext(TestClient(main.app))

    def ask(self, question):
        response = self.client.post(
            "/policy-assistant/ask",
            headers={"Authorization": "Bearer employee-test-token"},
            json={"question": question, "as_of": "2026-12-02"},
        )
        self.assertEqual(response.status_code, 200, response.text)
        return response.json()

    def passage(self, excerpt):
        return {
            "passage_id": "00000000-0000-4000-8000-000000000001",
            "title": "Employee Receipt Policy",
            "version": "1",
            "source_reference": "Development fixture",
            "section_heading": "Receipts",
            "excerpt": excerpt,
        }

    def test_supported_categories_retrieve_and_cite_the_exact_passage(self):
        for category, question in (
            ("meal", "Do I need a receipt for a meal?"),
            ("travel", "Are receipts required for travel?"),
            ("equipment", "Is a receipt required for equipment?"),
            ("office supplies", "Do I need receipts for office supplies?"),
            ("transportation", "Are receipts required for transportation reimbursements?"),
        ):
            with self.subTest(category=category):
                passage = self.passage(f"Receipts are required for {category} reimbursements.")
                self.retrieve.return_value = [passage]
                self.assertEqual(self.ask(question), {
                    "answer": passage["excerpt"], "citations": [passage], "abstained": False,
                })
                request, token = self.retrieve.call_args.args
                self.assertEqual(request.question, f"{category} receipts")
                self.assertEqual(request.as_of, date(2026, 12, 2))
                self.assertEqual(token, "employee-test-token")

    def test_abstains_for_missing_mismatched_or_ambiguous_evidence(self):
        equipment = self.passage("Receipts are required for equipment reimbursements.")
        transport = self.passage("Receipts are required for transportation reimbursements.")
        for passages in ([], [transport], [equipment, transport]):
            with self.subTest(passages=passages):
                self.retrieve.return_value = passages
                self.assertEqual(self.ask("Are receipts required for equipment?"), {
                    "answer": None, "citations": [], "abstained": True,
                })

    def test_compound_approval_and_limit_questions_abstain_before_retrieval(self):
        for question in (
            "Are receipts required for equipment, and will I be approved?",
            "What is the equipment spending limit?",
        ):
            self.assertTrue(self.ask(question)["abstained"])
        self.retrieve.assert_not_called()
