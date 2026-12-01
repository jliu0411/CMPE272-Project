import json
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

from app.ai import ReceiptExtraction, SuggestedField


class ReceiptAPITests(unittest.TestCase):
    def setUp(self):
        main.app.dependency_overrides[main.current_user] = (
            lambda: SimpleNamespace(id="employee")
        )
        self.client = TestClient(main.app)

    def tearDown(self):
        main.app.dependency_overrides.clear()

    def test_returns_structured_receipt_preview(self):
        extraction = ReceiptExtraction(
            merchant=SuggestedField(
                value="Acme Cafe",
                confidence=0.9,
                source="receipt",
            ),
            total=SuggestedField(
                value="24.50",
                confidence=0.9,
                source="receipt",
            ),
        )

        with patch.object(
            main,
            "extract_text_from_bytes",
            return_value="receipt text",
        ), patch.object(
            main,
            "parse_receipt_text",
            return_value=extraction,
        ):
            response = self.client.post(
                "/ai/receipts/extract",
                files={
                    "receipt": (
                        "receipt.pdf",
                        b"%PDF-1.4 test receipt",
                        "application/pdf",
                    )
                },
            )

        self.assertEqual(response.status_code, 200)
        self.assertEqual(
            response.json()["merchant"]["value"],
            "Acme Cafe",
        )
        self.assertEqual(
            response.json()["total"]["value"],
            "24.50",
        )
        self.assertTrue(
            response.json()["requires_confirmation"]
        )
    def test_unreadable_pdf_falls_back_to_manual_entry(self):
        response = self.client.post(
            "/ai/receipts/extract",
            files={
                "receipt": (
                    "incomplete.pdf",
                    b"%PDF-1.4\n",
                    "application/pdf",
                )
            },
        )

        self.assertEqual(response.status_code, 200)
        preview = response.json()
        self.assertTrue(preview["requires_confirmation"])
        self.assertIsNone(preview["total"]["value"])
        self.assertTrue(
            any("manually" in warning.lower() for warning in preview["warnings"]),
            preview["warnings"],
        )

    def test_unreadable_receipt_logs_only_monitoring_fields(self):
        filename = "private-test-filename.pdf"
        receipt_text = "private-test-receipt-text"
        token = "private-test-token"

        with self.assertLogs("uvicorn.error", level="INFO") as captured:
            response = self.client.post(
                "/ai/receipts/extract",
                headers={"Authorization": f"Bearer {token}"},
                files={
                    "receipt": (
                        filename,
                        f"%PDF-1.4\n{receipt_text}".encode(),
                        "application/pdf",
                    )
                },
            )

        self.assertEqual(response.status_code, 200)
        messages = [record.getMessage() for record in captured.records]
        for private_value in (filename, receipt_text, token):
            self.assertNotIn(private_value, "\n".join(messages))

        events = [json.loads(msg) for msg in messages if msg.startswith("{")]
        self.assertEqual(len(events), 1)
        event = events[0]
        self.assertEqual(set(event), {
            "event", "operation", "status", "outcome",
            "latency_ms", "estimated_model_cost_usd",
        })
        self.assertEqual(event["event"], "ai_request")
        self.assertEqual(event["operation"], "receipt_extraction")
        self.assertEqual(event["status"], 200)
        self.assertEqual(event["outcome"], "fallback")
        self.assertGreaterEqual(event["latency_ms"], 0)
        self.assertEqual(event["estimated_model_cost_usd"], 0.0)

    def test_rejects_unsupported_receipt_type(self):
        response = self.client.post(
            "/ai/receipts/extract",
            files={
                "receipt": (
                    "receipt.txt",
                    b"not a receipt image",
                    "text/plain",
                )
            },
        )

        self.assertEqual(response.status_code, 400)


if __name__ == "__main__":
    unittest.main()
